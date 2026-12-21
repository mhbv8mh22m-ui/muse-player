import Foundation
import SwiftUI

// MARK: - 字幕在线搜索（OpenSubtitles）
//
// 真实 API：api.opensubtitles.com v1。需要用户自己的 API Key
// （opensubtitles.com 注册后在 API Consumers 里建一个，免费额度
// 每天有限）。没填 Key 时页面明确提示去申请，不假装能搜。
// 搜到后点一条：POST /download 拿链接 → 下载 SRT → 复用现有
// SubtitleParser + 播放器字幕浮层。

struct OnlineSubtitle: Identifiable, Hashable {
    var fileId: Int
    var release: String
    var language: String
    var downloads: Int
    var id: Int { fileId }
}

enum OpenSubtitlesClient {
    private static func request(path: String, method: String = "GET",
                                apiKey: String,
                                body: [String: Any]? = nil) async throws -> Data {
        guard let url = URL(string: "https://api.opensubtitles.com/api/v1" + path)
        else { throw PlayerError.badURL(path) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 20
        req.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        req.setValue("MuseOne v1.0", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await SharedHTTP.session.data(for: req)
        if let http = response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            throw PlayerError.message(
                "OpenSubtitles 请求失败（HTTP \(http.statusCode)）"
                + (http.statusCode == 401 || http.statusCode == 403
                   ? "，多半是 API Key 不对或额度用完了。" : "。"))
        }
        return data
    }

    static func search(query: String, apiKey: String) async throws -> [OnlineSubtitle] {
        let encoded = query.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed) ?? query
        let data = try await request(
            path: "/subtitles?query=\(encoded)&languages=zh-cn,zh-tw,en",
            apiKey: apiKey)
        return parseSearchResults(data)
    }

    /// 纯解析（可单测）。
    static func parseSearchResults(_ data: Data) -> [OnlineSubtitle] {
        guard let json = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let rows = json["data"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let attrs = row["attributes"] as? [String: Any],
                  let files = attrs["files"] as? [[String: Any]],
                  let fileId = files.first?["file_id"] as? Int
            else { return nil }
            return OnlineSubtitle(
                fileId: fileId,
                release: (attrs["release"] as? String) ?? "未命名字幕",
                language: (attrs["language"] as? String) ?? "",
                downloads: (attrs["download_count"] as? Int) ?? 0)
        }
    }

    static func downloadCues(fileId: Int, apiKey: String) async throws -> [SubtitleCue] {
        let data = try await request(
            path: "/download", method: "POST", apiKey: apiKey,
            body: ["file_id": fileId])
        guard let json = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let link = json["link"] as? String else {
            throw PlayerError.message("没拿到字幕下载链接，可能今天的免费额度用完了。")
        }
        let text = try await APIClient.fetchText(link)
        let cues = SubtitleParser.parse(text)
        guard !cues.isEmpty else {
            throw PlayerError.message("字幕下载下来了但解析不出内容，换一条试试。")
        }
        return cues
    }
}

struct SubtitleSearchView: View {
    let initialQuery: String
    let onPick: ([SubtitleCue]) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("openSubtitlesKey") private var apiKey = ""
    @State private var query = ""
    @State private var results: [OnlineSubtitle] = []
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("OpenSubtitles API Key") {
                    SecureField("API Key", text: $apiKey)
                    if apiKey.isEmpty {
                        Text("还没填 Key，搜不了。去 opensubtitles.com 注册账号，在 API Consumers 里新建一个应用就能拿到 Key（免费额度每天有限），填到这里即可，Key 只存在本机。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("搜索") {
                    TextField("片名（英文名更容易搜到）", text: $query)
                    Button(busy ? "搜索中…" : "搜索字幕") {
                        Task { await search() }
                    }
                    .disabled(busy || apiKey.isEmpty || query.isEmpty)
                    if let message {
                        Text(message).font(.footnote)
                    }
                }
                if !results.isEmpty {
                    Section("结果（点一条加载到播放器）") {
                        ForEach(results) { subtitle in
                            Button {
                                Task { await pick(subtitle) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(subtitle.release).lineLimit(2)
                                    Text("\(subtitle.language) · 下载 \(subtitle.downloads) 次")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .disabled(busy)
                        }
                    }
                }
            }
            .cinemaBackground()
            .navigationTitle("在线字幕")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear { if query.isEmpty { query = initialQuery } }
        }
    }

    private func search() async {
        busy = true
        defer { busy = false }
        do {
            results = try await OpenSubtitlesClient.search(
                query: query, apiKey: apiKey)
            message = results.isEmpty
                ? "没搜到，换英文片名或去掉年份再试。"
                : "搜到 \(results.count) 条，点一条加载。"
        } catch {
            message = "搜索失败：\(error.localizedDescription)"
        }
    }

    private func pick(_ subtitle: OnlineSubtitle) async {
        busy = true
        defer { busy = false }
        do {
            let cues = try await OpenSubtitlesClient.downloadCues(
                fileId: subtitle.fileId, apiKey: apiKey)
            onPick(cues)
            dismiss()
        } catch {
            message = "加载失败：\(error.localizedDescription)"
        }
    }
}
