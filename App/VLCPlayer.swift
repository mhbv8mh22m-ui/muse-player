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
    var isLive: Bool = false
    var onEnded: (() -> Void)?
    /// 助手播放指令（暂停/继续/快进/倍速），seq 变化时执行一次。
    var command: PlayerCommandEnvelope?

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(onEnded: onEnded)
        // 不重放进入播放页之前发出的旧指令。
        coordinator.lastCommandSeq = command?.seq ?? 0
        return coordinator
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
                // 2.0 缓冲：直播小缓存保延迟，点播大缓存抗抖动。
                let cache = PlaybackBufferPolicy.policy(isLive: isLive)
                    .vlcCacheMillis
                media.addOption(":network-caching=\(cache)")
                media.addOption(":http-reconnect=true")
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
        let coordinator = context.coordinator
        coordinator.player?.rate = Float(rate)
        guard let command, command.seq != coordinator.lastCommandSeq
        else { return }
        coordinator.lastCommandSeq = command.seq
        switch command.command {
        case .pause:
            coordinator.player?.pause()
        case .resume:
            coordinator.player?.play()
            coordinator.player?.rate = Float(rate)
        case .seek(let seconds):
            if seconds >= 0 {
                coordinator.player?.jumpForward(seconds)
            } else {
                coordinator.player?.jumpBackward(-seconds)
            }
        case .rate(let value):
            coordinator.player?.rate = Float(value)
        default:
            break
        }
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
        var lastCommandSeq = 0
        let onEnded: (() -> Void)?
        init(onEnded: (() -> Void)?) { self.onEnded = onEnded }

        func mediaPlayerStateChanged(_ aNotification: Notification) {
            if player?.state == .stopped {
                onEnded?()
            }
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
    var isLive: Bool = false
    var onEnded: (() -> Void)?
    var command: PlayerCommandEnvelope?
    var body: some View {
        EmptyHint(title: "此格式暂不支持",
                  message: "VLC 内核正在修复中，请换一个源或格式试试。")
    }
}
#endif

enum PlaybackKernel {
    /// 2.0 智能选核的兼容入口（判定与说明见 SmartKernel）。
    static func needsVLC(urlString: String) -> Bool {
        SmartKernel.decide(urlString: urlString).choice == .vlc
    }
}
