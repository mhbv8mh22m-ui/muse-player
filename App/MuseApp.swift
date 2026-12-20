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
            .environmentObject(store)
            .tint(Theme.amber)
            .id(accentColor + appearance + visibleTabs)
            .preferredColorScheme(
                appearance == "light" ? .light
                    : appearance == "auto" ? nil : .dark)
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
                    .buttonStyle(.plain)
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
        .buttonStyle(.plain)
    }

}


/// The living Muse: looping avatar video (the character itself moves,
/// like in the chat interface), muted and cropped to a circle.
struct AvatarVideoView: View {
    /// When set ("avatar" idle / "avatar-playing" / "avatar-working"),
    /// stay in this mood instead of rotating (companion mode linkage).
    var fixedMood: String? = nil
    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?
    /// Muse's moods: idle （发呆）, working （工作）, playing （玩耍）, making.
    private let moods = ["avatar", "avatar-working", "avatar-playing",
                         "avatar", "avatar-making", "avatar-playing"]
    @State private var moodIndex = 0

    var body: some View {
        Group {
            if let player {
                VideoPlayer(player: player)
                    .disabled(true)
            } else {
                Image("Avatar").resizable().scaledToFill()
            }
        }
        .onAppear { playMood() }
        .onChange(of: fixedMood) { _, _ in playMood() }
        .task {
            // Switch mood every ~20 seconds, like the chat avatar.
            while !Task.isCancelled && fixedMood == nil {
                try? await Task.sleep(for: .seconds(20))
                moodIndex = (moodIndex + 1) % moods.count
                playMood()
            }
        }
        .onDisappear { player?.pause() }
    }

    private func playMood() {
        guard let url = Bundle.main.url(forResource: fixedMood ?? moods[moodIndex],
                                        withExtension: "mp4") else { return }
        let item = AVPlayerItem(url: url)
        let queue = AVQueuePlayer()
        queue.isMuted = true
        looper = AVPlayerLooper(player: queue, templateItem: item)
        player = queue
        queue.play()
    }
}


/// One bottom-bar item with an obvious tvOS focus state (zoom + amber
/// capsule), distinct from the merely-selected state.
struct TabBarItem: View {
    let tab: AppTab
    let selected: Bool
    @Environment(\.isFocused) private var focused

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: tab.icon)
                .font(.system(size: 23, weight: .semibold))
            Text(tab.title)
                .font(.footnote.weight(.semibold))
        }
        .foregroundStyle(focused || selected
                         ? Theme.amber : Color.white.opacity(0.85))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background {
            if focused {
                Capsule()
                    .fill(Theme.amber.opacity(0.30))
                    .overlay(Capsule().strokeBorder(
                        Theme.amber, lineWidth: 1.6))
                    .padding(.horizontal, 4)
            } else if selected {
                Capsule()
                    .fill(Theme.amber.opacity(0.16))
                    .overlay(Capsule().strokeBorder(
                        Theme.amber.opacity(0.45), lineWidth: 0.8))
                    .padding(.horizontal, 6)
            }
        }
        #if os(tvOS)
        .scaleEffect(focused ? 1.14 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.8),
                   value: focused)
        #endif
        .shadow(color: focused || selected
                ? Theme.amber.opacity(0.5) : .clear, radius: 8)
    }
}

/// Center assistant button label with tvOS focus zoom + brighter ring.
struct AssistantTabLabel: View {
    let selected: Bool
    let breathe: Bool
    let spin: Bool
    @Environment(\.isFocused) private var focused

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                Circle()
                    .strokeBorder(
                        AngularGradient(
                            colors: [Theme.amber, .clear, Theme.amberDeep,
                                     .clear, Theme.amber],
                            center: .center),
                        lineWidth: focused ? 4 : 2.5)
                    .frame(width: 58, height: 58)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                AvatarVideoView()
                    .frame(width: 50, height: 50)
                    .clipShape(Circle())
                    .shadow(color: Theme.amber.opacity(0.65),
                            radius: breathe ? 14 : 7)
            }
            .offset(y: -14)
            Text("助手")
                .font(.caption2)
                .foregroundStyle(focused || selected
                                 ? Theme.amber : .secondary)
                .offset(y: -12)
        }
        #if os(tvOS)
        .scaleEffect(focused ? 1.16 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.8),
                   value: focused)
        #endif
    }
}
