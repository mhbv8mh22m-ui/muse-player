import AVFoundation
import AVKit
import SwiftUI

@main
struct MuseApp: App {
    @StateObject private var store = Store()
    @AppStorage("appearanceV2") private var appearance = "light"
    @AppStorage("accentColor") private var accentColor = "amber"
    @AppStorage("visibleTabs") private var visibleTabs = AppTab.defaultTabs
    @State private var selection: AppTab = .now
    /// 只实例化打开过的页签：冷启动不再把搜索/发现/网盘/
    /// 助手等全部页面（及其网络任务）一口气建出来。
    @State private var visitedTabs: Set<AppTab> = [.now]
    @State private var showSplash = true
    /// 底栏滚动隐藏（真机反馈底栏太大）：下滑浏览时收起，
    /// 上滑或点底部小把手唤回。
    @State private var tabBarHidden = false
    @AppStorage(Onboarding.seenKey) private var hasSeenOnboarding = false
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var wake = WakeWordListener.shared

    init() {
        // 音频会话推迟到真正播放时激活（PlayerView.start），
        // 冷启动少一步系统调用，也不抢占其他 App 的音频。
    }

    /// Extra bottom inset so scrollable content / the assistant
    /// input can clear the floating glass bar (taller now that
    /// tab labels are a size larger) instead of hiding under it.
    private var bottomBarClearance: CGFloat {
        // 底栏已缩小（图标 20 + 11pt 标签），实际高约 58；
        // 68 留足不藏最后一行又不浪费屏。tvOS 焦点放大后更高，多留一点。
        #if os(tvOS)
        return 110
        #else
        return tabBarHidden ? 14 : 68
        #endif
    }

    private var tabs: [AppTab] {
        let selected = visibleTabs.split(separator: ",")
            .compactMap { AppTab(rawValue: String($0)) }
        let base = selected.isEmpty ? [.now, .discover, .settings, .assistant] : selected
        // 儿童模式上锁时隐藏源/搜索/直播/网盘/媒体库入口；
        // 设置保留但整页被 PIN 挡住（见 SettingsView）。
        guard ParentalLock.shared.isLocked else { return base }
        let hidden: Set<AppTab> = [.sources, .live, .search, .drive, .library, .discover]
        let filtered = base.filter { !hidden.contains($0) }
        return filtered.isEmpty ? [.now, .settings] : filtered
    }

    /// 开场结束（播完/失败/点按跳过/兜底计时）统一入口。
    private func dismissSplash() {
        guard showSplash else { return }
        withAnimation(.easeOut(duration: 0.5)) { showSplash = false }
        if wake.enabled { wake.start() }
    }

    var body: some Scene {
        WindowGroup {
          ZStack {
            #if os(tvOS)
            // 电视版专属布局：左竖导航（可置顶/收起）+ 顶部
            // 搜索时间 + 大 hero 海报墙（见 TVHome.swift），
            // 不再把手机底栏套到电视上。
            TVRootView()
            .environmentObject(store)
            .tint(Theme.amber)
            .id(accentColor + appearance)
            .preferredColorScheme(.dark)
            #else
            TabView(selection: $selection) {
                ForEach(tabs) { tab in
                    Group {
                        if visitedTabs.contains(tab) {
                        switch tab {
                        case .now: NowView()
                        case .sources: SourcesView()
                        case .live: LiveView()
                        case .search: SearchView()
                        case .discover: DiscoverView()
                        case .favorites: FavoritesView()
                        case .drive: DriveListView()
                        case .library: NavigationStack { MediaServersView() }
                        case .local: NavigationStack { LocalFilesView() }
                        case .settings: SettingsView()
                        case .assistant: AIChatView()
                        }
                        } else {
                            Color.clear
                        }
                    }
                    .safeAreaPadding(.bottom, bottomBarClearance)
                    #if !os(macOS)
                    .toolbar(.hidden, for: .tabBar)
                    #endif
                    .tag(tab)
                }
            }
            .overlay(alignment: .bottom) {
                if tabBarHidden {
                    // 收起后留一个小把手，点它唤回底栏。
                    Capsule()
                        .fill(Theme.amber.opacity(0.85))
                        .frame(width: 56, height: 5)
                        .padding(.bottom, 10)
                        .contentShape(Rectangle().inset(by: -14))
                        .onTapGesture {
                            withAnimation(.spring(response: 0.35,
                                                  dampingFraction: 0.85)) {
                                tabBarHidden = false
                            }
                        }
                        .transition(.opacity)
                } else {
                    GlassTabBar(tabs: tabs, selection: $selection)
                        .transition(.move(edge: .bottom)
                            .combined(with: .opacity))
                }
            }
            // 滚动隐藏底栏：手指上滑（往下浏览）收起，下滑
            // （回看上方）唤回。simultaneous 不抢滚动/点按；
            // 只认纵向为主的手势，横滑海报行不受影响。
            .simultaneousGesture(
                DragGesture(minimumDistance: 28)
                    .onChanged { value in
                        let dy = value.translation.height
                        guard abs(dy) > abs(value.translation.width)
                        else { return }
                        if dy < -28, !tabBarHidden {
                            withAnimation(.spring(response: 0.35,
                                                  dampingFraction: 0.85)) {
                                tabBarHidden = true
                            }
                        } else if dy > 28, tabBarHidden {
                            withAnimation(.spring(response: 0.35,
                                                  dampingFraction: 0.85)) {
                                tabBarHidden = false
                            }
                        }
                    })
            // 边缘滑动返回：不用返回键，左边缘右滑回上一页（见 SwipeBack.swift）。
            .background(SwipeBackEnabler())
            .environmentObject(store)
            .tint(Theme.amber)
            .id(accentColor + appearance + visibleTabs)
            .preferredColorScheme(
                appearance == "light" ? .light
                    : appearance == "auto" ? nil : .dark)
            #endif
            if !showSplash && !hasSeenOnboarding {
                // 首次打开（开场动画之后）：新手引导，可跳过；
                // 设置 → 关于 → 重看新手引导 会把标记清掉再次显示。
                OnboardingView { hasSeenOnboarding = true }
                    .transition(.opacity)
                    .zIndex(9)
            }
            if showSplash {
                SplashView(onFinish: dismissSplash)
                    .transition(.opacity)
                    .zIndex(10)
                    .onTapGesture { dismissSplash() }
            }
          }
          .museReadableTextSize()
          .onChange(of: selection) { _, tab in
              visitedTabs.insert(tab)
              tabBarHidden = false
          }
          .onChange(of: scenePhase) { _, phase in
              // 喊名字唤醒仅前台监听，后台自动停（省电/隐私）。
              wake.setAppActive(phase == .active)
              // 进后台立即落盘待记的播放进度，不等节流计时。
              if phase != .active { store.flushPendingSaves() }
          }
          .onChange(of: wake.lastCommand?.seq) { _, _ in
              // 喊醒后切到助手页执行指令（助手页消费 lastCommand）。
              if tabs.contains(.assistant) { selection = .assistant }
          }
          .task {
              // 开场期间不启动唤醒监听（麦克风/识别引擎很重），
              // 开场结束后再启动，冷启动更轻。正常由视频播完/
              // 失败回调 dismissSplash；这里只是兜底，防任何
              // 情况下卡在开场（真机曾黑屏只能点一下进入）。
              try? await Task.sleep(for: .seconds(11))
              dismissSplash()
          }
        }
    }
}


/// Custom glass bottom bar: Muse's animated avatar sits raised in the
/// center (breathing + rotating glow ring), other tabs flank it.
struct GlassTabBar: View {
    let tabs: [AppTab]
    @Binding var selection: AppTab
    @State private var breathe = false
    @State private var spin = false

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            ForEach(tabs) { tab in
                if tab == .assistant {
                    assistantButton
                        .frame(maxWidth: .infinity)
                } else {
                    Button {
                        selection = tab
                    } label: {
                        TabBarItem(tab: tab, selected: selection == tab)
                    }
                    .buttonStyle(.droplet)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 5)
        .padding(.bottom, 5)
        .background {
            // 底栏不能太透、标签必须清楚可读：用更实的 regular
            // 毛玻璃再压一层底色，玻璃感保留但文字不被背景吃掉。
            RoundedRectangle(cornerRadius: 26)
                .fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: 26)
                    .fill(Theme.isLight
                          ? Color.white.opacity(0.72)
                          : Color.black.opacity(0.38)))
                .overlay(RoundedRectangle(cornerRadius: 26)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Theme.amber.opacity(0.6),
                                     .white.opacity(0.12),
                                     Theme.amberDeep.opacity(0.4)],
                            startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1))
                .shadow(color: Theme.amber.opacity(0.25), radius: 18, y: 6)
                .shadow(color: .black.opacity(0.45), radius: 14, y: 8)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        // tvOS：底栏是一个焦点区，遥控下键稳定落到这里。
        #if os(tvOS)
        .focusSection()
        #endif
        .onAppear {
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                breathe = true
            }
            withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) {
                spin = true
            }
        }
    }

    private var assistantButton: some View {
        Button {
            selection = .assistant
        } label: {
            AssistantTabLabel(selected: selection == .assistant,
                              breathe: breathe, spin: spin)
        }
        .buttonStyle(.droplet)
    }

}
