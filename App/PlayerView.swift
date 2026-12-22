import AVKit
import CoreImage
import CoreMedia
import SwiftUI

struct PlayerView: View {
    let title: String
    let urlString: String
    /// Set for VOD so progress is saved and resumed; nil for live.
    var vodItem: VodItem?
    var episode: Episode?
    /// Headers returned by a plugin's play() (Referer / User-Agent ...).
    var headers: [String: String] = [:]
    /// 直播标记（选核/缓冲策略不同）；点播默认 false。
    var isLive: Bool = false
    /// 下一集直链（有则片尾预热；需解析的地址自动跳过）。
    var nextEpisodeURLString: String?
    var onEnded: (() -> Void)?
    /// 上一集（助手「上一集」指令用）；无选集上下文时为 nil。
    var onPrevious: (() -> Void)?
    /// 直播自动换源回调（LivePlayerView 注入）：返回 true 表示
    /// 已自动切到同频道其他线路，本页不用再走卡顿/失败自救；
    /// 返回 false（单线路/线路试完）继续原有重连/换核逻辑。
    var onLiveStall: (() -> Bool)?
    var onLiveFailure: (() -> Bool)?
    /// 直播时遥控上下键直接换台（少按几下，不用开数字键盘）。
    var onLiveChannelStep: ((Int) -> Void)?

    @EnvironmentObject private var store: Store
    @State private var player: AVPlayer?
    @AppStorage("playbackRate") private var rate: Double = 1.0
    @AppStorage("skipIntroSeconds") private var skipIntro: Double = 0
    @AppStorage("skipOutroSeconds") private var skipOutro: Double = 0
    @State private var outroTriggered = false
    @AppStorage("playbackKernel") private var kernel = "auto"
    @State private var timeObserver: Any?
    @State private var cues: [SubtitleCue] = []
    @State private var currentCue = ""
    @State private var subtitleURL = ""
    @State private var showSubtitlePrompt = false
    @State private var danmaku: [DanmakuItem] = []
    @State private var nowSeconds: Double = 0
    @State private var danmakuURL = ""
    @State private var showDanmakuPrompt = false
    @AppStorage("companionMode") private var companion = true
    @AppStorage("companionWhisper") private var companionWhisper = true
    @AppStorage(AssistantIdentity.nameKey) private var assistantName = "Muse One"
    @ObservedObject private var presence = MusePresence.shared
    @ObservedObject private var commandCenter = PlayerCommandCenter.shared
    @State private var playbackToken: UUID?
    @State private var whisperText = ""
    @State private var lastWhisperAt = Date.distantPast
    @State private var whisperedEmotions: Set<String> = []
    @State private var vlcPlaying = true
    @State private var showAudioTrackSheet = false
    @State private var companionSway = false
    @State private var durationSeconds: Double = 0
    @State private var isPlaying = true
    @State private var showCompanionChat = false
    /// Transient "快进 10 秒" hint (tvOS remote / iOS double-tap).
    @State private var seekHint = ""
    @State private var showSubtitleSearch = false
    /// 音轨（AVPlayer audible media selection group）。
    @State private var audioGroup: AVMediaSelectionGroup?
    @State private var audioOptions: [AVMediaSelectionOption] = []
    @State private var selectedAudioName = ""
    // 2.0 智能选核/卡顿自救/下一集预热状态
    @State private var kernelOverride: String?
    @State private var showKernelInfo = false
    @State private var stallTimes: [Date] = []
    @State private var stallBanner = ""
    @State private var bitrateCapped = false
    @State private var nextPreloaded = false
    @State private var preloadedAsset: AVURLAsset?
    // 内核升级：失败自动换核/断线重连/卡顿分级/双核轨道
    @State private var recoveryAttempt = 0
    @State private var triedKernels: Set<PlaybackKernelChoice> = []
    @State private var failureHandled = false
    @State private var resumePosition: Double = 0
    @State private var vlcRestartToken = 0
    @State private var vlcAudioTracks: [PlaybackTrackInfo] = []
    @State private var vlcSubtitleTracks: [PlaybackTrackInfo] = []
    @State private var vlcTrackCommand: VLCTrackCommand?
    @State private var vlcTrackSeq = 0
    @State private var stallLevel = 0
    @State private var lastStallAt: Date?
    @State private var vlcProgressTicks = 0
    @AppStorage("subtitleOffsetSeconds") private var subtitleOffset: Double = 0
    /// 内置字幕轨（AVPlayer legible media selection group）。
    @State private var legibleGroup: AVMediaSelectionGroup?
    @State private var legibleOptions: [AVMediaSelectionOption] = []
    @State private var selectedLegibleName = ""
    // tvOS 底部控制条：显示/自动隐藏 + 焦点落点
    @State private var showSubtitleSheet = false
    @State private var showMoreSheet = false
    #if os(tvOS)
    @State private var showTVControls = true
    @State private var tvControlsHideTask: Task<Void, Never>?
    @FocusState private var tvFocus: TVPlayerFocus?
    #endif

    /// 2.0 智能选核：按格式/直播/协议自动选，并能说明为什么。
    private var kernelDecision: PlaybackKernelDecision {
        SmartKernel.decide(urlString: urlString,
                           preference: kernelOverride ?? kernel,
                           isLiveHint: isLive)
    }

    /// 非系统核（VLC / 强核 mpv）共用同一套控制面与轨道模型。
    private var useExternalKernel: Bool {
        kernelDecision.choice != .system
    }

    private var useStrongKernel: Bool {
        kernelDecision.choice == .strong
    }

    var body: some View {
        content
            .overlay(alignment: .topLeading) { kernelBadge }
            .overlay(alignment: .top) { stallBannerView }
            #if os(tvOS)
            // 全屏沉浸：无导航栏，底部控制条浮在画面上，
            // 6 秒无操作自动收起只剩细进度线。
            .overlay(alignment: .bottom) { tvControlsOverlay }
            .ignoresSafeArea()
            .toolbar(.hidden, for: .navigationBar)
            #else
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { playerToolbar }
            #endif
            .alert("加载弹幕", isPresented: $showDanmakuPrompt) {
                TextField("弹幕地址（XML / JSON）", text: $danmakuURL)
                Button("加载") { Task { await loadDanmaku() } }
                Button("取消", role: .cancel) {}
            }
            .alert("加载字幕", isPresented: $showSubtitlePrompt) {
                TextField("字幕地址（.srt / .vtt）", text: $subtitleURL)
                Button("加载") { Task { await loadSubtitles() } }
                Button("取消", role: .cancel) {}
            }
            .sheet(isPresented: $showSubtitleSearch) {
                SubtitleSearchView(initialQuery: title) { picked in
                    cues = picked
                }
            }
            .sheet(isPresented: $showCompanionChat) {
                AIChatView()
                    .environmentObject(store)
            }
            .sheet(isPresented: $showAudioTrackSheet) {
                audioTrackSheet
            }
            .sheet(isPresented: $showSubtitleSheet) {
                subtitleSheet
            }
            .sheet(isPresented: $showMoreSheet) {
                moreSheet
            }
            .alert("播放核", isPresented: $showKernelInfo) {
                if kernelDecision.choice != .system {
                    Button("换系统核") { kernelOverride = "av" }
                }
                if kernelDecision.choice != .vlc {
                    Button("换 VLC 核") { kernelOverride = "vlc" }
                }
                if kernelDecision.choice != .strong {
                    Button("换强核 mpv") { kernelOverride = "strong" }
                }
                Button("恢复自动") { kernelOverride = nil }
                Button("知道了", role: .cancel) {}
            } message: {
                Text(kernelDecision.explanation
                     + (nextPreloaded ? "\n下一集已预热，播完衔接更快。" : "")
                     + "\n\n格式覆盖：\n" + FormatCoverageTable.summaryText
                     + "\n\n" + PlaybackKernelRegistry.strongKernelNote)
            }
            .onReceive(Timer.publish(every: 1, on: .main, in: .common)
                .autoconnect()) { _ in
                isPlaying = useExternalKernel ? vlcPlaying : (player?.rate ?? 0) > 0
                if !useExternalKernel, player?.currentItem?.status == .failed {
                    handleFailure(.network)
                }
                if bitrateCapped,
                   StallEscalation.shouldRestoreBitrate(
                       lastStall: lastStallAt) {
                    bitrateCapped = false
                    stallLevel = 0
                    player?.currentItem?.preferredPeakBitRate = 0
                }
                syncPresence()
            }
            .onChange(of: commandCenter.last) { _, envelope in
                if let envelope { execute(envelope.command) }
            }
            .onChange(of: kernelDecision.choice) { _, choice in
                // 换核（手动/自动/卡顿自救）：停旧核、起新核，
                // 从刚才的进度接着播，不从头来。
                resumePosition = nowSeconds
                failureHandled = false
                vlcAudioTracks = []
                vlcSubtitleTracks = []
                if choice != .system {
                    player?.pause()
                    player = nil
                } else {
                    start()
                }
                syncPresence()
            }
            .onReceive(NotificationCenter.default.publisher(
                for: .AVPlayerItemPlaybackStalled)) { _ in
                handleStall()
            }
            .onReceive(NotificationCenter.default.publisher(
                for: .AVPlayerItemFailedToPlayToEndTime)) { _ in
                if !useExternalKernel { handleFailure(.network) }
            }
            .onChange(of: companionEmotion) { _, emotion in
                maybeWhisper(emotion)
                syncPresence()
            }
            .onAppear {
                playbackToken = presence.beginPlayback()
                #if os(tvOS)
                pokeTVControls()
                #endif
                start()
                syncPresence()
                maybeWhisper(companionEmotion, force: true)
            }
            .onDisappear {
                stop()
                if let playbackToken {
                    presence.playbackEnded(token: playbackToken)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if useExternalKernel {
            externalContent
        } else if let player {
            avContent(player)
        } else {
            loadingView
        }
    }

    @ViewBuilder
    private var externalContent: some View {
        #if os(iOS) || os(tvOS)
        Group {
            if useStrongKernel {
                MPVPlayerView(
                    urlString: urlString, headers: headers,
                    rate: rate,
                    preferredAudioLanguage:
                        AVPlaybackPreferences.preferredAudioLanguage,
                    isLive: isLive,
                    stallLevel: stallLevel,
                    startPositionSeconds: resumePosition,
                    restartToken: vlcRestartToken,
                    onEnded: onEnded,
                    onError: { handleFailure(.unknown) },
                    onStall: { handleStall() },
                    onTime: { position, duration in
                        handleVLCTime(position: position,
                                      duration: duration)
                    },
                    onTracks: { audio, subtitles in
                        vlcAudioTracks = audio
                        vlcSubtitleTracks = subtitles
                    },
                    command: commandCenter.last,
                    trackCommand: vlcTrackCommand)
            } else {
                VLCPlayerView(
                urlString: urlString, headers: headers,
                rate: rate,
                preferredAudioLanguage:
                    AVPlaybackPreferences.preferredAudioLanguage,
                isLive: isLive,
                stallLevel: stallLevel,
                startPositionSeconds: resumePosition,
                restartToken: vlcRestartToken,
                onEnded: onEnded,
                onError: { handleFailure(.unknown) },
                onStall: { handleStall() },
                onTime: { position, duration in
                    handleVLCTime(position: position, duration: duration)
                },
                onTracks: { audio, subtitles in
                    vlcAudioTracks = audio
                    vlcSubtitleTracks = subtitles
                },
                command: commandCenter.last,
                trackCommand: vlcTrackCommand)
            }
        }
        .overlay {
            if !danmaku.isEmpty {
                DanmakuOverlay(items: danmaku, now: nowSeconds)
            }
        }
        .overlay(alignment: .bottom) { subtitleOverlay }
        .overlay(alignment: .bottomTrailing) { companionOverlay }
        .overlay { seekHintView }
        #if os(tvOS)
        // 外部核（VLC/强核）同样支持遥控与底部控制条：
        // 方向键逻辑与系统核共用 handleTVMove。
        .focusable()
        .focused($tvFocus, equals: .video)
        .onMoveCommand { direction in handleTVMove(direction) }
        .onPlayPauseCommand { togglePlayPauseTV() }
        #endif
        #else
        EmptyHint(title: "此格式需要 VLC / 强核",
                  message: "Mac 版暂不支持，请在 iPhone 或 Apple TV 上播放。")
        #endif
    }

    private func avContent(_ player: AVPlayer) -> some View {
        Group {
            #if os(iOS) || os(tvOS)
            PiPPlayerView(player: player)
            #else
            VideoPlayer(player: player)
            #endif
        }
        .overlay {
            if !danmaku.isEmpty {
                DanmakuOverlay(items: danmaku, now: nowSeconds)
            }
        }
        .overlay(alignment: .bottomTrailing) { companionOverlay }
        .overlay(alignment: .leading) { edgeSeekOverlay(seconds: -10) }
        .overlay(alignment: .trailing) { edgeSeekOverlay(seconds: 10) }
        .overlay(alignment: .bottom) { subtitleOverlay }
        .overlay { seekHintView }
        #if os(tvOS)
        // Siri Remote：左右快退/快进、下键进底部控制条、
        // 上键收起、播放暂停键切换（见 handleTVMove）。
        .focusable()
        .focused($tvFocus, equals: .video)
        .onMoveCommand { direction in handleTVMove(direction) }
        .onPlayPauseCommand { togglePlayPauseTV() }
        #endif
    }

    /// 陪看情绪与助手页共享同一套（AssistantBrain）：随剧情阶段
    /// 兴奋/开心/紧张/感动/不舍，暂停时等你，深夜关心模式。
    /// 画面上只留 Muse 本人：没有状态栏、没有大卡片。
    private var companionEmotion: MuseEmotion {
        let progress = durationSeconds > 0
            ? nowSeconds / durationSeconds : 0
        return MuseEmotion.companion(
            progress: progress, isPlaying: isPlaying,
            hour: Calendar.current.component(.hour, from: Date()))
    }

    private var companionGlow: Color {
        switch companionEmotion {
        case .excited, .proud: return Theme.amber
        case .happy: return .pink
        case .tense: return .purple
        case .moved: return .cyan
        case .reluctant: return .orange
        case .sleepy: return .indigo
        case .calm, .waiting: return Theme.amber.opacity(0.6)
        }
    }

    private var companionTilt: Double {
        switch companionEmotion {
        case .excited: return 7
        case .happy, .proud: return 5
        case .tense: return 2.5
        case .moved: return 3
        case .reluctant: return 4
        case .calm, .waiting, .sleepy: return 2
        }
    }

    /// 左上角小徽章：当前核 + 格式，点开看为什么这么选、可换核。
    /// 只留主字，不挡画面。
    private var kernelBadge: some View {
        Button { showKernelInfo = true } label: {
            HStack(spacing: 5) {
                Image(systemName: useStrongKernel ? "bolt.fill" : useExternalKernel ? "film.stack" : "play.rectangle")
                Text(kernelDecision.badgeText)
                    .font(.caption.bold())
                if nextPreloaded {
                    Image(systemName: "bolt.fill").font(.caption2)
                }
            }
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(.ultraThinMaterial, in: Capsule())
            .background(Color.black.opacity(0.45), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.amber.opacity(0.7),
                                            lineWidth: 1.2))
        }
        .buttonStyle(.plain)
        .padding(12)
        .accessibilityLabel("播放核：\(kernelDecision.explanation)，点开可换核")
    }

    @ViewBuilder
    private var stallBannerView: some View {
        if !stallBanner.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "wifi.exclamationmark")
                Text(stallBanner).font(.subheadline.weight(.medium))
                if stallLevel >= 2 {
                    Button("换个核试试") {
                        stallBanner = ""
                        if let next = KernelFallbackPlanner.nextKernel(
                            current: kernelDecision.choice,
                            tried: triedKernels) {
                            triedKernels.insert(kernelDecision.choice)
                            kernelOverride = next.preferenceValue
                        }
                    }
                    .font(.subheadline.bold())
                    .foregroundStyle(Theme.amber)
                }
                Button("知道了") { stallBanner = "" }
                    .font(.subheadline.bold())
                    .foregroundStyle(Theme.amber)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(.black.opacity(0.72),
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Theme.amber.opacity(0.6)))
            .padding(.top, 52).padding(.horizontal)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// 卡顿分级自救：降码率阶梯保流畅，反复卡给一键换核，
    /// 90 秒顺了自动恢复清晰度（见 StallEscalation）。
    private func handleStall() {
        // 直播多线路：先给自动换源判定（卡够次数就换线）。
        if isLive, let onLiveStall, onLiveStall() { return }
        let now = Date()
        stallTimes.append(now)
        stallTimes = stallTimes.filter {
            now.timeIntervalSince($0) <= 120
        }
        lastStallAt = now
        let plan = StallEscalation.plan(stallTimes: stallTimes,
                                        isLive: isLive, now: now)
        stallLevel = plan.level
        if plan.bitrateCap > 0 {
            bitrateCapped = true
            player?.currentItem?.preferredPeakBitRate = plan.bitrateCap
        }
        if let message = plan.message {
            showBanner(message)
        }
    }

    private func showBanner(_ message: String) {
        withAnimation { stallBanner = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            withAnimation { stallBanner = "" }
        }
    }

    /// 播放失败统一入口：自动模式先退避重连、再自动换核；
    /// 手动选核不擅自换，只提示（见 KernelFallbackPlanner）。
    private func handleFailure(_ kind: PlaybackFailureKind) {
        guard !failureHandled else { return }
        failureHandled = true
        // 直播多线路：失败立刻自动换线，不等退避重连；
        // 没线路可换时回调返回 false，继续下面的重连/换核。
        if isLive, let onLiveFailure, onLiveFailure() { return }
        let current = kernelDecision.choice
        let action = KernelFallbackPlanner.nextAction(
            current: current,
            preference: kernelOverride ?? kernel,
            failure: kind,
            attempt: recoveryAttempt,
            isLive: isLive,
            otherKernelCanPlay: KernelFallbackPlanner
                .otherKernelCanPlay(urlString: urlString, current: current),
            tried: triedKernels)
        switch action {
        case .reconnect(let delay, let message):
            recoveryAttempt += 1
            resumePosition = nowSeconds
            showBanner(message)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                failureHandled = false
                if useExternalKernel {
                    vlcRestartToken += 1
                } else {
                    player?.pause()
                    player = nil
                    start()
                }
            }
        case .switchKernel(let to, let message):
            recoveryAttempt = 0
            triedKernels.insert(current)
            showBanner(message)
            kernelOverride = to.preferenceValue
        case .giveUp(let message):
            recoveryAttempt = 0
            showBanner(message)
        }
    }

    /// VLC 进度回调：字幕/弹幕/陪看/续播与系统核同一套。
    private func handleVLCTime(position: Double, duration: Double) {
        nowSeconds = position
        if duration > 0 { durationSeconds = duration }
        if !cues.isEmpty {
            currentCue = SubtitleCueLookup.currentText(
                cues: cues, position: position,
                offsetSeconds: subtitleOffset)
        }
        maybePreloadNext(position: position, duration: duration)
        vlcProgressTicks += 1
        if vlcProgressTicks % 5 == 0, let vodItem, let episode {
            store.recordProgress(item: vodItem, episode: episode,
                                 position: position)
        }
        if skipOutro > 0, !outroTriggered, episode != nil,
           duration > skipOutro + 60,
           position >= duration - skipOutro {
            outroTriggered = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                onEnded?()
            }
        }
    }

    /// 下一集预热：片尾提前加载直链资产元数据，衔接更快。
    private func maybePreloadNext(position: Double, duration: Double) {
        guard !nextPreloaded,
              NextEpisodePreloader.shouldPreload(
                position: position, duration: duration,
                nextURLString: nextEpisodeURLString),
              let next = nextEpisodeURLString,
              let url = URL(string: next) else { return }
        nextPreloaded = true
        let asset = AVURLAsset(url: url)
        preloadedAsset = asset
        NextEpisodeAssetCache.shared.store(urlString: next, asset: asset)
        asset.loadValuesAsynchronously(
            forKeys: ["playable", "duration", "tracks"]) {}
    }

    /// 把当前陪看状态同步给助手页/底栏（同一个 Muse）。
    private func syncPresence() {
        presence.companionUpdate(
            title: title, emotion: companionEmotion,
            isPlaying: isPlaying, visible: companion,
            kernel: kernelDecision.choice.rawValue)
    }

    /// 悄悄话：克制——只在开场/紧张/不舍/暂停/深夜这些节点，
    /// 每种情绪一场播放最多一次、间隔至少 45 秒，飘 4 秒就走。
    private func maybeWhisper(_ emotion: MuseEmotion, force: Bool = false) {
        guard companion, companionWhisper else { return }
        let milestones: Set<MuseEmotion> = [.excited, .tense,
                                            .reluctant, .waiting, .sleepy]
        guard milestones.contains(emotion) else { return }
        guard force || !whisperedEmotions.contains(emotion.rawValue)
        else { return }
        guard force || Date().timeIntervalSince(lastWhisperAt) > 45
        else { return }
        whisperedEmotions.insert(emotion.rawValue)
        lastWhisperAt = Date()
        let lines = emotion.whisperLines(title: title)
        whisperText = AssistantPhrases.pick(
            lines, seed: AssistantPhrases.daySeed + whisperedEmotions.count)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            withAnimation { whisperText = "" }
        }
    }

    /// 执行助手发来的播放指令（能真做的真做）。
    private func execute(_ command: PlayerCommand) {
        switch command {
        case .pause:
            player?.pause()
            vlcPlaying = false
            isPlaying = false
        case .resume:
            player?.play()
            player?.rate = Float(rate)
            vlcPlaying = true
            isPlaying = true
        case .restart:
            if !useExternalKernel {
                player?.seek(to: .zero)
                seekHint = "回到开头"
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                    seekHint = ""
                }
            }
        case .seek(let seconds):
            if !useExternalKernel { seek(by: seconds) }
            // VLC 内核由 VLCPlayerView 收到同一指令执行快进/快退。
        case .rate(let value):
            rate = value
            if isPlaying { player?.rate = Float(value) }
        case .mute(let muted):
            player?.isMuted = muted
        case .nextEpisode:
            onEnded?()
        case .previousEpisode:
            onPrevious?()
        case .openSubtitles:
            showSubtitleSearch = true
        case .openAudioTracks:
            showAudioTrackSheet = true
        }
        syncPresence()
    }

    /// 助手「换音轨」打开的音轨选择（系统内核真切换）。
    private var audioTrackSheet: some View {
        NavigationStack {
            List {
                if useExternalKernel {
                    if vlcAudioTracks.count < 2 {
                        Text(vlcAudioTracks.isEmpty
                             ? "这个视频没有可切换的音轨（或还没加载出来）。"
                             : "只有一条音轨：\(vlcAudioTracks[0].name)")
                            .font(.body)
                    } else {
                        ForEach(vlcAudioTracks) { track in
                            Button {
                                selectVLCTrack(track)
                                showAudioTrackSheet = false
                            } label: {
                                HStack {
                                    Text(track.name).font(.body)
                                    Spacer()
                                    if track.isSelected {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Theme.amber)
                                    }
                                }
                            }
                        }
                    }
                } else if audioOptions.count < 2 {
                    Text(audioOptions.isEmpty
                         ? "这个视频没有可切换的音轨。"
                         : "只有一条音轨：\(selectedAudioName)")
                        .font(.body)
                } else {
                    ForEach(audioOptions, id: \.displayName) { option in
                        Button {
                            selectAudio(option)
                            showAudioTrackSheet = false
                        } label: {
                            HStack {
                                Text(option.displayName).font(.body)
                                Spacer()
                                if option.displayName == selectedAudioName {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Theme.amber)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("音轨")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showAudioTrackSheet = false }
                }
            }
        }
    }

    /// 陪看画面只留 Muse 本人；悄悄话偶尔在他头顶飘一句就走。
    /// 退出后留一个小小的他，点一下叫回来。
    @ViewBuilder
    private var companionOverlay: some View {
        if companion {
            VStack(alignment: .trailing, spacing: 6) {
                if !whisperText.isEmpty {
                    Text(whisperText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.black.opacity(0.55), in: Capsule())
                        .overlay(Capsule().strokeBorder(
                            companionGlow.opacity(0.6)))
                        .transition(.opacity.combined(
                            with: .move(edge: .bottom)))
                }
                ZStack(alignment: .topTrailing) {
                    Button {
                        showCompanionChat = true
                    } label: {
                        AvatarVideoView(
                            fixedMood: companionEmotion.mood.rawValue)
                            .frame(width: 62, height: 62)
                            .clipShape(Circle())
                            .overlay(Circle().strokeBorder(
                                companionGlow.opacity(0.85), lineWidth: 2))
                            .shadow(color: companionGlow.opacity(0.75),
                                    radius: 14)
                            .rotationEffect(.degrees(companionSway
                                                     ? companionTilt
                                                     : -companionTilt))
                            .offset(y: companionSway ? -3 : 3)
                            .scaleEffect(companionEmotion == .tense
                                         ? 1.08 : 1.0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        "\(assistantName) 陪看中，\(companionEmotion.label)，点开聊天")

                    Button {
                        withAnimation { companion = false }
                        whisperText = ""
                        syncPresence()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(.black.opacity(0.65), in: Circle())
                            .overlay(Circle().strokeBorder(
                                Color.white.opacity(0.5)))
                    }
                    .buttonStyle(.plain)
                    .offset(x: 6, y: -6)
                    .accessibilityLabel("退出陪看")
                }
            }
            .padding(14)
            #if os(tvOS)
            .padding(.bottom, 190)
            #endif
            .transition(.scale.combined(with: .opacity))
            .onAppear {
                withAnimation(.easeInOut(duration: 1.4)
                    .repeatForever(autoreverses: true)) {
                    companionSway = true
                }
            }
        } else {
            // 叫回：角落小小的 Muse，半透明不挡画面。
            Button {
                withAnimation { companion = true }
                syncPresence()
                maybeWhisper(.excited, force: true)
            } label: {
                AvatarVideoView(fixedMood: MuseMood.idle.rawValue)
                    .frame(width: 34, height: 34)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(
                        Theme.amber.opacity(0.5)))
                    .opacity(0.55)
            }
            .buttonStyle(.plain)
            .padding(14)
            .accessibilityLabel("叫\(assistantName)回来陪看")
        }
    }

    @ViewBuilder
    private func edgeSeekOverlay(seconds: Double) -> some View {
        #if os(iOS)
        Color.clear.frame(width: 70)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { seek(by: seconds) }
        #else
        EmptyView()
        #endif
    }

    @ViewBuilder
    private var subtitleOverlay: some View {
        if !currentCue.isEmpty {
            Text(currentCue)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(.black.opacity(0.65),
                            in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 16)
                #if os(tvOS)
                .padding(.bottom, 230)
                #else
                .padding(.bottom, 56)
                #endif
        }
    }

    private var loadingView: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            // 以海报浮现为主的加载呈现，不做单独的加载菊花秀
            PosterWallSkeleton(label: "正在加载…", compact: true,
                               onDark: true)
        }
    }

    @ToolbarContentBuilder
    private var playerToolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                withAnimation { companion.toggle() }
                if !companion { whisperText = "" }
                syncPresence()
            } label: {
                Label(companion ? "退出陪看" : "陪看",
                      systemImage: companion
                          ? "person.crop.circle.badge.xmark"
                          : "person.crop.circle")
                    // 竖屏工具行挤：只留图标，标题才露得全；
                    // 陪看开关在画面上也有退出按钮。
                    .labelStyle(.iconOnly)
            }
            .accessibilityLabel(companion ? "退出陪看" : "陪看")
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                ForEach([Float(0.5), 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0], id: \.self) { value in
                    Button {
                        rate = Double(value)
                        player?.rate = Float(value)
                    } label: {
                        if rate == Double(value) {
                            Label("\(value, specifier: "%g")×", systemImage: "checkmark")
                        } else {
                            Text("\(value, specifier: "%g")×")
                        }
                    }
                }
            } label: {
                Text("\(rate, specifier: "%g")×").fontWeight(.semibold)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button { showSubtitlePrompt = true } label: {
                    Label("填字幕地址", systemImage: "link")
                }
                Button { showSubtitleSearch = true } label: {
                    Label("在线搜索字幕", systemImage: "magnifyingglass")
                }
                if useExternalKernel, vlcSubtitleTracks.count > 1 {
                    Divider()
                    ForEach(vlcSubtitleTracks) { track in
                        Button { selectVLCTrack(track) } label: {
                            if track.isSelected {
                                Label(track.name, systemImage: "checkmark")
                            } else { Text(track.name) }
                        }
                    }
                } else if !useExternalKernel, legibleOptions.count > 1 {
                    Divider()
                    ForEach(legibleOptions, id: \.displayName) { option in
                        Button { selectLegible(option) } label: {
                            if option.displayName == selectedLegibleName {
                                Label(option.displayName,
                                      systemImage: "checkmark")
                            } else { Text(option.displayName) }
                        }
                    }
                }
                if !cues.isEmpty {
                    Divider()
                    Button {
                        subtitleOffset = max(-10, subtitleOffset - 0.5)
                    } label: {
                        Label("字幕提前 0.5 秒",
                              systemImage: "backward.frame")
                    }
                    Button {
                        subtitleOffset = min(10, subtitleOffset + 0.5)
                    } label: {
                        Label("字幕延后 0.5 秒",
                              systemImage: "forward.frame")
                    }
                    if subtitleOffset != 0 {
                        Button { subtitleOffset = 0 } label: {
                            Label("字幕偏移归零",
                                  systemImage: "arrow.counterclockwise")
                        }
                    }
                }
                if !cues.isEmpty {
                    Button(role: .destructive) {
                        cues = []
                        currentCue = ""
                    } label: {
                        Label("关闭字幕", systemImage: "captions.bubble")
                    }
                }
            } label: {
                Image(systemName: cues.isEmpty
                      ? "captions.bubble" : "captions.bubble.fill")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                if useExternalKernel {
                    if vlcAudioTracks.count < 2 {
                        Text(vlcAudioTracks.isEmpty
                             ? "这个视频没有可切换的音轨"
                             : "只有一条音轨：\(vlcAudioTracks[0].name)")
                    } else {
                        ForEach(vlcAudioTracks) { track in
                            Button { selectVLCTrack(track) } label: {
                                if track.isSelected {
                                    Label(track.name,
                                          systemImage: "checkmark")
                                } else { Text(track.name) }
                            }
                        }
                    }
                } else if audioOptions.count < 2 {
                    Text(audioOptions.isEmpty
                         ? "这个视频没有可切换的音轨"
                         : "只有一条音轨：\(selectedAudioName)")
                } else {
                    ForEach(audioOptions, id: \.displayName) { option in
                        Button {
                            selectAudio(option)
                        } label: {
                            if option.displayName == selectedAudioName {
                                Label(option.displayName,
                                      systemImage: "checkmark")
                            } else {
                                Text(option.displayName)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "waveform")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button { showDanmakuPrompt = true } label: {
                Image(systemName: danmaku.isEmpty ? "text.bubble" : "text.bubble.fill")
            }
        }
    }

    @ViewBuilder
    private var seekHintView: some View {
        if !seekHint.isEmpty {
            Label(seekHint,
                  systemImage: seekHint.hasPrefix("快进")
                      ? "goforward.10" : "gobackward.10")
                .font(.title2.weight(.black))
                .padding(.horizontal, 24).padding(.vertical, 14)
                .background(.ultraThinMaterial, in: Capsule())
                .background(Color.black.opacity(0.45), in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.amber.opacity(0.8),
                                                lineWidth: 1.5))
                .shadow(color: Theme.amber.opacity(0.4), radius: 16)
                .foregroundStyle(.white)
                .transition(.opacity)
        }
    }

    private func start() {
        guard !useExternalKernel, player == nil, let url = URL(string: urlString) else { return }
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance()
            .setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        // 下一集预热过的资产直接复用，衔接不用从零加载。
        let asset = NextEpisodeAssetCache.shared.take(urlString: urlString)
            ?? (headers.isEmpty
                ? AVURLAsset(url: url)
                : AVURLAsset(url: url, options: [
                    "AVURLAssetHTTPHeaderFieldsKey": headers
                ]))
        let item = AVPlayerItem(asset: asset)
        // 缓冲优化：点播多预缓冲抗抖动，直播少缓冲保低延迟；
        // 卡顿后加大预缓冲（stallLevel）。
        let bufferPolicy = PlaybackBufferPolicy.policy(
            isLive: isLive, stallLevel: stallLevel)
        if bitrateCapped {
            item.preferredPeakBitRate = StallEscalation.bitrateCaps[1]
        }
        item.preferredForwardBufferDuration =
            bufferPolicy.forwardBufferSeconds
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = isLive
        // HDR 动态映射/增强层：逐帧 HDR 元数据开关（下次播放生效）。
        item.appliesPerFrameHDRDisplayMetadata =
            AVPlaybackPreferences.appliesPerFrameHDRMetadata
        Task { @MainActor in
            if let group = try? await asset.loadMediaSelectionGroup(
                for: .audible) {
                audioGroup = group
                audioOptions = group.options
                // 音频首选语言：多音轨时自动选对应语言，
                // 找不到就用媒体默认；播放中手动切换不受影响。
                if let preferred = preferredAudioOption(in: group.options) {
                    item.select(preferred, in: group)
                    selectedAudioName = preferred.displayName
                } else {
                    selectedAudioName = item.currentMediaSelection
                        .selectedMediaOption(in: group)?.displayName
                        ?? group.defaultOption?.displayName ?? ""
                }
            }
            if let group = try? await asset.loadMediaSelectionGroup(
                for: .legible) {
                legibleGroup = group
                legibleOptions = group.options
                selectedLegibleName = item.currentMediaSelection
                    .selectedMediaOption(in: group)?.displayName ?? ""
            }
            await applyBetaColorConversion(item: item, asset: asset)
        }
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.automaticallyWaitsToMinimizeStalling =
            bufferPolicy.waitsToMinimizeStalling
        avPlayer.allowsExternalPlayback = true // AirPlay
        player = avPlayer

        if resumePosition > 5, !isLive {
            // 换核/重连回来：接着刚才的进度播。
            avPlayer.seek(to: CMTime(seconds: resumePosition,
                                     preferredTimescale: 600))
        } else if let episode {
            let saved = store.savedPosition(
                itemTitle: vodItem?.title ?? title,
                episode: episode)
            // 容差 seek：不必精确到帧，起播快一截（关键帧对齐）。
            let tolerance = CMTime(seconds: 2, preferredTimescale: 600)
            if saved > 5 {
                avPlayer.seek(to: CMTime(seconds: saved, preferredTimescale: 600),
                              toleranceBefore: tolerance,
                              toleranceAfter: tolerance)
            } else if skipIntro > 0 {
                avPlayer.seek(to: CMTime(seconds: skipIntro, preferredTimescale: 600),
                              toleranceBefore: tolerance,
                              toleranceAfter: tolerance)
            }
        }
        avPlayer.play()
        avPlayer.rate = Float(rate)
        NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { onEnded?() }
        }

        // 每秒更新进度（电视底部进度条要顺滑）；
        // 落盘仍每 5 秒一次（见下方节流）。
        timeObserver = avPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1, preferredTimescale: 600),
            queue: .main
        ) { time in
            Task { @MainActor in
                nowSeconds = time.seconds
                if let duration = player?.currentItem?.duration.seconds,
                   duration.isFinite, duration > 0 {
                    durationSeconds = duration
                }
                if skipOutro > 0, !outroTriggered, episode != nil,
                   let duration = player?.currentItem?.duration.seconds,
                   duration.isFinite, duration > skipOutro + 60,
                   time.seconds >= duration - skipOutro {
                    outroTriggered = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        onEnded?()
                    }
                }
                if !cues.isEmpty {
                    currentCue = CueLookup.text(
                        in: cues, at: time.seconds - subtitleOffset,
                        start: \.start, end: \.end, text: \.text)
                }
                maybePreloadNext(position: time.seconds,
                                 duration: durationSeconds)
            }
            guard let vodItem, let episode,
                  Int(time.seconds) % 5 == 0 else { return }
            Task { @MainActor in
                store.recordProgress(
                    item: vodItem, episode: episode,
                    position: time.seconds
                )
            }
        }
    }

    private func seek(by seconds: Double) {
        guard let player else { return }
        let target = max(0, player.currentTime().seconds + seconds)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        showSeekHint(seconds)
    }

    private func showSeekHint(_ seconds: Double) {
        withAnimation {
            seekHint = seconds >= 0
                ? "快进 \(Int(seconds)) 秒" : "快退 \(Int(-seconds)) 秒"
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            withAnimation { seekHint = "" }
        }
    }

    private func loadDanmaku() async {
        let url = danmakuURL.trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty,
              let data = try? await APIClient.fetchData(url) else { return }
        let xml = DanmakuParser.parseXML(data)
        danmaku = xml.isEmpty ? DanmakuParser.parseJSON(data) : xml
    }

    private func loadSubtitles() async {
        let url = subtitleURL.trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty,
              let text = try? await APIClient.fetchText(url) else { return }
        cues = SubtitleParser.parse(text)
    }

    /// 按首选语言挑音轨：先比语言标签，再比音轨名关键词。
    private func preferredAudioOption(
        in options: [AVMediaSelectionOption]) -> AVMediaSelectionOption? {
        let language = AVPlaybackPreferences.preferredAudioLanguage
        guard language != "default", options.count > 1 else { return nil }
        if let byTag = options.first(where: {
            AVPlaybackPreferences.languageTag(
                $0.extendedLanguageTag ?? "", matches: language)
        }) {
            return byTag
        }
        let keywords = AVPlaybackPreferences.audioNameKeywords(for: language)
        return options.first { option in
            keywords.contains {
                option.displayName.localizedCaseInsensitiveContains($0)
            }
        }
    }

    /// SDR↔HDR Beta：文件型片源（非 HLS）做真色彩转换；
    /// HLS 流媒体不走合成管线，改由系统动态范围请求兼容
    /// （见 PiPPlayerView）。已是目标动态范围时不处理。
    private func applyBetaColorConversion(item: AVPlayerItem,
                                          asset: AVURLAsset) async {
        let toSDR = AVPlaybackPreferences.hdrToSDRBeta
        let toHDR = AVPlaybackPreferences.sdrToHDRBeta
        guard toSDR || toHDR,
              !urlString.lowercased().contains(".m3u8"),
              let track = try? await asset.loadTracks(
                withMediaType: .video).first else { return }
        let characteristics = (try? await track.load(.mediaCharacteristics))
            ?? []
        let formatDescriptions =
            (try? await track.load(.formatDescriptions)) ?? []
        let hasHDRTransfer = formatDescriptions.contains {
            let transfer = CMFormatDescriptionGetExtension(
                $0, extensionKey:
                    kCMFormatDescriptionExtension_TransferFunction)
            let text = String(describing: transfer ?? "" as CFString)
            return text.contains("2084") || text.contains("HLG")
                || text.contains("2100")
        }
        let isHDR = characteristics.contains(.containsHDRVideo)
            || hasHDRTransfer
        let context = CIContext()
        if toSDR, isHDR {
            let composition = AVMutableVideoComposition(
                asset: asset, applyingCIFiltersWithHandler: { request in
                    request.finish(with: request.sourceImage,
                                   context: context)
                })
            composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            composition.colorTransferFunction =
                AVVideoTransferFunction_ITU_R_709_2
            composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
            item.videoComposition = composition
        } else if toHDR, !isHDR {
            let composition = AVMutableVideoComposition(
                asset: asset, applyingCIFiltersWithHandler: { request in
                    let filter = CIFilter(name: "CIColorControls")
                    filter?.setValue(request.sourceImage,
                                     forKey: kCIInputImageKey)
                    filter?.setValue(0.06, forKey: kCIInputBrightnessKey)
                    filter?.setValue(1.05, forKey: kCIInputContrastKey)
                    filter?.setValue(1.12, forKey: kCIInputSaturationKey)
                    request.finish(
                        with: filter?.outputImage ?? request.sourceImage,
                        context: context)
                })
            composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_2020
            composition.colorTransferFunction =
                AVVideoTransferFunction_ITU_R_2100_HLG
            composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_2020
            item.videoComposition = composition
        }
    }

    private func selectVLCTrack(_ track: PlaybackTrackInfo) {
        vlcTrackSeq += 1
        vlcTrackCommand = VLCTrackCommand(seq: vlcTrackSeq,
                                          kind: track.kind,
                                          index: track.index)
        if track.kind == .audio {
            vlcAudioTracks = vlcAudioTracks.map {
                var copy = $0
                copy.isSelected = $0.index == track.index
                return copy
            }
        } else {
            vlcSubtitleTracks = vlcSubtitleTracks.map {
                var copy = $0
                copy.isSelected = $0.index == track.index
                return copy
            }
        }
    }

    private func selectLegible(_ option: AVMediaSelectionOption) {
        guard let legibleGroup, let item = player?.currentItem
        else { return }
        item.select(option, in: legibleGroup)
        selectedLegibleName = option.displayName
    }

    private func selectAudio(_ option: AVMediaSelectionOption) {
        guard let audioGroup, let item = player?.currentItem else { return }
        item.select(option, in: audioGroup)
        selectedAudioName = option.displayName
    }


    // MARK: - tvOS 底部控制条逻辑

    #if os(tvOS)
    @ViewBuilder
    private var tvControlsOverlay: some View {
        if showTVControls {
            TVPlayerControlBar(
                title: title,
                isPlaying: isPlaying,
                position: nowSeconds,
                duration: durationSeconds,
                rate: rate,
                isLive: isLive,
                focus: $tvFocus,
                onPlayPause: { togglePlayPauseTV(); pokeTVControls() },
                onSeek: { seekTV(by: $0); pokeTVControls() },
                onRate: { value in
                    rate = value
                    if isPlaying { player?.rate = Float(value) }
                    pokeTVControls()
                },
                onSubtitles: { showSubtitleSheet = true },
                onAudio: { showAudioTrackSheet = true },
                onMore: { showMoreSheet = true })
            .transition(.move(edge: .bottom)
                .combined(with: .opacity))
        } else if !isLive, durationSeconds > 0 {
            // 收起后只剩一条细进度线，不挡画面。
            GeometryReader { geo in
                Capsule().fill(Theme.amberGradient)
                    .frame(width: geo.size.width
                           * min(max(nowSeconds / durationSeconds,
                                     0), 1),
                           height: 5)
            }
            .frame(height: 5)
            .padding(.horizontal, 64)
            .padding(.bottom, 30)
            .transition(.opacity)
        }
    }

    /// 显示控制条并重置 6 秒自动收起（暂停时不收起）。
    private func pokeTVControls() {
        withAnimation(.easeOut(duration: 0.3)) {
            showTVControls = true
        }
        tvControlsHideTask?.cancel()
        tvControlsHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, isPlaying else { return }
            withAnimation(.easeIn(duration: 0.3)) {
                showTVControls = false
            }
            tvFocus = .video
        }
    }

    /// 遥控方向键状态机（画面焦点时）：
    /// 控制条收起：左右快退/快进，下键打开控制条并落到播放键，
    /// 直播上下换台。控制条打开：左右/下进入控制条对应按钮，
    /// 上键收起。直播下键优先换台，进控制条用右键。
    private func handleTVMove(_ direction: MoveCommandDirection) {
        if !showTVControls {
            switch direction {
            case .left: seekTV(by: -10)
            case .right: seekTV(by: 10)
            case .up:
                if isLive { onLiveChannelStep?(-1); pokeTVControls() }
            case .down:
                if isLive {
                    onLiveChannelStep?(1); pokeTVControls()
                } else {
                    pokeTVControls()
                    tvFocus = .play
                }
            default: break
            }
            return
        }
        switch direction {
        case .left: tvFocus = .back
        case .right: tvFocus = .forward
        case .down:
            if isLive { onLiveChannelStep?(1) }
            tvFocus = .play
        case .up:
            if isLive {
                onLiveChannelStep?(-1)
                pokeTVControls()
            } else {
                tvControlsHideTask?.cancel()
                withAnimation(.easeIn(duration: 0.3)) {
                    showTVControls = false
                }
                tvFocus = .video
            }
        default: break
        }
    }

    private func togglePlayPauseTV() {
        if useExternalKernel {
            commandCenter.send(vlcPlaying ? .pause : .resume)
            vlcPlaying.toggle()
            isPlaying = vlcPlaying
        } else if let player {
            if player.rate > 0 {
                player.pause()
                isPlaying = false
            } else {
                player.play()
                player.rate = Float(rate)
                isPlaying = true
            }
        }
        pokeTVControls()
    }

    private func seekTV(by seconds: Double) {
        if useExternalKernel {
            commandCenter.send(.seek(seconds))
            showSeekHint(seconds)
        } else {
            seek(by: seconds)
        }
    }
    #endif

    /// 字幕面板（电视底部控制条「字幕」/工具栏共用逻辑）：
    /// 填地址、在线搜索、内置轨道、偏移、关闭。
    private var subtitleSheet: some View {
        NavigationStack {
            List {
                Button {
                    showSubtitleSheet = false
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + 0.45) {
                        showSubtitlePrompt = true
                    }
                } label: {
                    Label("填字幕地址（.srt / .vtt）",
                          systemImage: "link")
                }
                Button {
                    showSubtitleSheet = false
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + 0.45) {
                        showSubtitleSearch = true
                    }
                } label: {
                    Label("在线搜索字幕",
                          systemImage: "magnifyingglass")
                }
                if useExternalKernel, vlcSubtitleTracks.count > 1 {
                    Section("内置字幕轨") {
                        ForEach(vlcSubtitleTracks) { track in
                            Button {
                                selectVLCTrack(track)
                                showSubtitleSheet = false
                            } label: {
                                HStack {
                                    Text(track.name)
                                    Spacer()
                                    if track.isSelected {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Theme.amber)
                                    }
                                }
                            }
                        }
                    }
                } else if !useExternalKernel,
                          legibleOptions.count > 1 {
                    Section("内置字幕轨") {
                        ForEach(legibleOptions,
                                id: \.displayName) { option in
                            Button {
                                selectLegible(option)
                                showSubtitleSheet = false
                            } label: {
                                HStack {
                                    Text(option.displayName)
                                    Spacer()
                                    if option.displayName
                                        == selectedLegibleName {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Theme.amber)
                                    }
                                }
                            }
                        }
                    }
                }
                if !cues.isEmpty {
                    Section("外挂字幕") {
                        Button("字幕提前 0.5 秒") {
                            subtitleOffset = max(
                                -10, subtitleOffset - 0.5)
                        }
                        Button("字幕延后 0.5 秒") {
                            subtitleOffset = min(
                                10, subtitleOffset + 0.5)
                        }
                        if subtitleOffset != 0 {
                            Button("字幕偏移归零") {
                                subtitleOffset = 0
                            }
                        }
                        Button(role: .destructive) {
                            cues = []
                            currentCue = ""
                            showSubtitleSheet = false
                        } label: {
                            Label("关闭字幕",
                                  systemImage: "captions.bubble")
                        }
                    }
                }
            }
            .navigationTitle("字幕")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showSubtitleSheet = false }
                }
            }
        }
    }

    /// 更多面板：弹幕、陪看、播放核、上下集、直播换台。
    private var moreSheet: some View {
        NavigationStack {
            List {
                Button {
                    showMoreSheet = false
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + 0.45) {
                        showDanmakuPrompt = true
                    }
                } label: {
                    Label(danmaku.isEmpty ? "加载弹幕" : "弹幕已加载",
                          systemImage: danmaku.isEmpty
                              ? "text.bubble" : "text.bubble.fill")
                }
                Button {
                    withAnimation { companion.toggle() }
                    if !companion { whisperText = "" }
                    syncPresence()
                    showMoreSheet = false
                } label: {
                    Label(companion ? "退出陪看" : "叫 Muse 陪看",
                          systemImage: "person.crop.circle")
                }
                Button {
                    showMoreSheet = false
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + 0.45) {
                        showKernelInfo = true
                    }
                } label: {
                    Label("播放核：\(kernelDecision.badgeText)",
                          systemImage: "bolt.fill")
                }
                if onPrevious != nil {
                    Button {
                        showMoreSheet = false
                        onPrevious?()
                    } label: {
                        Label("上一集",
                              systemImage: "backward.end.fill")
                    }
                }
                if onEnded != nil, !isLive {
                    Button {
                        showMoreSheet = false
                        onEnded?()
                    } label: {
                        Label("下一集",
                              systemImage: "forward.end.fill")
                    }
                }
                if isLive {
                    Button {
                        showMoreSheet = false
                        onLiveChannelStep?(-1)
                    } label: {
                        Label("上一频道", systemImage: "chevron.up")
                    }
                    Button {
                        showMoreSheet = false
                        onLiveChannelStep?(1)
                    } label: {
                        Label("下一频道", systemImage: "chevron.down")
                    }
                }
            }
            .navigationTitle("更多")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showMoreSheet = false }
                }
            }
        }
    }

    private func stop() {
        if let timeObserver {
            player?.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let vodItem, let episode, let player {
            store.recordProgress(
                item: vodItem, episode: episode,
                position: player.currentTime().seconds
            )
        }
        player?.pause()
        player = nil
    }
}
