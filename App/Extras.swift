import Foundation
import SwiftUI

// MARK: - Subtitles (SRT / VTT)

struct SubtitleCue: Identifiable {
    var start: Double
    var end: Double
    var text: String
    var id: Double { start }
}

enum SubtitleParser {
    static func parse(_ text: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        let blocks = text.components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard let timeLine = lines.first(where: { $0.contains("-->") }) else { continue }
            let parts = timeLine.components(separatedBy: "-->")
            guard parts.count == 2,
                  let start = timestamp(parts[0]),
                  let end = timestamp(parts[1]) else { continue }
            let index = lines.firstIndex(of: timeLine) ?? 0
            let body = lines.dropFirst(index + 1)
                .joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]+>", with: "",
                                      options: .regularExpression)
            if !body.isEmpty {
                cues.append(SubtitleCue(start: start, end: end, text: body))
            }
        }
        return cues.sorted { $0.start < $1.start }
    }

    private static func timestamp(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespaces)
            .components(separatedBy: " ").first ?? ""
        let normalized = cleaned.replacingOccurrences(of: ",", with: ".")
        let parts = normalized.split(separator: ":").map(String.init)
        guard parts.count >= 2 else { return nil }
        var seconds = 0.0
        for part in parts {
            guard let value = Double(part) else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds
    }
}

// MARK: - EPG (XMLTV)

struct EPGProgram: Identifiable {
    var channel: String
    var title: String
    var start: Date
    var stop: Date
    var id: String { channel + title + "\(start.timeIntervalSince1970)" }
}

enum EPGParser {
    static func parse(_ data: Data) -> [EPGProgram] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.programs
    }

    static func nowPlaying(_ programs: [EPGProgram], channel: String,
                           at date: Date = Date()) -> EPGProgram? {
        programs.first {
            $0.channel == channel && $0.start <= date && date < $0.stop
        }
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMddHHmmss Z"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private final class Delegate: NSObject, XMLParserDelegate {
        var programs: [EPGProgram] = []
        private var channel = ""
        private var start = ""
        private var stop = ""
        private var title = ""
        private var element = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            element = elementName
            if elementName == "programme" {
                channel = attributeDict["channel"] ?? ""
                start = attributeDict["start"] ?? ""
                stop = attributeDict["stop"] ?? ""
                title = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if element == "title" { title += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?) {
            guard elementName == "programme",
                  let startDate = EPGParser.formatter.date(from: start),
                  let stopDate = EPGParser.formatter.date(from: stop)
            else { return }
            programs.append(EPGProgram(
                channel: channel,
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                start: startDate, stop: stopDate
            ))
        }
    }
}

// MARK: - Downloads

struct DownloadRecord: Codable, Identifiable {
    var id: UUID = UUID()
    var title: String
    var fileName: String
    var addedAt: Date = Date()

    var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(fileName)
    }
}

@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()
    @Published var records: [DownloadRecord] = []
    @Published var progress: [UUID: Double] = [:]
    /// Set when a download was refused (e.g. Wi-Fi-only while on cellular).
    @Published var blockedMessage: String?

    private init() {
        if let data = UserDefaults.standard.data(forKey: "downloads"),
           let saved = try? JSONDecoder().decode([DownloadRecord].self, from: data) {
            records = saved.filter {
                FileManager.default.fileExists(atPath: $0.fileURL.path)
            }
        }
    }

    func download(title: String, urlString: String,
                  headers: [String: String] = [:]) {
        guard let url = URL(string: urlString) else { return }
        // 仅 Wi-Fi 下缓存/下载: refuse to start on cellular when enabled.
        guard CachePreferences.canCacheNow else {
            blockedMessage = "已开启「仅 Wi-Fi 下缓存」，当前是\(NetworkMonitor.shared.statusText)，连上 Wi-Fi 后再下载，或在设置里关闭该开关。"
            return
        }
        blockedMessage = nil
        let record = DownloadRecord(
            title: title,
            fileName: UUID().uuidString + "." + (url.pathExtension.isEmpty ? "mp4" : url.pathExtension)
        )
        var request = URLRequest(url: url)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        // Belt and braces: the session itself also refuses cellular data
        // while Wi-Fi-only is on (covers Wi-Fi dropping mid-download).
        let config = URLSessionConfiguration.default
        config.allowsCellularAccess = !CachePreferences.wifiOnly
        let session = URLSession(configuration: config)
        let task = session.downloadTask(with: request) { [weak self] temp, _, _ in
            defer { session.finishTasksAndInvalidate() }
            guard let temp else { return }
            try? FileManager.default.moveItem(at: temp, to: record.fileURL)
            Task { @MainActor in
                self?.records.append(record)
                self?.persist()
            }
        }
        task.resume()
    }

    func remove(_ record: DownloadRecord) {
        try? FileManager.default.removeItem(at: record.fileURL)
        records.removeAll { $0.id == record.id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: "downloads")
        }
    }
}

struct DownloadsView: View {
    @ObservedObject private var manager = DownloadManager.shared

    var body: some View {
        Group {
            if manager.records.isEmpty {
                EmptyHint(title: "还没有下载",
                          message: "在网盘或详情页长按视频可以下载，下载后没网也能看。")
            } else {
                List(manager.records) { record in
                    NavigationLink {
                        PlayerView(title: record.title,
                                   urlString: record.fileURL.absoluteString)
                    } label: {
                        HStack {
                            Image(systemName: "arrow.down.circle.fill")
                                .foregroundStyle(Theme.amber)
                            Text(record.title).lineLimit(2)
                        }
                    }
                    .listRowBackground(Color.clear)
                    #if !os(tvOS)
                    .swipeActions {
                        Button(role: .destructive) {
                            manager.remove(record)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                    #endif
                }
                #if !os(tvOS)
                .scrollContentBackground(.hidden)
                #endif
            }
        }
        .cinemaBackground()
        .navigationTitle("下载")
        .alert("无法下载", isPresented: Binding(
            get: { manager.blockedMessage != nil },
            set: { if !$0 { manager.blockedMessage = nil } }
        )) {
            Button("好") { manager.blockedMessage = nil }
        } message: {
            Text(manager.blockedMessage ?? "")
        }
    }
}
