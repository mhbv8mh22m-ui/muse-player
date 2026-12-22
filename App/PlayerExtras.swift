import AVKit
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// 音画副页的播放偏好（设置页写入，播放器下次播放时读取）。
/// 诚实分工：音频首选语言双内核真选轨；HDR 动态映射/增强层
/// 接系统逐帧 HDR 元数据与动态范围请求；SDR↔HDR Beta 对
/// 文件型片源做色彩转换、流媒体走系统兼容方式；补帧没有
/// 系统插帧接口，只请求高刷新率呈现（见设置页说明）。
enum AVPlaybackPreferences {
    static let hdrToneMappingKey = "hdrToneMapping"       // auto/on/off
    static let hdrEnhancementKey = "hdrEnhancement"       // auto/on/off
    static let preferredAudioLanguageKey = "preferredAudioLanguage"
    static let sdrToHDRBetaKey = "sdrToHDRBeta"
    static let hdrToSDRBetaKey = "hdrToSDRBeta"
    static let frameInterpolationKey = "frameInterpolation"

    private static var defaults: UserDefaults { .standard }
    static var hdrToneMapping: String {
        defaults.string(forKey: hdrToneMappingKey) ?? "auto"
    }
    static var hdrEnhancement: String {
        defaults.string(forKey: hdrEnhancementKey) ?? "auto"
    }
    static var preferredAudioLanguage: String {
        defaults.string(forKey: preferredAudioLanguageKey) ?? "default"
    }
    static var sdrToHDRBeta: Bool { defaults.bool(forKey: sdrToHDRBetaKey) }
    static var hdrToSDRBeta: Bool { defaults.bool(forKey: hdrToSDRBetaKey) }
    static var frameInterpolation: Bool {
        defaults.bool(forKey: frameInterpolationKey)
    }

    /// 逐帧 HDR 元数据（动态映射/增强层）是否应用：
    /// 任一关掉就不应用，自动与开都应用。
    static var appliesPerFrameHDRMetadata: Bool {
        hdrToneMapping != "off" && hdrEnhancement != "off"
    }

    /// 请求的显示动态范围：HDR→SDR Beta 优先压到标准范围；
    /// 其次 SDR→HDR Beta / 增强层开 请求高范围；增强层关
    /// 限制峰值；其余交给系统自动。
    enum DynamicRangeRequest { case automatic, standard, constrainedHigh, high }
    static var dynamicRangeRequest: DynamicRangeRequest {
        if hdrToSDRBeta { return .standard }
        if sdrToHDRBeta || hdrEnhancement == "on" { return .high }
        if hdrEnhancement == "off" { return .constrainedHigh }
        return .automatic
    }

    /// Apple TV 是否自动切换到内容原生帧率/动态范围：
    /// 动态映射关或 HDR→SDR 时不请求切到 HDR 模式。
    static var appliesDisplayCriteriaAutomatically: Bool {
        hdrToneMapping != "off" && !hdrToSDRBeta
    }

    /// 音轨名/语言标签匹配关键词（双内核共用）。
    static func audioNameKeywords(for language: String) -> [String] {
        switch language {
        case "zh": return ["中文", "国语", "普通话", "mandarin", "chinese"]
        case "yue": return ["粤语", "广东话", "cantonese"]
        case "en": return ["英文", "英语", "english"]
        case "ja": return ["日文", "日语", "japanese"]
        case "ko": return ["韩文", "韩语", "korean"]
        default: return []
        }
    }

    /// 语言标签的语言子标签是否命中首选语言。
    static func languageTag(_ tag: String, matches language: String) -> Bool {
        let primary = tag.lowercased()
            .split(separator: "-").first.map(String.init) ?? ""
        switch language {
        case "zh": return ["zh", "cmn", "zho", "chi"].contains(primary)
        case "yue": return primary == "yue"
        case "en": return ["en", "eng"].contains(primary)
        case "ja": return ["ja", "jpn"].contains(primary)
        case "ko": return ["ko", "kor"].contains(primary)
        default: return false
        }
    }
}

/// AVPlayerViewController wrapper: enables Picture in Picture and
/// the system playback UI on iOS / tvOS.
#if os(iOS) || os(tvOS)
struct PiPPlayerView: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        #if os(iOS)
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        #endif
        applyAVPreferences(to: controller)
        context.coordinator.startHighRefreshIfNeeded()
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController,
                                context: Context) {
        if controller.player !== player {
            controller.player = player
        }
        applyAVPreferences(to: controller)
    }

    static func dismantleUIViewController(
        _ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.stopHighRefresh()
    }

    private func applyAVPreferences(to controller: AVPlayerViewController) {
        #if os(tvOS)
        controller.appliesPreferredDisplayCriteriaAutomatically =
            AVPlaybackPreferences.appliesDisplayCriteriaAutomatically
        #endif
        // 系统动态范围请求（较新系统才有此接口；旧系统靠
        // 逐帧元数据开关与文件型片源的色彩转换兼容）。
        // preferredDisplayDynamicRange 只有 iOS 有，tvOS 用上面的
        // appliesPreferredDisplayCriteriaAutomatically（Xcode 26 编译实测）。
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            switch AVPlaybackPreferences.dynamicRangeRequest {
            case .automatic:
                controller.preferredDisplayDynamicRange = .automatic
            case .standard:
                controller.preferredDisplayDynamicRange = .standard
            case .constrainedHigh:
                controller.preferredDisplayDynamicRange = .constrainedHigh
            case .high:
                controller.preferredDisplayDynamicRange = .high
            }
        }
        #endif
    }

    /// 「视频补帧」兼容方式：系统播放器没有真插帧接口，
    /// 开启时请求屏幕高刷新率呈现（ProMotion 设备），
    /// 动作更跟手，但不生成中间帧。
    final class Coordinator: NSObject {
        #if os(iOS)
        private var displayLink: CADisplayLink?
        #endif

        func startHighRefreshIfNeeded() {
            #if os(iOS)
            guard AVPlaybackPreferences.frameInterpolation,
                  displayLink == nil else { return }
            let link = CADisplayLink(target: self,
                                     selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(
                minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLink = link
            #endif
        }

        func stopHighRefresh() {
            #if os(iOS)
            displayLink?.invalidate()
            displayLink = nil
            #endif
        }

        #if os(iOS)
        @objc private func tick() {}
        #endif
    }
}
#endif

// MARK: - Danmaku

struct DanmakuItem: Identifiable {
    var time: Double
    var text: String
    var id: String { "\(time)-\(text)" }
}

enum DanmakuParser {
    /// Bilibili-style XML: <d p="time,mode,size,color,...">text</d>
    static func parseXML(_ data: Data) -> [DanmakuItem] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.items.sorted { $0.time < $1.time }
    }

    /// JSON array: [{"time": 12.3, "text": "..."}] or dandanplay format.
    static func parseJSON(_ data: Data) -> [DanmakuItem] {
        struct Entry: Decodable {
            var time: Double?
            var text: String?
            var p: String?
            var m: String?
        }
        struct Root: Decodable { var comments: [Entry]? }
        let decoder = JSONDecoder()
        let entries = (try? decoder.decode([Entry].self, from: data))
            ?? (try? decoder.decode(Root.self, from: data))?.comments
            ?? []
        return entries.compactMap { entry in
            if let time = entry.time, let text = entry.text {
                return DanmakuItem(time: time, text: text)
            }
            if let p = entry.p, let m = entry.m,
               let time = Double(p.split(separator: ",").first ?? "") {
                return DanmakuItem(time: time, text: m)
            }
            return nil
        }.sorted { $0.time < $1.time }
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var items: [DanmakuItem] = []
        private var currentTime: Double?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            if elementName == "d", let p = attributeDict["p"] {
                currentTime = Double(p.split(separator: ",").first ?? "")
                text = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if currentTime != nil { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?) {
            if elementName == "d", let time = currentTime,
               !text.isEmpty {
                items.append(DanmakuItem(time: time, text: text))
            }
            if elementName == "d" { currentTime = nil }
        }
    }
}

/// Scrolling danmaku overlay: shows items whose time is near `now`.
struct DanmakuOverlay: View {
    let items: [DanmakuItem]
    let now: Double

    var body: some View {
        GeometryReader { geometry in
            let active = items.filter { now - $0.time >= 0 && now - $0.time < 8 }
            ZStack(alignment: .topLeading) {
                ForEach(Array(active.enumerated()), id: \.element.id) { index, item in
                    let progress = (now - item.time) / 8
                    Text(item.text)
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .shadow(color: .black, radius: 2)
                        .offset(
                            x: geometry.size.width * (1 - progress),
                            y: CGFloat(index % 6) * 28 + 12
                        )
                }
            }
        }
        .allowsHitTesting(false)
        .clipped()
    }
}
