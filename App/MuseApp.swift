import AVFoundation
import AVKit
import SwiftUI

@main
struct MuseApp: App {
    @StateObject private var store = Store()
    @AppStorage("appearance") private var appearance = "dark"
    @AppStorage("accentColor") private var accentColor = "amber"
    @AppStorage("visibleTabs") private var visibleTabs = AppTab.defaultTabs
    @State private var selection: AppTab = .now
    @State private var showSplash = true

    init() {
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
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

    var body: some Scene {
        WindowGroup {
          ZStack {
            TabView(selection: $selection) {
                ForEach(tabs) { tab in
                    Group {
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
                    }
                    #if !os(macOS)
                    .toolbar(.hidden, for: .tabBar)
                    #endif
                    .tag(tab)
                }
            }
            .overlay(alignment: .bottom) {
                GlassTabBar(tabs: tabs, selection: $selection)
            }
            // 边缘滑动返回：不用返回键，左边缘右滑回上一页（见 SwipeBack.swift）。
            .background(SwipeBackEnabler())
            .environmentObject(store)
            .tint(Theme.amber)
            .id(accentColor + appearance + visibleTabs)
            .preferredColorScheme(
                appearance == "light" ? .light
                    : appearance == "auto" ? nil : .dark)
            if showSplash {
                SplashView()
                    .transition(.opacity)
                    .zIndex(10)
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.4)) {
                            showSplash = false
                        }
                    }
            }
          }
          .task {
              // 追剧更新检查（6 小时节流）+ 遥控接收端按上次开关恢复。
              if UserDefaults.standard.bool(forKey: "episodeRemindersOn") {
                  _ = await EpisodeReminderService.check(store: store)
              }
              if UserDefaults.standard.bool(forKey: "remoteReceiverOn") {
                  await MainActor.run { RemoteReceiver.shared.start() }
              }
              try? await Task.sleep(for: .seconds(10))
              withAnimation(.easeOut(duration: 0.5)) { showSplash = false }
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
        HStack(alignment: .bottom, spacing: 0) {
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
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background {
            RoundedRectangle(cornerRadius: 28)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 28)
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
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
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
