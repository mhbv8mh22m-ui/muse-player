import Foundation
import Network
import SwiftUI
#if os(iOS) || os(macOS)
import WebKit
#endif

// MARK: - Network reachability (Wi-Fi check for caching / downloads)

/// Watches the current network path so downloads and caching can be
/// restricted to Wi-Fi (or wired ethernet on Mac / Apple TV).
@MainActor
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    /// True when the current path goes over Wi-Fi or wired ethernet.
    @Published private(set) var isOnWiFiOrWired = false
    /// True when the current path is metered (e.g. cellular / hotspot).
    @Published private(set) var isExpensive = false
    @Published private(set) var isConnected = false

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "muse.network-monitor")

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let wifiOrWired = path.usesInterfaceType(.wifi)
                || path.usesInterfaceType(.wiredEthernet)
            let expensive = path.isExpensive
            let connected = path.status == .satisfied
            Task { @MainActor in
                self?.isOnWiFiOrWired = wifiOrWired
                self?.isExpensive = expensive
                self?.isConnected = connected
            }
        }
        monitor.start(queue: queue)
        // Seed synchronously so the first download attempt isn't judged
        // against the default `false` before the first path update lands.
        let path = monitor.currentPath
        isOnWiFiOrWired = path.usesInterfaceType(.wifi)
            || path.usesInterfaceType(.wiredEthernet)
        isExpensive = path.isExpensive
        isConnected = path.status == .satisfied
    }

    var statusText: String {
        if !isConnected { return "无网络" }
        if isOnWiFiOrWired { return "Wi-Fi / 有线网络" }
        return isExpensive ? "蜂窝 / 计费网络" : "其他网络"
    }
}

/// User preference: only cache / download on Wi-Fi. Defaults to on.
enum CachePreferences {
    static let wifiOnlyKey = "wifiOnlyCache"

    static var wifiOnly: Bool {
        get {
            if UserDefaults.standard.object(forKey: wifiOnlyKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: wifiOnlyKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: wifiOnlyKey) }
    }

    /// Whether a cache/download operation may start right now.
    @MainActor
    static var canCacheNow: Bool {
        !wifiOnly || NetworkMonitor.shared.isOnWiFiOrWired
    }
}

// MARK: - Cache size & clearing

/// Measures and clears on-disk caches: image / HTTP responses (URLCache),
/// the app Caches directory, temporary files and web-view data.
/// Downloads (Documents), favorites, history and settings are untouched.
enum CacheManager {

    /// Total cache size in bytes (Caches + temporary directory).
    /// URLCache's disk store lives inside Caches, so it is included.
    static func cacheSize() async -> Int64 {
        await Task.detached(priority: .utility) {
            var total: Int64 = 0
            for dir in cacheDirectories() {
                total += directorySize(dir)
            }
            return total
        }.value
    }

    static func formattedSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// One-tap clear: HTTP/image cache, Caches + tmp contents, web-view
    /// data and in-memory plugin script/session caches.
    static func clearCache() async {
        SharedHTTP.cache.removeAllCachedResponses()
        PosterImageLoader.clearMemoryCache()
        PluginEngine.clearCaches()
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            for dir in cacheDirectories() {
                guard let items = try? fm.contentsOfDirectory(
                    at: dir, includingPropertiesForKeys: nil) else { continue }
                for item in items {
                    try? fm.removeItem(at: item)
                }
            }
        }.value
        #if os(iOS) || os(macOS)
        await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                modifiedSince: .distantPast
            ) {
                continuation.resume()
            }
        }
        #endif
    }

    private static func cacheDirectories() -> [URL] {
        var dirs: [URL] = []
        if let caches = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask).first {
            dirs.append(caches)
        }
        dirs.append(FileManager.default.temporaryDirectory)
        return dirs
    }

    private static func directorySize(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(
                forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            total += Int64(values?.totalFileAllocatedSize
                           ?? values?.fileSize ?? 0)
        }
        return total
    }
}
