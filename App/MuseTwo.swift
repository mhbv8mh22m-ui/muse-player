import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

// MARK: - Muse One 2.0（开发版）核心逻辑
//
// 这一版只学成熟播放器的结构感觉（影院感首页、氛围随海报走、
// 一键开看），文案与品牌全部原创；核心仍是 Muse 本人：记得
// 偏好、防剧透陪聊、一句话组局。纯逻辑集中在这里便于单测，
// 界面分别接在 Views / AIChat / PlayerView。

// MARK: 海报主色（首页背景随海报变色）

struct PosterRGB: Equatable {
    var red: Double
    var green: Double
    var blue: Double

    var color: Color { Color(red: red, green: green, blue: blue) }

    func scaled(_ factor: Double) -> PosterRGB {
        PosterRGB(red: min(1, red * factor),
                  green: min(1, green * factor),
                  blue: min(1, blue * factor))
    }

    /// 氛围色：压暗、略提饱和，保证大字在上面清楚可读。
    var ambience: PosterRGB {
        let avg = (red + green + blue) / 3
        func lift(_ v: Double) -> Double {
            min(0.72, max(0.05, (avg + (v - avg) * 1.35) * 0.62))
        }
        return PosterRGB(red: lift(red), green: lift(green),
                         blue: lift(blue))
    }

    /// 海报还没加载/加载失败时的兜底：按片名稳定选一组影院色，
    /// 换一部片背景就换一种氛围，不会一片死黑。
    static func fallback(forTitle title: String) -> PosterRGB {
        let palette: [PosterRGB] = [
            PosterRGB(red: 0.98, green: 0.62, blue: 0.20),  // 暖金
            PosterRGB(red: 0.25, green: 0.55, blue: 0.95),  // 深海蓝
            PosterRGB(red: 0.62, green: 0.35, blue: 0.95),  // 紫
            PosterRGB(red: 0.20, green: 0.80, blue: 0.60),  // 青绿
            PosterRGB(red: 0.95, green: 0.35, blue: 0.45),  // 玫瑰
            PosterRGB(red: 0.95, green: 0.45, blue: 0.15),  // 橙红
        ]
        var hash = 5381
        for scalar in title.unicodeScalars {
            hash = ((hash << 5) &+ hash) &+ Int(scalar.value)
        }
        return palette[abs(hash) % palette.count]
    }
}

enum PosterPalette {
    private actor Cache {
        static let shared = Cache()
        private var values: [String: PosterRGB] = [:]
        func get(_ key: String) -> PosterRGB? { values[key] }
        func set(_ key: String, _ value: PosterRGB) {
            if values.count > 60 { values.removeAll() }
            values[key] = value
        }
    }

    /// 下载海报缩略图取主色（偏饱和像素加权平均）。
    /// 失败返回 nil，界面用 fallback 色，不阻塞首页。
    static func load(urlString: String?) async -> PosterRGB? {
        guard let urlString, let url = URL(string: urlString),
              url.scheme?.hasPrefix("http") == true else { return nil }
        if let cached = await Cache.shared.get(urlString) { return cached }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.cachePolicy = .returnCacheDataElseLoad
        guard let (data, _) = try? await SharedHTTP.session.data(for: request),
              let rgb = dominantColor(in: data) else { return nil }
        await Cache.shared.set(urlString, rgb)
        return rgb
    }

    static func dominantColor(in data: Data) -> PosterRGB? {
        // 只解 48px 缩略图取色，不全尺寸解码整张海报。
        guard let image = PosterImageLoader.downsample(
            data: data, maxPixel: 48) else { return nil }
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side,
                bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image,
                         in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var r = 0.0, g = 0.0, b = 0.0, weight = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let pr = Double(pixels[i]) / 255
            let pg = Double(pixels[i + 1]) / 255
            let pb = Double(pixels[i + 2]) / 255
            let mx = max(pr, pg, pb), mn = min(pr, pg, pb)
            let saturation = mx <= 0 ? 0 : (mx - mn) / mx
            // 太暗/太白的像素不代表氛围，降权；饱和色加权。
            let brightness = (pr + pg + pb) / 3
            guard brightness > 0.06, brightness < 0.96 else { continue }
            let w = 0.25 + saturation * 2.0
            r += pr * w; g += pg * w; b += pb * w; weight += w
        }
        guard weight > 0 else { return nil }
        return PosterRGB(red: r / weight, green: g / weight, blue: b / weight)
    }
}

// MARK: 「今晚看这个」一键推荐

enum TonightPick {
    /// 从收藏/历史/源首页候选里挑今晚这一部：显式偏好、推断
    /// 口味、评分共同打分，看过的降权；理由如实引用记忆。
    static func choose(candidates: [VodItem],
                       memoryRaw: String,
                       watchedTitles: Set<String>,
                       favoriteTitles: Set<String>,
                       tasteGenres: [String],
                       seed: Int,
                       excludingTitle: String? = nil) -> AssistantPick? {
        let pool = candidates.filter { $0.title != excludingTitle }
        let ranked = AssistantRecommender.rank(
            candidates: pool, mood: nil, genre: nil,
            memoryRaw: memoryRaw, watchedTitles: watchedTitles,
            favoriteTitles: favoriteTitles, seed: seed,
            tasteGenres: tasteGenres)
        return ranked.first
    }

    static func reasonText(_ pick: AssistantPick) -> String {
        if pick.reasons.isEmpty {
            return "从你的片单里挑的，今晚就它了。"
        }
        return pick.reasons.prefix(2).joined(separator: "，") + "。"
    }
}

// MARK: 防剧透剧情问答（只讲到当前进度）

struct WatchProgressContext: Equatable {
    var title: String
    var episodeTitle: String?
    var episodeNumber: Int?
    var positionSeconds: Double = 0

    var progressLabel: String {
        if let episodeTitle, !episodeTitle.isEmpty {
            return "看到「\(title)」\(episodeTitle)"
        }
        if let episodeNumber { return "看到「\(title)」第\(episodeNumber)集" }
        return "在看「\(title)」"
    }

    /// 从「第12集」「EP12」「E12」「12」里解析集数。
    static func episodeNumber(in text: String) -> Int? {
        let patterns = [#"第\s*(\d+)\s*[集话]"#, #"(?i)\bEP?\s*(\d+)\b"#,
                        #"^\s*(\d+)\s*$"#]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(
                   in: text,
                   range: NSRange(text.startIndex..., in: text)),
               match.numberOfRanges > 1,
               let range = Range(match.range(at: 1), in: text) {
                return Int(text[range])
            }
        }
        return nil
    }
}

enum SpoilerGuard {
    /// 是否在问剧情（本地规则先拦，再决定本地答还是带约束问大模型）。
    static func isPlotQuestion(_ text: String) -> Bool {
        let markers = ["剧透", "结局", "最后谁", "凶手是谁", "后面会",
                       "接下来会", "之后会", "前情回顾", "之前讲了",
                       "讲到哪", "看到哪了", "剧情讲", "这集讲",
                       "上一集讲", "人物关系", "谁是卧底", "真凶",
                       "会不会死", "死了吗", "在一起了吗"]
        return markers.contains(where: text.contains)
    }

    /// 问的是「还没看到的未来」吗（结局/凶手/后面…）。
    static func asksFuture(_ text: String) -> Bool {
        let markers = ["结局", "最后谁", "凶手是谁", "真凶", "后面会",
                       "接下来会", "之后会", "会不会死", "死了吗",
                       "在一起了吗", "谁是卧底"]
        return markers.contains(where: text.contains)
    }

    /// 本地防剧透回复：只用已知元数据/简介梗概，不编未看剧情。
    static func localReply(question: String,
                           context: WatchProgressContext?,
                           item: VodItem?) -> String {
        guard let context else {
            return "我还不知道你看到哪部、哪一集了。先打开一部看，或者告诉我片名和看到第几集，我只讲你看过的部分，绝不剧透后面的。"
        }
        if asksFuture(question) {
            return "这个我先不说——你\(context.progressLabel)，后面的我替你守着，剧透了就没意思啦。想回顾已看的，问我「前情回顾」；想知道人物关系，我也只讲你看到的进度为止。"
        }
        var lines = ["好，只讲到你看过的地方：你\(context.progressLabel)，后面的我一个字都不剧透。"]
        if let item {
            let meta = item.metaLine
            if !meta.isEmpty { lines.append("「\(item.title)」（\(meta)）") }
            if let content = item.content?.strippedHTML, !content.isEmpty {
                lines.append("故事梗概（源里给的简介，不含你没看到的转折）："
                             + String(content.prefix(140))
                             + (content.count > 140 ? "…" : ""))
            } else {
                lines.append("这个源没给简介，我就不编已看剧情了。你看到的画面细节跟我说，我陪你一起捋人物和线索。")
            }
        }
        if context.positionSeconds > 5 {
            let m = Int(context.positionSeconds) / 60
            let s = Int(context.positionSeconds) % 60
            lines.append("进度我记着：\(m):\(String(format: "%02d", s))，说「继续」就接着放。")
        }
        return lines.joined(separator: "\n")
    }

    /// 有大模型 Key 时的提示词约束：进度封顶、禁止未来剧情。
    static func promptConstraint(context: WatchProgressContext?) -> String {
        guard let context else {
            return "防剧透规则：用户问剧情时，先确认他看到哪部、哪一集；不知道进度就不要讲任何具体剧情转折。"
        }
        var text = "防剧透规则（必须遵守）：他\(context.progressLabel)"
        if let number = context.episodeNumber {
            text += "（第\(number)集）"
        }
        text += "。只允许讲这一集及以前已经发生的内容；严禁透露之后集数、结局、凶手/卧底身份、人物生死与关系走向。用户追问未来剧情时，温柔拒绝并引导他继续看或回顾已看部分。不确定是否超进度时，宁可不讲。"
        return text
    }
}

// MARK: 一句话组局（人数 / 氛围 / 时长 -> 片单方案）

struct GroupPlanRequest: Equatable {
    var people: Int?
    var mood: AssistantMoodWish?
    var genre: String?
    var minutes: Int?
    var occasion: String

    var summary: String {
        var parts: [String] = []
        if let people { parts.append("\(people) 个人") }
        parts.append(occasion)
        if let genre { parts.append("想看\(genre)") }
        else if let mood { parts.append(mood.label) }
        if let minutes {
            parts.append(minutes >= 60
                         ? "约 \(minutes / 60) 小时\(minutes % 60 == 30 ? "半" : "")"
                         : "约 \(minutes) 分钟")
        }
        return parts.joined(separator: " · ")
    }

    /// 解析组局句；不是组局返回 nil（不抢普通推荐）。
    static func parse(_ raw: String) -> GroupPlanRequest? {
        let t = raw.replacingOccurrences(of: " ", with: "")
        let occasionWords: [(String, String, Int?)] = [
            ("一家三口", "一家人", 3), ("一家四口", "一家人", 4),
            ("一家人", "一家人", 3), ("全家", "一家人", 3),
            ("带孩子", "亲子", 3), ("亲子", "亲子", 3),
            ("情侣", "两个人", 2), ("约会", "两个人", 2),
            ("我和女朋友", "两个人", 2), ("我和男朋友", "两个人", 2),
            ("我和老婆", "两个人", 2), ("我和老公", "两个人", 2),
            ("朋友聚会", "朋友聚会", 4), ("朋友来家里", "朋友聚会", 4),
            ("聚会", "朋友聚会", 4), ("组局", "组局", nil),
            ("宿舍", "宿舍一起看", 4), ("室友", "宿舍一起看", 4),
        ]
        var occasion: String?
        var people: Int?
        for (word, label, count) in occasionWords where t.contains(word) {
            occasion = label
            people = count
            break
        }
        if let counted = peopleCount(in: t) { people = counted }
        let mood = AssistantMoodWish.detect(in: t)
        let minutes = durationMinutes(in: t)
        let wantsPlan = ["组局", "安排", "看什么", "推荐", "挑", "选",
                         "看点", "来一部", "片单", "方案", "想看", "一起看"]
            .contains(where: t.contains) || mood != nil || minutes != nil
        let hasPeople = people != nil
            && (t.contains("个人") || t.contains("人一起")
                || t.contains("人看") || occasion != nil)
        guard (occasion != nil && wantsPlan)
                || (hasPeople && wantsPlan) else { return nil }
        return GroupPlanRequest(
            people: people,
            mood: mood,
            genre: AssistantBrain.genres.first { t.contains($0) },
            minutes: minutes,
            occasion: occasion ?? "一起看")
    }

    static func peopleCount(in t: String) -> Int? {
        let chinese: [String: Int] = ["两": 2, "二": 2, "三": 3, "四": 4,
                                      "五": 5, "六": 6, "七": 7, "八": 8]
        for (word, value) in chinese
        where t.contains("\(word)个人") || t.contains("\(word)人一起")
            || t.contains("\(word)人看") {
            return value
        }
        if let regex = try? NSRegularExpression(pattern: #"(\d+)\s*(?:个人|人一起|人看)"#),
           let match = regex.firstMatch(
               in: t, range: NSRange(t.startIndex..., in: t)),
           let range = Range(match.range(at: 1), in: t) {
            return Int(t[range])
        }
        return nil
    }

    static func durationMinutes(in t: String) -> Int? {
        if t.contains("半小时") && !t.contains("个半小时") { return 30 }
        if t.contains("一晚上") || t.contains("整晚") { return 240 }
        let chinese: [String: Double] = ["一": 1, "两": 2, "二": 2,
                                         "三": 3, "四": 4]
        for (word, value) in chinese {
            if t.contains("\(word)个半小时") {
                return Int(value * 60) + 30
            }
            if t.contains("\(word)小时") || t.contains("\(word)个小时") {
                return Int(value * 60)
            }
        }
        if let regex = try? NSRegularExpression(
            pattern: #"(\d+(?:\.\d+)?)\s*(?:个)?小时"#),
           let match = regex.firstMatch(
               in: t, range: NSRange(t.startIndex..., in: t)),
           let range = Range(match.range(at: 1), in: t),
           let hours = Double(t[range]) {
            return Int(hours * 60)
        }
        if let regex = try? NSRegularExpression(pattern: #"(\d+)\s*分钟"#),
           let match = regex.firstMatch(
               in: t, range: NSRange(t.startIndex..., in: t)),
           let range = Range(match.range(at: 1), in: t) {
            return Int(t[range])
        }
        return nil
    }

    /// 按时长给节奏方案（不编具体片长，片长以详情页为准）。
    var scheduleText: String {
        guard let minutes else {
            return "节奏：一部主片看完，中途歇一次；还有劲儿再加一集短的收尾。"
        }
        switch minutes {
        case ..<60:
            return "节奏：时间不长，选一集剧或一部短片，一口气看完不拖沓。"
        case ..<110:
            return "节奏：一部主片刚好，开场前把零食饮料备齐，中途不暂停。"
        case ..<170:
            return "节奏：主片一部 + 中场休息十分钟，备选留作下次或加映一集。"
        default:
            return "节奏：双片局——先轻松的热场，再上主片；中间休息、补零食。"
        }
    }

    var vibeText: String {
        if occasion == "亲子" || occasion == "一家人" {
            return "氛围：全家都能看，避开太吓人/太沉重的，大家都舒服。"
        }
        if occasion == "两个人" {
            return "氛围：两个人看，选有情绪、有话聊的，看完还能聊聊。"
        }
        if (people ?? 0) >= 4 {
            return "氛围：人多要热闹、节奏快，冷场片先排除。"
        }
        return "氛围：按你说的来，不合心意随时喊我换。"
    }
}

// MARK: 智能选核（系统核 / VLC + 说明）

enum PlaybackKernelChoice: String, Equatable, Hashable {
    case system = "系统核"
    case vlc = "VLC 核"
    case strong = "强核 mpv"

    /// 设置值（playbackKernel / kernelOverride）映射。
    var preferenceValue: String {
        switch self {
        case .system: return "av"
        case .vlc: return "vlc"
        case .strong: return "strong"
        }
    }
}

struct PlaybackKernelDecision: Equatable {
    var choice: PlaybackKernelChoice
    var formatLabel: String
    var reason: String
    var isLive: Bool

    var badgeText: String { "\(choice.rawValue) · \(formatLabel)" }
    var explanation: String {
        "\(badgeText)：\(reason)"
    }
}

enum SmartKernel {
    static let vlcExtensions = ["mkv", "avi", "rmvb", "rm", "flv", "wmv",
                                "vob", "mpg", "mpeg", "3gp", "f4v", "ts",
                                "webm", "ogv", "asf", "divx", "m2ts",
                                "mts", "iso", "wma", "flac", "ogg",
                                "opus", "mka", "tp", "trp"]
    static let systemExtensions = ["m3u8", "mp4", "mov", "m4v", "mp3",
                                   "aac", "m4a"]

    static func pathExtension(of urlString: String) -> String {
        let lower = urlString.lowercased()
        let path = lower.split(separator: "?").first.map(String.init) ?? lower
        func ext(of text: String) -> String {
            guard let dot = text.lastIndex(of: ".") else { return "" }
            let tail = String(text[text.index(after: dot)...])
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .first.map(String.init) ?? ""
            return tail.count <= 5 ? tail : ""
        }
        let pathExt = ext(of: path)
        if systemExtensions.contains(pathExt)
            || vlcExtensions.contains(pathExt) {
            return pathExt
        }
        // 签名直链常把真实格式藏在查询串里（?file=a.mkv）。
        if let query = lower.split(separator: "?").dropFirst().first {
            for known in vlcExtensions + systemExtensions
            where query.contains(".\(known)") {
                return known
            }
        }
        return pathExt
    }

    static func isDirectMediaURL(_ urlString: String) -> Bool {
        let ext = pathExtension(of: urlString)
        return systemExtensions.contains(ext) || vlcExtensions.contains(ext)
    }

    /// 自动选核：格式/直播/协议共同决定；用户手动指定优先并说明。
    static func decide(urlString: String,
                       preference: String = "auto",
                       isLiveHint: Bool = false) -> PlaybackKernelDecision {
        let lower = urlString.lowercased()
        let ext = pathExtension(of: urlString)
        let isLive = isLiveHint
        let format = ext.isEmpty ? "流媒体" : ext.uppercased()

        if preference == "strong" {
            #if os(macOS)
            // Mac 版暂未链接 MPVKit（与 VLC 核同范围：iPhone/Apple TV）。
            var auto = decide(urlString: urlString, preference: "auto",
                              isLiveHint: isLiveHint)
            auto.reason = "Mac 版强核还没装，先用自动选核："
                + auto.reason
            return auto
            #else
            return .init(choice: .strong, formatLabel: format,
                         reason: "你在设置里手动选了强核 mpv：ASS 特效字幕、杜比视界映射、多音轨最强；想省电和用画中画可切回自动。",
                         isLive: isLive)
            #endif
        }
        if preference == "vlc" {
            return .init(choice: .vlc, formatLabel: format,
                         reason: "你在设置里手动选了 VLC 核，兼容格式更广；想省电和用画中画可切回自动。",
                         isLive: isLive)
        }
        if preference == "av" {
            return .init(choice: .system, formatLabel: format,
                         reason: "你在设置里手动选了系统核，省电、支持画中画和 AirPlay；播不了的格式切回自动即可。",
                         isLive: isLive)
        }
        #if !os(macOS)
        if lower.contains(".ass") || lower.contains("ass字幕") {
            return .init(choice: .strong, formatLabel: format,
                         reason: "带 ASS 特效字幕，强核 mpv 用 libass 原生渲染特效，自动用强核。",
                         isLive: isLive)
        }
        if ["dolby vision", "dolbyvision", "dovi", "dvhe"]
            .contains(where: lower.contains) {
            return .init(choice: .strong, formatLabel: format,
                         reason: "杜比视界片源，强核 mpv 的色调映射更准，自动用强核。",
                         isLive: isLive)
        }
        #endif
        if lower.hasPrefix("rtmp") || lower.hasPrefix("rtsp")
            || lower.hasPrefix("udp") || lower.hasPrefix("rtp") {
            return .init(choice: .vlc, formatLabel: "直播协议",
                         reason: "这类直播协议系统核不支持，自动用 VLC 核接。",
                         isLive: true)
        }
        if ["ac3", "eac3", "dts", "truehd"].contains(where: lower.contains) {
            return .init(choice: .vlc, formatLabel: format,
                         reason: "音轨编码系统核可能没声，自动用 VLC 核保声音。",
                         isLive: isLive)
        }
        if vlcExtensions.contains(ext) {
            let liveNote = ext == "ts" && isLiveHint ? "直播 TS 流" : "\(format) 格式"
            return .init(choice: .vlc, formatLabel: format,
                         reason: "\(liveNote)系统核播不了，自动用 VLC 核，不用你操心。",
                         isLive: isLive)
        }
        if ext == "m3u8" {
            return .init(choice: .system, formatLabel: "HLS",
                         reason: isLiveHint
                             ? "直播 HLS 用系统核延迟低、切台快，还支持画中画。"
                             : "HLS 用系统核最稳，支持画中画、AirPlay 和自适应清晰度。",
                         isLive: isLive)
        }
        if systemExtensions.contains(ext) {
            return .init(choice: .system, formatLabel: format,
                         reason: "\(format) 是系统核的主场：省电、流畅，画中画和 AirPlay 都在。",
                         isLive: isLive)
        }
        if lower.hasPrefix("file:") {
            return .init(choice: .system, formatLabel: "本地文件",
                         reason: "本地文件先用系统核试，播不了会自动换 VLC 核接着播。",
                         isLive: false)
        }
        return .init(choice: .system, formatLabel: format,
                     reason: "地址没带明确格式，先用系统核（省电、画中画）；播不了会自动换 VLC 核。",
                     isLive: isLive)
    }
}

// MARK: 缓冲 / 预加载 / 卡顿自救

struct PlaybackBufferPolicy: Equatable {
    /// AVPlayerItem.preferredForwardBufferDuration（秒）。
    var forwardBufferSeconds: Double
    /// VLC network-caching（毫秒）。
    var vlcCacheMillis: Int
    var waitsToMinimizeStalling: Bool

    static func policy(isLive: Bool) -> PlaybackBufferPolicy {
        // 起播优先：不等攒够缓冲就先出画（waits=false），
        // 点播预缓冲 20 秒抗抖动、直播 4 秒保低延迟；
        // 卡顿自救仍由 StallAdvisor 降码率兜底。
        isLive
            ? .init(forwardBufferSeconds: 4, vlcCacheMillis: 1000,
                    waitsToMinimizeStalling: false)
            : .init(forwardBufferSeconds: 20, vlcCacheMillis: 2000,
                    waitsToMinimizeStalling: false)
    }
}

enum StallAdvisor {
    enum Advice: Equatable {
        case none
        case lowerBitrate   // 自动降码率保流畅
        case suggestSwitch  // 提示换线/换核
    }

    /// 60 秒内卡顿次数 -> 建议：2 次先自动降码率，4 次提示换线/换核。
    static func advice(stallTimes: [Date], now: Date = Date()) -> Advice {
        let recent = stallTimes.filter { now.timeIntervalSince($0) <= 60 }
        if recent.count >= 4 { return .suggestSwitch }
        if recent.count >= 2 { return .lowerBitrate }
        return .none
    }

    static func message(for advice: Advice, isLive: Bool) -> String? {
        switch advice {
        case .none: return nil
        case .lowerBitrate:
            return "有点卡，我先把清晰度降一档保流畅，顺了再升回去。"
        case .suggestSwitch:
            return isLive
                ? "这条直播线不太稳，换个频道线路或稍等片刻会更顺。"
                : "这条线反复卡顿，建议回选集换一条线路，或点左上角换个播放核试试。"
        }
    }
}

enum NextEpisodePreloader {
    /// 剩 2 分钟内或进度过 85% 时预热下一集（只预热直链，
    /// 需解析/嗅探的地址不提前乱请求）。
    static func shouldPreload(position: Double, duration: Double,
                              nextURLString: String?) -> Bool {
        guard let nextURLString,
              SmartKernel.isDirectMediaURL(nextURLString),
              duration > 0, position > 0 else { return false }
        return duration - position <= 120 || position / duration >= 0.85
    }
}
