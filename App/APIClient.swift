import Foundation

enum PlayerError: LocalizedError {
    case badURL(String)
    case http(Int)
    case emptyResponse
    case unsupportedSite(String)
    case sniffTimeout
    case sniffUnsupportedOnTV
    case message(String)

    var errorDescription: String? {
        switch self {
        case .badURL(let value): return "地址无效：\(value)"
        case .http(let code): return "请求失败（HTTP \(code)）"
        case .emptyResponse: return "服务器返回了空内容"
        case .unsupportedSite(let name):
            return "「\(name)」不是 JSON 接口源"
        case .sniffTimeout: return "网页嗅探超时，未找到可播放的视频地址"
        case .sniffUnsupportedOnTV: return "该集需要网页嗅探，Apple TV 暂不支持，请在 iPhone 上播放"
        case .message(let text): return text
        }
    }
}

enum APIClient {
    private static var session: URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
        ]
        return URLSession(configuration: config)
    }

    static func fetchData(_ urlString: String) async throws -> Data {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespaces)) else {
            throw PlayerError.badURL(urlString)
        }
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PlayerError.http(http.statusCode)
        }
        guard !data.isEmpty else { throw PlayerError.emptyResponse }
        return data
    }

    static func fetchText(_ urlString: String) async throws -> String {
        try await fetchText(urlString, headers: [:])
    }

    static func fetchText(
        _ urlString: String, headers: [String: String]
    ) async throws -> String {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespaces)) else {
            throw PlayerError.badURL(urlString)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PlayerError.http(http.statusCode)
        }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .gb18030)
            ?? ""
    }

    // MARK: TVBox subscription

    static func fetchConfig(_ urlString: String) async throws -> TVBoxConfig {
        var text = try await fetchText(urlString)
        // Many published configs carry // comment lines; strip them before decoding.
        text = text
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        guard let data = text.data(using: .utf8) else {
            throw PlayerError.emptyResponse
        }
        return try JSONDecoder().decode(TVBoxConfig.self, from: data)
    }

    // MARK: JSON CMS (MacCMS-style) API

    struct CMSResponse: Decodable {
        var list: [CMSVod] = []
        var categories: [CMSClass] = []

        enum CodingKeys: String, CodingKey { case list, categories = "class" }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            list = (try? c.decodeIfPresent([CMSVod].self, forKey: .list)) ?? []
            categories = (try? c.decodeIfPresent([CMSClass].self, forKey: .categories)) ?? []
        }
    }

    struct CMSClass: Decodable {
        var typeId: String
        var typeName: String

        init(typeId: String, typeName: String) {
            self.typeId = typeId; self.typeName = typeName
        }

        enum CodingKeys: String, CodingKey {
            case typeId = "type_id"
            case typeName = "type_name"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            typeId = try c.decodeFlexibleString(.typeId) ?? ""
            typeName = try c.decodeFlexibleString(.typeName) ?? ""
        }
    }

    struct CMSVod: Decodable {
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

        enum CodingKeys: String, CodingKey {
            case vodId = "vod_id"
            case title = "vod_name"
            case pic = "vod_pic"
            case remarks = "vod_remarks"
            case year = "vod_year"
            case area = "vod_area"
            case typeName = "type_name"
            case actor = "vod_actor"
            case director = "vod_director"
            case content = "vod_content"
            case playFrom = "vod_play_from"
            case playURL = "vod_play_url"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            vodId = try c.decodeFlexibleString(.vodId) ?? UUID().uuidString
            title = try c.decodeFlexibleString(.title) ?? "未命名"
            pic = try c.decodeFlexibleString(.pic)
            remarks = try c.decodeFlexibleString(.remarks)
            year = try c.decodeFlexibleString(.year)
            area = try c.decodeFlexibleString(.area)
            typeName = try c.decodeFlexibleString(.typeName)
            actor = try c.decodeFlexibleString(.actor)
            director = try c.decodeFlexibleString(.director)
            content = try c.decodeFlexibleString(.content)
            playFrom = try c.decodeFlexibleString(.playFrom)
            playURL = try c.decodeFlexibleString(.playURL)
        }

        init(vodId: String, title: String, pic: String? = nil,
             remarks: String? = nil, year: String? = nil, area: String? = nil,
             typeName: String? = nil, actor: String? = nil,
             director: String? = nil, content: String? = nil,
             playFrom: String? = nil, playURL: String? = nil) {
            self.vodId = vodId; self.title = title; self.pic = pic
            self.remarks = remarks; self.year = year; self.area = area
            self.typeName = typeName; self.actor = actor
            self.director = director; self.content = content
            self.playFrom = playFrom; self.playURL = playURL
        }

        func toVodItem(site: Site) -> VodItem {
            VodItem(
                siteKey: site.key, siteName: site.name, vodId: vodId,
                title: title, pic: pic, remarks: remarks, year: year,
                area: area, typeName: typeName, actor: actor,
                director: director, content: content,
                playFrom: playFrom, playURL: playURL
            )
        }
    }

    private static func cmsRequest(
        site: Site, query: [URLQueryItem]
    ) async throws -> CMSResponse {
        guard site.isJSONCMS || site.kind == .xmlCMS else { throw PlayerError.unsupportedSite(site.name) }
        guard var components = URLComponents(string: site.api) else {
            throw PlayerError.badURL(site.api)
        }
        var items = components.queryItems ?? []
        items.append(contentsOf: query)
        components.queryItems = items
        guard let url = components.url else { throw PlayerError.badURL(site.api) }
        let data = try await fetchData(url.absoluteString)
        if site.kind == .xmlCMS {
            return XMLCMSParser.parse(data)
        }
        return try JSONDecoder().decode(CMSResponse.self, from: data)
    }

    static func categories(site: Site) async throws -> [VodCategory] {
        if site.isJSPlugin {
            let json = try await PluginEngine.call(
                site: site, function: "home", args: [true]
            )
            return try decodeCMS(json).categories
                .filter { !$0.typeId.isEmpty && !$0.typeName.isEmpty }
                .map { VodCategory(id: $0.typeId, name: $0.typeName) }
        }
        let response = try await cmsRequest(
            site: site, query: [URLQueryItem(name: "ac", value: "list")]
        )
        return response.categories
            .filter { !$0.typeId.isEmpty && !$0.typeName.isEmpty }
            .map { VodCategory(id: $0.typeId, name: $0.typeName) }
    }

    static func catalog(
        site: Site, categoryId: String?, page: Int
    ) async throws -> [VodItem] {
        if site.isJSPlugin {
            if categoryId == nil, page == 1 {
                let json = try await PluginEngine.call(
                    site: site, function: "home", args: [true]
                )
                let items = try decodeCMS(json).list.map { $0.toVodItem(site: site) }
                if !items.isEmpty { return items }
            }
            let json = try await PluginEngine.call(
                site: site, function: "category",
                args: [categoryId ?? "", page, true, [String: String]()]
            )
            return try decodeCMS(json).list.map { $0.toVodItem(site: site) }
        }
        var query = [
            URLQueryItem(name: "ac", value: "detail"),
            URLQueryItem(name: "pg", value: String(page))
        ]
        if let categoryId {
            query.append(URLQueryItem(name: "t", value: categoryId))
        }
        let response = try await cmsRequest(site: site, query: query)
        return response.list.map { $0.toVodItem(site: site) }
    }

    static func search(site: Site, keyword: String) async throws -> [VodItem] {
        if site.isJSPlugin {
            let json = try await PluginEngine.call(
                site: site, function: "search", args: [keyword, false, 1]
            )
            return try decodeCMS(json).list.map { $0.toVodItem(site: site) }
        }
        let response = try await cmsRequest(site: site, query: [
            URLQueryItem(name: "ac", value: "detail"),
            URLQueryItem(name: "wd", value: keyword)
        ])
        return response.list.map { $0.toVodItem(site: site) }
    }

    static func detail(site: Site, vodId: String) async throws -> VodItem? {
        if site.isJSPlugin {
            let json = try await PluginEngine.call(
                site: site, function: "detail", args: [vodId]
            )
            return try decodeCMS(json).list.first?.toVodItem(site: site)
        }
        let response = try await cmsRequest(site: site, query: [
            URLQueryItem(name: "ac", value: "detail"),
            URLQueryItem(name: "ids", value: vodId)
        ])
        return response.list.first?.toVodItem(site: site)
    }
}

extension APIClient {
    static func decodeCMS(_ json: String) throws -> CMSResponse {
        guard let data = json.data(using: .utf8), !data.isEmpty else {
            return CMSResponse()
        }
        return try JSONDecoder().decode(CMSResponse.self, from: data)
    }

    struct PlayResult {
        var url: String
        var headers: [String: String]
        var needsSniffing: Bool
    }

    /// Resolve an episode to a playable URL. JSON CMS episodes are
    /// already direct; plugin episodes go through the spider's play().
    static func resolvePlay(
        site: Site?, flag: String, episodeURL: String
    ) async throws -> PlayResult {
        guard let site, site.isJSPlugin else {
            return PlayResult(url: episodeURL, headers: [:], needsSniffing: false)
        }
        let json = try await PluginEngine.call(
            site: site, function: "play", args: [flag, episodeURL, [String]()]
        )
        struct PlayResponse: Decodable {
            var parse: Int?
            var jx: Int?
            var url: String?
            var header: [String: String]?

            enum CodingKeys: String, CodingKey { case parse, jx, url, header }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                parse = try c.decodeFlexibleInt(.parse)
                jx = try c.decodeFlexibleInt(.jx)
                url = try c.decodeFlexibleString(.url)
                header = try? c.decodeIfPresent([String: String].self, forKey: .header)
            }
        }
        guard let data = json.data(using: .utf8),
              let response = try? JSONDecoder().decode(PlayResponse.self, from: data),
              let url = response.url, !url.isEmpty else {
            // Spider returned a bare URL string.
            if json.hasPrefix("http") {
                return PlayResult(url: json, headers: [:], needsSniffing: false)
            }
            throw PlayerError.emptyResponse
        }
        return PlayResult(
            url: url,
            headers: response.header ?? [:],
            needsSniffing: (response.parse ?? 0) == 1 || (response.jx ?? 0) == 1
        )
    }
}

extension String.Encoding {
    static let gb18030 = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
    )
}

// MARK: - Live playlist parsers (M3U / TXT)

enum PlaylistParser {
    static func parse(_ text: String) -> [LiveChannel] {
        if text.contains("#EXTM3U") || text.contains("#EXTINF") {
            return parseM3U(text)
        }
        return parseTXT(text)
    }

    static func parseM3U(_ text: String) -> [LiveChannel] {
        var channels: [LiveChannel] = []
        var pendingName: String?
        var pendingGroup = "直播"
        var pendingLogo: String?
        var pendingTvgId: String?

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXTINF") {
                pendingGroup = attribute("group-title", in: line) ?? "直播"
                pendingLogo = attribute("tvg-logo", in: line)
                pendingTvgId = attribute("tvg-id", in: line)
                pendingName = line.components(separatedBy: ",").last?
                    .trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("http"), let name = pendingName, !name.isEmpty {
                channels.append(LiveChannel(
                    name: name, group: pendingGroup,
                    urlString: line, logo: pendingLogo, tvgId: pendingTvgId
                ))
                pendingName = nil
                pendingLogo = nil
            }
        }
        return channels
    }

    private static func attribute(_ name: String, in line: String) -> String? {
        guard let start = line.range(of: "\(name)=\"") else { return nil }
        let rest = line[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        let value = String(rest[..<end])
        return value.isEmpty ? nil : value
    }

    /// TVBox TXT format:
    ///   分组名,#genre#
    ///   频道名,http://...  (multiple URLs separated by #)
    static func epgURL(in text: String) -> String? {
        for line in text.components(separatedBy: .newlines) where line.hasPrefix("#EXTM3U") {
            return attribute("x-tvg-url", in: line) ?? attribute("url-tvg", in: line)
        }
        return nil
    }

    static func parseTXT(_ text: String) -> [LiveChannel] {
        var channels: [LiveChannel] = []
        var group = "直播"

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.contains("#genre#") {
                group = line.components(separatedBy: ",").first?
                    .trimmingCharacters(in: .whitespaces) ?? group
                continue
            }
            let parts = line.components(separatedBy: ",")
            guard parts.count >= 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            let urls = parts.dropFirst().joined(separator: ",")
                .components(separatedBy: "#")
            for url in urls {
                let trimmed = url.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("http"), !name.isEmpty {
                    channels.append(LiveChannel(
                        name: name, group: group,
                        urlString: trimmed, logo: nil
                    ))
                }
            }
        }
        return channels
    }
}


/// MacCMS XML API (TVBox type 0): <rss><class><ty id="1">电影</ty></class>
/// <list><video><id>..</id><name>..</name><dl><dd flag="线路">集$url#..</dd></dl>
enum XMLCMSParser {
    static func parse(_ data: Data) -> APIClient.CMSResponse {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        var response = APIClient.CMSResponse()
        response.list = delegate.videos
        response.categories = delegate.categories
        return response
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var videos: [APIClient.CMSVod] = []
        var categories: [APIClient.CMSClass] = []
        private var fields: [String: String] = [:]
        private var element = ""
        private var inVideo = false
        private var playFrom: [String] = []
        private var playURL: [String] = []
        private var ddFlag = ""
        private var tyId = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            element = elementName
            if elementName == "video" {
                inVideo = true; fields = [:]; playFrom = []; playURL = []
            }
            if elementName == "dd" { ddFlag = attributeDict["flag"] ?? "线路" }
            if elementName == "ty" { tyId = attributeDict["id"] ?? "" }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            fields[element, default: ""] += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if let text = String(data: CDATABlock, encoding: .utf8) {
                fields[element, default: ""] += text
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?) {
            switch elementName {
            case "dd":
                playFrom.append(ddFlag)
                playURL.append((fields["dd"] ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines))
                fields["dd"] = ""
            case "ty":
                let name = (fields["ty"] ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !tyId.isEmpty, !name.isEmpty {
                    categories.append(.init(typeId: tyId, typeName: name))
                }
                fields["ty"] = ""
            case "video":
                func f(_ key: String) -> String? {
                    let value = (fields[key] ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return value.isEmpty ? nil : value
                }
                videos.append(.init(
                    vodId: f("id") ?? UUID().uuidString,
                    title: f("name") ?? "未命名",
                    pic: f("pic"),
                    remarks: f("state") ?? f("remarks") ?? f("note"),
                    year: f("year"), area: f("area"),
                    typeName: f("type"), actor: f("actor"),
                    director: f("director"), content: f("des"),
                    playFrom: playFrom.isEmpty ? nil : playFrom.joined(separator: "$$$"),
                    playURL: playURL.isEmpty ? nil : playURL.joined(separator: "$$$")
                ))
                inVideo = false
            default:
                break
            }
            _ = inVideo
        }
    }
}
