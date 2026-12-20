import Foundation

/// Fallback interpreter for drpy rule files (`var rule = {...}`), used
/// when the drpy engine script itself cannot run in JavaScriptCore
/// (typically because it imports app-bundled assets). Covers the common
/// rule shape:
///
///   host / homeUrl / url / searchUrl templates (fyclass, fypage, **)
///   class_name & class_url category lists
///   一级 / 推荐 / 搜索 selector specs:
///     "list;title&&Text;pic&&src;remarks&&Text;link&&href"
///   二级 detail spec object { title, img, desc, content, tabs, lists }
///   lazy play snippet (`js:` code with `input`)
///
/// Rules using heavy custom JS in every field still need the real drpy
/// engine; those fields are evaluated as snippets where practical.
struct DrpyRule {
    let rule: [String: Any]
    weak var session: SpiderSession?

    private var host: String { string("host") }
    private var headers: [String: String] {
        (rule["headers"] as? [String: Any])?.reduce(into: [:]) { out, pair in
            out[pair.key] = String(describing: pair.value)
        } ?? [:]
    }

    private func string(_ key: String) -> String {
        rule[key] as? String ?? ""
    }

    // MARK: Spider function dispatch (returns CMS-shaped JSON)

    func handle(function: String, args: [Any], site: Site) async throws -> String {
        switch function {
        case "init":
            return ""
        case "home":
            let categories = categoryList().map {
                ["type_id": $0.id, "type_name": $0.name]
            }
            let items = (try? await homeItems(site: site)) ?? []
            return json(["class": categories, "list": items])
        case "homeVod":
            return json(["list": (try? await homeItems(site: site)) ?? []])
        case "category":
            let tid = args.first.map { String(describing: $0) } ?? ""
            let page = (args.dropFirst().first as? NSNumber)?.intValue
                ?? Int(String(describing: args.dropFirst().first ?? "1")) ?? 1
            let items = try await catalog(
                site: site, categoryId: tid, page: page
            )
            return json([
                "page": page, "pagecount": page + (items.isEmpty ? 0 : 1),
                "limit": 30, "total": items.count, "list": items
            ])
        case "search":
            let keyword = args.first.map { String(describing: $0) } ?? ""
            let items = try await search(site: site, keyword: keyword)
            return json(["list": items])
        case "detail":
            let id = args.first.map { String(describing: $0) } ?? ""
            let item = try await detail(site: site, id: id)
            return json(["list": item.map { [$0] } ?? []])
        case "play":
            let flag = args.first.map { String(describing: $0) } ?? ""
            let id = args.dropFirst().first.map { String(describing: $0) } ?? ""
            return json(try play(flag: flag, id: id))
        default:
            throw PluginError.missingFunction(site.name, function)
        }
    }

    // MARK: Categories & lists

    private func categoryList() -> [VodCategory] {
        let names = string("class_name").components(separatedBy: "&")
        let ids = string("class_url").components(separatedBy: "&")
        guard names.count == ids.count, !names.first!.isEmpty else { return [] }
        let excluded = Set(string("cate_exclude").components(separatedBy: "|"))
        return zip(ids, names)
            .filter { !excluded.contains($0.1) }
            .map { VodCategory(id: $0.0, name: $0.1) }
    }

    private func homeItems(site: Site) async throws -> [[String: Any]] {
        let spec = string("推荐")
        let homeURL = absolute(string("homeUrl").isEmpty ? host : string("homeUrl"))
        if !spec.isEmpty, spec != "*" {
            let html = try await fetch(homeURL)
            return try parseList(html: html, spec: spec, baseURL: homeURL)
        }
        if let first = categoryList().first {
            return try await catalog(site: site, categoryId: first.id, page: 1)
        }
        return []
    }

    private func catalog(
        site: Site, categoryId: String, page: Int
    ) async throws -> [[String: Any]] {
        var template = string("url")
        guard !template.isEmpty else { return [] }
        template = applyPageBracket(template, page: page)
        let url = absolute(template
            .replacingOccurrences(of: "fyclass", with: categoryId)
            .replacingOccurrences(of: "fypage", with: String(page))
            .replacingOccurrences(of: "fyfilter", with: ""))
        let html = try await fetch(url)
        return try parseList(html: html, spec: string("一级"), baseURL: url)
    }

    private func search(
        site: Site, keyword: String
    ) async throws -> [[String: Any]] {
        var template = string("searchUrl")
        guard !template.isEmpty else { return [] }
        template = applyPageBracket(template, page: 1)
        let encoded = keyword.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed
        ) ?? keyword
        let url = absolute(template
            .replacingOccurrences(of: "**", with: encoded)
            .replacingOccurrences(of: "fypage", with: "1"))
        let html = try await fetch(url)
        let spec = string("搜索").isEmpty || string("搜索") == "*"
            ? string("一级") : string("搜索")
        return try parseList(html: html, spec: spec, baseURL: url)
    }

    /// drpy list spec: "listSelector;title;pic;remarks;link"
    /// where each field is "selector&&attr". A leading "js:" spec is
    /// evaluated as a snippet that fills VODS/d.
    private func parseList(
        html: String, spec: String, baseURL: String
    ) throws -> [[String: Any]] {
        guard !spec.isEmpty else { return [] }
        if spec.hasPrefix("js:") {
            return try evaluateListSnippet(
                String(spec.dropFirst(3)), html: html
            )
        }
        let parts = spec.components(separatedBy: ";")
        guard parts.count >= 2 else { return [] }
        let elements = HTMLSelector.pdfa(html: html, selector: parts[0])
        return elements.compactMap { element in
            func field(_ index: Int, resolve: Bool = false) -> String {
                guard index < parts.count else { return "" }
                let rule = parts[index].trimmingCharacters(in: .whitespaces)
                guard !rule.isEmpty else { return "" }
                return resolve
                    ? HTMLSelector.pd(html: element, rule: rule, baseURL: baseURL)
                    : HTMLSelector.pdfh(html: element, rule: rule)
            }
            let title = field(1)
            let link = field(4, resolve: true)
            guard !title.isEmpty, !link.isEmpty else { return nil }
            return [
                "vod_id": link,
                "vod_name": title,
                "vod_pic": field(2, resolve: true),
                "vod_remarks": field(3)
            ]
        }
    }

    private func evaluateListSnippet(
        _ code: String, html: String
    ) throws -> [[String: Any]] {
        guard let session else { return [] }
        let (_, vodsJSON) = try session.evaluateSnippet(code, input: html)
        guard let data = vodsJSON.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data)
                as? [[String: Any]] else {
            return []
        }
        return list
    }

    // MARK: Detail & play

    private func detail(site: Site, id: String) async throws -> [String: Any]? {
        let detailTemplate = string("detailUrl")
        let url: String
        if id.hasPrefix("http") {
            url = id
        } else if !detailTemplate.isEmpty {
            url = absolute(detailTemplate.replacingOccurrences(of: "fyid", with: id))
        } else {
            url = absolute(id)
        }
        let html = try await fetch(url)

        var item: [String: Any] = ["vod_id": id]
        let secondary = rule["二级"]

        if let spec = secondary as? [String: Any] {
            func field(_ key: String, resolve: Bool = false) -> String {
                guard let ruleText = spec[key] as? String, !ruleText.isEmpty
                else { return "" }
                if ruleText.hasPrefix("js:") {
                    let code = String(ruleText.dropFirst(3))
                    return (try? session?.evaluateSnippet(code, input: html).input) ?? ""
                }
                return resolve
                    ? HTMLSelector.pd(html: html, rule: ruleText, baseURL: url)
                    : HTMLSelector.pdfh(html: html, rule: ruleText)
            }
            item["vod_name"] = field("title")
            item["vod_pic"] = field("img", resolve: true)
            item["vod_content"] = field("content")
            item["vod_remarks"] = field("desc")

            // tabs + lists -> vod_play_from / vod_play_url
            let tabSpec = spec["tabs"] as? String ?? ""
            let listSpec = spec["lists"] as? String ?? ""
            if !listSpec.isEmpty {
                let tabNames = tabSpec.isEmpty
                    ? []
                    : HTMLSelector.pdfa(html: html, selector: tabSpec)
                        .map { HTMLSelector.pdfh(html: $0, rule: "&&Text") }
                let lists = HTMLSelector.pdfa(html: html, selector: listSpec)
                var sources: [String] = []
                var groups: [String] = []
                for (index, listHTML) in lists.enumerated() {
                    let episodes = HTMLSelector.pdfa(html: listHTML, selector: "a")
                        .compactMap { anchor -> String? in
                            let name = HTMLSelector.pdfh(html: anchor, rule: "&&Text")
                            let href = HTMLSelector.pd(
                                html: anchor, rule: "&&href", baseURL: url
                            )
                            guard !href.isEmpty else { return nil }
                            return "\(name.isEmpty ? "播放" : name)$\(href)"
                        }
                    guard !episodes.isEmpty else { continue }
                    sources.append(
                        index < tabNames.count && !tabNames[index].isEmpty
                            ? tabNames[index] : "线路\(index + 1)"
                    )
                    groups.append(episodes.joined(separator: "#"))
                }
                item["vod_play_from"] = sources.joined(separator: "$$$")
                item["vod_play_url"] = groups.joined(separator: "$$$")
            }
        }

        if (item["vod_play_url"] as? String ?? "").isEmpty {
            // No episode spec: the detail page itself is the play target,
            // resolved later by lazy/play handling.
            item["vod_play_from"] = "播放"
            item["vod_play_url"] = "播放$\(url)"
        }
        if (item["vod_name"] as? String ?? "").isEmpty {
            item["vod_name"] = HTMLSelector.pdfh(html: html, rule: "title&&Text")
        }
        return item
    }

    private func play(flag: String, id: String) throws -> [String: Any] {
        var resolved = id
        let lazy = string("lazy")
        if lazy.hasPrefix("js:"), let session {
            let code = String(lazy.dropFirst(3))
            resolved = try session.evaluateSnippet(code, input: id).input
        }
        let direct = [".m3u8", ".mp4", ".flv", ".mkv", ".mpd"]
            .contains { resolved.lowercased().contains($0) }
        return [
            "parse": direct ? 0 : 1,
            "url": resolved,
            "header": headers
        ]
    }

    // MARK: Helpers

    private func fetch(_ urlString: String) async throws -> String {
        try await APIClient.fetchText(urlString, headers: headers)
    }

    private func absolute(_ value: String) -> String {
        if value.hasPrefix("http") { return value }
        if value.hasPrefix("//") { return "https:" + value }
        guard !host.isEmpty, let base = URL(string: host),
              let resolved = URL(string: value, relativeTo: base) else {
            return value
        }
        return resolved.absoluteString
    }

    /// drpy url templates may carry a first-page variant in brackets:
    /// "/list/fyclass-fypage.html[/list/fyclass.html]"
    private func applyPageBracket(_ template: String, page: Int) -> String {
        guard let open = template.firstIndex(of: "["),
              let close = template.lastIndex(of: "]"), open < close else {
            return template
        }
        if page == 1 {
            let first = template[template.index(after: open)..<close]
            return String(template[..<open]) + first
        }
        return String(template[..<open])
    }

    private func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else {
            return "{}"
        }
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
