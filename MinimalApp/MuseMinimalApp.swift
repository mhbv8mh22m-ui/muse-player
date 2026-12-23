import SwiftUI

// 极简验证版（2026-12-23）：按 1.0 成功方案重写的第一步。
// 只保留一个页面，不带 VLC/Widget/开场视频/任何业务代码，
// 用来隔离验证 TestFlight 安装问题到底在包内容还是账号/设备。
// 能装上后，再逐项加回功能（Widget、VLC、播放器界面……）。
@main
struct MuseMinimalApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    var body: some View {
        ZStack {
            Color(red: 0.02, green: 0.10, blue: 0.20).ignoresSafeArea()
            VStack(spacing: 16) {
                Text("Muse One")
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("光影之间 · 发现好电影")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.75))
                Text("极简验证版 \(version)")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.55))
                Text("能看到这一页，说明安装成功。")
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.top, 8)
            }
            .padding()
        }
    }
}
