import SwiftUI

/// 首次打开引导（原创设计）：抽象海报环绕 Muse 标志，逐页介绍
/// 点播/直播/网盘媒体库、陪看助手，最后点「开始使用」进入。
/// 可跳过；设置 → 关于 → 重看新手引导 可再次打开。
enum Onboarding {
    static let seenKey = "hasSeenOnboardingV1"
    struct Page: Identifiable {
        let id: Int
        let icon: String
        let title: String
        let body: String
    }
    static var pages: [Page] { [
        Page(id: 0, icon: "sparkles",
             title: "光影之间 · 发现好电影",
             body: "欢迎来到 Muse One。你的片源、你的媒体库，都汇到这一块屏幕上。"),
        Page(id: 1, icon: "play.rectangle.on.rectangle",
             title: "点播 · 直播 · 网盘",
             body: "导入自己的订阅（单仓/多仓），看直播频道，扫码登录网盘，或连家里的 Emby / Jellyfin / Plex。"),
        Page(id: 2, icon: "heart.circle",
             title: "\(AssistantIdentity.current) 陪你看",
             body: "只有 Muse One 有我：底栏中间就是我本人，陪看时随剧情变情绪，记得你的口味和看到哪一集——记忆存本机，可经你的 iCloud 同步。搜片、按心情推荐、语音控制播放，不用填 Key 就能用；大模型闲聊才需要你自己的 Key。"),
        Page(id: 3, icon: "checkmark.circle",
             title: "准备好了",
             body: "先去设置里添加你的订阅源或网盘，然后挑一部片子开始吧。"),
    ] }
    static func isLast(_ index: Int) -> Bool { index >= pages.count - 1 }
}

struct OnboardingView: View {
    var onFinish: () -> Void
    @State private var page = 0
    @State private var ringAngle: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            Circle().fill(Theme.amber.opacity(0.22))
                .frame(width: 360, height: 360).blur(radius: 100)
                .offset(y: -220)
            VStack(spacing: 22) {
                HStack {
                    Spacer()
                    Button("跳过") { finish() }
                        .foregroundStyle(.secondary)
                        .buttonStyle(.droplet)
                }
                .padding(.horizontal, 24)

                posterRing
                    .frame(height: 300)

                VStack(spacing: 12) {
                    Image(systemName: Onboarding.pages[page].icon)
                        .font(.title2)
                        .foregroundStyle(Theme.amber)
                    Text(Onboarding.pages[page].title)
                        .font(.title.bold())
                        .multilineTextAlignment(.center)
                    Text(Onboarding.pages[page].body)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 520)
                }
                .padding(.horizontal, 32)
                .id(page)
                .transition(.opacity.combined(with: .move(edge: .trailing)))

                HStack(spacing: 8) {
                    ForEach(Onboarding.pages) { p in
                        Capsule()
                            .fill(p.id == page ? Theme.amber : .white.opacity(0.25))
                            .frame(width: p.id == page ? 26 : 8, height: 8)
                    }
                }

                Button {
                    if Onboarding.isLast(page) { finish() }
                    else {
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                            page += 1
                        }
                    }
                } label: {
                    Text(Onboarding.isLast(page) ? "开始使用" : "下一步")
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(maxWidth: 320)
                        .padding(.vertical, 15)
                        .background(Theme.amberGradient, in: Capsule())
                        .shadow(color: Theme.amber.opacity(0.55), radius: 18, y: 6)
                }
                .buttonStyle(.droplet)
                .padding(.horizontal, 32)
                Spacer(minLength: 12)
            }
            .padding(.top, 18)
        }
        .foregroundStyle(.white)
        #if !os(tvOS)
        .gesture(
            DragGesture(minimumDistance: 40)
                .onEnded { value in
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                        if value.translation.width < -40,
                           page < Onboarding.pages.count - 1 { page += 1 }
                        if value.translation.width > 40, page > 0 { page -= 1 }
                    }
                }
        )
        #endif
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 46).repeatForever(autoreverses: false)) {
                ringAngle = 360
            }
        }
    }

    /// 抽象渐变海报环绕中心 Muse（原创图形，不用任何影视海报）。
    private var posterRing: some View {
        ZStack {
            ForEach(0..<10, id: \.self) { i in
                let angle = Double(i) / 10.0 * 360.0 + ringAngle
                let rad = angle * .pi / 180.0
                posterCard(index: i)
                    .offset(x: CGFloat(cos(rad)) * 132,
                            y: CGFloat(sin(rad)) * 104)
                    .rotationEffect(.degrees(angle + 90))
                    .opacity(0.92)
            }
            Circle()
                .strokeBorder(
                    AngularGradient(colors: [Theme.amber, Theme.amberDeep,
                                             .white.opacity(0.7), Theme.amber],
                                    center: .center),
                    lineWidth: 3)
                .frame(width: 128, height: 128)
                .shadow(color: Theme.amber.opacity(0.8), radius: 20)
            AvatarVideoView(fixedMood: "avatar-playing")
                .frame(width: 116, height: 116)
                .clipShape(Circle())
            VStack {
                Spacer()
                Text("MUSE ONE")
                    .font(.headline.bold()).tracking(5)
                    .padding(.top, 150)
            }
        }
    }

    private func posterCard(index: Int) -> some View {
        let palettes: [[Color]] = [
            [.orange, .pink], [.purple, .blue], [.teal, .green],
            [.red, .orange], [.indigo, .purple], [.yellow, .orange],
            [.blue, .cyan], [.pink, .purple], [.green, .teal],
            [.orange, .yellow],
        ]
        return RoundedRectangle(cornerRadius: 10)
            .fill(LinearGradient(colors: palettes[index % palettes.count],
                                 startPoint: .topLeading,
                                 endPoint: .bottomTrailing))
            .frame(width: 54, height: 78)
            .overlay(
                Image(systemName: "play.fill")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
            )
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.white.opacity(0.35), lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 8, y: 4)
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: Onboarding.seenKey)
        onFinish()
    }
}
