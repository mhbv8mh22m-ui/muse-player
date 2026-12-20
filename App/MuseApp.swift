import AVFoundation
import SwiftUI

@main
struct MuseApp: App {
    @StateObject private var store = Store()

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
            .tint(Color(red: 1.0, green: 0.72, blue: 0.25))
            .preferredColorScheme(.dark)
        }
    }
}
