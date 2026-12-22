import SwiftUI
#if (os(iOS) || os(tvOS)) && canImport(VLCKit)
import VLCKit
import UIKit

/// Second playback kernel: VLC (FFmpeg-based) for formats AVPlayer
/// cannot handle (MKV / AVI / RMVB / FLV / WMV ...).
/// 失败/卡顿/进度/轨道都回调给 PlayerView，由统一的
/// KernelFallbackPlanner 决定重连还是换核（见 PlaybackEngine）。
struct VLCPlayerView: UIViewRepresentable {
    let urlString: String
    var headers: [String: String] = [:]
    var rate: Double = 1.0
    /// 音频首选语言（设置页）：VLC 按此自动选音轨。
    var preferredAudioLanguage: String = "default"
    var isLive: Bool = false
    /// 卡顿等级（0 正常）：越高网络缓存越大，抗抖动。
    var stallLevel: Int = 0
    /// 换核/重连时从这里接着播（秒）；0 = 从头/直播边缘。
    var startPositionSeconds: Double = 0
    /// 重连代次：变化时重建播放（断线重连用）。
    var restartToken: Int = 0
    var onEnded: (() -> Void)?
    var onError: (() -> Void)?
    var onStall: (() -> Void)?
    /// 进度回调（秒, 总时长秒），约每秒一次：字幕/陪看/续播共用。
    var onTime: ((Double, Double) -> Void)?
    /// 轨道清单回调：(音轨, 字幕轨)，含当前选中项。
    var onTracks: (([PlaybackTrackInfo], [PlaybackTrackInfo]) -> Void)?
    /// 助手播放指令（暂停/继续/快进/倍速），seq 变化时执行一次。
    var command: PlayerCommandEnvelope?
    /// 音轨/字幕轨切换指令，seq 变化时执行一次。
    var trackCommand: VLCTrackCommand?

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.onEnded = onEnded
        coordinator.onError = onError
        coordinator.onStall = onStall
        coordinator.onTime = onTime
        coordinator.onTracks = onTracks
        // 不重放进入播放页之前发出的旧指令。
        coordinator.lastCommandSeq = command?.seq ?? 0
        coordinator.lastTrackSeq = trackCommand?.seq ?? 0
        coordinator.restartToken = restartToken
        return coordinator
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        context.coordinator.attach(to: view)
        startPlayback(context.coordinator)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let coordinator = context.coordinator
        // 回调闭包每次刷新都换新，避免捕获旧状态。
        coordinator.onEnded = onEnded
        coordinator.onError = onError
        coordinator.onStall = onStall
        coordinator.onTime = onTime
        coordinator.onTracks = onTracks
        coordinator.player?.rate = Float(rate)
        if coordinator.restartToken != restartToken {
            coordinator.restartToken = restartToken
            startPlayback(coordinator)
        }
        if let trackCommand, trackCommand.seq != coordinator.lastTrackSeq {
            coordinator.lastTrackSeq = trackCommand.seq
            coordinator.applyTrack(trackCommand)
        }
        guard let command, command.seq != coordinator.lastCommandSeq
        else { return }
        coordinator.lastCommandSeq = command.seq
        switch command.command {
        case .pause:
            coordinator.player?.pause()
        case .resume:
            coordinator.player?.play()
            coordinator.player?.rate = Float(rate)
        case .restart:
            coordinator.player?.position = 0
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

    private func startPlayback(_ coordinator: Coordinator) {
        coordinator.begin(urlString: urlString, headers: headers,
                          rate: rate,
                          audioLanguageCodes: vlcAudioLanguageCodes,
                          cacheMillis: PlaybackBufferPolicy
                              .policy(isLive: isLive,
                                      stallLevel: stallLevel)
                              .vlcCacheMillis,
                          startPositionSeconds: startPositionSeconds)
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
        coordinator.teardown()
    }

    final class Coordinator: NSObject, VLCMediaPlayerDelegate {
        var player: VLCMediaPlayer?
        private weak var drawableView: UIView?
        var lastCommandSeq = 0
        var lastTrackSeq = 0
        var restartToken = 0
        var onEnded: (() -> Void)?
        var onError: (() -> Void)?
        var onStall: (() -> Void)?
        var onTime: ((Double, Double) -> Void)?
        var onTracks: (([PlaybackTrackInfo], [PlaybackTrackInfo]) -> Void)?
        private var hasPlayed = false
        private var errorReported = false
        private var pendingStartSeconds: Double = 0
        private var lastTimeReport = Date.distantPast
        private var lastStallReport = Date.distantPast

        func attach(to view: UIView) { drawableView = view }

        func begin(urlString: String, headers: [String: String],
                   rate: Double, audioLanguageCodes: String?,
                   cacheMillis: Int, startPositionSeconds: Double) {
            player?.stop()
            hasPlayed = false
            errorReported = false
            pendingStartSeconds = startPositionSeconds
            let player = VLCMediaPlayer()
            player.delegate = self
            player.drawable = drawableView
            if let url = URL(string: urlString),
               let media = VLCMedia(url: url) {
                for (key, value) in headers {
                    media.addOption(":http-\(key.lowercased())=\(value)")
                }
                // 缓冲：直播小缓存保延迟，点播大缓存抗抖动；
                // 卡顿后 stallLevel 抬高缓存（见 PlaybackEngine）。
                media.addOption(":network-caching=\(cacheMillis)")
                media.addOption(":http-reconnect=true")
                if let codes = audioLanguageCodes {
                    media.addOption(":audio-language=\(codes)")
                }
                player.media = media
            }
            self.player = player
            player.play()
            player.rate = Float(rate)
        }

        func teardown() {
            player?.stop()
            player = nil
        }

        func applyTrack(_ command: VLCTrackCommand) {
            guard let player else { return }
            // VLCKit 4.0 轨道 API：audioTracks/textTracks + isSelectedExclusively；
            // index 是列表位置，-1 = 关闭（deselectAll）。
            switch command.kind {
            case .audio:
                if command.index < 0 {
                    player.deselectAllAudioTracks()
                } else if player.audioTracks.indices
                    .contains(Int(command.index)) {
                    player.audioTracks[Int(command.index)]
                        .isSelectedExclusively = true
                }
            case .subtitle:
                if command.index < 0 {
                    player.deselectAllTextTracks()
                } else if player.textTracks.indices
                    .contains(Int(command.index)) {
                    player.textTracks[Int(command.index)]
                        .isSelectedExclusively = true
                }
            }
            reportTracks()
        }

        // VLCKit 4.0 代理：状态直接传枚举，缓冲走单独回调；
        // 没有 buffering/ended 状态（播完以 stopped 到达）。
        func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
            switch newState {
            case .playing:
                hasPlayed = true
                seekToPendingStartIfNeeded()
                reportTracks()
            case .error:
                if !errorReported {
                    errorReported = true
                    onError?()
                }
            case .stopped:
                // 没播起来就停 = 加载失败；播完停 = 正常结束。
                if hasPlayed {
                    onEnded?()
                } else if !errorReported {
                    errorReported = true
                    onError?()
                }
            default:
                break
            }
        }

        func mediaPlayerBufferingChanged(_ progress: Float) {
            // 播起来之后又缓冲 = 卡顿（限频上报，防刷屏）。
            guard hasPlayed, progress < 1,
                  Date().timeIntervalSince(lastStallReport) > 5
            else { return }
            lastStallReport = Date()
            onStall?()
        }

        func mediaPlayerTimeChanged(_ aNotification: Notification) {
            guard let player,
                  Date().timeIntervalSince(lastTimeReport) > 0.9
            else { return }
            lastTimeReport = Date()
            let position = Double(player.time.intValue) / 1000
            let duration = Double(player.media?.length.intValue ?? 0) / 1000
            if position > 0 || duration > 0 {
                onTime?(position, duration)
            }
            seekToPendingStartIfNeeded()
        }

        private func seekToPendingStartIfNeeded() {
            guard pendingStartSeconds > 5, let player,
                  let length = player.media?.length.intValue,
                  length > 0 else { return }
            let target = pendingStartSeconds
            pendingStartSeconds = 0
            player.position = min(0.99,
                                  target / (Double(length) / 1000))
        }

        private func reportTracks() {
            guard let player else { return }
            // VLCKit 4.0：轨道对象带 trackName/isSelected，
            // index 用列表位置（切换时按位置选，见 applyTrack）。
            func tracks(_ list: [VLCMediaPlayer.Track],
                        kind: PlaybackTrackKind) -> [PlaybackTrackInfo] {
                var result = list.enumerated().map { offset, track in
                    PlaybackTrackInfo(
                        kind: kind, index: Int32(offset),
                        name: track.trackName.isEmpty
                            ? "轨道 \(offset + 1)" : track.trackName,
                        isSelected: track.isSelected)
                }
                if kind == .subtitle, !result.isEmpty {
                    result.insert(PlaybackTrackInfo(
                        kind: kind, index: -1, name: "关闭",
                        isSelected: !result.contains { $0.isSelected }),
                        at: 0)
                }
                return result
            }
            onTracks?(tracks(player.audioTracks, kind: .audio),
                      tracks(player.textTracks, kind: .subtitle))
        }
    }
}

/// VLC 音轨/字幕轨切换指令（seq 保证重复点同一轨也能再执行）。
struct VLCTrackCommand: Equatable {
    var seq: Int
    var kind: PlaybackTrackKind
    var index: Int32
}
#elseif os(iOS) || os(tvOS)
/// Stub until VLCKit SPM resolution is fixed; AVPlayer handles playback.
struct VLCPlayerView: View {
    let urlString: String
    var headers: [String: String] = [:]
    var rate: Double = 1.0
    var preferredAudioLanguage: String = "default"
    var isLive: Bool = false
    var stallLevel: Int = 0
    var startPositionSeconds: Double = 0
    var restartToken: Int = 0
    var onEnded: (() -> Void)?
    var onError: (() -> Void)?
    var onStall: (() -> Void)?
    var onTime: ((Double, Double) -> Void)?
    var onTracks: (([PlaybackTrackInfo], [PlaybackTrackInfo]) -> Void)?
    var command: PlayerCommandEnvelope?
    var trackCommand: VLCTrackCommand?
    var body: some View {
        EmptyHint(title: "此格式暂不支持",
                  message: "VLC 内核正在修复中，请换一个源或格式试试。")
    }
}

struct VLCTrackCommand: Equatable {
    var seq: Int
    var kind: PlaybackTrackKind
    var index: Int32
}
#endif

#if os(macOS)
/// Mac 无 VLC 核：类型占位，保证 PlayerView 跨平台编译。
struct VLCTrackCommand: Equatable {
    var seq: Int
    var kind: PlaybackTrackKind
    var index: Int32
}
#endif

enum PlaybackKernel {
    /// 智能选核的兼容入口（判定与说明见 SmartKernel）。
    static func needsVLC(urlString: String) -> Bool {
        SmartKernel.decide(urlString: urlString).choice == .vlc
    }
}
