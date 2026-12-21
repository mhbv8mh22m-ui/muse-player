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
    var onEnded: (() -> Void)?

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

    private var useVLC: Bool {
        if kernel == "vlc" { return true }
        if kernel == "av" { return false }
        return PlaybackKernel.needsVLC(urlString: urlString)
    }

    var body: some View {
        content
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { playerToolbar }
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
            .onReceive(Timer.publish(every: 1, on: .main, in: .common)
                .autoconnect()) { _ in
                isPlaying = (player?.rate ?? 0) > 0
            }
            .onAppear(perform: start)
            .onDisappear(perform: stop)
    }

    @ViewBuilder
    private var content: some View {
        if useVLC {
            vlcContent
        } else if let player {
            avContent(player)
        } else {
            loadingView
        }
    }

    @ViewBuilder
    private var vlcContent: some View {
        #if os(iOS) || os(tvOS)
            VLCPlayerView(
                urlString: urlString, headers: headers,
                rate: rate,
                preferredAudioLanguage:
                    AVPlaybackPreferences.preferredAudioLanguage,
                onEnded: onEnded)
        .overlay(alignment: .bottomTrailing) { companionOverlay }
        #else
        EmptyHint(title: "此格式需要 VLC 内核",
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
        // Siri Remote: swipe/click left-right to seek ±10s,
        // play/pause button toggles. AVPlayerViewController also
        // handles the remote; these give visible feedback.
        .focusable()
        .onMoveCommand { direction in
            switch direction {
            case .left: seek(by: -10)
            case .right: seek(by: 10)
            default: break
            }
        }
        .onPlayPauseCommand {
            if (player.rate) > 0 {
                player.pause()
            } else {
                player.play()
                player.rate = Float(rate)
            }
        }
        #endif
    }

    /// Companion emotion follows playback progress. Only Muse himself
    /// is on screen: no status card, no text bubble (2026-12-21).
    private var companionEmotion: String {
        if !isPlaying { return "waiting" }
        guard durationSeconds > 0 else { return "excited" }
        let progress = nowSeconds / durationSeconds
        switch progress {
        case ..<0.10: return "excited"
        case ..<0.45: return "happy"
        case ..<0.70: return "tense"
        case ..<0.90: return "moved"
        default: return "reluctant"
        }
    }

    private var companionMood: String {
        switch companionEmotion {
        case "excited", "happy": return "avatar-playing"
        case "tense": return "avatar-working"
        case "reluctant": return "avatar-making"
        default: return "avatar"
        }
    }

    private var companionGlow: Color {
        switch companionEmotion {
        case "excited": return Theme.amber
        case "happy": return .pink
        case "tense": return .purple
        case "moved": return .cyan
        case "reluctant": return .orange
        default: return Theme.amber.opacity(0.6)
        }
    }

    private var companionTilt: Double {
        switch companionEmotion {
        case "excited": return 7
        case "happy": return 5
        case "tense": return 2.5
        case "moved": return 3
        case "reluctant": return 4
        default: return 2
        }
    }

    @ViewBuilder
    private var companionOverlay: some View {
        if companion {
            ZStack(alignment: .topTrailing) {
                Button {
                    showCompanionChat = true
                } label: {
                    AvatarVideoView(fixedMood: companionMood)
                        .frame(width: 52, height: 52)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(
                            companionGlow.opacity(0.85), lineWidth: 2))
                        .shadow(color: companionGlow.opacity(0.75),
                                radius: 14)
                        .rotationEffect(.degrees(companionSway
                                                 ? companionTilt
                                                 : -companionTilt))
                        .offset(y: companionSway ? -3 : 3)
                        .scaleEffect(companionEmotion == "tense"
                                     ? 1.08 : 1.0)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Muse 陪看，点开聊天")

                Button {
                    withAnimation { companion = false }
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
            .padding(14)
            .transition(.scale.combined(with: .opacity))
            .onAppear {
                withAnimation(.easeInOut(duration: 1.4)
                    .repeatForever(autoreverses: true)) {
                    companionSway = true
                }
            }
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
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.black.opacity(0.65),
                            in: RoundedRectangle(cornerRadius: 8))
                .padding(.bottom, 48)
        }
    }

    private var loadingView: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(
                            colors: [Color(red: 1.0, green: 0.72, blue: 0.25),
                                     Color(red: 0.95, green: 0.45, blue: 0.10)],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 72, height: 72)
                        .shadow(color: Color(red: 1.0, green: 0.72, blue: 0.25).opacity(0.55),
                                radius: 20)
                    Image(systemName: "play.fill")
                        .font(.title.bold())
                        .foregroundStyle(.black)
                        .offset(x: 3)
                }
                ProgressView()
                    .tint(Color(red: 1.0, green: 0.72, blue: 0.25))
                Text("正在加载…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ToolbarContentBuilder
    private var playerToolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                withAnimation { companion.toggle() }
            } label: {
                Label(companion ? "退出陪看" : "陪看",
                      systemImage: companion
                          ? "person.crop.circle.badge.xmark"
                          : "person.crop.circle")
            }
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
                Label("\(rate, specifier: "%g")×", systemImage: "gauge.with.dots.needle.33percent")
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
                if useVLC {
                    Text("VLC 内核按设置里的首选语言自动选音轨")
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
                .font(.title3.bold())
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.amber.opacity(0.6)))
                .foregroundStyle(Theme.amber)
                .transition(.opacity)
        }
    }

    private func start() {
        guard !useVLC, player == nil, let url = URL(string: urlString) else { return }
        let asset = headers.isEmpty
            ? AVURLAsset(url: url)
            : AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": headers
            ])
        let item = AVPlayerItem(asset: asset)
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
            await applyBetaColorConversion(item: item, asset: asset)
        }
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.allowsExternalPlayback = true // AirPlay
        player = avPlayer

        if let episode {
            let saved = store.savedPosition(forEpisodeURL: episode.urlString)
            if saved > 5 {
                avPlayer.seek(to: CMTime(seconds: saved, preferredTimescale: 600))
            } else if skipIntro > 0 {
                avPlayer.seek(to: CMTime(seconds: skipIntro, preferredTimescale: 600))
            }
        }
        avPlayer.play()
        avPlayer.rate = Float(rate)
        NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { onEnded?() }
        }

        // Save VOD progress every 5 seconds.
        timeObserver = avPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 5, preferredTimescale: 600),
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
                    currentCue = cues.first {
                        $0.start <= time.seconds && time.seconds <= $0.end
                    }?.text ?? ""
                }
            }
            guard let vodItem, let episode else { return }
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

    private func selectAudio(_ option: AVMediaSelectionOption) {
        guard let audioGroup, let item = player?.currentItem else { return }
        item.select(option, in: audioGroup)
        selectedAudioName = option.displayName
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
