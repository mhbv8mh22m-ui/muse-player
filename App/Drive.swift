import Foundation
import SwiftUI

// MARK: - Cloud drive (AList / WebDAV)
//
// TVBox-style netdisk browsing: connect an AList server (which itself can
// mount 夸克/UC/阿里云盘/115 etc.) or any WebDAV server, browse folders,
// and play video files directly. Credentials stay on-device.

enum DriveKind: String, Codable, CaseIterable {
    case alist = "AList"
    case webdav = "WebDAV"
    case aliyun = "阿里云盘"
    case quark = "夸克网盘"
    case pan115 = "115网盘"

    var isQRLogin: Bool { self == .aliyun || self == .quark || self == .pan115 }
}

struct DriveRecord: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var kind: DriveKind
    var baseURL: String
    var username: String = ""
    var password: String = ""
    var token: String = ""
    // 扫码登录凭据（可选字段，兼容旧版本已保存的记录）
    var cookie: String?
    var refreshToken: String?
    var driveId: String?
}

struct DriveItem: Identifiable, Hashable {
    var name: String
    var path: String
    var isDirectory: Bool
    var size: Int64 = 0
    var pickCode: String? = nil

    var id: String { path }

    var isVideo: Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ["mp4", "mkv", "mov", "m4v", "avi", "ts", "m3u8", "flv", "wmv", "webm"]
            .contains(ext)
    }

    var sizeText: String {
        guard size > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

enum DriveClient {
    static func list(_ drive: DriveRecord, path: String) async throws -> [DriveItem] {
        switch drive.kind {
        case .alist: return try await alistList(drive, path: path)
        case .webdav: return try await webdavList(drive, path: path)
        case .aliyun, .quark, .pan115:
            return try await QRDriveClient.list(drive, path: path)
        }
    }

    /// Returns (playURL, headers) for a file.
    static func playInfo(_ drive: DriveRecord, item: DriveItem) async throws -> (String, [String: String]) {
        switch drive.kind {
        case .alist:
            let raw = try await alistRawURL(drive, path: item.path)
            return (raw, [:])
        case .webdav:
            let url = drive.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                + item.path
            return (url, ["Authorization": basicAuth(drive)])
        case .aliyun, .quark, .pan115:
            return try await QRDriveClient.playInfo(drive, item: item)
        }
    }

    private static func basicAuth(_ drive: DriveRecord) -> String {
        let raw = "\(drive.username):\(drive.password)"
        return "Basic " + Data(raw.utf8).base64EncodedString()
    }

    // MARK: AList

    private static func alistRequest(_ drive: DriveRecord, endpoint: String,
                                     body: [String: Any]) async throws -> [String: Any] {
        var base = drive.baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + endpoint) else { throw PlayerError.badURL(base) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !drive.token.isEmpty {
            request.setValue(drive.token, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await SharedHTTP.session.data(for: request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlayerError.emptyResponse
        }
        if let code = json["code"] as? Int, code != 200 {
            throw PlayerError.message((json["message"] as? String) ?? "AList 请求失败 (\(code))")
        }
        return json
    }

    static func alistLogin(_ drive: DriveRecord) async throws -> String {
        let json = try await alistRequest(drive, endpoint: "/api/auth/login",
                                          body: ["username": drive.username,
                                                 "password": drive.password])
        let data = json["data"] as? [String: Any]
        return (data?["token"] as? String) ?? ""
    }

    private static func alistList(_ drive: DriveRecord, path: String) async throws -> [DriveItem] {
        let json = try await alistRequest(drive, endpoint: "/api/fs/list",
                                          body: ["path": path, "password": "",
                                                 "page": 1, "per_page": 0, "refresh": false])
        let data = json["data"] as? [String: Any]
        let content = (data?["content"] as? [[String: Any]]) ?? []
        return content.compactMap { entry in
            guard let name = entry["name"] as? String else { return nil }
            let isDir = (entry["is_dir"] as? Bool) ?? false
            let size = (entry["size"] as? NSNumber)?.int64Value ?? 0
            let childPath = (path == "/" ? "" : path) + "/" + name
            return DriveItem(name: name, path: childPath, isDirectory: isDir, size: size)
        }
    }

    private static func alistRawURL(_ drive: DriveRecord, path: String) async throws -> String {
        let json = try await alistRequest(drive, endpoint: "/api/fs/get",
                                          body: ["path": path, "password": ""])
        let data = json["data"] as? [String: Any]
        guard let raw = data?["raw_url"] as? String, !raw.isEmpty else {
            throw PlayerError.emptyResponse
        }
        return raw
    }

    // MARK: WebDAV

    private static func webdavList(_ drive: DriveRecord, path: String) async throws -> [DriveItem] {
        var base = drive.baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        guard let url = URL(string: base + encodedPath) else { throw PlayerError.badURL(base) }
        var request = URLRequest(url: url)
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        if !drive.username.isEmpty {
            request.setValue(basicAuth(drive), forHTTPHeaderField: "Authorization")
        }
        request.httpBody = Data("""
        <?xml version="1.0"?><propfind xmlns="DAV:"><prop><displayname/><resourcetype/><getcontentlength/></prop></propfind>
        """.utf8)
        let (data, response) = try await SharedHTTP.session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw PlayerError.message("WebDAV 请求失败 (\(http.statusCode))，请检查地址和账号")
        }
        return WebDAVParser.parse(data, requestPath: path)
    }
}

enum WebDAVParser {
    static func parse(_ data: Data, requestPath: String) -> [DriveItem] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.items.filter { item in
            // Drop the directory itself (first entry / same path).
            let normalized = item.path.hasSuffix("/") ? String(item.path.dropLast()) : item.path
            let request = requestPath.hasSuffix("/") && requestPath.count > 1
                ? String(requestPath.dropLast()) : requestPath
            return normalized != request && !item.name.isEmpty
        }
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var items: [DriveItem] = []
        private var current: [String: String] = [:]
        private var element = ""
        private var isCollection = false

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            element = elementName.components(separatedBy: ":").last ?? elementName
            if element == "response" { current = [:]; isCollection = false }
            if element == "collection" { isCollection = true }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            current[element, default: ""] += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?) {
            let name = elementName.components(separatedBy: ":").last ?? elementName
            guard name == "response", let href = current["href"] else { return }
            let decoded = href.removingPercentEncoding ?? href
            let trimmed = decoded.hasSuffix("/") ? String(decoded.dropLast()) : decoded
            let display = current["displayname"]?.trimmingCharacters(in: .whitespaces)
            let fileName = (display?.isEmpty == false) ? display! : (trimmed as NSString).lastPathComponent
            let size = Int64(current["getcontentlength"]?
                .trimmingCharacters(in: .whitespaces) ?? "") ?? 0
            items.append(DriveItem(name: fileName, path: decoded,
                                   isDirectory: isCollection, size: size))
        }
    }
}

// MARK: - Views

struct DriveListView: View {
    @EnvironmentObject private var store: Store
    @State private var showingAdd = false
    @State private var showingQRLogin = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if store.drives.isEmpty {
                        EmptyHint(
                            title: "还没有网盘",
                            message: "阿里云盘、夸克、115 可直接扫码登录；也可添加 AList 或 WebDAV 网盘浏览播放里面的视频。"
                        )
                    }
                    Button {
                        showingQRLogin = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "qrcode.viewfinder")
                            Text("扫码登录网盘（阿里云盘 / 夸克 / 115）")
                                .fontWeight(.semibold)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                        }
                        .foregroundStyle(Theme.amber)
                        .padding(14)
                        .background(Color.black.opacity(0.04),
                                    in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(Theme.amber.opacity(0.35)))
                    }
                    .buttonStyle(.droplet)
                    ForEach(store.drives) { drive in
                        NavigationLink {
                            DriveBrowseView(drive: drive, path: "/")
                        } label: {
                            HStack(spacing: 14) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(Theme.amberGradient)
                                        .frame(width: 48, height: 48)
                                    Image(systemName: "externaldrive.fill")
                                        .foregroundStyle(.black)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(drive.name).font(.headline)
                                    Text(drive.kind.isQRLogin
                                         ? "\(drive.kind.rawValue) · 扫码登录"
                                         : "\(drive.kind.rawValue) · \(drive.baseURL)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(14)
                            .background(Color.black.opacity(0.04),
                                        in: RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16)
                                .strokeBorder(Color.black.opacity(0.05)))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                store.drives.removeAll { $0.id == drive.id }
                            } label: {
                                Label("删除网盘", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding()
            }
            .cinemaBackground()
            .navigationTitle("网盘")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingAdd = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingAdd) {
                AddDriveView()
            }
            .sheet(isPresented: $showingQRLogin) {
                NavigationStack { QRDriveLoginView() }
            }
        }
    }
}

struct AddDriveView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind: DriveKind = .alist
    @State private var baseURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var errorText: String?
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            Form {
                Section("类型") {
                    Picker("类型", selection: $kind) {
                        ForEach([DriveKind.alist, .webdav], id: \.self) { value in
                            Text(value.rawValue).tag(value)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Section("服务器") {
                    TextField("名称（可选）", text: $name)
                    TextField(kind == .alist ? "AList 地址，如 https://alist.example.com"
                                             : "WebDAV 地址，如 https://dav.example.com/dav",
                              text: $baseURL)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    TextField("账号（可选）", text: $username)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    SecureField("密码（可选）", text: $password)
                }
                if let errorText {
                    Section {
                        Text(errorText).foregroundStyle(.red)
                    }
                }
                Section {
                    Text("账号密码只保存在本机。阿里云盘、夸克、115 也可在网盘页直接扫码登录；AList 可挂载更多网盘。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("添加网盘")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "连接中…" : "保存") {
                        Task { await save() }
                    }
                    .disabled(baseURL.isEmpty || isSaving)
                }
            }
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        var drive = DriveRecord(
            name: name.isEmpty ? (URL(string: baseURL)?.host ?? "网盘") : name,
            kind: kind, baseURL: baseURL.trimmingCharacters(in: .whitespaces),
            username: username, password: password
        )
        do {
            if kind == .alist, !username.isEmpty {
                drive.token = try await DriveClient.alistLogin(drive)
            }
            _ = try await DriveClient.list(drive, path: "/")
            store.drives.append(drive)
            dismiss()
        } catch {
            errorText = "连接失败：\(error.localizedDescription)"
        }
    }
}

struct DriveBrowseView: View {
    let drive: DriveRecord
    let path: String
    var title: String? = nil

    @State private var items: [DriveItem] = []
    @State private var errorText: String?
    @State private var isLoading = true

    var body: some View {
        List {
            if isLoading {
                HStack { Spacer(); ProgressView(); Spacer() }
                    .listRowBackground(Color.clear)
            } else if let errorText {
                Text(errorText).foregroundStyle(.red)
                    .listRowBackground(Color.clear)
            } else if items.isEmpty {
                EmptyHint(title: "空文件夹", message: "这个目录里没有文件。")
                    .listRowBackground(Color.clear)
            }
            ForEach(items) { item in
                if item.isDirectory {
                    NavigationLink {
                        DriveBrowseView(drive: drive, path: item.path, title: item.name)
                    } label: {
                        row(item, icon: "folder.fill", tint: Theme.amber)
                    }
                    .listRowBackground(Color.clear)
                } else if item.isVideo {
                    NavigationLink {
                        DrivePlayView(drive: drive, item: item)
                    } label: {
                        row(item, icon: "play.rectangle.fill", tint: .white)
                    }
                    .listRowBackground(Color.clear)
                } else {
                    row(item, icon: "doc", tint: .secondary)
                        .listRowBackground(Color.clear)
                }
            }
        }
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .cinemaBackground()
        .navigationTitle(title ?? (path == "/" ? drive.name : (path as NSString).lastPathComponent))
        .task { await load() }
    }

    private func row(_ item: DriveItem, icon: String, tint: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(2)
                if !item.sizeText.isEmpty {
                    Text(item.sizeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func load() async {
        do {
            items = try await DriveClient.list(drive, path: path)
                .sorted { ($0.isDirectory ? 0 : 1, $0.name) < ($1.isDirectory ? 0 : 1, $1.name) }
        } catch {
            errorText = "加载失败：\(error.localizedDescription)"
        }
        isLoading = false
    }
}

struct DrivePlayView: View {
    let drive: DriveRecord
    let item: DriveItem

    @State private var playURL: String?
    @State private var headers: [String: String] = [:]
    @State private var errorText: String?

    var body: some View {
        Group {
            if let playURL {
                PlayerView(title: item.name, urlString: playURL, headers: headers)
            } else if let errorText {
                EmptyHint(title: "无法播放", message: errorText)
                    .cinemaBackground()
            } else {
                ProgressView("正在获取播放地址…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .cinemaBackground()
            }
        }
        .task {
            do {
                let info = try await DriveClient.playInfo(drive, item: item)
                playURL = info.0
                headers = info.1
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}
