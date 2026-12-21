import Foundation

/// iCloud 同步（NSUbiquitousKeyValueStore）。
///
/// 真同步的内容：收藏、播放历史、收藏频道（Store 数据）+
/// 非敏感偏好（外观、倍速、陪看、音画选项等）+ 助手记忆
/// （aiMemory）+ 搜索历史。经用户自己的 iCloud 在设备间同步。
///
/// 不同步（诚实说明）：订阅源、直播列表、网盘/媒体库账号与
/// 凭据、API 密钥、PIN、下载与缓存——敏感或体积大，只存本机。
///
/// 前提：真机使用需开发者账号为 App ID 开启 iCloud 能力
/// （Key-value storage）且工程带 ubiquity-kvstore entitlement
/// （project.yml 已配）；未开启时系统不会真正同步，界面会如实
/// 显示「未检测到 iCloud」。KV 同步由系统调度，synchronize()
/// 只是请求尽快同步，不能保证立刻到达其他设备。
@MainActor
final class CloudSyncManager: ObservableObject {
    static let shared = CloudSyncManager()

    static let enabledKey = "iCloudSyncEnabled"
    static let lastRequestKey = "iCloudLastSyncRequestAt"
    static let lastReceivedKey = "iCloudLastReceivedAt"
    /// Store 数据键（JSON Data）。
    static let storeKeys = ["favorites", "history", "favoriteChannels"]
    /// 非敏感偏好键（UserDefaults 原生类型）。
    static let preferenceKeys = [
        "appearanceV2", "accentColor", "glassIntensity", "uiStyle",
        "visibleTabs", "playbackRate", "playbackKernel",
        "skipIntroSeconds", "skipOutroSeconds",
        "companionMode", "companionWhisper", "aiVoiceReply",
        "aiMemory", "assistantName", "searchHistory", "wifiOnlyCache",
        "hdrToneMapping", "hdrEnhancement", "preferredAudioLanguage",
        "sdrToHDRBeta", "hdrToSDRBeta", "frameInterpolation",
    ]
    /// KV 总量上限 1MB；单值过大时跳过并如实提示，不硬塞。
    static let maxValueBytes = 900_000

    /// Store 外部变更通知（userInfo["keys"] = [String]）。
    static let storeChangedNotification =
        Notification.Name("CloudSyncStoreChanged")

    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            if enabled { enableSync() }
        }
    }
    @Published var lastSyncRequestAt: Date?
    @Published var lastReceivedAt: Date?
    @Published var oversizedKeys: [String] = []

    private let kv = NSUbiquitousKeyValueStore.default
    private var applyingRemote = false

    private init() {
        enabled = UserDefaults.standard.object(forKey: Self.enabledKey)
            as? Bool ?? true
        lastSyncRequestAt = UserDefaults.standard
            .object(forKey: Self.lastRequestKey) as? Date
        lastReceivedAt = UserDefaults.standard
            .object(forKey: Self.lastReceivedKey) as? Date

        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: kv, queue: .main) { [weak self] note in
            Task { @MainActor in self?.handleExternalChange(note) }
        }
        // 偏好（含助手记忆）一改就推：AppStorage 写 UserDefaults
        // 会触发这个通知；与云端相同的值不重复推，避免回环。
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.pushChangedPreferences() }
        }
        if enabled {
            kv.synchronize()
            pullPreferences()
        }
    }

    /// 设备是否登录 iCloud 且 App 具备 iCloud 能力。
    /// 未开 entitlement / 未登录时 token 为 nil。
    var isAvailable: Bool {
        FileManager.default.ubiquityIdentityToken != nil
    }

    var statusText: String {
        if !enabled { return "已关闭，只存本机" }
        if !isAvailable {
            return "未检测到 iCloud（未登录，或开发者账号未开启 iCloud 能力）"
        }
        if !oversizedKeys.isEmpty {
            return "同步中；\(oversizedKeys.joined(separator: "、")) 数据过大已跳过"
        }
        return "同步中（由系统调度）"
    }

    // MARK: 推送

    /// Store 数据保存时调用（收藏/历史/收藏频道）。
    func pushStoreData(key: String, data: Data) {
        guard enabled, Self.storeKeys.contains(key) else { return }
        guard data.count <= Self.maxValueBytes else {
            if !oversizedKeys.contains(key) { oversizedKeys.append(key) }
            return
        }
        oversizedKeys.removeAll { $0 == key }
        kv.set(data, forKey: key)
        kv.synchronize()
    }

    private func pushChangedPreferences() {
        guard enabled, !applyingRemote else { return }
        var changed = false
        for key in Self.preferenceKeys {
            guard let local = UserDefaults.standard.object(forKey: key)
            else { continue }
            if let remote = kv.object(forKey: key),
               (local as? NSObject)?.isEqual(remote) == true {
                continue
            }
            kv.set(local, forKey: key)
            changed = true
        }
        if changed { kv.synchronize() }
    }

    /// 立即同步：把本机数据全部推给 iCloud 并请求系统尽快同步。
    /// 返回 synchronize() 结果；到达其他设备的时间由系统决定。
    @discardableResult
    func synchronizeNow() -> Bool {
        guard enabled else { return false }
        for key in Self.storeKeys {
            if let data = UserDefaults.standard.data(forKey: key) {
                pushStoreData(key: key, data: data)
            }
        }
        pushChangedPreferences()
        let accepted = kv.synchronize()
        lastSyncRequestAt = Date()
        UserDefaults.standard.set(lastSyncRequestAt,
                                  forKey: Self.lastRequestKey)
        return accepted
    }

    // MARK: 拉取

    private func enableSync() {
        kv.synchronize()
        pullPreferences()
        // Store 数据：云端有就用云端的（另一台设备已同步过），
        // 没有才把本机的推上去，避免新设备空数据覆盖云端。
        var pulled: [String] = []
        for key in Self.storeKeys {
            if kv.data(forKey: key) != nil {
                pulled.append(key)
            } else if let data = UserDefaults.standard.data(forKey: key) {
                pushStoreData(key: key, data: data)
            }
        }
        if !pulled.isEmpty {
            NotificationCenter.default.post(
                name: Self.storeChangedNotification, object: nil,
                userInfo: ["keys": pulled])
        }
        pushChangedPreferences()
    }

    private func pullPreferences() {
        guard enabled else { return }
        applyingRemote = true
        defer { applyingRemote = false }
        for key in Self.preferenceKeys {
            if let remote = kv.object(forKey: key) {
                UserDefaults.standard.set(remote, forKey: key)
            }
        }
    }

    private func handleExternalChange(_ note: Notification) {
        guard enabled else { return }
        lastReceivedAt = Date()
        UserDefaults.standard.set(lastReceivedAt,
                                  forKey: Self.lastReceivedKey)
        pullPreferences()
        let changed = (note.userInfo?[
            NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]) ?? []
        let storeChanged = changed.filter { Self.storeKeys.contains($0) }
        if !storeChanged.isEmpty {
            NotificationCenter.default.post(
                name: Self.storeChangedNotification, object: nil,
                userInfo: ["keys": storeChanged])
        }
    }

    /// 云端某 Store 键的数据（Store 启动/外部变更时读）。
    func cloudData(forKey key: String) -> Data? {
        guard enabled else { return nil }
        return kv.data(forKey: key)
    }
}
