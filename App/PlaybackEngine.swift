import AVFoundation
import Foundation

// MARK: - 播放内核升级（三核：系统 + VLC + 强核 mpv）
//
// 现行三核：系统核（AVPlayer）+ VLC 核（VLCKit，LGPL-2.1）
// + 强核（mpv/libmpv，经 MPVKit LGPL 版 SPM 二进制接入）。
// 这一层把「失败怎么办」做实：三级自动换核、断线重连（退避）、
// 卡顿分级自救（降码率→提示换线/换核→顺了恢复）、下一集
// 预加载资产复用、字幕/音轨统一模型、格式覆盖说明。
// 选型与许可证证据见仓库根目录 KERNEL.md（KSPlayer 免费版
// GPL 且 iOS 真机不在覆盖内，故不用；MPVKit 选 LGPL 产品）。

// MARK: 内核注册表（第三核插槽）

struct PlaybackKernelDescriptor: Equatable, Identifiable {
    var id: String            // auto 之外的手动值：av / vlc / strong
    var name: String
    var isAvailable: Bool
    var summary: String
    var strengths: [String]
}

enum PlaybackKernelRegistry {
    static let all: [PlaybackKernelDescriptor] = [
        .init(id: "av", name: "系统核", isAvailable: true,
              summary: "HLS / MP4 / MOV 主场，省电流畅",
              strengths: ["画中画", "AirPlay", "自适应清晰度", "HDR"]),
        .init(id: "vlc", name: "VLC 核", isAvailable: true,
              summary: "MKV 等怪格式与直播协议兜底",
              strengths: ["格式广", "多音轨", "内嵌字幕", "RTSP/RTMP"]),
        .init(id: "strong", name: "强核 mpv", isAvailable: false,
              summary: "暂时停用（验证安装问题）",
              strengths: ["ASS 特效字幕", "杜比视界映射", "多音轨", "色调映射"]),
    ]

    static func descriptor(id: String) -> PlaybackKernelDescriptor? {
        all.first { $0.id == id }
    }

    /// 强核说明（一句话版，设置与选核说明共用）。
    static let strongKernelNote =
        "强核 mpv 暂时停用（验证安装问题），现在是系统/VLC 双核；"
        + "播失败会在系统核和 VLC 核之间自动换核接着播。"
}

// MARK: 格式覆盖说明

struct FormatCoverage: Equatable, Identifiable {
    var format: String
    var system: Bool
    var vlc: Bool
    var strong: Bool = false
    var note: String
    var id: String { format }
}

enum FormatCoverageTable {
    static let rows: [FormatCoverage] = [
        .init(format: "HLS (.m3u8)", system: true, vlc: true,
              note: "直播/点播首选系统核，延迟低"),
        .init(format: "MP4 / MOV / M4V", system: true, vlc: true,
              note: "系统核主场，画中画/AirPlay"),
        .init(format: "MKV", system: false, vlc: true,
              note: "自动走 VLC 核，内嵌字幕音轨可切"),
        .init(format: "AVI / FLV / WMV / RMVB", system: false, vlc: true,
              note: "老格式自动走 VLC 核"),
        .init(format: "WebM / OGV / ASF / ISO", system: false, vlc: true,
              note: "自动走 VLC 核"),
        .init(format: "TS / M2TS 直播流", system: false, vlc: true,
              note: "裸 TS 流系统核播不了，走 VLC 核"),
        .init(format: "RTSP / RTMP / UDP", system: false, vlc: true,
              note: "直播协议走 VLC 核"),
        .init(format: "无扩展名直链", system: true, vlc: true,
              note: "先系统核，失败自动换 VLC 核"),
    ]

    static var summaryText: String {
        rows.map { row in
            let who = row.system && row.vlc && row.strong ? "三核"
                : row.system && row.vlc ? "系统/VLC"
                : row.vlc && row.strong ? "VLC/强核"
                : row.vlc ? "VLC 核" : "系统核"
            return "\(row.format)：\(who)（\(row.note)）"
        }.joined(separator: "\n")
    }
}

// MARK: 失败自动换核 / 断线重连

enum PlaybackFailureKind: Equatable {
    case network        // 断线/超时/加载失败：先重连
    case unsupported    // 格式/编码不支持：直接换核
    case unknown
}

enum KernelRecoveryAction: Equatable {
    case reconnect(delaySeconds: Double, message: String)
    case switchKernel(to: PlaybackKernelChoice, message: String)
    case giveUp(message: String)
}

enum ReconnectPolicy {
    /// 退避：1 → 2 → 4 → 8 → 15 秒封顶；直播多试几次。
    static func delay(attempt: Int) -> Double {
        min(15, pow(2.0, Double(max(0, attempt))))
    }

    static func maxAttempts(isLive: Bool) -> Int { isLive ? 5 : 3 }
}

enum KernelFallbackPlanner {
    /// 失败后的下一步（纯逻辑，可单测）：
    /// - 格式不支持：能换核就立刻换（另一核也播不了则放弃并说明）
    /// - 网络/未知：先同核退避重连；重连用尽且自动模式可换核时换核；
    ///   手动指定内核时不擅自换，放弃并提示手动换。
    /// attempt 从 0 起（第几次失败处理）。
    /// 换核链：系统核 → VLC 核 → 强核 mpv，逐级兜底；
    /// 已试过的核不再回头，避免三核之间无限循环。
    static func nextKernel(current: PlaybackKernelChoice,
                           tried: Set<PlaybackKernelChoice>)
        -> PlaybackKernelChoice? {
        let ordered: [PlaybackKernelChoice]
        // 强核停用期间换核链只在系统/VLC 双核之间走。
        switch current {
        case .system: ordered = [.vlc]
        case .vlc: ordered = [.system]
        case .strong: ordered = [.vlc, .system]
        }
        return ordered.first { !tried.contains($0) }
    }

    static func nextAction(current: PlaybackKernelChoice,
                           preference: String,
                           failure: PlaybackFailureKind,
                           attempt: Int,
                           isLive: Bool,
                           otherKernelCanPlay: Bool,
                           tried: Set<PlaybackKernelChoice> = [])
        -> KernelRecoveryAction {
        let other = nextKernel(current: current,
                               tried: tried.union([current]))
            ?? current
        let canSwitch = otherKernelCanPlay && other != current
        let manual = preference == "av" || preference == "vlc"
            || preference == "strong"
        if failure == .unsupported {
            if canSwitch && !manual {
                return .switchKernel(
                    to: other,
                    message: "\(current.rawValue)播不了这个格式，已自动换\(other.rawValue)接着播。")
            }
            if canSwitch && manual {
                return .giveUp(
                    message: "你手动选的\(current.rawValue)播不了这个格式，点左上角换\(other.rawValue)试试。")
            }
            return .giveUp(
                message: "这个格式现有内核都播不了，换一条线路或换个源试试。")
        }
        if attempt < ReconnectPolicy.maxAttempts(isLive: isLive) {
            let delay = ReconnectPolicy.delay(attempt: attempt)
            return .reconnect(
                delaySeconds: delay,
                message: isLive
                    ? "直播断线了，正在自动重连…"
                    : "网络断了一下，正在自动重连并接着刚才的进度…")
        }
        if canSwitch && !manual {
            return .switchKernel(
                to: other,
                message: "重连几次没通，已自动换\(other.rawValue)试试。")
        }
        return .giveUp(
            message: isLive
                ? "这条直播线连不上，换个频道或稍后再试。"
                : "这条线连不上，回选集换一条线路试试。")
    }

    /// 另一核能不能播这个地址（换核前先问，避免换过去也播不了）。
    static func otherKernelCanPlay(urlString: String,
                                   current: PlaybackKernelChoice) -> Bool {
        // 换核链下一站是 VLC/强核时覆盖面广，基本都值得一试；
        // 只有绕回系统核时才挑主场格式（其余它也播不了）。
        let next = nextKernel(current: current, tried: [current])
        if next == .system {
            let ext = SmartKernel.pathExtension(of: urlString)
            return SmartKernel.systemExtensions.contains(ext)
                || ext.isEmpty
        }
        return true
    }
}

// MARK: 卡顿分级自救（降码率 → 换线/换核 → 恢复）

enum StallEscalation {
    /// 码率上限阶梯（bps）：卡一次降一档，0 = 不限。
    static let bitrateCaps: [Double] = [4_000_000, 2_500_000, 1_200_000]

    struct Plan: Equatable {
        var level: Int          // 0 无 / 1 降码率 / 2 建议换线换核
        var bitrateCap: Double  // 0 不限
        var message: String?
    }

    /// 60 秒窗口内卡顿次数 → 计划。2 次降一档，4 次降到底，
    /// 6 次建议换线/换核（界面给一键换核按钮，不擅自打断）。
    static func plan(stallTimes: [Date], isLive: Bool,
                     now: Date = Date()) -> Plan {
        let recent = stallTimes.filter {
            now.timeIntervalSince($0) <= 60
        }.count
        switch recent {
        case ..<2:
            return Plan(level: 0, bitrateCap: 0, message: nil)
        case 2...3:
            return Plan(level: 1, bitrateCap: bitrateCaps[1],
                        message: "有点卡，我先把清晰度降一档保流畅，顺了再升回去。")
        case 4...5:
            return Plan(level: 1, bitrateCap: bitrateCaps[2],
                        message: "还是卡，再降一档清晰度保流畅。")
        default:
            return Plan(level: 2, bitrateCap: bitrateCaps[2],
                        message: isLive
                            ? "这条直播线不太稳，换个频道线路会更顺。"
                            : "这条线反复卡顿，可以一键换个播放核，或回选集换线路。")
        }
    }

    /// 90 秒没再卡 → 恢复不限码率。
    static func shouldRestoreBitrate(lastStall: Date?, now: Date = Date())
        -> Bool {
        guard let lastStall else { return false }
        return now.timeIntervalSince(lastStall) >= 90
    }
}

// MARK: 缓冲策略（随卡顿加深）

extension PlaybackBufferPolicy {
    /// 卡顿后加大预缓冲抗抖动；直播保持小缓存保延迟。
    static func policy(isLive: Bool, stallLevel: Int) -> PlaybackBufferPolicy {
        if isLive {
            return .init(forwardBufferSeconds: stallLevel > 0 ? 10 : 6,
                         vlcCacheMillis: stallLevel > 0 ? 3000 : 1500,
                         waitsToMinimizeStalling: true)
        }
        return .init(forwardBufferSeconds: stallLevel > 0 ? 45 : 30,
                     vlcCacheMillis: stallLevel > 0 ? 6000 : 3000,
                     waitsToMinimizeStalling: true)
    }
}

// MARK: 下一集预加载资产复用

/// 预热好的下一集资产放这里，下一集播放页直接取用，
/// 不再从零加载。只缓存一份，用完即弃。
final class NextEpisodeAssetCache {
    static let shared = NextEpisodeAssetCache()
    private var cachedURL: String?
    private var cachedAsset: AVURLAsset?
    private let lock = NSLock()

    func store(urlString: String, asset: AVURLAsset) {
        lock.lock(); defer { lock.unlock() }
        cachedURL = urlString
        cachedAsset = asset
    }

    func take(urlString: String) -> AVURLAsset? {
        lock.lock(); defer { lock.unlock() }
        guard cachedURL == urlString else { return nil }
        let asset = cachedAsset
        cachedURL = nil
        cachedAsset = nil
        return asset
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        cachedURL = nil
        cachedAsset = nil
    }
}

// MARK: 字幕 / 音轨统一模型

enum PlaybackTrackKind: Equatable {
    case audio
    case subtitle
}

struct PlaybackTrackInfo: Equatable, Identifiable {
    var kind: PlaybackTrackKind
    var index: Int32        // 内核侧轨道索引（VLC）或序号（系统核）
    var name: String
    var isSelected: Bool
    var id: String { "\(kind)-\(index)-\(name)" }
}

/// 外挂字幕按偏移取当前句（正偏移 = 字幕延后显示）。
enum SubtitleCueLookup {
    static func currentText(cues: [SubtitleCue], position: Double,
                            offsetSeconds: Double) -> String {
        // 复用二分查找：长字幕每秒多次查询不再线性扫全表。
        CueLookup.text(in: cues, at: position - offsetSeconds,
                       start: \.start, end: \.end, text: \.text)
    }
}
