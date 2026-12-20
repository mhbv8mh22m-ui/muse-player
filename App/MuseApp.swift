import AVFoundation
import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case now, sources, live, search, discover, favorites, drive, settings, assistant
    var id: String { rawValue }
    var title: String {
        switch self {
        case .now: return "现在播放"
        case .sources: return "点播源"
        case .live: return "直播"
        case .search: return "搜索"
        case .discover: return "发现"
        case .favorites: return "收藏"
        case .drive: return "网盘"
        case .settings: return "设置"
        case .assistant: return "助手"
        }
    }
    var icon: String {
        switch self {
        case .now: return "play.rectangle.fill"
        case .sources: return "antenna.radiowaves.left.and.right"
        case .live: return "tv"
        case .search: return "magnifyingglass"
        case .discover: return "safari"
        case .favorites: return "heart"
        case .drive: return "externaldrive"
        case .settings: return "gearshape"
        case .assistant: return "sparkles"
        }
    }
    /// Default bottom bar: 助手 / 发现 / 设置 / 点播源(现在播放含来源) / 现在播放
    static let defaultTabs = "assistant,discover,settings,sources,now"
}

@main
struct MuseApp: App {
    @StateObject private var store = Store()
    @AppStorage("appearance") private var appearance = "dark"
    @AppStorage("accentColor") private var accentColor = "amber"
    @AppStorage("visibleTabs") private var visibleTabs = AppTab.defaultTabs

    init() {
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    private var tabs: [AppTab] {
        let selected = visibleTabs.split(separator: ",")
            .compactMap { AppTab(rawValue: String($0)) }
        return selected.isEmpty ? [.now, .discover, .settings, .assistant] : selected
    }

    var body: some Scene {
        WindowGroup {
            TabView {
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
                        case .settings: SettingsView()
                        case .assistant: AIChatView()
                        }
                    }
                    .tabItem { Label(tab.title, systemImage: tab.icon) }
                    .tag(tab)
                }
            }
            .environmentObject(store)
            .tint(Theme.amber)
            .id(accentColor + appearance + visibleTabs)
            .preferredColorScheme(
                appearance == "light" ? .light
                    : appearance == "auto" ? nil : .dark)
        }
    }
}
