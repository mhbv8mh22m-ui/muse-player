import AVFoundation
import SwiftUI

@main
struct MuseApp: App {
    @StateObject private var store = Store()
    @AppStorage("appearance") private var appearance = "dark"
    @AppStorage("accentColor") private var accentColor = "amber"

    init() {
        // Keep audio playing in the background / Picture in Picture.
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    var body: some Scene {
        WindowGroup {
            TabView {
                NowView()
                    .tabItem { Label("现在观看", systemImage: "play.rectangle.fill") }
                LiveView()
                    .tabItem { Label("直播", systemImage: "tv") }
                SearchView()
                    .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                DiscoverView()
                    .tabItem { Label("发现", systemImage: "safari") }
                FavoritesView()
                    .tabItem { Label("收藏", systemImage: "heart") }
                DriveListView()
                    .tabItem { Label("网盘", systemImage: "externaldrive") }
                SettingsView()
                    .tabItem { Label("设置", systemImage: "gearshape") }
                AIChatView()
                    .tabItem { Label("Muse", systemImage: "sparkles") }
            }
            .environmentObject(store)
            .tint(Theme.amber)
            .id(accentColor + appearance)
            .preferredColorScheme(
                appearance == "light" ? .light
                    : appearance == "auto" ? nil : .dark)
        }
    }
}
