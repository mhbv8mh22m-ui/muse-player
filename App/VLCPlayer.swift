import SwiftUI
#if (os(iOS) || os(tvOS)) && canImport(VLCKit)
import VLCKit
import UIKit

/// Second playback kernel: VLC (FFmpeg-based) for formats AVPlayer
/// cannot handle (MKV / AVI / RMVB / FLV / WMV ...).
struct VLCPlayerView: UIViewRepresentable {
    let urlString: String
    var headers: [String: String] = [:]
    var rate: Double = 1.0
    /// 音频首选语言（设置页）：VLC 按此自动选音轨。
    var preferredAudioLanguage: String = "default"
    var onEnded: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(onEnded: onEnded,
                    preferredAudioLanguage: preferredAudioLanguage)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        let player = VLCMediaPlayer()
        player.delegate = context.coordinator
        player.drawable = view
        if let url = URL(string: urlString) {
            if let media = VLCMedia(url: url) {
                for (key, value) in headers {
                    media.addOption(":http-\(key.lowercased())=\(value)")
                }
                if let codes = vlcAudioLanguageCodes {
                    media.addOption(":audio-language=\(codes)")
                }
                player.media = media
            }
        }
        context.coordinator.player = player
        player.play()
        player.rate = Float(rate)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.player?.rate = Float(rate)
        context.coordinator.selectPreferredAudioTrackIfNeeded()
    }

    /// libvlc 偏好音轨语言代码（逗号分隔，按优先级）。
    private var vlcAudioLanguageCodes: String? {
        switch preferredAudioLanguage {
        case "zh": return "chi,zho,zh,cmn"
        case "yue": return "yue,chi"
        case "en": return "eng,en"
        case "ja": return "jpn,ja"
        case "ko": return "kor,ko"
        default: return nil
        }
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.player?.stop()
        coordinator.player = nil
    }

    final class Coordinator: NSObject, VLCMediaPlayerDelegate {
        var player: VLCMediaPlayer?
        let onEnded: (() -> Void)?
        let preferredAudioLanguage: String
        private var didSelectPreferredAudio = false

        init(onEnded: (() -> Void)?, preferredAudioLanguage: String) {
            self.onEnded = onEnded
            self.preferredAudioLanguage = preferredAudioLanguage
        }

        func mediaPlayerStateChanged(_ aNotification: Notification) {
            if player?.state == .stopped {
                onEnded?()
            }
            selectPreferredAudioTrackIfNeeded()
        }

        /// 音轨加载出来后，按首选语言关键词选一次；
        /// 媒体选项已带语言偏好，这里是名称匹配的兜底。
        func selectPreferredAudioTrackIfNeeded() {
            guard !didSelectPreferredAudio,
                  preferredAudioLanguage != "default",
                  let player else { return }
            let names = (player.audioTrackNames as? [String]) ?? []
            let indexes = (player.audioTrackIndexes as? [NSNumber]) ?? []
            guard names.count > 1, names.count == indexes.count else {
                return
            }
            let keywords = AVPlaybackPreferences.audioNameKeywords(
                for: preferredAudioLanguage)
            guard let match = names.firstIndex(where: { name in
                keywords.contains {
                    name.localizedCaseInsensitiveContains($0)
                }
            }) else {
                didSelectPreferredAudio = true
                return
            }
            player.currentAudioTrackIndex = indexes[match].int32Value
            didSelectPreferredAudio = true
        }
    }
}
#elseif os(iOS) || os(tvOS)
/// Stub until VLCKit SPM resolution is fixed; AVPlayer handles playback.
struct VLCPlayerView: View {
    let urlString: String
    var headers: [String: String] = [:]
    var rate: Double = 1.0
    var preferredAudioLanguage: String = "default"
    var onEnded: (() -> Void)?
    var body: some View {
        EmptyHint(title: "此格式暂不支持",
                  message: "VLC 内核正在修复中，请换一个源或格式试试。")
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
