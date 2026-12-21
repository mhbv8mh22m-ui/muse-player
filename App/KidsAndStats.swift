import CryptoKit
import Foundation
import SwiftUI
import UserNotifications

// MARK: - 儿童模式 / 家长锁
//
// 真生效的锁：开启后（且本次打开 App 还没输对 PIN 时）
// - 底部栏隐藏点播源 / 直播搜索等入口（见 MuseApp 的 tab 过滤）；
// - 设置页整页被 PIN 挡住，源管理、删除订阅都在里面；
// - 本地文件不许删除（LocalMedia.swift 检查 isLocked）。
// PIN 只存 SHA-256 哈希，不存明文。忘了 PIN 只能删 App 重装，
// 设置时已在文案里提醒。

@MainActor
final class ParentalLock: ObservableObject {
    static let shared = ParentalLock()

    @Published var kidsMode: Bool {
        didSet { UserDefaults.standard.set(kidsMode, forKey: "kidsMode") }
    }
    /// 本次运行是否已输对 PIN（不持久化，冷启动重新上锁）。
    @Published var sessionUnlocked = false

    private init() {
        kidsMode = UserDefaults.standard.bool(forKey: "kidsMode")
    }

    var isLocked: Bool { kidsMode && !sessionUnlocked }
    var hasPIN: Bool {
        !(UserDefaults.standard.string(forKey: "kidsPinHash") ?? "").isEmpty
    }

    nonisolated static func hash(pin: String) -> String {
        let digest = SHA256.hash(data: Data("muse-one-pin:\(pin)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func setPIN(_ pin: String) {
        UserDefaults.standard.set(Self.hash(pin: pin), forKey: "kidsPinHash")
    }

    @discardableResult
    func unlock(pin: String) -> Bool {
        guard hasPIN,
              Self.hash(pin: pin)
                == UserDefaults.standard.string(forKey: "kidsPinHash")
        else { return false }
        sessionUnlocked = true
        return true
    }

    /// 退出儿童模式（需先解锁）。
    func turnOff() {
        kidsMode = false
        sessionUnlocked = false
        UserDefaults.standard.removeObject(forKey: "kidsPinHash")
    }
}

/// 4 位数字 PIN 输入（设置 / 解锁共用）。
struct PINEntryView: View {
    let title: String
    let subtitle: String
    let onSubmit: (String) -> Bool
    @State private var pin = ""
    @State private var wrong = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield")
                .font(.largeTitle).foregroundStyle(Theme.amber)
            Text(title).font(.title3.bold())
            Text(subtitle)
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 14) {
                ForEach(0..<4, id: \.self) { index in
                    Circle()
                        .fill(index < pin.count ? Theme.amber
                                                : Color.secondary.opacity(0.3))
                        .frame(width: 16, height: 16)
                }
            }
            if wrong {
                Text("PIN 不对，再试一次。")
                    .font(.footnote).foregroundStyle(.red)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(72)), count: 3),
                      spacing: 14) {
                ForEach(["1", "2", "3", "4", "5", "6", "7", "8", "9",
                         "", "0", "⌫"], id: \.self) { key in
                    if key.isEmpty {
                        Color.clear.frame(width: 72, height: 56)
                    } else {
                        Button {
                            tap(key)
                        } label: {
                            Text(key)
                                .font(.title2.weight(.semibold))
                                .frame(width: 72, height: 56)
                        }
                        .buttonStyle(.droplet)
                        .glassCard(cornerRadius: 16)
                    }
                }
            }
        }
        .padding(24)
    }

    private func tap(_ key: String) {
        wrong = false
        if key == "⌫" {
            if !pin.isEmpty { pin.removeLast() }
            return
        }
        guard pin.count < 4 else { return }
        pin += key
        if pin.count == 4 {
            let entered = pin
            pin = ""
            if !onSubmit(entered) {
                wrong = true
            }
        }
    }
}

struct KidsModeView: View {
    @ObservedObject private var lock = ParentalLock.shared
    @State private var settingPIN = false
    @State private var firstPIN: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("开启后：底部栏隐藏点播源、搜索、直播、网盘、媒体库入口；设置页需要 PIN 才能进；本地文件不能删除。孩子只能看收藏、本地文件和继续观看。")
                    .font(.subheadline).foregroundStyle(.secondary)
                if !lock.kidsMode {
                    Button {
                        settingPIN = true
                        firstPIN = nil
                    } label: {
                        Label("设置 PIN 并开启儿童模式", systemImage: "lock.fill")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    .buttonStyle(.droplet)
                    .glassCard()
                    Text("请记住 PIN：忘了只能删除 App 重装，收藏和历史也会一起没。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if lock.isLocked {
                    PINEntryView(title: "儿童模式已开启",
                                 subtitle: "输入 PIN 解锁本次使用") { pin in
                        lock.unlock(pin: pin)
                    }
                } else {
                    Label("儿童模式已开启（本次已解锁，重启 App 会重新上锁）",
                          systemImage: "checkmark.shield")
                        .foregroundStyle(Theme.amber)
                    Button(role: .destructive) {
                        lock.turnOff()
                    } label: {
                        Label("关闭儿童模式", systemImage: "lock.open")
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    .buttonStyle(.droplet)
                    .glassCard()
                }
            }
            .padding()
        }
        .cinemaBackground()
        .navigationTitle("儿童模式 / 家长锁")
        .sheet(isPresented: $settingPIN) {
            PINEntryView(
                title: firstPIN == nil ? "设置 4 位 PIN" : "再输一次确认",
                subtitle: "家长解锁和关闭儿童模式时要用"
            ) { pin in
                if let firstPIN {
                    guard firstPIN == pin else { return false }
                    lock.setPIN(pin)
                    lock.kidsMode = true
                    lock.sessionUnlocked = true
                    settingPIN = false
                    return true
                }
                firstPIN = pin
                return true
            }
            .cinemaBackground()
        }
    }
}

// MARK: - 观影统计（基于真实播放历史）

struct WatchStats: Equatable {
    var distinctTitles = 0
    var episodes = 0
    /// 估算观看秒数：历史里每集记的是「看到的位置」，不是真实
    /// 观看时长，所以这是下限估算，UI 里已标注。
    var estimatedSeconds: Double = 0
    var thisWeekTitles = 0
    var thisWeekSeconds: Double = 0
    var topTypes: [(name: String, count: Int)] = []
    var topSites: [(name: String, count: Int)] = []

    static func == (lhs: WatchStats, rhs: WatchStats) -> Bool {
        lhs.distinctTitles == rhs.distinctTitles
            && lhs.episodes == rhs.episodes
            && lhs.estimatedSeconds == rhs.estimatedSeconds
            && lhs.thisWeekTitles == rhs.thisWeekTitles
    }

    static func compute(history: [HistoryEntry],
                        now: Date = Date(),
                        calendar: Calendar = .current) -> WatchStats {
        var stats = WatchStats()
        stats.episodes = history.count
        stats.distinctTitles = Set(history.map(\.item.id)).count
        stats.estimatedSeconds = history.reduce(0) { $0 + $1.positionSeconds }
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: now)?.start
            ?? now.addingTimeInterval(-7 * 86_400)
        let week = history.filter { $0.updatedAt >= weekStart }
        stats.thisWeekTitles = Set(week.map(\.item.id)).count
        stats.thisWeekSeconds = week.reduce(0) { $0 + $1.positionSeconds }
        stats.topTypes = top(history.compactMap(\.item.typeName))
        stats.topSites = top(history.map(\.item.siteName))
        return stats
    }

    private static func top(_ values: [String]) -> [(name: String, count: Int)] {
        Dictionary(grouping: values.filter { !$0.isEmpty }, by: { $0 })
            .map { (name: $0.key, count: $0.value.count) }
            .sorted { $0.count > $1.count }
            .prefix(5)
            .map { $0 }
    }

    static func durationText(_ seconds: Double) -> String {
        let total = Int(seconds)
        if total < 60 { return "\(total) 秒" }
        if total < 3600 { return "\(total / 60) 分钟" }
        return String(format: "%.1f 小时", Double(total) / 3600)
    }
}

struct StatsView: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        let stats = WatchStats.compute(history: store.history)
        ScrollView {
            VStack(spacing: 16) {
                if store.history.isEmpty {
                    EmptyHint(title: "还没有观影记录",
                              message: "看过的影片会自动统计到这里。")
                } else {
                    HStack(spacing: 14) {
                        tile("看过", "\(stats.distinctTitles) 部",
                             icon: "film.stack")
                        tile("集数", "\(stats.episodes) 集",
                             icon: "play.rectangle.on.rectangle")
                    }
                    HStack(spacing: 14) {
                        tile("累计时长（估算）",
                             WatchStats.durationText(stats.estimatedSeconds),
                             icon: "clock")
                        tile("本周",
                             "\(stats.thisWeekTitles) 部 · "
                                + WatchStats.durationText(stats.thisWeekSeconds),
                             icon: "calendar")
                    }
                    if !stats.topTypes.isEmpty {
                        breakdown("常看类型", stats.topTypes)
                    }
                    if !stats.topSites.isEmpty {
                        breakdown("常看来源", stats.topSites)
                    }
                    Text("时长按每集「看到的位置」估算，是实际观看时长的下限；历史最多保留最近 100 集。")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                NavigationLink {
                    TraktView()
                } label: {
                    HStack {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .foregroundStyle(Theme.amber)
                        Text("同步到 Trakt").fontWeight(.semibold)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(16)
                }
                .buttonStyle(.droplet)
                .glassCard()
            }
            .padding()
        }
        .cinemaBackground()
        .navigationTitle("观影统计")
    }

    private func tile(_ title: String, _ value: String,
                      icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold()).foregroundStyle(Theme.amber)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard()
    }

    private func breakdown(_ title: String,
                           _ rows: [(name: String, count: Int)]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.bold()).foregroundStyle(Theme.amber)
            ForEach(rows, id: \.name) { row in
                HStack {
                    Text(row.name)
                    Spacer()
                    Text("\(row.count) 集").foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard()
    }
}

// MARK: - Trakt 同步
//
// 真实 API：用 Client ID + Access Token，先按片名在 Trakt 搜索匹配，
// 再 POST /sync/history 标记已看。Token 需要用户自己在
// trakt.tv/oauth/applications 建应用并走 OAuth 拿到，App 里只填
// 现成的（未填时明确占位说明，不假装能同步）。

enum TraktClient {
    static func syncHistory(items: [VodItem], clientId: String,
                            accessToken: String) async throws -> Int {
        var movies: [[String: Any]] = []
        var shows: [[String: Any]] = []
        for item in items.prefix(30) {
            let isShow = (item.typeName ?? "").contains("剧")
                || item.episodeGroups.first.map { $0.episodes.count > 1 } == true
            let kind = isShow ? "show" : "movie"
            if let traktId = try? await search(
                title: item.title, kind: kind,
                clientId: clientId, accessToken: accessToken) {
                let entry: [String: Any] = ["ids": ["trakt": traktId]]
                if isShow { shows.append(entry) } else { movies.append(entry) }
            }
        }
        guard !movies.isEmpty || !shows.isEmpty else {
            throw PlayerError.message("Trakt 上没匹配到这些片名，没有同步任何内容。")
        }
        var body: [String: Any] = [:]
        if !movies.isEmpty { body["movies"] = movies }
        if !shows.isEmpty { body["shows"] = shows }
        _ = try await request(path: "/sync/history", method: "POST",
                              body: body, clientId: clientId,
                              accessToken: accessToken)
        return movies.count + shows.count
    }

    private static func search(title: String, kind: String,
                               clientId: String,
                               accessToken: String) async throws -> Int? {
        let query = title.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed) ?? title
        let data = try await request(
            path: "/search/\(kind)?query=\(query)", method: "GET",
            body: nil, clientId: clientId, accessToken: accessToken)
        guard let results = try? JSONSerialization.jsonObject(with: data)
                as? [[String: Any]],
              let first = results.first,
              let media = first[kind] as? [String: Any],
              let ids = media["ids"] as? [String: Any]
        else { return nil }
        return ids["trakt"] as? Int
    }

    private static func request(path: String, method: String,
                                body: [String: Any]?,
                                clientId: String,
                                accessToken: String) async throws -> Data {
        guard let url = URL(string: "https://api.trakt.tv" + path) else {
            throw PlayerError.badURL(path)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("2", forHTTPHeaderField: "trakt-api-version")
        req.setValue(clientId, forHTTPHeaderField: "trakt-api-key")
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            throw PlayerError.message(
                "Trakt 请求失败（HTTP \(http.statusCode)），请检查 Client ID 和 Access Token 是否过期。")
        }
        return data
    }
}

struct TraktView: View {
    @EnvironmentObject private var store: Store
    @AppStorage("traktClientId") private var clientId = ""
    @AppStorage("traktAccessToken") private var accessToken = ""
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        Form {
            Section("Trakt 凭据") {
                TextField("Client ID", text: $clientId)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                SecureField("Access Token", text: $accessToken)
                Text("在 trakt.tv 登录后到 Settings → Your API Apps 新建应用，拿到 Client ID 并完成 OAuth 授权，把 Access Token 填到这里。凭据只存在本机。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Button(busy ? "同步中…" : "把播放历史同步到 Trakt") {
                    Task { await sync() }
                }
                .disabled(busy || clientId.isEmpty || accessToken.isEmpty
                          || store.history.isEmpty)
                if clientId.isEmpty || accessToken.isEmpty {
                    Text("还没填凭据，填好后才能同步（现在点不了是正常的）。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let message {
                    Text(message).font(.footnote)
                }
            }
        }
        .cinemaBackground()
        .navigationTitle("Trakt 同步")
    }

    private func sync() async {
        busy = true
        defer { busy = false }
        var seen = Set<String>()
        let items = store.history.map(\.item)
            .filter { seen.insert($0.id).inserted }
        do {
            let count = try await TraktClient.syncHistory(
                items: items, clientId: clientId, accessToken: accessToken)
            message = "已同步 \(count) 部到 Trakt 的已看历史（按片名匹配，匹配不上的已跳过）。"
        } catch {
            message = "同步失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 追剧更新提醒
//
// 真实检查：对收藏的剧，重新拉详情数集数，和上次记录的集数比，
// 变多就发本地通知。打开 App 时自动查（6 小时节流），也可手动查。
// 限制：源站没更新集数信息、或收藏条目的源已被删，就查不到——
// 页面里会如实显示每个收藏的上次集数和检查结果。

enum EpisodeReminderService {
    private static let countsKey = "episodeCounts"
    private static let lastCheckKey = "episodeLastCheck"

    static var counts: [String: Int] {
        get {
            guard let data = UserDefaults.standard.data(forKey: countsKey),
                  let value = try? JSONDecoder().decode(
                    [String: Int].self, from: data)
            else { return [:] }
            return value
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: countsKey)
            }
        }
    }

    static func episodeCount(of item: VodItem) -> Int {
        item.episodeGroups.map(\.episodes.count).max() ?? 0
    }

    /// 纯逻辑：哪些收藏集数变多了（可单测）。
    static func updates(old: [String: Int],
                        new: [String: Int]) -> [String: Int] {
        new.filter { id, count in
            if let previous = old[id] { return count > previous }
            return false // 首次记录只做基线，不提醒
        }
    }

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .badge, .sound])) ?? false
    }

    /// 检查全部收藏，返回更新文案列表；有更新时发本地通知。
    @MainActor
    static func check(store: Store, force: Bool = false) async -> [String] {
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        if !force, Date().timeIntervalSince1970 - last < 6 * 3600 {
            return []
        }
        UserDefaults.standard.set(Date().timeIntervalSince1970,
                                  forKey: lastCheckKey)
        var fresh = counts
        var titles: [String: String] = [:]
        for favorite in store.favorites {
            guard let site = store.site(forKey: favorite.siteKey),
                  let detail = try? await APIClient.detail(
                    site: site, vodId: favorite.vodId)
            else { continue }
            let count = episodeCount(of: detail)
            if count > 0 {
                fresh[favorite.id] = count
                titles[favorite.id] = favorite.title
            }
        }
        let changed = updates(old: counts, new: fresh)
        counts = fresh
        let messages = changed.compactMap { id, count -> String? in
            guard let title = titles[id] else { return nil }
            return "《\(title)》更新了，现在共 \(count) 集"
        }
        #if !os(tvOS)
        // tvOS 的通知内容 API 不可用，电视上只在页面里显示结果。
        if !messages.isEmpty {
            let content = UNMutableNotificationContent()
            content.title = "追剧更新"
            content.body = messages.joined(separator: "；")
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "episode-update-\(Int(Date().timeIntervalSince1970))",
                content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
        }
        #endif
        return messages
    }
}

struct EpisodeRemindersView: View {
    @EnvironmentObject private var store: Store
    @AppStorage("episodeRemindersOn") private var enabled = false
    @State private var checking = false
    @State private var message: String?
    @State private var counts: [String: Int] = EpisodeReminderService.counts

    var body: some View {
        Form {
            Section {
                Toggle("追剧更新提醒", isOn: $enabled)
                    .tint(Theme.amber)
                    .onChange(of: enabled) { _, on in
                        if on {
                            Task {
                                let granted = await EpisodeReminderService
                                    .requestPermission()
                                if !granted {
                                    message = "通知权限没开：请到系统设置里允许 Muse One 发通知，不然更新了也提醒不了你。"
                                }
                            }
                        }
                    }
                Text("打开 App 时自动检查收藏剧集的集数（每 6 小时最多一次），有新集就发通知。源站不报集数、或源被删的收藏查不到，会在下面标出来。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(checking ? "检查中…" : "现在检查一次") {
                    Task { await checkNow() }
                }
                .disabled(checking || store.favorites.isEmpty)
                if let message {
                    Text(message).font(.footnote)
                }
            }
            Section("收藏的剧") {
                if store.favorites.isEmpty {
                    Text("还没有收藏。先在详情页点爱心收藏一部剧。")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.favorites) { item in
                    HStack {
                        Text(item.title).lineLimit(1)
                        Spacer()
                        if let count = counts[item.id] {
                            Text("共 \(count) 集")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("未检查")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .cinemaBackground()
        .navigationTitle("追剧更新提醒")
    }

    private func checkNow() async {
        checking = true
        defer { checking = false }
        _ = await EpisodeReminderService.requestPermission()
        let messages = await EpisodeReminderService.check(
            store: store, force: true)
        counts = EpisodeReminderService.counts
        message = messages.isEmpty
            ? "检查完了，暂时没有新集（首次检查只记录当前集数，下次变多才会提醒）。"
            : messages.joined(separator: "；")
    }
}

// MARK: - 更多功能入口（设置页挂这里）

struct MoreFeaturesView: View {
    var body: some View {
        List {
            row("媒体库（Emby / Jellyfin / Plex）", icon: "server.rack") {
                MediaServersView()
            }
            row("本地文件", icon: "folder") { LocalFilesView() }
            row("观影统计与 Trakt", icon: "chart.bar") { StatsView() }
            row("追剧更新提醒", icon: "bell.badge") {
                EpisodeRemindersView()
            }
            row("手机遥控电视", icon: "iphone.radiowaves.left.and.right") {
                RemoteControlView()
            }
            row("儿童模式 / 家长锁", icon: "lock.shield") { KidsModeView() }
        }
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .cinemaBackground()
        .navigationTitle("更多功能")
    }

    private func row<Destination: View>(
        _ title: String, icon: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination) {
            Label(title, systemImage: icon)
        }
        .listRowBackground(Color.clear)
    }
}
