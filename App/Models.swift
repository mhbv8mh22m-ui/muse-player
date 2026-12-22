import Foundation

enum AppTab: String, CaseIterable, Identifiable {
    case now, sources, live, search, discover, favorites, drive, library, local, settings, assistant
    var id: String { rawValue }
    var title: String {
        switch self {
        case .now: return "现在播放"
        case .sources: return "点播源"
        case .live: return "直播"
        case .search: return "搜索"
        case .discover: return "发现"
        case .favorites: return "收藏"
        case .drive: return "网盘"
        case .library: return "媒体库"
        case .local: return "本地文件"
        case .settings: return "设置"
        case .assistant: return "助手"
        }
    }
    var icon: String {
        switch self {
        case .now: return "play.rectangle"
        case .sources: return "antenna.radiowaves.left.and.right"
        case .live: return "tv"
        case .search: return "magnifyingglass"
        case .discover: return "safari"
        case .favorites: return "heart"
        case .drive: return "externaldrive"
        case .library: return "server.rack"
        case .local: return "folder"
        case .settings: return "gearshape"
        case .assistant: return "sparkles"
        }
    }
    /// Default bottom bar: 助手 / 发现 / 设置 / 点播源(现在播放含来源) / 现在播放
    static let defaultTabs = "now,sources,assistant,discover,settings"
}


// MARK: - TVBox subscription models

/// One entry of a multi-warehouse （多仓） config: a named link to a
/// single-warehouse （单仓） config. Published form:
/// `{"urls":[{"name":"仓库一","url":"https://…/tvbox.json"}, …]}`
struct WarehouseEntry: Decodable, Equatable {
    var name: String
    var url: String

    enum CodingKeys: String, CodingKey { case name, url }

    init(name: String, url: String) {
        self.name = name
        self.url = url
    }

    init(from decoder: Decoder) throws {
        // Tolerate a bare string entry ("https://…") as well as objects.
        if let single = try? decoder.singleValueContainer(),
           let value = try? single.decode(String.self) {
            name = ""
            url = value
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeFlexibleString(.name) ?? ""
        url = try c.decodeFlexibleString(.url) ?? ""
    }

    /// Absolute URL string, resolving relative warehouse links against
    /// the multi-warehouse config they were listed in.
    func resolvedURLString(against base: URL?) -> String {
        let trimmed = url.trimmingCharacters(in: .whitespaces)
        guard let base, !trimmed.hasPrefix("http") else { return trimmed }
        return URL(string: trimmed, relativeTo: base)?.absoluteString ?? trimmed
    }
}

struct TVBoxConfig: Decodable {
    var sites: [Site] = []
    var lives: [LiveSource] = []
    /// Multi-warehouse entries; empty for a plain single-warehouse config.
    var urls: [WarehouseEntry] = []
    /// Default spider JAR (Android DEX) referenced by csp_ sites.
    var spider: String?

    enum CodingKeys: String, CodingKey { case sites, lives, urls, spider }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sites = (try? c.decodeIfPresent([Site].self, forKey: .sites)) ?? []
        lives = (try? c.decodeIfPresent([LiveSource].self, forKey: .lives)) ?? []
        urls = ((try? c.decodeIfPresent([WarehouseEntry].self, forKey: .urls)) ?? [])
            .filter { !$0.url.trimmingCharacters(in: .whitespaces).isEmpty }
        spider = try c.decodeFlexibleString(.spider)
    }

    var isMultiWarehouse: Bool { !urls.isEmpty }
    var isEmpty: Bool { sites.isEmpty && lives.isEmpty && urls.isEmpty }
}

/// What kind of engine a site needs, derived from TVBox `type` + `api`.
enum SiteKind: String {
    case jsonCMS       // type 1, http API
    case xmlCMS        // type 0, http API (not implemented yet)
    case jsPlugin      // type 3, api is a .js spider / drpy engine
    case pythonPlugin  // type 3, api is a .py spider (needs embedded CPython)
    case jarPlugin     // type 3, api is csp_ClassName (Android DEX in a JAR)
    case unknown

    var label: String {
        switch self {
        case .jsonCMS: return "JSON 源"
        case .xmlCMS: return "XML 源"
        case .jsPlugin: return "JS 插件源"
        case .pythonPlugin: return "Python 插件 · 暂不支持"
        case .jarPlugin: return "JAR 插件 · 暂不支持"
        case .unknown: return "未知类型 · 暂不支持"
        }
    }
}

struct Site: Codable, Identifiable, Hashable {
    var key: String
    var name: String
    var type: Int
    var api: String
    var searchable: Int?
    var quickSearch: Int?
    /// Plugin parameter: a rule-file URL for drpy sites, or an arbitrary
    /// string / JSON object handed to the spider's init(). Stored raw.
    var ext: String?
    /// Per-site spider JAR override (csp_ sites).
    var jar: String?

    var id: String { key }

    var kind: SiteKind {
        let lower = api.lowercased()
        if type == 1, api.hasPrefix("http") { return .jsonCMS }
        if type == 0, api.hasPrefix("http") { return .xmlCMS }
        if type == 3 {
            if api.hasPrefix("csp_") { return .jarPlugin }
            if lower.hasSuffix(".py") || lower.contains(".py?") { return .pythonPlugin }
            if lower.contains(".js") || api.hasPrefix("muse://") { return .jsPlugin }
        }
        return .unknown
    }

    var isJSONCMS: Bool { kind == .jsonCMS }
    var isJSPlugin: Bool { kind == .jsPlugin }
    var isSupported: Bool { isJSONCMS || isJSPlugin || kind == .xmlCMS }

    enum CodingKeys: String, CodingKey {
        case key, name, type, api, searchable, quickSearch, ext, jar
    }

    init(key: String, name: String, type: Int, api: String,
         searchable: Int? = 1, quickSearch: Int? = 1,
         ext: String? = nil, jar: String? = nil) {
        self.key = key; self.name = name; self.type = type; self.api = api
        self.searchable = searchable; self.quickSearch = quickSearch
        self.ext = ext; self.jar = jar
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decodeFlexibleString(.key) ?? UUID().uuidString
        name = try c.decodeFlexibleString(.name) ?? key
        type = try c.decodeFlexibleInt(.type) ?? 0
        api = try c.decodeFlexibleString(.api) ?? ""
        searchable = try c.decodeFlexibleInt(.searchable)
        quickSearch = try c.decodeFlexibleInt(.quickSearch)
        ext = try c.decodeRawJSONValue(.ext)
        jar = try c.decodeFlexibleString(.jar)
    }

    /// Resolve relative api/ext/jar paths (e.g. "./js/rule.js") against
    /// the subscription URL they came from.
    func resolved(against base: URL?) -> Site {
        guard let base else { return self }
        var copy = self
        copy.api = Self.resolve(api, against: base)
        if let ext { copy.ext = Self.resolve(ext, against: base) }
        if let jar { copy.jar = Self.resolve(jar, against: base) }
        return copy
    }

    private static func resolve(_ value: String, against base: URL) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("./") || trimmed.hasPrefix("../")
            || trimmed.hasPrefix("/") else { return value }
        return URL(string: trimmed, relativeTo: base)?.absoluteString ?? value
    }
}

struct LiveSource: Codable, Identifiable, Hashable {
    var name: String
    var url: String
    var type: Int?

    var id: String { url }

    enum CodingKeys: String, CodingKey { case name, url, type }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeFlexibleString(.name) ?? "直播"
        url = try c.decodeFlexibleString(.url) ?? ""
        type = try c.decodeFlexibleInt(.type)
    }
}

struct SubscriptionRecord: Codable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var urlString: String
    var addedAt: Date = Date()
    var sites: [Site]
    var lives: [LiveSource]
    var spider: String?
}

struct PlaylistRecord: Codable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var urlString: String
    var addedAt: Date = Date()
    var channels: [LiveChannel]
}

// MARK: - Catalog models

struct VodCategory: Identifiable, Hashable {
    var id: String
    var name: String
}

struct Episode: Identifiable, Hashable {
    var sourceName: String
    var title: String
    var urlString: String
    var id: String { sourceName + "|" + title + "|" + urlString }
}

struct VodItem: Codable, Identifiable, Hashable {
    var siteKey: String
    var siteName: String
    var vodId: String
    var title: String
    var pic: String?
    var remarks: String?
    var year: String?
    var area: String?
    var typeName: String?
    var actor: String?
    var director: String?
    var content: String?
    var playFrom: String?
    var playURL: String?
    var score: String?

    var id: String { siteKey + "-" + vodId }

    var metaLine: String {
        [year, area, typeName, remarks]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// TVBox play strings: sources separated by "$$$", episodes by "#",
    /// each episode is "title$url".
    var episodeGroups: [(source: String, episodes: [Episode])] {
        guard let playURL, !playURL.isEmpty else { return [] }
        let sources = (playFrom ?? "")
            .components(separatedBy: "$$$")
        let groups = playURL.components(separatedBy: "$$$")
        return groups.enumerated().compactMap { index, group in
            let sourceName = index < sources.count && !sources[index].isEmpty
                ? sources[index] : "线路 \(index + 1)"
            let episodes: [Episode] = group
                .components(separatedBy: "#")
                .compactMap { raw in
                    let parts = raw.components(separatedBy: "$")
                    guard parts.count >= 2 else { return nil }
                    let url = parts.dropFirst().joined(separator: "$")
                        .trimmingCharacters(in: .whitespaces)
                    guard !url.isEmpty else { return nil }
                    let title = parts[0].trimmingCharacters(in: .whitespaces)
                    return Episode(
                        sourceName: sourceName,
                        title: title.isEmpty ? "播放" : title,
                        urlString: url
                    )
                }
            return episodes.isEmpty ? nil : (sourceName, episodes)
        }
    }
}

struct LiveChannel: Codable, Identifiable, Hashable {
    var name: String
    var group: String
    var urlString: String
    var logo: String?
    var tvgId: String?

    var id: String { group + "|" + name + "|" + urlString }
}

struct HistoryEntry: Codable, Identifiable {
    var item: VodItem
    var episodeTitle: String
    var episodeURL: String
    var positionSeconds: Double
    var updatedAt: Date
    /// 本集总时长（秒）；旧记录没有，进度百分比就不显示，
    /// 不拿估算值糊弄。播放时由各内核回调补齐。
    var durationSeconds: Double?

    var id: String { episodeURL }

    /// 真实观看进度 0...1；总时长未知时 nil。
    var progressFraction: Double? {
        guard let durationSeconds, durationSeconds > 30 else { return nil }
        return min(1, max(0, positionSeconds / durationSeconds))
    }

    var progressPercentText: String? {
        progressFraction.map { "\(Int(($0 * 100).rounded()))%" }
    }
}

// MARK: - Flexible decoding helpers (CMS APIs mix strings and numbers)

extension KeyedDecodingContainer {
    func decodeFlexibleString(_ key: Key) throws -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return String(value)
        }
        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return String(value)
        }
        return nil
    }

    func decodeFlexibleInt(_ key: Key) throws -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return Int(value)
        }
        return nil
    }
}

extension String {
    var strippedHTML: String {
        replacingOccurrences(
            of: "<[^>]+>", with: "",
            options: .regularExpression
        )
        .replacingOccurrences(of: "&nbsp;", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension KeyedDecodingContainer {
    /// Decode a value that may be a string, number, object or array and
    /// return it as raw text (objects/arrays are re-serialized to JSON).
    func decodeRawJSONValue(_ key: Key) throws -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(JSONValue.self, forKey: key),
           let data = try? JSONEncoder().encode(value) {
            return String(data: data, encoding: .utf8)
        }
        return nil
    }
}

enum JSONValue: Codable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .null }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
}
