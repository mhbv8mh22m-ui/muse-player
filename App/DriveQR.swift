import Foundation
import SwiftUI
import CoreImage

// MARK: - 网盘扫码登录（阿里云盘 / 夸克 / 115）
//
// 使用各网盘网页端公开的扫码登录接口（非官方开放平台），凭据只保存在本机。
// 接口可能随官方调整而失效，失效时界面会显示具体错误，可改用 AList/WebDAV。
// 百度网盘、123 云盘的扫码需要开放平台应用资质，暂未接入（见登录页说明）。

enum QRDriveProvider: String, CaseIterable, Identifiable {
    case aliyun = "阿里云盘"
    case quark = "夸克网盘"
    case pan115 = "115网盘"

    var id: String { rawValue }

    var kind: DriveKind {
        switch self {
        case .aliyun: return .aliyun
        case .quark: return .quark
        case .pan115: return .pan115
        }
    }

    var scanHint: String {
        switch self {
        case .aliyun: return "用阿里云盘 App「扫一扫」扫描"
        case .quark: return "用夸克 App「扫一扫」扫描"
        case .pan115: return "用 115 App「扫一扫」扫描（电视端登录，少互踢）"
        }
    }
}

struct QRChallenge {
    var provider: QRDriveProvider
    var qrContent: String
    var session: URLSession
    // 阿里云盘
    var t: String = ""
    var ck: String = ""
    // 夸克
    var token: String = ""
    // 115
    var uid: String = ""
    var time: String = ""
    var sign: String = ""
}

enum QRPollResult {
    case waiting(String)
    case done(DriveRecord)
    case expired(String)
}

enum QRDriveClient {
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        + "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36"

    // MARK: 通用 HTTP / JSON

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        return URLSession(configuration: config)
    }

    static func requestJSON(_ session: URLSession, _ urlString: String,
                            method: String = "GET",
                            query: [String: String] = [:],
                            jsonBody: [String: Any]? = nil,
                            formBody: [String: String]? = nil,
                            headers: [String: String] = [:]
    ) async throws -> ([String: Any], HTTPURLResponse?) {
        guard var components = URLComponents(string: urlString) else {
            throw PlayerError.badURL(urlString)
        }
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }
                .map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components.url else { throw PlayerError.badURL(urlString) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let jsonBody {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
        } else if let formBody {
            request.setValue("application/x-www-form-urlencoded",
                             forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(formBody
                .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0.value)" }
                .joined(separator: "&").utf8)
        }
        let (data, response) = try await session.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return (json, response as? HTTPURLResponse)
    }

    static func str(_ value: Any?) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }

    static func int64(_ value: Any?) -> Int64 {
        if let n = value as? NSNumber { return n.int64Value }
        return Int64(str(value)) ?? 0
    }

    // MARK: 凭据持久化（刷新 token / cookie 后写回，避免下次启动失效）

    static func latest(_ drive: DriveRecord) -> DriveRecord {
        guard let data = UserDefaults.standard.data(forKey: "drives"),
              let records = try? JSONDecoder().decode([DriveRecord].self, from: data),
              let found = records.first(where: { $0.id == drive.id }) else { return drive }
        return found
    }

    static func persist(_ drive: DriveRecord) {
        guard let data = UserDefaults.standard.data(forKey: "drives"),
              var records = try? JSONDecoder().decode([DriveRecord].self, from: data),
              let index = records.firstIndex(where: { $0.id == drive.id }) else { return }
        records[index] = drive
        if let encoded = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(encoded, forKey: "drives")
        }
    }

    /// 把新 cookie 合并进旧 cookie 串（同名覆盖）。
    static func mergeCookie(_ old: String, setCookieHeader: String?) -> String {
        guard let header = setCookieHeader, !header.isEmpty else { return old }
        var pairs: [(String, String)] = old.split(separator: ";").compactMap {
            let parts = $0.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            return (parts[0].trimmingCharacters(in: .whitespaces),
                    parts[1].trimmingCharacters(in: .whitespaces))
        }
        // Set-Cookie 可能含多个 cookie；只取每个 cookie 的 name=value 段。
        for chunk in header.components(separatedBy: ", ") {
            let first = chunk.split(separator: ";").first.map(String.init) ?? ""
            let parts = first.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            guard name.hasPrefix("__") || name.contains("pus") || name.contains("puus")
            else { continue }
            if let index = pairs.firstIndex(where: { $0.0 == name }) {
                pairs[index].1 = value
            } else {
                pairs.append((name, value))
            }
        }
        return pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "; ")
    }

    // MARK: 生成二维码

    static func makeChallenge(_ provider: QRDriveProvider) async throws -> QRChallenge {
        let session = makeSession()
        switch provider {
        case .aliyun:
            let (json, _) = try await requestJSON(
                session, "https://passport.aliyundrive.com/newlogin/qrcode/generate.do",
                query: ["appName": "aliyun_drive", "fromSite": "52"])
            let data = ((json["content"] as? [String: Any])?["data"] as? [String: Any]) ?? [:]
            let content = str(data["codeContent"])
            guard !content.isEmpty else {
                throw PlayerError.message("阿里云盘二维码生成失败，请稍后重试")
            }
            return QRChallenge(provider: provider, qrContent: content, session: session,
                               t: str(data["t"]), ck: str(data["ck"]))
        case .quark:
            let (json, _) = try await requestJSON(
                session, "https://uop.quark.cn/cas/ajax/getTokenForQrcodeLogin",
                query: ["client_id": "532", "v": "1.2",
                        "request_id": UUID().uuidString],
                headers: ["Referer": "https://pan.quark.cn/"])
            let members = ((json["data"] as? [String: Any])?["members"] as? [String: Any]) ?? [:]
            let token = str(members["token"])
            guard !token.isEmpty else {
                throw PlayerError.message("夸克二维码生成失败，请稍后重试")
            }
            let content = "https://su.quark.cn/4_eMHBJ?token=\(token)&client_id=532&ssb=weblogin"
            return QRChallenge(provider: provider, qrContent: content,
                               session: session, token: token)
        case .pan115:
            // tv 端登录，减少把手机/网页端挤下线。
            let (json, _) = try await requestJSON(
                session, "https://qrcodeapi.115.com/api/1.0/tv/1.0/token/")
            let data = (json["data"] as? [String: Any]) ?? [:]
            let uid = str(data["uid"])
            guard !uid.isEmpty else {
                throw PlayerError.message("115 二维码生成失败，请稍后重试")
            }
            let content = str(data["qrcode"]).isEmpty
                ? "https://115.com/scan/dg-\(uid)" : str(data["qrcode"])
            return QRChallenge(provider: provider, qrContent: content, session: session,
                               uid: uid, time: str(data["time"]), sign: str(data["sign"]))
        }
    }

    // MARK: 轮询扫码状态

    static func poll(_ challenge: QRChallenge) async throws -> QRPollResult {
        switch challenge.provider {
        case .aliyun: return try await pollAliyun(challenge)
        case .quark: return try await pollQuark(challenge)
        case .pan115: return try await poll115(challenge)
        }
    }

    /// 解析阿里云盘 bizExt（base64 JSON），取出登录结果。
    static func parseAliyunBizExt(_ bizExt: String) -> [String: Any]? {
        guard let data = Data(base64Encoded: bizExt,
                              options: .ignoreUnknownCharacters),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        if let result = json["pds_login_result"] as? [String: Any] { return result }
        if let text = json["pds_login_result"] as? String,
           let inner = (try? JSONSerialization.jsonObject(with: Data(text.utf8)))
               as? [String: Any] { return inner }
        return json
    }

    private static func pollAliyun(_ challenge: QRChallenge) async throws -> QRPollResult {
        let (json, _) = try await requestJSON(
            challenge.session,
            "https://passport.aliyundrive.com/newlogin/qrcode/query.do",
            query: ["appName": "aliyun_drive", "fromSite": "52",
                    "t": challenge.t, "ck": challenge.ck])
        let data = ((json["content"] as? [String: Any])?["data"] as? [String: Any]) ?? [:]
        switch str(data["qrCodeStatus"]) {
        case "NEW":
            return .waiting("等待扫码…")
        case "SCANED", "SCANNED":
            return .waiting("已扫码，请在手机上确认登录")
        case "CONFIRMED":
            guard let result = parseAliyunBizExt(str(data["bizExt"])),
                  !str(result["refreshToken"]).isEmpty else {
                throw PlayerError.message("阿里云盘登录结果解析失败，请重新扫码")
            }
            let nick = str(result["nickName"]).isEmpty
                ? str(result["userName"]) : str(result["nickName"])
            var record = DriveRecord(
                name: nick.isEmpty ? "阿里云盘" : "阿里云盘 · \(nick)",
                kind: .aliyun, baseURL: "https://www.aliyundrive.com",
                username: nick)
            record.token = str(result["accessToken"])
            record.refreshToken = str(result["refreshToken"])
            record.driveId = str(result["defaultDriveId"])
            return .done(record)
        case "EXPIRED", "CANCELED", "CANCELLED":
            return .expired("二维码已过期，请刷新")
        default:
            return .waiting("等待扫码…")
        }
    }

    private static func pollQuark(_ challenge: QRChallenge) async throws -> QRPollResult {
        let (json, _) = try await requestJSON(
            challenge.session,
            "https://uop.quark.cn/cas/ajax/getServiceTicketByQrcodeToken",
            query: ["client_id": "532", "v": "1.2", "token": challenge.token,
                    "request_id": UUID().uuidString],
            headers: ["Referer": "https://pan.quark.cn/"])
        let members = ((json["data"] as? [String: Any])?["members"] as? [String: Any]) ?? [:]
        let ticket = str(members["service_ticket"])
        guard (json["status"] as? NSNumber)?.intValue == 2000000, !ticket.isEmpty else {
            return .waiting("等待扫码确认…")
        }
        // 用 ticket 换取登录 Cookie（同一 session 收集 Set-Cookie）。
        _ = try await requestJSON(
            challenge.session, "https://pan.quark.cn/account/info",
            query: ["st": ticket, "lw": "scan"],
            headers: ["Referer": "https://pan.quark.cn/"])
        var seen: [String: String] = [:]
        for host in ["https://pan.quark.cn", "https://drive-pc.quark.cn",
                     "https://uop.quark.cn"] {
            if let url = URL(string: host),
               let cookies = challenge.session.configuration.httpCookieStorage?
                   .cookies(for: url) {
                for cookie in cookies { seen[cookie.name] = cookie.value }
            }
        }
        let cookie = seen.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
        guard cookie.contains("__pus") || cookie.contains("__puus") else {
            throw PlayerError.message("夸克登录未拿到 Cookie，请重新扫码")
        }
        var record = DriveRecord(name: "夸克网盘", kind: .quark,
                                 baseURL: "https://pan.quark.cn")
        record.cookie = cookie
        return .done(record)
    }

    /// 115 扫码状态码含义：0 等待、1 已扫、2 已确认、-1 过期、-2 取消。
    static func pan115StatusText(_ status: Int) -> String {
        switch status {
        case 0: return "等待扫码…"
        case 1: return "已扫码，请在手机上确认登录"
        case 2: return "登录成功"
        case -1: return "二维码已过期，请刷新"
        case -2: return "已取消扫码，请刷新"
        default: return "等待扫码…"
        }
    }

    private static func poll115(_ challenge: QRChallenge) async throws -> QRPollResult {
        let (json, _) = try await requestJSON(
            challenge.session, "https://qrcodeapi.115.com/get/status/",
            query: ["uid": challenge.uid, "time": challenge.time,
                    "sign": challenge.sign,
                    "_": String(Int(Date().timeIntervalSince1970 * 1000))])
        let data = (json["data"] as? [String: Any]) ?? [:]
        let status = (data["status"] as? NSNumber)?.intValue ?? 0
        switch status {
        case 2:
            let (result, _) = try await requestJSON(
                challenge.session,
                "https://passportapi.115.com/app/1.0/tv/1.0/login/qrcode/",
                method: "POST",
                formBody: ["app": "tv", "account": challenge.uid])
            let resultData = (result["data"] as? [String: Any]) ?? [:]
            let cookieDict = (resultData["cookie"] as? [String: Any]) ?? [:]
            let order = ["UID", "CID", "SEID", "KID"]
            let cookie = order.compactMap { key -> String? in
                let value = str(cookieDict[key])
                return value.isEmpty ? nil : "\(key)=\(value)"
            }.joined(separator: "; ")
            guard cookie.contains("UID="), cookie.contains("SEID=") else {
                let message = str(result["message"]).isEmpty
                    ? str(result["error"]) : str(result["message"])
                throw PlayerError.message(message.isEmpty
                    ? "115 登录结果解析失败，请重新扫码" : message)
            }
            let userName = str(resultData["user_name"])
            var record = DriveRecord(
                name: userName.isEmpty ? "115网盘" : "115网盘 · \(userName)",
                kind: .pan115, baseURL: "https://115.com", username: userName)
            record.cookie = cookie
            return .done(record)
        case -1, -2:
            return .expired(pan115StatusText(status))
        default:
            return .waiting(pan115StatusText(status))
        }
    }

    // MARK: 文件列表 / 播放

    static func list(_ drive: DriveRecord, path: String) async throws -> [DriveItem] {
        let drive = latest(drive)
        switch drive.kind {
        case .aliyun: return try await aliyunList(drive, parent: path)
        case .quark: return try await quarkList(drive, parent: path)
        case .pan115: return try await pan115List(drive, parent: path)
        default: throw PlayerError.message("该网盘不支持扫码登录浏览")
        }
    }

    static func playInfo(_ drive: DriveRecord,
                         item: DriveItem) async throws -> (String, [String: String]) {
        let drive = latest(drive)
        switch drive.kind {
        case .aliyun: return try await aliyunPlay(drive, item: item)
        case .quark: return try await quarkPlay(drive, item: item)
        case .pan115: return try await pan115Play(drive, item: item)
        default: throw PlayerError.message("该网盘不支持扫码登录播放")
        }
    }

    // MARK: 阿里云盘文件

    private static func aliyunHeaders(_ drive: DriveRecord) -> [String: String] {
        ["Authorization": "Bearer \(drive.token)",
         "Referer": "https://www.aliyundrive.com/",
         "Origin": "https://www.aliyundrive.com"]
    }

    private static func aliyunRefresh(_ drive: DriveRecord) async throws -> DriveRecord {
        guard let refresh = drive.refreshToken, !refresh.isEmpty else {
            throw PlayerError.message("阿里云盘登录已过期，请重新扫码")
        }
        let (json, _) = try await requestJSON(
            makeSession(), "https://auth.aliyundrive.com/v2/account/token",
            method: "POST",
            jsonBody: ["refresh_token": refresh, "grant_type": "refresh_token"])
        guard !str(json["access_token"]).isEmpty else {
            throw PlayerError.message("阿里云盘登录已过期，请重新扫码")
        }
        var updated = drive
        updated.token = str(json["access_token"])
        if !str(json["refresh_token"]).isEmpty {
            updated.refreshToken = str(json["refresh_token"])
        }
        if !str(json["default_drive_id"]).isEmpty {
            updated.driveId = str(json["default_drive_id"])
        }
        persist(updated)
        return updated
    }

    private static func aliyunJSON(_ drive: DriveRecord, _ url: String,
                                   body: [String: Any],
                                   retry: Bool = true) async throws -> [String: Any] {
        let (json, response) = try await requestJSON(
            makeSession(), url, method: "POST", jsonBody: body,
            headers: aliyunHeaders(drive))
        let code = str(json["code"])
        if retry, response?.statusCode == 401
            || code.contains("TokenExpired") || code.contains("AccessTokenInvalid") {
            let refreshed = try await aliyunRefresh(drive)
            return try await aliyunJSON(refreshed, url, body: body, retry: false)
        }
        if !code.isEmpty {
            throw PlayerError.message(str(json["message"]).isEmpty
                ? "阿里云盘请求失败（\(code)）" : str(json["message"]))
        }
        return json
    }

    private static func aliyunDriveId(_ drive: DriveRecord) async throws -> String {
        if let id = drive.driveId, !id.isEmpty { return id }
        let json = try await aliyunJSON(
            drive, "https://api.aliyundrive.com/adrive/v1.0/user/getDriveInfo", body: [:])
        let id = str(json["default_drive_id"])
        guard !id.isEmpty else {
            throw PlayerError.message("未获取到阿里云盘空间，请重新扫码")
        }
        var updated = drive
        updated.driveId = id
        persist(updated)
        return id
    }

    private static func aliyunList(_ drive: DriveRecord,
                                   parent: String) async throws -> [DriveItem] {
        let driveId = try await aliyunDriveId(drive)
        var items: [DriveItem] = []
        var marker = ""
        repeat {
            var body: [String: Any] = [
                "drive_id": driveId,
                "parent_file_id": parent == "/" ? "root" : parent,
                "limit": 100,
                "order_by": "updated_at",
                "order_direction": "DESC",
                "fields": "*",
            ]
            if !marker.isEmpty { body["marker"] = marker }
            let json = try await aliyunJSON(
                drive, "https://api.aliyundrive.com/adrive/v3/file/list", body: body)
            for entry in (json["items"] as? [[String: Any]]) ?? [] {
                let name = str(entry["name"])
                guard !name.isEmpty else { continue }
                items.append(DriveItem(
                    name: name, path: str(entry["file_id"]),
                    isDirectory: str(entry["type"]) == "folder",
                    size: int64(entry["size"])))
            }
            marker = str(json["next_marker"])
        } while !marker.isEmpty
        return items
    }

    private static func aliyunPlay(_ drive: DriveRecord,
                                   item: DriveItem) async throws -> (String, [String: String]) {
        let driveId = try await aliyunDriveId(drive)
        let json = try await aliyunJSON(
            drive, "https://api.aliyundrive.com/v2/file/get_download_url",
            body: ["drive_id": driveId, "file_id": item.path, "expire_sec": 14400])
        let url = str(json["url"])
        guard !url.isEmpty else { throw PlayerError.emptyResponse }
        return (url, ["Referer": "https://www.aliyundrive.com/",
                      "User-Agent": userAgent])
    }

    // MARK: 夸克文件

    private static func quarkHeaders(_ drive: DriveRecord) -> [String: String] {
        ["Cookie": drive.cookie ?? "",
         "Referer": "https://pan.quark.cn/",
         "Origin": "https://pan.quark.cn"]
    }

    private static func quarkJSON(_ drive: DriveRecord, _ url: String,
                                  method: String = "GET",
                                  query: [String: String] = [:],
                                  body: [String: Any]? = nil) async throws -> [String: Any] {
        var query = query
        query["pr"] = "ucpro"
        query["fr"] = "pc"
        let (json, response) = try await requestJSON(
            makeSession(), url, method: method, query: query, jsonBody: body,
            headers: quarkHeaders(drive))
        // __puus 会滚动刷新，写回保存。
        if let setCookie = response?.value(forHTTPHeaderField: "Set-Cookie"),
           setCookie.contains("__puus") {
            var updated = drive
            updated.cookie = mergeCookie(drive.cookie ?? "", setCookieHeader: setCookie)
            persist(updated)
        }
        if let code = (json["code"] as? NSNumber)?.intValue, code != 0 {
            throw PlayerError.message(str(json["message"]).isEmpty
                ? "夸克请求失败（\(code)），可能登录已过期，请重新扫码"
                : str(json["message"]))
        }
        return json
    }

    private static func quarkList(_ drive: DriveRecord,
                                  parent: String) async throws -> [DriveItem] {
        var items: [DriveItem] = []
        var page = 1
        var total = Int.max
        while items.count < total {
            let json = try await quarkJSON(
                drive, "https://drive-pc.quark.cn/1/clouddrive/file/sort",
                query: ["pdir_fid": parent == "/" ? "0" : parent,
                        "_page": String(page), "_size": "100",
                        "_fetch_total": "1", "_fetch_sub_dirs": "0",
                        "_sort": "file_type:asc,updated_at:desc"])
            let data = (json["data"] as? [String: Any]) ?? [:]
            let metadata = (json["metadata"] as? [String: Any]) ?? [:]
            total = (metadata["_total"] as? NSNumber)?.intValue ?? 0
            let list = (data["list"] as? [[String: Any]]) ?? []
            if list.isEmpty { break }
            for entry in list {
                let name = str(entry["file_name"])
                guard !name.isEmpty else { continue }
                items.append(DriveItem(
                    name: name, path: str(entry["fid"]),
                    isDirectory: (entry["dir"] as? NSNumber)?.boolValue ?? false,
                    size: int64(entry["size"])))
            }
            page += 1
        }
        return items
    }

    private static func quarkPlay(_ drive: DriveRecord,
                                  item: DriveItem) async throws -> (String, [String: String]) {
        let json = try await quarkJSON(
            drive, "https://drive-pc.quark.cn/1/clouddrive/file/download",
            method: "POST", body: ["fids": [item.path]])
        let first = ((json["data"] as? [[String: Any]]) ?? []).first ?? [:]
        let url = str(first["download_url"])
        guard !url.isEmpty else { throw PlayerError.emptyResponse }
        return (url, ["Cookie": drive.cookie ?? "",
                      "Referer": "https://pan.quark.cn/",
                      "User-Agent": userAgent])
    }

    // MARK: 115 文件

    private static func pan115Headers(_ drive: DriveRecord) -> [String: String] {
        ["Cookie": drive.cookie ?? "", "Referer": "https://115.com/"]
    }

    private static func pan115JSON(_ drive: DriveRecord, _ url: String,
                                   query: [String: String]) async throws -> [String: Any] {
        let (json, _) = try await requestJSON(
            makeSession(), url, query: query, headers: pan115Headers(drive))
        let state = str(json["state"])
        if state == "0" || state == "false" {
            let message = str(json["error"]).isEmpty
                ? str(json["message"]) : str(json["error"])
            throw PlayerError.message(message.isEmpty
                ? "115 请求失败，可能登录已过期，请重新扫码" : message)
        }
        return json
    }

    private static func pan115List(_ drive: DriveRecord,
                                   parent: String) async throws -> [DriveItem] {
        var items: [DriveItem] = []
        var offset = 0
        var total = Int.max
        while items.count < total {
            let json = try await pan115JSON(
                drive, "https://webapi.115.com/files",
                query: ["aid": "1", "cid": parent == "/" ? "0" : parent,
                        "o": "user_ptime", "asc": "0",
                        "offset": String(offset), "show_dir": "1",
                        "limit": "200", "snap": "0", "natsort": "1",
                        "format": "json"])
            total = (json["count"] as? NSNumber)?.intValue ?? 0
            let list = (json["data"] as? [[String: Any]]) ?? []
            if list.isEmpty { break }
            for entry in list {
                let name = str(entry["n"])
                guard !name.isEmpty else { continue }
                let pickCode = str(entry["pc"])
                let isDirectory = pickCode.isEmpty
                items.append(DriveItem(
                    name: name,
                    path: isDirectory ? str(entry["cid"]) : str(entry["fid"]),
                    isDirectory: isDirectory,
                    size: int64(entry["s"]),
                    pickCode: pickCode.isEmpty ? nil : pickCode))
            }
            offset += list.count
        }
        return items
    }

    private static func pan115Play(_ drive: DriveRecord,
                                   item: DriveItem) async throws -> (String, [String: String]) {
        guard let pickCode = item.pickCode, !pickCode.isEmpty else {
            throw PlayerError.message("该文件缺少 115 提取码，无法播放")
        }
        let json = try await pan115JSON(
            drive, "https://webapi.115.com/files/download",
            query: ["pickcode": pickCode])
        let data = (json["data"] as? [String: Any]) ?? [:]
        let url = [str(json["file_url"]), str(json["url"]),
                   str(data["file_url"]), str(data["url"])]
            .first { !$0.isEmpty } ?? ""
        guard !url.isEmpty else { throw PlayerError.emptyResponse }
        return (url, ["Cookie": drive.cookie ?? "",
                      "Referer": "https://115.com/",
                      "User-Agent": userAgent])
    }
}

// MARK: - 二维码图片

struct QRCodeImageView: View {
    let content: String

    var body: some View {
        if let image = Self.makeImage(content) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "qrcode")
                .font(.largeTitle)
        }
    }

    static func makeImage(_ content: String) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(content.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}

// MARK: - 扫码登录页

struct QRDriveLoginView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var provider: QRDriveProvider = .aliyun
    @State private var challenge: QRChallenge?
    @State private var statusText = "正在生成二维码…"
    @State private var errorText: String?
    @State private var expired = false
    @State private var pendingRecord: DriveRecord?
    @State private var generation = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Picker("网盘", selection: $provider) {
                    ForEach(QRDriveProvider.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                ZStack {
                    RoundedRectangle(cornerRadius: 20)
                        .fill(.white)
                        .frame(width: 260, height: 260)
                    if let challenge {
                        QRCodeImageView(content: challenge.qrContent)
                            .frame(width: 232, height: 232)
                            .opacity(expired ? 0.25 : 1)
                    } else {
                        ProgressView()
                    }
                    if expired {
                        Button("刷新二维码") { generation += 1 }
                            .buttonStyle(.borderedProminent)
                    }
                }

                Text(provider.scanHint).font(.headline)
                Text(statusText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let errorText {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
                if let pendingRecord {
                    Text("已拿到登录凭据，但读取文件列表失败。可以先保存，稍后在网盘页重试；若一直失败请重新扫码。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("仍保存 \(pendingRecord.name)") {
                        save(pendingRecord)
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("换一个二维码") { generation += 1 }
                    .buttonStyle(.droplet)

                VStack(alignment: .leading, spacing: 6) {
                    Text("说明").font(.subheadline.bold()).foregroundStyle(Theme.amber)
                    Text("二维码显示在电视/Mac 上、用手机扫最方便；只有一台手机时，可截图后在官方 App 里识别相册二维码（部分 App 支持）。登录凭据只保存在本机。")
                    Text("百度网盘、123 云盘：官方扫码需要开放平台应用资质，暂未接入；可通过 AList / WebDAV 挂载后浏览播放。")
                    Text("扫码接口为各网盘网页端接口，可能随官方调整失效；失效时请改用 AList / WebDAV。")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .glassCard(cornerRadius: 16)
            }
            .padding()
        }
        .cinemaBackground()
        .navigationTitle("网盘扫码登录")
        .task(id: "\(provider.rawValue)-\(generation)") { await run() }
    }

    private func run() async {
        challenge = nil
        errorText = nil
        expired = false
        pendingRecord = nil
        statusText = "正在生成二维码…"
        do {
            let current = try await QRDriveClient.makeChallenge(provider)
            guard !Task.isCancelled else { return }
            challenge = current
            statusText = "等待扫码…"
            while !Task.isCancelled {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                switch try await QRDriveClient.poll(current) {
                case .waiting(let text):
                    statusText = text
                case .expired(let text):
                    statusText = text
                    expired = true
                    return
                case .done(let record):
                    statusText = "登录成功，正在读取文件…"
                    do {
                        _ = try await QRDriveClient.list(record, path: "/")
                        save(record)
                    } catch {
                        errorText = "读取文件失败：\(error.localizedDescription)"
                        pendingRecord = record
                    }
                    return
                }
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled {
                errorText = error.localizedDescription
                expired = true
            }
        }
    }

    private func save(_ record: DriveRecord) {
        // 同一网盘重新扫码时更新旧记录，避免重复。
        if let index = store.drives.firstIndex(where: { $0.kind == record.kind }) {
            var updated = record
            updated.id = store.drives[index].id
            store.drives[index] = updated
        } else {
            store.drives.append(record)
        }
        dismiss()
    }
}
