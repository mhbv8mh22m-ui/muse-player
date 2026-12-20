import AVFoundation
import SwiftUI

/// Launch animation: Muse walks out of the icon, climbs onto the
/// MUSE letters and sits down (bundled video, muted).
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
