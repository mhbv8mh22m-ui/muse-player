import AVFoundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Launch animation: Muse walks out of the icon, climbs onto the
/// MUSE letters and sits down. The 10s video plays at 1.8x so the
/// whole animation (footsteps + slogan) finishes in ~5.6s, then the
/// app fades to the main interface. Tap to skip.
struct SplashView: View {
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let url = Bundle.main.url(forResource: "splash", withExtension: "mp4") {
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
        player.currentItem?.audioTimePitchAlgorithm = .spectral
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        view.layer?.addSublayer(layer)
        context.coordinator.player = player
        context.coordinator.layer = layer
        player.rate = 1.8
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
        player.currentItem?.audioTimePitchAlgorithm = .spectral
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        context.coordinator.player = player
        context.coordinator.layer = layer
        player.rate = 1.8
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
