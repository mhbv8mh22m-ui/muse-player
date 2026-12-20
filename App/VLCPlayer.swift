import SwiftUI
#if os(iOS) || os(tvOS)
import VLCKit
import UIKit

/// Second playback kernel: VLC (FFmpeg-based) for formats AVPlayer
/// cannot handle (MKV / AVI / RMVB / FLV / WMV ...).
struct VLCPlayerView: UIViewRepresentable {
    let urlString: String
    var headers: [String: String] = [:]
    var rate: Double = 1.0
    var onEnded: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(onEnded: onEnded) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        let player = VLCMediaPlayer()
        player.delegate = context.coordinator
        player.drawable = view
        if let url = URL(string: urlString) {
            let media = VLCMedia(url: url)
            for (key, value) in headers {
                media.addOption(":http-\(key.lowercased())=\(value)")
            }
            player.media = media
        }
        context.coordinator.player = player
        player.play()
        player.rate = Float(rate)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.player?.rate = Float(rate)
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.player?.stop()
        coordinator.player = nil
    }

    final class Coordinator: NSObject, VLCMediaPlayerDelegate {
        var player: VLCMediaPlayer?
        let onEnded: (() -> Void)?
        init(onEnded: (() -> Void)?) { self.onEnded = onEnded }

        func mediaPlayerStateChanged(_ aNotification: Notification) {
            if player?.state == .ended {
                onEnded?()
            }
        }
    }
}
#endif

enum PlaybackKernel {
    /// Formats AVPlayer cannot play -> route to VLC automatically.
    static func needsVLC(urlString: String) -> Bool {
        let lower = urlString.lowercased()
        let exts = [".mkv", ".avi", ".rmvb", ".rm", ".flv", ".wmv",
                    ".ts", ".vob", ".mpg", ".mpeg", ".3gp", ".f4v"]
        return exts.contains { lower.contains($0) }
    }
}
