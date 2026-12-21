import Foundation

@MainActor
final class Store: ObservableObject {
    @Published var subscriptions: [SubscriptionRecord] = [] { didSet { save(subscriptions, key: "subscriptions") } }
    @Published var playlists: [PlaylistRecord] = [] { didSet { save(playlists, key: "playlists") } }
    @Published var favorites: [VodItem] = [] { didSet { save(favorites, key: "favorites") } }
    @Published var favoriteChannels: [LiveChannel] = [] { didSet { save(favoriteChannels, key: "favoriteChannels") } }
    @Published var history: [HistoryEntry] = [] { didSet { save(history, key: "history") } }
    @Published var drives: [DriveRecord] = [] { didSet { save(drives, key: "drives") } }
    @Published var mediaServers: [MediaServerRecord] = [] { didSet { save(mediaServers, key: "mediaServers") } }
    @Published var epgPrograms: [EPGProgram] = []

    private var loading = true

    init() {
        subscriptions = load([SubscriptionRecord].self, key: "subscriptions") ?? []
        playlists = load([PlaylistRecord].self, key: "playlists") ?? []
        favorites = load([VodItem].self, key: "favorites") ?? []
        favoriteChannels = load([LiveChannel].self, key: "favoriteChannels") ?? []
        history = load([HistoryEntry].self, key: "history") ?? []
        drives = load([DriveRecord].self, key: "drives") ?? []
        mediaServers = load([MediaServerRecord].self, key: "mediaServers") ?? []
        loading = false
    }

    var allSites: [Site] {
        var seen = Set<String>()
        return subscriptions.flatMap(\.sites).filter { seen.insert($0.key).inserted }
    }

    var supportedSites: [Site] { allSites.filter(\.isSupported) }

    var allChannels: [LiveChannel] {
        playlists.flatMap(\.channels)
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

    func recordProgress(item: VodItem, episode: Episode, position: Double) {
        guard position > 5 else { return }
        let entry = HistoryEntry(
            item: item, episodeTitle: episode.title,
            episodeURL: episode.urlString,
            positionSeconds: position, updatedAt: Date()
        )
        history.removeAll { $0.episodeURL == episode.urlString }
        history.insert(entry, at: 0)
        if history.count > 100 { history = Array(history.prefix(100)) }
        let shared = UserDefaults(suiteName: "group.com.liujie.muse")
        shared?.set(item.title, forKey: "widgetTitle")
        shared?.set(episode.title, forKey: "widgetEpisode")
    }

    func savedPosition(forEpisodeURL url: String) -> Double {
        history.first { $0.episodeURL == url }?.positionSeconds ?? 0
    }

    func removeHistory(_ entry: HistoryEntry) {
        history.removeAll { $0.episodeURL == entry.episodeURL }
    }

    func clearHistory() {
        history = []
    }

    // MARK: Persistence (UserDefaults; swap for iCloud KV later)

    private func save<T: Encodable>(_ value: T, key: String) {
        guard !loading else { return }
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
            // iCloud key-value sync for favorites/history across devices.
            if key == "favorites" || key == "history" || key == "favoriteChannels" {
                NSUbiquitousKeyValueStore.default.set(data, forKey: key)
                NSUbiquitousKeyValueStore.default.synchronize()
            }
        }
    }

    private func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        // Prefer iCloud copy when present (synced from another device).
        if key == "favorites" || key == "history" || key == "favoriteChannels",
           let cloud = NSUbiquitousKeyValueStore.default.data(forKey: key),
           let value = try? JSONDecoder().decode(type, from: cloud) {
            return value
        }
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
