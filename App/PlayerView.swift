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
    @State private var timeObserver: Any?
    @State private var cues: [SubtitleCue] = []
    @State private var currentCue = ""
    @State private var subtitleURL = ""
    @State private var showSubtitlePrompt = false

    var body: some View {
        Group {
            if let player {
                VideoPlayer(player: player)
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
        }
        .alert("加载字幕", isPresented: $showSubtitlePrompt) {
            TextField("字幕地址（.srt / .vtt）", text: $subtitleURL)
            Button("加载") { Task { await loadSubtitles() } }
            Button("取消", role: .cancel) {}
        }
        .onAppear(perform: start)
        .onDisappear(perform: stop)
    }

    private func start() {
        guard player == nil, let url = URL(string: urlString) else { return }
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
        ) { _ in onEnded?() }

        // Save VOD progress every 5 seconds.
        timeObserver = avPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 5, preferredTimescale: 600),
            queue: .main
        ) { time in
            Task { @MainActor in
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
