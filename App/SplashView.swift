import AVFoundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Launch animation: Muse walks out of the icon, climbs onto the
/// MUSE ONE letters and sits down. The bundled video is pre-edited to
/// 10s at normal speed: normal-speed footsteps while walking, then a short music
/// sting as the slogan text appears (no voice-over). Plays at 1x,
/// then the app fades to the main interface. Tap to skip.
struct SplashView: View {
    /// Apple TV / Mac get the 1920x1080 full-screen cut (blur-extended
    /// sides, no black bars); iPhone/iPad keep the square cut.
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
            if let url = Self.splashURL {
                SplashVideo(url: url)
                    .ignoresSafeArea()
            } else {
                VStack(spacing: 16) {
                    Image("Logo").resizable().scaledToFit()
                        .frame(width: 220)
                    Text("光影之间 · 发现好电影")
                        .foregroundStyle(Theme.amber)
                }
            }
        }
    }
}

#if os(macOS)
private struct SplashVideo: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        let player = AVPlayer(url: url)
        player.isMuted = false
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        view.layer?.addSublayer(layer)
        context.coordinator.player = player
        context.coordinator.layer = layer
        player.play()
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.layer?.frame = view.bounds
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var player: AVPlayer?
        var layer: AVPlayerLayer?
    }
}
#else
private struct SplashVideo: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        let player = AVPlayer(url: url)
        player.isMuted = false
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        context.coordinator.player = player
        context.coordinator.layer = layer
        player.play()
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.layer?.frame = view.bounds
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var player: AVPlayer?
        var layer: AVPlayerLayer?
    }
}
#endif
