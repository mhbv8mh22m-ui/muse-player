import AVFoundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Launch animation: deep-sea whale, the ONE letters sweep in
/// with a light trail (Netflix-style sting, original artwork).
/// The bundled video is 10s, plays at 1x, then fades to the main
/// interface. Tap to skip.
///
/// 真机修复（2026-12-22）：旧版把 AVPlayerLayer 作为子层加进
/// UIView、只在 updateUIView 里设一次 frame，真机上层尺寸为零
/// → 全程黑屏、只能点一下跳过。现改用 layerClass 标准做法，
/// 层随视图自动铺满；播放失败/播完都回调 onFinish 自动进入，
/// 绝不黑等。
struct SplashView: View {
    /// 播完或播放失败时回调，父级据此淡出进入主界面。
    var onFinish: () -> Void = {}

    /// Apple TV / Mac get the 1920x1080 full-screen cut; iPhone/iPad
    /// get the 720x1280 vertical cut (feathered blur extension
    /// top/bottom so the wide ONE letters stay whole).
    static var splashURL: URL? {
        #if os(tvOS) || os(macOS)
        if let tv = Bundle.main.url(forResource: "splash-tv", withExtension: "mp4") {
            return tv
        }
        #endif
        return Bundle.main.url(forResource: "splash", withExtension: "mp4")
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            // 视频首帧出来前先垫 Logo，任何情况下都不纯黑屏。
            VStack(spacing: 16) {
                Image("Logo").resizable().scaledToFit()
                    .frame(width: 220)
                Text("光影之间 · 发现好电影")
                    .foregroundStyle(Theme.amber)
            }
            if let url = Self.splashURL {
                SplashVideo(url: url, onFinish: onFinish)
                    .ignoresSafeArea()
            }
        }
        .task {
            // 资源缺失时别黑等 10 秒，短暂停留后直接进入。
            if Self.splashURL == nil {
                try? await Task.sleep(for: .seconds(1.2))
                onFinish()
            }
        }
    }
}

/// 播放开场视频并监听状态：ready 后播放，播完/失败回调。
/// 音频会话在此激活，静音开关下也能出声。
private final class SplashPlayerController {
    private var player: AVPlayer?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var finished = false
    private let onFinish: () -> Void

    init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
    }

    func attach(to layer: AVPlayerLayer, url: URL) {
        #if !os(macOS)
        try? AVAudioSession.sharedInstance()
            .setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.isMuted = false
        player.actionAtItemEnd = .pause
        self.player = player
        layer.player = player
        layer.videoGravity = .resizeAspectFill
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)

        statusObservation = item.observe(\.status, options: [.initial, .new]) {
            [weak self] item, _ in
            guard let self else { return }
            switch item.status {
            case .readyToPlay:
                self.player?.play()
            case .failed:
                self.finish()
            default:
                break
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item, queue: .main) { [weak self] _ in
            self?.finish()
        }
        // 看门狗：本地文件 3 秒还没开始播（rate 仍为 0）就直接
        // 进入主界面，不让用户对着黑屏等。
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, !self.finished else { return }
            if (self.player?.rate ?? 0) == 0 { self.finish() }
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        player?.pause()
        DispatchQueue.main.async { [onFinish] in onFinish() }
    }

    deinit {
        statusObservation?.invalidate()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        player?.pause()
    }
}

#if os(macOS)
private final class SplashPlayerNSView: NSView {
    override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

private struct SplashVideo: NSViewRepresentable {
    let url: URL
    let onFinish: () -> Void

    func makeNSView(context: Context) -> SplashPlayerNSView {
        let view = SplashPlayerNSView(frame: .zero)
        context.coordinator.controller.attach(to: view.playerLayer, url: url)
        return view
    }

    func updateNSView(_ view: SplashPlayerNSView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator {
        let controller: SplashPlayerController
        init(onFinish: @escaping () -> Void) {
            controller = SplashPlayerController(onFinish: onFinish)
        }
    }
}
#else
/// layerClass 即 AVPlayerLayer：层随视图尺寸自动铺满，
/// 不再手动设 frame（旧版黑屏根源）。
private final class SplashPlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

private struct SplashVideo: UIViewRepresentable {
    let url: URL
    let onFinish: () -> Void

    func makeUIView(context: Context) -> SplashPlayerUIView {
        let view = SplashPlayerUIView(frame: .zero)
        context.coordinator.controller.attach(to: view.playerLayer, url: url)
        return view
    }

    func updateUIView(_ view: SplashPlayerUIView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator {
        let controller: SplashPlayerController
        init(onFinish: @escaping () -> Void) {
            controller = SplashPlayerController(onFinish: onFinish)
        }
    }
}
#endif
