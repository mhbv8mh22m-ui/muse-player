import Foundation

@MainActor
final class Store: ObservableObject {
    @Published var subscriptions: [SubscriptionRecord] = [] {
        didSet { save(subscriptions, key: "subscriptions"); rebuildSiteCache() }
    }
    @Published var playlists: [PlaylistRecord] = [] {
        didSet { save(playlists, key: "playlists"); rebuildChannelCache() }
    }
    @Published var favorites: [VodItem] = [] { didSet { save(favorites, key: "favorites") } }
    @Published var favoriteChannels: [LiveChannel] = [] { didSet { save(favoriteChannels, key: "favoriteChannels") } }
    /// 历史落盘节流：播放中每 5 秒记进度，旧版每次都全量
    /// JSON 编码+写盘+iCloud 推送；现合并为最多 20 秒一次，
    /// 切后台/暂停时 flushPendingSaves() 立即落盘不丢进度。
    @Published var history: [HistoryEntry] = [] {
        didSet { scheduleHistorySave() }
    }
    @Published var drives: [DriveRecord] = [] { didSet { save(drives, key: "drives") } }
    @Published var mediaServers: [MediaServerRecord] = [] { didSet { save(mediaServers, key: "mediaServers") } }
    @Published var epgPrograms: [EPGProgram] = []

    private var loading = true
    private var cachedSites: [Site] = []
    private var cachedSupported: [Site] = []
    private var cachedChannels: [LiveChannel] = []
    private var historySaveTask: Task<Void, Never>?
    private var pendingProgress: HistoryEntry?
    private var lastProgressPublish = Date.distantPast

    init() {
        subscriptions = load([SubscriptionRecord].self, key: "subscriptions") ?? []
        playlists = load([PlaylistRecord].self, key: "playlists") ?? []
        favorites = load([VodItem].self, key: "favorites") ?? []
        favoriteChannels = load([LiveChannel].self, key: "favoriteChannels") ?? []
        history = load([HistoryEntry].self, key: "history") ?? []
        drives = load([DriveRecord].self, key: "drives") ?? []
        mediaServers = load([MediaServerRecord].self, key: "mediaServers") ?? []
        loading = false
        rebuildSiteCache()
        rebuildChannelCache()
        // iCloud 外部变更（另一台设备改了收藏/历史）时热更新。
        NotificationCenter.default.addObserver(
            forName: CloudSyncManager.storeChangedNotification,
            object: nil, queue: .main) { [weak self] note in
            let keys = (note.userInfo?["keys"] as? [String]) ?? []
            Task { @MainActor in self?.reloadFromCloud(keys: keys) }
        }
    }

    private func reloadFromCloud(keys: [String]) {
        loading = true
        defer { loading = false }
        for key in keys {
            guard let data = CloudSyncManager.shared.cloudData(forKey: key)
            else { continue }
            switch key {
            case "favorites":
                if let value = try? JSONDecoder().decode(
                    [VodItem].self, from: data) { favorites = value }
            case "history":
                if let value = try? JSONDecoder().decode(
                    [HistoryEntry].self, from: data) { history = value }
            case "favoriteChannels":
                if let value = try? JSONDecoder().decode(
                    [LiveChannel].self, from: data) {
                    favoriteChannels = value
                }
            default:
                break
            }
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // 视图每帧都读这三个：缓存好，订阅/列表变了才重算，
    // 不再每次 flatMap+去重全表（源多时滚动明显掉帧）。
    var allSites: [Site] { cachedSites }
    var supportedSites: [Site] { cachedSupported }
    var allChannels: [LiveChannel] { cachedChannels }

    private func rebuildSiteCache() {
        var seen = Set<String>()
        cachedSites = subscriptions.flatMap(\.sites)
            .filter { seen.insert($0.key).inserted }
        cachedSupported = cachedSites.filter(\.isSupported)
    }

    private func rebuildChannelCache() {
        cachedChannels = playlists.flatMap(\.channels)
    }

    func site(forKey key: String) -> Site? {
        allSites.first { $0.key == key }
    }

    // MARK: Import

    /// Import a single-warehouse （单仓） or multi-warehouse （多仓）
    /// subscription. A multi-warehouse config lists named links to
    /// single-warehouse configs; each reachable warehouse becomes its
    /// own subscription record, so the user can use or delete them
    /// individually. Warehouses that fail to load are skipped as long
    /// as at least one succeeds. Returns how many warehouses were
    /// imported (1 for a plain single-warehouse config).
    /// On failure the previous copies are kept untouched.
    @discardableResult
    func importSubscription(urlString: String) async throws -> Int {
        var visited = Set<String>()
        let records = try await fetchSubscriptionRecords(
            urlString: urlString, name: nil, depth: 0, visited: &visited
        )
        guard !records.isEmpty else { throw PlayerError.emptyResponse }
        for record in records {
            if let index = subscriptions.firstIndex(
                where: { $0.urlString == record.urlString }
            ) {
                subscriptions[index] = record
            } else {
                subscriptions.append(record)
            }
        }
        return records.count
    }

    private func fetchSubscriptionRecords(
        urlString: String, name: String?, depth: Int,
        visited: inout Set<String>
    ) async throws -> [SubscriptionRecord] {
        let trimmed = urlString.trimmingCharacters(in: .whitespaces)
        guard visited.insert(trimmed).inserted else { return [] }
        let config = try await APIClient.fetchConfig(trimmed)
        guard !config.isEmpty else { throw PlayerError.emptyResponse }
        let base = URL(string: trimmed)

        var records: [SubscriptionRecord] = []
        // A config may carry its own sites and also list warehouses.
        if !config.sites.isEmpty || !config.lives.isEmpty {
            let fallback = base?.host ?? "订阅"
            records.append(SubscriptionRecord(
                name: (name?.isEmpty == false) ? name! : fallback,
                urlString: trimmed,
                sites: config.sites.map { $0.resolved(against: base) },
                lives: config.lives,
                spider: config.spider
            ))
        }
        if config.isMultiWarehouse, depth < 2 {
            for entry in config.urls {
                let warehouseURL = entry.resolvedURLString(against: base)
                // One dead warehouse must not sink the whole import.
                if let nested = try? await fetchSubscriptionRecords(
                    urlString: warehouseURL,
                    name: entry.name.isEmpty ? nil : entry.name,
                    depth: depth + 1, visited: &visited
                ) {
                    records.append(contentsOf: nested)
                }
            }
        }
        return records
    }

    func importPlaylist(urlString: String, name: String) async throws {
        let trimmed = urlString.trimmingCharacters(in: .whitespaces)
        let text = try await APIClient.fetchText(trimmed)
        let channels = PlaylistParser.parse(text)
        if let epg = PlaylistParser.epgURL(in: text),
           let data = try? await APIClient.fetchData(epg) {
            epgPrograms = EPGParser.parse(data)
        }
        guard !channels.isEmpty else { throw PlayerError.emptyResponse }
        let record = PlaylistRecord(
            name: name.isEmpty ? (URL(string: trimmed)?.host ?? "直播列表") : name,
            urlString: trimmed, channels: channels
        )
        if let index = playlists.firstIndex(where: { $0.urlString == trimmed }) {
            playlists[index] = record
        } else {
            playlists.append(record)
        }
    }

    /// Built-in sample JS spider, for verifying the plugin pipeline
    /// without a subscription. Plays only Apple's sample HLS stream.
    func addSamplePlugin() {
        let site = Site(
            key: "muse_sample_js", name: "示例 JS 插件",
            type: 3, api: "muse://sample-spider", ext: "demo"
        )
        let record = SubscriptionRecord(
            name: "内置示例", urlString: "muse://sample",
            sites: [site], lives: [], spider: nil
        )
        if let index = subscriptions.firstIndex(where: { $0.urlString == record.urlString }) {
            subscriptions[index] = record
        } else {
            subscriptions.append(record)
        }
    }

    /// Pull every live playlist referenced by imported subscriptions.
    func importSubscriptionLives() async -> Int {
        var imported = 0
        for live in subscriptions.flatMap(\.lives) where live.url.hasPrefix("http") {
            do {
                try await importPlaylist(urlString: live.url, name: live.name)
                imported += 1
            } catch {
                continue
            }
        }
        return imported
    }

    // MARK: Favorites & history

    func isFavorite(_ item: VodItem) -> Bool {
        favorites.contains { $0.id == item.id }
    }

    func toggleFavorite(_ item: VodItem) {
        if let index = favorites.firstIndex(where: { $0.id == item.id }) {
            favorites.remove(at: index)
        } else {
            favorites.insert(item, at: 0)
        }
    }

    func isFavoriteChannel(_ channel: LiveChannel) -> Bool {
        favoriteChannels.contains { $0.id == channel.id }
    }

    func toggleFavoriteChannel(_ channel: LiveChannel) {
        if let index = favoriteChannels.firstIndex(where: { $0.id == channel.id }) {
            favoriteChannels.remove(at: index)
        } else {
            favoriteChannels.insert(channel, at: 0)
        }
    }

    func recordProgress(item: VodItem, episode: Episode, position: Double,
                        duration: Double = 0) {
        guard position > 5 else {
            // 从头重看这一集：清掉旧进度，下次不再跳回中间。
            if pendingProgress?.episodeURL == episode.urlString {
                pendingProgress = nil
            }
            if history.contains(where: { $0.episodeURL == episode.urlString }) {
                history.removeAll { $0.episodeURL == episode.urlString }
            }
            return
        }
        // 内核偶尔报 0 时长：沿用这条历史已知的总时长，
        // 进度百分比不闪没。
        let knownDuration = duration > 30 ? duration
            : history.first { $0.episodeURL == episode.urlString }?
                .durationSeconds
        let entry = HistoryEntry(
            item: item, episodeTitle: episode.title,
            episodeURL: episode.urlString,
            positionSeconds: position, updatedAt: Date(),
            durationSeconds: knownDuration
        )
        pendingProgress = entry
        // 同一集连续记进度时，30 秒才刷新一次已发布的历史，
        // 避免播放中每 5 秒触发全应用视图重排；换集立即刷新。
        let isNewEpisode = history.first?.episodeURL != episode.urlString
        guard isNewEpisode
            || Date().timeIntervalSince(lastProgressPublish) >= 30
        else { return }
        publishPendingProgress()
    }

    private func publishPendingProgress() {
        guard let entry = pendingProgress else { return }
        // 发布即清空待记进度：否则删历史/清空后 flush 会把旧条目复活，
        // 切后台也会重复插入同一条。
        pendingProgress = nil
        lastProgressPublish = Date()
        history.removeAll { $0.episodeURL == entry.episodeURL }
        history.insert(entry, at: 0)
        if history.count > 100 { history = Array(history.prefix(100)) }
        let shared = UserDefaults(suiteName: "group.com.liujie.muse")
        shared?.set(entry.item.title, forKey: "widgetTitle")
        shared?.set(entry.episodeTitle, forKey: "widgetEpisode")
    }

    private func scheduleHistorySave() {
        guard !loading else { return }
        historySaveTask?.cancel()
        historySaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self else { return }
            self.save(self.history, key: "history")
        }
    }

    /// 切后台/退出播放时调用：待记进度与待落盘历史立即写。
    func flushPendingSaves() {
        publishPendingProgress()
        historySaveTask?.cancel()
        historySaveTask = nil
        if !loading { save(history, key: "history") }
    }

    func savedPosition(forEpisodeURL url: String) -> Double {
        if let pending = pendingProgress, pending.episodeURL == url {
            return pending.positionSeconds
        }
        return history.first { $0.episodeURL == url }?.positionSeconds ?? 0
    }

    /// 历史里存的是解析后的直链，详情页选集是解析前的原始地址，
    /// 两者常常对不上（带签名的直链还会变），只按 URL 查会把
    /// 看过的集显示成没看过、续播也找不到进度。按
    /// 「片名 + 集名」兜底匹配，watched / 续播 / 续看同一集。
    func savedPosition(itemTitle: String, episode: Episode) -> Double {
        let byURL = savedPosition(forEpisodeURL: episode.urlString)
        if byURL > 5 { return byURL }
        if let pending = pendingProgress,
           pending.item.title == itemTitle,
           pending.episodeTitle == episode.title {
            return pending.positionSeconds
        }
        return history.first {
            $0.item.title == itemTitle
                && $0.episodeTitle == episode.title
        }?.positionSeconds ?? byURL
    }

    /// 上次看到的那一集（详情「继续播放」/ 首页一键定片用）：
    /// 在当前选集里按集名找回，避免每次都从第一集跳回去。
    /// 没看过或选集里找不到（换源集名变了）返回 nil。
    func resumeEpisode(for item: VodItem) -> Episode? {
        guard let entry = history.first(where: {
            $0.item.title == item.title && $0.positionSeconds > 5
        }) else { return nil }
        for group in item.episodeGroups {
            if let episode = group.episodes.first(where: {
                $0.title == entry.episodeTitle
                    || $0.urlString == entry.episodeURL
            }) {
                return episode
            }
        }
        return nil
    }

    func removeHistory(_ entry: HistoryEntry) {
        if pendingProgress?.episodeURL == entry.episodeURL {
            pendingProgress = nil
        }
        history.removeAll { $0.episodeURL == entry.episodeURL }
    }

    func clearHistory() {
        pendingProgress = nil
        history = []
    }

    // MARK: Persistence (UserDefaults + iCloud KV，见 CloudSync.swift)
    // 收藏/历史/收藏频道经 iCloud 同步（开关在设置 → 数据与缓存）；
    // 订阅、网盘、媒体库等敏感数据只存本机，不同步。

    private func save<T: Encodable>(_ value: T, key: String) {
        guard !loading else { return }
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
            CloudSyncManager.shared.pushStoreData(key: key, data: data)
        }
    }

    private func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        // 同步开启时优先云端副本（另一台设备同步过来的）。
        if CloudSyncManager.storeKeys.contains(key),
           let cloud = CloudSyncManager.shared.cloudData(forKey: key),
           let value = try? JSONDecoder().decode(type, from: cloud) {
            return value
        }
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
