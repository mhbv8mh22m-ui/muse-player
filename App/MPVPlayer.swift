import SwiftUI
#if (os(iOS) || os(tvOS)) && canImport(Libmpv)
import Libmpv
import QuartzCore
import UIKit

/// 第三播放核（强核）：mpv / libmpv，经 MPVKit 的 LGPL 版
/// SPM 二进制接入（product "MPVKit"，非 GPL 版；见 KERNEL.md）。
/// 渲染走 gpu-next + MoltenVK + CAMetalLayer，硬解 VideoToolbox；
/// ASS 特效字幕由 libass 原生渲染，杜比视界/HDR 由 libplacebo
/// 色调映射。失败/卡顿/进度/轨道回调面与 VLC 核一致，
/// PlayerView 与 KernelFallbackPlanner 不用区分。
struct MPVPlayerView: UIViewRepresentable {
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

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.syncCallbacks(from: self)
        coordinator.lastCommandSeq = command?.seq ?? 0
        coordinator.lastTrackSeq = trackCommand?.seq ?? 0
        coordinator.restartToken = restartToken
        return coordinator
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        context.coordinator.attach(to: view)
        context.coordinator.begin(
            urlString: urlString, headers: headers, rate: rate,
            audioLanguage: preferredAudioLanguage, isLive: isLive,
            stallLevel: stallLevel,
            startPositionSeconds: startPositionSeconds)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let coordinator = context.coordinator
        coordinator.syncCallbacks(from: self)
        coordinator.setRate(rate)
        if coordinator.restartToken != restartToken {
            coordinator.restartToken = restartToken
            coordinator.begin(
                urlString: urlString, headers: headers, rate: rate,
                audioLanguage: preferredAudioLanguage, isLive: isLive,
                stallLevel: stallLevel,
                startPositionSeconds: startPositionSeconds)
        }
        if let trackCommand, trackCommand.seq != coordinator.lastTrackSeq {
            coordinator.lastTrackSeq = trackCommand.seq
            coordinator.applyTrack(trackCommand)
        }
        guard let command, command.seq != coordinator.lastCommandSeq
        else { return }
        coordinator.lastCommandSeq = command.seq
        switch command.command {
        case .pause: coordinator.setPaused(true)
        case .resume:
            coordinator.setPaused(false)
            coordinator.setRate(rate)
        case .restart: coordinator.seekAbsolute(0)
        case .seek(let seconds): coordinator.seekRelative(seconds)
        case .rate(let value): coordinator.setRate(value)
        default: break
        }
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    /// MoltenVK 会把 drawableSize 设成 1x1 强制完成呈现，
    /// 导致闪烁/卡在 1x1；忽略这种尺寸（mpv 上游已知问题）。
    final class MetalLayer: CAMetalLayer {
        override var drawableSize: CGSize {
            get { super.drawableSize }
            set {
                if Int(newValue.width) > 1 && Int(newValue.height) > 1 {
                    super.drawableSize = newValue
                }
            }
        }
    }

    final class Coordinator: NSObject {
        var lastCommandSeq = 0
        var lastTrackSeq = 0
        var restartToken = 0
        var onEnded: (() -> Void)?
        var onError: (() -> Void)?
        var onStall: (() -> Void)?
        var onTime: ((Double, Double) -> Void)?
        var onTracks: (([PlaybackTrackInfo], [PlaybackTrackInfo]) -> Void)?

        private var mpv: OpaquePointer?
        private var metalLayer = MetalLayer()
        private weak var hostView: UIView?
        private let queue = DispatchQueue(label: "muse.mpv",
                                          qos: .userInitiated)
        private var hasPlayed = false
        private var errorReported = false
        private var endedReported = false
        private var pendingStartSeconds: Double = 0
        private var lastTimeReport = Date.distantPast
        private var lastStallReport = Date.distantPast
        private var observersInstalled = false

        func syncCallbacks(from view: MPVPlayerView) {
            onEnded = view.onEnded
            onError = view.onError
            onStall = view.onStall
            onTime = view.onTime
            onTracks = view.onTracks
        }

        func attach(to view: UIView) {
            hostView = view
            metalLayer.frame = view.bounds
            metalLayer.contentsScale = UIScreen.main.nativeScale
            metalLayer.framebufferOnly = true
            metalLayer.backgroundColor = UIColor.black.cgColor
            view.layer.addSublayer(metalLayer)
            // 尺寸跟随宿主视图（旋转/分屏）。
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }

        func begin(urlString: String, headers: [String: String],
                   rate: Double, audioLanguage: String, isLive: Bool,
                   stallLevel: Int, startPositionSeconds: Double) {
            teardownPlayer()
            hasPlayed = false
            errorReported = false
            endedReported = false
            pendingStartSeconds = startPositionSeconds
            guard let handle = mpv_create() else {
                reportError()
                return
            }
            mpv = handle
            // 渲染：gpu-next + Vulkan/MoltenVK 直出 Metal 层；
            // 硬解 VideoToolbox，失败自动软解。
            setOption("vo", "gpu-next")
            setOption("gpu-api", "vulkan")
            setOption("gpu-context", "moltenvk")
            setOption("hwdec", "videotoolbox")
            setOption("video-rotate", "no")
            setOption("target-colorspace-hint", "yes") // HDR 直通提示
            setOption("subs-match-os-language", "yes")
            setOption("subs-fallback", "yes")
            setOption("keep-open", "no")
            // 缓冲：直播小缓存保延迟，点播大缓存抗抖动；
            // 卡顿后 stallLevel 抬高缓存（与 VLC 核同一策略）。
            let cacheSeconds = isLive
                ? (stallLevel > 0 ? 10 : 4)
                : (stallLevel > 0 ? 60 : 30)
            setOption("cache", "yes")
            setOption("cache-secs", String(cacheSeconds))
            setOption("demuxer-readahead-secs", String(cacheSeconds))
            if let codes = Self.alangCodes(audioLanguage) {
                setOption("alang", codes)
                setOption("slang", codes)
            }
            // 插件直链的请求头：UA/Referer 走专用选项，
            // 其余走 http-header-fields。
            var extraHeaders: [String] = []
            for (key, value) in headers {
                switch key.lowercased() {
                case "user-agent": setOption("user-agent", value)
                case "referer", "referrer": setOption("referrer", value)
                default: extraHeaders.append("\(key): \(value)")
                }
            }
            if !extraHeaders.isEmpty {
                setOption("http-header-fields",
                          extraHeaders.joined(separator: ","))
            }
            var layer: AnyObject = metalLayer
            _ = mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &layer)
            guard mpv_initialize(handle) >= 0 else {
                reportError()
                return
            }
            mpv_observe_property(handle, 0, "time-pos", MPV_FORMAT_DOUBLE)
            mpv_observe_property(handle, 0, "paused-for-cache",
                                 MPV_FORMAT_FLAG)
            mpv_observe_property(handle, 0, "track-list", MPV_FORMAT_NONE)
            mpv_set_wakeup_callback(handle, { ctx in
                guard let ctx else { return }
                let client = Unmanaged<Coordinator>
                    .fromOpaque(ctx).takeUnretainedValue()
                client.readEvents()
            }, Unmanaged.passUnretained(self).toOpaque())
            installBackgroundObservers()
            setRate(rate)
            command("loadfile", args: [urlString, "replace"])
        }

        func teardown() {
            teardownPlayer()
            if observersInstalled {
                NotificationCenter.default.removeObserver(self)
                observersInstalled = false
            }
        }

        private func teardownPlayer() {
            guard let handle = mpv else { return }
            mpv = nil
            mpv_set_wakeup_callback(handle, nil, nil)
            queue.async { mpv_terminate_destroy(handle) }
        }

        // MARK: 控制

        func setPaused(_ paused: Bool) {
            setFlag("pause", paused)
        }

        func setRate(_ rate: Double) {
            guard let handle = mpv else { return }
            var value = rate
            mpv_set_property(handle, "speed", MPV_FORMAT_DOUBLE, &value)
        }

        func seekRelative(_ seconds: Double) {
            command("seek", args: [String(seconds), "relative"])
        }

        func seekAbsolute(_ seconds: Double) {
            command("seek", args: [String(seconds), "absolute"])
        }

        func applyTrack(_ trackCommand: VLCTrackCommand) {
            // mpv 轨道 id 即 PlaybackTrackInfo.index；-1 = 关闭。
            let property = trackCommand.kind == .audio ? "aid" : "sid"
            if trackCommand.index < 0 {
                setPropertyString(property, "no")
            } else {
                setPropertyString(property, String(trackCommand.index))
            }
            reportTracks()
        }

        // MARK: 事件

        private func readEvents() {
            queue.async { [weak self] in
                guard let self, let handle = self.mpv else { return }
                while self.mpv != nil {
                    guard let event = mpv_wait_event(handle, 0)?.pointee
                    else { break }
                    if event.event_id == MPV_EVENT_NONE { break }
                    switch event.event_id {
                    case MPV_EVENT_FILE_LOADED:
                        DispatchQueue.main.async { [weak self] in
                            guard let self else { return }
                            self.hasPlayed = true
                            if self.pendingStartSeconds > 5 {
                                self.seekAbsolute(
                                    self.pendingStartSeconds)
                                self.pendingStartSeconds = 0
                            }
                            self.reportTracks()
                        }
                    case MPV_EVENT_END_FILE:
                        let reason = event.data.map {
                            $0.assumingMemoryBound(
                                to: mpv_event_end_file.self)
                                .pointee.reason
                        }
                        DispatchQueue.main.async { [weak self] in
                            guard let self else { return }
                            if reason == MPV_END_FILE_REASON_EOF,
                               self.hasPlayed {
                                if !self.endedReported {
                                    self.endedReported = true
                                    self.onEnded?()
                                }
                            } else if reason == MPV_END_FILE_REASON_ERROR
                                        || !self.hasPlayed {
                                self.reportError()
                            }
                        }
                    case MPV_EVENT_PROPERTY_CHANGE:
                        self.handlePropertyChange(event)
                    case MPV_EVENT_SHUTDOWN:
                        return
                    default:
                        break
                    }
                }
            }
        }

        private func handlePropertyChange(_ event: mpv_event) {
            guard let data = event.data else { return }
            let property = data.assumingMemoryBound(
                to: mpv_event_property.self).pointee
            guard let namePtr = property.name else { return }
            switch String(cString: namePtr) {
            case "time-pos":
                guard let valuePtr = property.data else { return }
                let position = valuePtr.assumingMemoryBound(
                    to: Double.self).pointee
                let duration = getDouble("duration")
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          Date().timeIntervalSince(self.lastTimeReport)
                              > 0.9
                    else { return }
                    self.lastTimeReport = Date()
                    if position > 0 || duration > 0 {
                        self.onTime?(position, duration)
                    }
                }
            case "paused-for-cache":
                guard let valuePtr = property.data else { return }
                let buffering = valuePtr.assumingMemoryBound(
                    to: Int64.self).pointee > 0
                guard buffering else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.hasPlayed,
                          Date().timeIntervalSince(self.lastStallReport)
                              > 5
                    else { return }
                    self.lastStallReport = Date()
                    self.onStall?()
                }
            case "track-list":
                DispatchQueue.main.async { [weak self] in
                    self?.reportTracks()
                }
            default:
                break
            }
        }

        private func reportError() {
            guard !errorReported else { return }
            errorReported = true
            DispatchQueue.main.async { [weak self] in
                self?.onError?()
            }
        }

        /// track-list 以 JSON 返回：id/type/title/lang/selected。
        private func reportTracks() {
            guard let handle = mpv,
                  let cString = mpv_get_property_string(handle,
                                                        "track-list")
            else { return }
            defer { mpv_free(cString) }
            let json = String(cString: cString)
            guard let data = json.data(using: .utf8),
                  let list = try? JSONSerialization.jsonObject(with: data)
                      as? [[String: Any]]
            else { return }
            func tracks(_ type: String, kind: PlaybackTrackKind)
                -> [PlaybackTrackInfo] {
                var result = list.filter { $0["type"] as? String == type }
                    .enumerated().map { offset, track in
                        let title = (track["title"] as? String) ?? ""
                        let lang = (track["lang"] as? String) ?? ""
                        let name = !title.isEmpty ? title
                            : !lang.isEmpty ? lang
                            : "轨道 \(offset + 1)"
                        return PlaybackTrackInfo(
                            kind: kind,
                            index: Int32(track["id"] as? Int ?? offset + 1),
                            name: name,
                            isSelected: track["selected"] as? Bool ?? false)
                    }
                if kind == .subtitle, !result.isEmpty {
                    result.insert(PlaybackTrackInfo(
                        kind: kind, index: -1, name: "关闭",
                        isSelected: !result.contains { $0.isSelected }),
                        at: 0)
                }
                return result
            }
            onTracks?(tracks("audio", kind: .audio),
                      tracks("sub", kind: .subtitle))
        }

        // MARK: 前后台（回前台黑屏修复，与上游 demo 同法）

        private func installBackgroundObservers() {
            guard !observersInstalled else { return }
            observersInstalled = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(enterBackground),
                name: UIApplication.didEnterBackgroundNotification,
                object: nil)
            NotificationCenter.default.addObserver(
                self, selector: #selector(enterForeground),
                name: UIApplication.willEnterForegroundNotification,
                object: nil)
        }

        @objc private func enterBackground() {
            setPaused(true)
            setPropertyString("vid", "no")
        }

        @objc private func enterForeground() {
            if let hostView {
                metalLayer.frame = hostView.bounds
            }
            setPropertyString("vid", "auto")
            setPaused(false)
        }

        // MARK: libmpv 小工具

        private func setOption(_ name: String, _ value: String) {
            guard let handle = mpv else { return }
            mpv_set_option_string(handle, name, value)
        }

        private func setPropertyString(_ name: String, _ value: String) {
            guard let handle = mpv else { return }
            mpv_set_property_string(handle, name, value)
        }

        private func setFlag(_ name: String, _ flag: Bool) {
            guard let handle = mpv else { return }
            var value: Int64 = flag ? 1 : 0
            mpv_set_property(handle, name, MPV_FORMAT_FLAG, &value)
        }

        private func getDouble(_ name: String) -> Double {
            guard let handle = mpv else { return 0 }
            var value = 0.0
            mpv_get_property(handle, name, MPV_FORMAT_DOUBLE, &value)
            return value
        }

        private func command(_ name: String, args: [String]) {
            guard let handle = mpv else { return }
            var cargs: [UnsafePointer<CChar>?] =
                ([name] + args).map { UnsafePointer(strdup($0)) }
            cargs.append(nil)
            defer {
                for ptr in cargs where ptr != nil {
                    free(UnsafeMutablePointer(mutating: ptr!))
                }
            }
            mpv_command(handle, &cargs)
        }

        private static func alangCodes(_ preference: String) -> String? {
            switch preference {
            case "zh": return "chi,zho,zh,cmn"
            case "yue": return "yue,chi"
            case "en": return "eng,en"
            case "ja": return "jpn,ja"
            case "ko": return "kor,ko"
            default: return nil
            }
        }
    }
}
#elseif os(iOS) || os(tvOS)
/// MPVKit 未链接时的占位（正常构建不会走到这里）。
struct MPVPlayerView: View {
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
        EmptyHint(title: "强核未链接",
                  message: "请切回自动选核，用系统核或 VLC 核播放。")
    }
}
#endif
