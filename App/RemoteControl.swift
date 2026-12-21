import Foundation
import Network
import SwiftUI

// MARK: - 手机遥控电视
//
// 同一 Wi-Fi 下的简单 HTTP 控制（未真机验证，协议本身很直白）：
// - 接收端（电视/任意设备）：在本机 18080 端口监听，收到
//   GET /cmd?action=play|pause|toggle|seek&value=±秒|volume&value=0~1
//   就作用到当前正在播放的 AVPlayer（PlayerView 注册了处理器）。
//   没在播放时返回 {"ok":false,...}，不假装成功。
// - 发送端（手机）：填电视的局域网 IP，点按钮发同样的请求。
// VLC 内核播放时暂不支持遥控（处理器只挂在 AVPlayer 路径）。

enum RemoteCommand: Equatable {
    case play, pause, toggle
    case seek(Double)
    case volume(Double)

    /// 解析 "/cmd?action=seek&value=-10" 这样的请求路径（可单测）。
    static func parse(path: String) -> RemoteCommand? {
        guard let components = URLComponents(string: path),
              components.path == "/cmd" else { return nil }
        let query = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") })
        switch query["action"] {
        case "play": return .play
        case "pause": return .pause
        case "toggle": return .toggle
        case "seek":
            guard let value = query["value"].flatMap(Double.init)
            else { return nil }
            return .seek(value)
        case "volume":
            guard let value = query["value"].flatMap(Double.init)
            else { return nil }
            return .volume(min(max(value, 0), 1))
        default: return nil
        }
    }

    var path: String {
        switch self {
        case .play: return "/cmd?action=play"
        case .pause: return "/cmd?action=pause"
        case .toggle: return "/cmd?action=toggle"
        case .seek(let value): return "/cmd?action=seek&value=\(value)"
        case .volume(let value): return "/cmd?action=volume&value=\(value)"
        }
    }
}

@MainActor
final class RemoteReceiver: ObservableObject {
    static let shared = RemoteReceiver()
    static let port: UInt16 = 18080

    @Published var isListening = false
    @Published var lastCommandText = ""
    /// PlayerView 注册：返回 true 表示已作用到播放器。
    var handler: ((RemoteCommand) -> Bool)?

    private var listener: NWListener?

    private init() {}

    func start() {
        guard listener == nil,
              let port = NWEndpoint.Port(rawValue: Self.port),
              let listener = try? NWListener(using: .tcp, on: port)
        else { return }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                self?.isListening = (state == .ready)
                if case .failed = state { self?.listener = nil }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1,
                               maximumLength: 4096) { data, _, _, _ in
                Task { @MainActor in
                    self?.handle(data: data, connection: connection)
                }
            }
        }
        listener.start(queue: .main)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isListening = false
    }

    private func handle(data: Data?, connection: NWConnection) {
        let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        // 请求行：GET /cmd?action=play HTTP/1.1
        let path = text.split(separator: " ").dropFirst().first
            .map(String.init) ?? ""
        var ok = false
        var message = "未知指令"
        if let command = RemoteCommand.parse(path: path) {
            if let handler {
                ok = handler(command)
                message = ok ? "已执行" : "播放器没能执行"
            } else {
                message = "电视上现在没有正在播放的视频，先打开一部再遥控"
            }
            lastCommandText = "\(path) → \(message)"
        }
        let body = "{\"ok\":\(ok),\"message\":\"\(message)\"}"
        let response = "HTTP/1.1 \(ok ? 200 : 409) OK\r\n"
            + "Content-Type: application/json\r\n"
            + "Content-Length: \(body.utf8.count)\r\n"
            + "Connection: close\r\n\r\n" + body
        connection.send(content: Data(response.utf8),
                        completion: .contentProcessed { _ in
                            connection.cancel()
                        })
    }

    /// 本机局域网 IPv4（给用户填到手机上看的）。
    static func localIPAddress() -> String? {
        var address: String?
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces
        else { return nil }
        defer { freeifaddrs(interfaces) }
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let flags = Int32(current.pointee.ifa_flags)
            if let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET),
               flags & IFF_LOOPBACK == 0,
               flags & IFF_UP != 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                               &host, socklen_t(host.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    address = String(cString: host)
                    break
                }
            }
            pointer = current.pointee.ifa_next
        }
        return address
    }
}

enum RemoteSender {
    static func send(_ command: RemoteCommand, host: String) async throws -> String {
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        guard let url = URL(
            string: "http://\(trimmed):\(RemoteReceiver.port)\(command.path)")
        else { throw PlayerError.badURL(trimmed) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        let (data, _) = try await URLSession.shared.data(for: request)
        if let json = try? JSONSerialization.jsonObject(with: data)
            as? [String: Any],
           let message = json["message"] as? String {
            return message
        }
        return "已发送"
    }
}

struct RemoteControlView: View {
    @ObservedObject private var receiver = RemoteReceiver.shared
    @AppStorage("remoteTVHost") private var host = ""
    @AppStorage("remoteReceiverOn") private var receiverOn = false
    @State private var message: String?
    @State private var volume: Double = 0.7

    var body: some View {
        Form {
            Section("用这台设备遥控电视") {
                TextField("电视的局域网 IP，如 192.168.1.20", text: $host)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.decimalPad)
                    #endif
                HStack(spacing: 12) {
                    controlButton("后退 10 秒", icon: "gobackward.10") {
                        .seek(-10)
                    }
                    controlButton("播放/暂停", icon: "playpause.fill") {
                        .toggle
                    }
                    controlButton("快进 10 秒", icon: "goforward.10") {
                        .seek(10)
                    }
                }
                HStack {
                    Image(systemName: "speaker.fill")
                    #if os(tvOS)
                    TVStepper(value: $volume, range: 0...1, step: 0.1)
                    #else
                    Slider(value: $volume, in: 0...1)
                        .tint(Theme.amber)
                    #endif
                    Button("设音量") { send(.volume(volume)) }
                }
                if let message {
                    Text(message).font(.footnote)
                }
                Text("手机和电视要连同一个 Wi-Fi；电视上要先在这一页打开下面的「接收遥控」，并正在播放视频（系统内核）。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("让这台设备被遥控") {
                Toggle("接收遥控（端口 \(RemoteReceiver.port)）",
                       isOn: $receiverOn)
                    .tint(Theme.amber)
                    .onChange(of: receiverOn) { _, on in
                        if on { receiver.start() } else { receiver.stop() }
                    }
                if receiverOn {
                    Text(receiver.isListening
                         ? "正在监听。本机 IP：\(RemoteReceiver.localIPAddress() ?? "查不到，请在路由器/系统设置里看")，把这个 IP 填到手机上。"
                         : "正在启动监听…若一直不成功，可能是系统没给本地网络权限，请到系统设置里允许 Muse One 访问本地网络。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !receiver.lastCommandText.isEmpty {
                        Text("最近指令：\(receiver.lastCommandText)")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .cinemaBackground()
        .navigationTitle("手机遥控电视")
        .onAppear {
            if receiverOn { receiver.start() }
        }
    }

    private func controlButton(_ title: String, icon: String,
                               command: @escaping () -> RemoteCommand)
        -> some View {
        Button {
            send(command())
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title2)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 10)
        }
        .buttonStyle(.droplet)
        .glassCard(cornerRadius: 14)
        .disabled(host.isEmpty)
    }

    private func send(_ command: RemoteCommand) {
        Task {
            do {
                message = try await RemoteSender.send(command, host: host)
            } catch {
                message = "发不出去：\(error.localizedDescription)。检查 IP、同一 Wi-Fi、电视上是否已打开接收遥控。"
            }
        }
    }
}
