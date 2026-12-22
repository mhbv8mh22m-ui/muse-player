import Foundation
import ImageIO
import SwiftUI

// MARK: - 性能层（启动 / 滚动 / 海报 / 搜索 / 内存）
// 原则：连接复用、海报只解码到显示尺寸、并发有上限、
// 重复请求合并、慢源不拖住快源。纯逻辑可单测。

/// 全应用共享的 HTTP 会话：连接池复用 + 磁盘/内存 URLCache。
/// 之前 APIClient 每次请求新建 URLSession，TLS/连接全重来、
/// 缓存也攒不下来，是搜索与海报慢的主因之一。
enum SharedHTTP {
    static let cache = URLCache(
        memoryCapacity: 32 * 1024 * 1024,
        diskCapacity: 256 * 1024 * 1024,
        diskPath: "muse-http-cache")

    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = cache
        config.requestCachePolicy = .useProtocolCachePolicy
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpMaximumConnectionsPerHost = 6
        config.waitsForConnectivity = false
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
        ]
        return URLSession(configuration: config)
    }()
}

// MARK: 海报加载：降采样 + 内存缓存 + 请求合并 + 并发上限

final class CGImageBox: NSObject {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
    var cost: Int { image.width * image.height * 4 }
}

enum PosterImageLoader {
    /// 内存缓存上限 ~64MB（按解码后像素计），系统内存紧张时
    /// NSCache 自动回收；滚动回看命中缓存零网络零解码。
    private static let memoryCache: NSCache<NSString, CGImageBox> = {
        let cache = NSCache<NSString, CGImageBox>()
        cache.totalCostLimit = 64 * 1024 * 1024
        cache.countLimit = 400
        return cache
    }()

    private actor Inflight {
        static let shared = Inflight()
        private var tasks: [String: Task<CGImageBox?, Never>] = [:]
        func task(for key: String,
                  make: @Sendable () -> Task<CGImageBox?, Never>)
            -> Task<CGImageBox?, Never> {
            if let existing = tasks[key] { return existing }
            let created = make()
            tasks[key] = created
            return created
        }
        func finish(_ key: String) { tasks.removeValue(forKey: key) }
    }

    /// 同时下载的海报上限，避免海报墙几十张一起抢带宽/解码。
    private actor Gate {
        static let shared = Gate(limit: 6)
        private var available: Int
        private var waiters: [CheckedContinuation<Void, Never>] = []
        init(limit: Int) { available = limit }
        func acquire() async {
            if available > 0 { available -= 1; return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func release() {
            if waiters.isEmpty { available += 1 }
            else { waiters.removeFirst().resume() }
        }
    }

    static func cached(url: URL, maxPixel: Int) -> CGImage? {
        memoryCache.object(forKey: key(url, maxPixel) as NSString)?.image
    }

    /// 失败负缓存：坏海报链接（404/防盗链）滚动时不再反复重试，
    /// 5 分钟后才再试，避免海报墙被死链拖住、流量白耗。
    private static let failureLock = NSLock()
    private static var failures: [String: Date] = [:]
    static let failureTTL: TimeInterval = 300

    static func isRecentlyFailed(_ cacheKey: String,
                                 now: Date = Date()) -> Bool {
        failureLock.lock(); defer { failureLock.unlock() }
        guard let at = failures[cacheKey] else { return false }
        if now.timeIntervalSince(at) > failureTTL {
            failures.removeValue(forKey: cacheKey)
            return false
        }
        return true
    }

    private static func markFailed(_ cacheKey: String) {
        failureLock.lock(); defer { failureLock.unlock() }
        if failures.count > 600 { failures.removeAll() }
        failures[cacheKey] = Date()
    }

    static func load(url: URL, maxPixel: Int) async -> CGImage? {
        let cacheKey = key(url, maxPixel)
        if let hit = memoryCache.object(forKey: cacheKey as NSString) {
            return hit.image
        }
        if isRecentlyFailed(cacheKey) { return nil }
        // 同一张海报多处同时出现（首页/收藏/搜索）只下一次。
        let task = await Inflight.shared.task(for: cacheKey) {
            Task.detached(priority: .userInitiated) {
                await Gate.shared.acquire()
                let box = await fetchAndDecode(url: url, maxPixel: maxPixel)
                await Gate.shared.release()
                if let box {
                    memoryCache.setObject(box, forKey: cacheKey as NSString,
                                          cost: box.cost)
                } else {
                    markFailed(cacheKey)
                }
                await Inflight.shared.finish(cacheKey)
                return box
            }
        }
        return await task.value?.image
    }

    /// 预取下一屏海报（只暖缓存，不阻塞界面）。
    static func prefetch(urls: [URL], maxPixel: Int = 420) {
        for url in urls.prefix(18)
        where cached(url: url, maxPixel: maxPixel) == nil {
            Task.detached(priority: .utility) {
                _ = await load(url: url, maxPixel: maxPixel)
            }
        }
    }

    static func clearMemoryCache() {
        memoryCache.removeAllObjects()
        failureLock.lock(); failures.removeAll(); failureLock.unlock()
    }

    private static func key(_ url: URL, _ maxPixel: Int) -> String {
        "\(maxPixel)|\(url.absoluteString)"
    }

    /// 豆瓣图床防盗链：不带 Referer 直接 418（真机实测发现页
    /// 海报全不出来，2026-12-22），带 movie.douban.com 才给图。
    static func referer(for url: URL) -> String? {
        let host = url.host?.lowercased() ?? ""
        if host == "doubanio.com" || host.hasSuffix(".doubanio.com") {
            return "https://movie.douban.com/"
        }
        return nil
    }

    private static func fetchAndDecode(url: URL,
                                       maxPixel: Int) async -> CGImageBox? {
        if let box = await fetchOnce(url: url, maxPixel: maxPixel,
                                     ignoreCache: false) {
            return box
        }
        // 旧版无 Referer 时 418 可能已进 URLCache，缓存键只有 URL、
        // 不看请求头，不绕缓存会一直拿旧的失败响应。绕缓存重试一次。
        guard referer(for: url) != nil else { return nil }
        return await fetchOnce(url: url, maxPixel: maxPixel,
                               ignoreCache: true)
    }

    private static func fetchOnce(url: URL, maxPixel: Int,
                                  ignoreCache: Bool) async -> CGImageBox? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        // 海报基本不变：优先用缓存，省流量也秒开。
        request.cachePolicy = ignoreCache
            ? .reloadIgnoringLocalCacheData
            : .returnCacheDataElseLoad
        if let referer = referer(for: url) {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        guard let (data, response) = try? await SharedHTTP.session
            .data(for: request),
            (response as? HTTPURLResponse).map({
                (200..<300).contains($0.statusCode)
            }) ?? true,
            let image = downsample(data: data, maxPixel: maxPixel)
        else { return nil }
        return CGImageBox(image)
    }

    /// 只解码到显示尺寸：一张 2000px 海报在 130pt 卡片里
    /// 全尺寸解码约占 16MB，降到 420px 约 0.7MB，滚动也不卡。
    static func downsample(data: Data, maxPixel: Int) -> CGImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData,
                                                       options)
        else { return nil }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixel),
        ]
        return CGImageSourceCreateThumbnailAtIndex(
            source, 0, thumbOptions as CFDictionary)
    }
}

/// AsyncImage 的缓存版替身：签名一致，命中内存缓存时首帧
/// 就有图（无占位闪烁），滚动复用零重复下载/解码。
struct CachedPosterImage<Content: View, Placeholder: View>: View {
    let url: URL?
    var maxPixel: Int = 420
    @ViewBuilder var content: (Image) -> Content
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var loaded: CGImage?
    @State private var loadedKey = ""

    var body: some View {
        Group {
            if let image = (loadedKey == (url?.absoluteString ?? "")
                            ? loaded : nil) ?? url.flatMap({
                PosterImageLoader.cached(url: $0, maxPixel: maxPixel)
            }) {
                content(Image(decorative: image, scale: 1))
            } else {
                placeholder()
            }
        }
        .task(id: url?.absoluteString ?? "") {
            guard let url else { loaded = nil; loadedKey = ""; return }
            // 单元格复用换了海报：先清掉上一张，绝不串图闪现。
            if loadedKey != url.absoluteString { loaded = nil }
            loadedKey = url.absoluteString
            if let hit = PosterImageLoader.cached(url: url,
                                                  maxPixel: maxPixel) {
                loaded = hit
                return
            }
            loaded = await PosterImageLoader.load(url: url,
                                                  maxPixel: maxPixel)
        }
    }
}

// MARK: 搜索：限流并发 + 增量去重 + 截止时间 + 精确命中早退

enum SearchEngine {
    /// 同时查的源上限：源再多也不一起压上去，快的先回来。
    static let maxConcurrent = 6
    static let resultCap = 300

    /// 流式搜索：每批结果一回来就回调（界面先出图），
    /// 增量去重 O(n)；到截止时间或精确命中足够多就停，
    /// 不等最慢的源。fetcher 可注入便于单测。
    @MainActor
    static func search(
        sites: [Site], keyword: String,
        deadlineSeconds: Double = 12,
        earlyExactCount: Int = 0,
        fetcher: @escaping @Sendable (Site, String) async -> [VodItem] = {
            (try? await APIClient.search(site: $0, keyword: $1)) ?? []
        },
        onBatch: @MainActor ([VodItem]) -> Void = { _ in }
    ) async -> [VodItem] {
        let searchable = sites.filter { $0.searchable != 0 }
        guard !searchable.isEmpty else { return [] }
        let deadline = Date().addingTimeInterval(deadlineSeconds)
        var results: [VodItem] = []
        var seen = Set<String>()
        var exact = 0
        var nextIndex = 0

        await withTaskGroup(of: [VodItem].self) { group in
            func enqueue() {
                guard nextIndex < searchable.count else { return }
                let site = searchable[nextIndex]
                nextIndex += 1
                group.addTask { await fetcher(site, keyword) }
            }
            for _ in 0..<min(maxConcurrent, searchable.count) { enqueue() }
            for await batch in group {
                if Task.isCancelled { group.cancelAll(); break }
                let fresh = batch.filter { seen.insert($0.id).inserted }
                if !fresh.isEmpty {
                    results += fresh
                    exact += fresh.filter { $0.title == keyword }.count
                    onBatch(Array(results.prefix(resultCap)))
                }
                let enoughExact = earlyExactCount > 0
                    && exact >= earlyExactCount
                if enoughExact || results.count >= resultCap
                    || Date() >= deadline {
                    group.cancelAll()
                    break
                }
                enqueue()
            }
        }
        return Array(results.prefix(resultCap))
    }

    /// 精确片名优先、同名最多留两个源（助手回复不刷屏）。
    static func ranked(_ items: [VodItem], keyword: String) -> [VodItem] {
        let sorted = items.sorted { rank($0, keyword) < rank($1, keyword) }
        var perTitle: [String: Int] = [:]
        return sorted.filter { item in
            perTitle[item.title, default: 0] += 1
            return perTitle[item.title, default: 0] <= 2
        }
    }

    private static func rank(_ item: VodItem, _ keyword: String) -> Int {
        if item.title == keyword { return 0 }
        if item.title.contains(keyword) { return 1 }
        return 2
    }
}

// MARK: 字幕二分查找（原线性扫描每 5 秒一遍全表）

enum CueLookup {
    static func text<C>(in cues: [C], at seconds: Double,
                        start: (C) -> Double,
                        end: (C) -> Double,
                        text: (C) -> String) -> String {
        var low = 0, high = cues.count - 1, candidate: C?
        while low <= high {
            let mid = (low + high) / 2
            if start(cues[mid]) <= seconds {
                candidate = cues[mid]
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        guard let candidate, seconds <= end(candidate) else { return "" }
        return text(candidate)
    }
}
