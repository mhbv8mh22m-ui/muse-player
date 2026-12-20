import AVKit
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
    @State private var companionLine = ""
    @State private var isPlaying = true
    @State private var showCompanionChat = false
    /// Transient "快进 10 秒" hint (tvOS remote / iOS double-tap).
    @State private var seekHint = ""

    private var useVLC: Bool {
        if kernel == "vlc" { return true }
        if kernel == "av" { return false }
        return PlaybackKernel.needsVLC(urlString: urlString)
    }

    var body: some View {
        Group {
            if useVLC {
                #if os(iOS) || os(tvOS)
                VLCPlayerView(urlString: urlString, headers: headers,
                              rate: rate, onEnded: onEnded)
                #else
                EmptyHint(title: "此格式需要 VLC 内核",
                          message: "Mac 版暂不支持，请在 iPhone 或 Apple TV 上播放。")
                #endif
            } else if let player {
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
                .overlay(alignment: .bottomTrailing) {
                    if companion {
                        HStack(alignment: .bottom, spacing: 8) {
                            if !companionLine.isEmpty {
                                Text(companionLine)
                                    .font(.caption)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(.ultraThinMaterial,
                                                in: RoundedRectangle(cornerRadius: 12))
                                    .overlay(RoundedRectangle(cornerRadius: 12)
                                        .strokeBorder(Theme.amber.opacity(0.4)))
                                    .transition(.opacity)
                            }
                            Button {
                                showCompanionChat = true
                            } label: {
                                AvatarVideoView(fixedMood: isPlaying
                                                ? "avatar-playing" : "avatar")
                                    .frame(width: 44, height: 44)
                                    .clipShape(Circle())
                                    .overlay(Circle().strokeBorder(
                                        Theme.amber.opacity(0.6), lineWidth: 1.5))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(12)
                    }
                }
                .overlay(alignment: .leading) {
                    #if os(iOS)
                    Color.clear.frame(width: 70)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { seek(by: -10) }
                    #endif
                }
                .overlay(alignment: .trailing) {
                    #if os(iOS)
                    Color.clear.frame(width: 70)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { seek(by: 10) }
                    #endif
                }
                    .overlay(alignment: .bottom) {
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
                .overlay {
                    if !seekHint.isEmpty {
                        Label(seekHint,
                              systemImage: seekHint.hasPrefix("快进")
                                  ? "goforward.10" : "gobackward.10")
                            .font(.title3.bold())
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(
                                Theme.amber.opacity(0.6)))
                            .foregroundStyle(Theme.amber)
                            .transition(.opacity)
                    }
                }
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
                    if (player?.rate ?? 0) > 0 {
                        player?.pause()
                    } else {
                        player?.play()
                        player?.rate = Float(rate)
                    }
                }
                #endif
            } else {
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
        }
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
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
                Button { showSubtitlePrompt = true } label: {
                    Image(systemName: "captions.bubble")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showDanmakuPrompt = true } label: {
                    Image(systemName: danmaku.isEmpty ? "text.bubble" : "text.bubble.fill")
                }
            }
        }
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

    private func start() {
        guard !useVLC, player == nil, let url = URL(string: urlString) else { return }
        let asset = headers.isEmpty
            ? AVURLAsset(url: url)
            : AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": headers
            ])
        let item = AVPlayerItem(asset: asset)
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
            Task { @MainActor in
                let rec = store.favorites.first { $0.title != vodItem?.title }
                    ?? store.history.first { $0.item.title != vodItem?.title }?.item
                withAnimation {
                    companionLine = rec.map {
                        "这一集看完了，好看吗？下一部试试「\($0.title)」"
                    } ?? "这一集看完了，好看吗？"
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { onEnded?() }
        }

        // Save VOD progress every 5 seconds.
        timeObserver = avPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 5, preferredTimescale: 600),
            queue: .main
        ) { time in
            Task { @MainActor in
                nowSeconds = time.seconds
                if skipOutro > 0, !outroTriggered, episode != nil,
                   let duration = player?.currentItem?.duration.seconds,
                   duration.isFinite, duration > skipOutro + 60,
                   time.seconds >= duration - skipOutro {
                    outroTriggered = true
                    withAnimation { companionLine = "片尾到了，马上连播下一集" }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        onEnded?()
                    }
                }
                if companion {
                    let hour = Calendar.current.component(.hour, from: Date())
                    let late = hour >= 23 || hour < 5
                    let lines = late
                        ? ["", "这么晚还在追剧呀", "", "看完这集早点睡哦",
                           "", "我陪你，困了就眯一会儿", "", "夜深了，声音小一点"]
                        : ["", "这段不错", "", "我陪你一起看",
                           "", "前方高能预警", "", "看得我都入迷了",
                           "", "这个镜头拍得真好", "", "你猜接下来会怎样"]
                    let slot = Int(time.seconds / 40) % lines.count
                    withAnimation { companionLine = lines[slot] }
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
