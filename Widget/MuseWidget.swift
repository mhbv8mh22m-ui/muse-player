import SwiftUI
import WidgetKit

struct ContinueEntry: TimelineEntry {
    var date: Date
    var title: String
    var episode: String
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> ContinueEntry {
        ContinueEntry(date: Date(), title: "Muse One", episode: "光影之间 · 发现好电影")
    }

    func getSnapshot(in context: Context,
                     completion: @escaping (ContinueEntry) -> Void) {
        completion(current())
    }

    func getTimeline(in context: Context,
                     completion: @escaping (Timeline<ContinueEntry>) -> Void) {
        completion(Timeline(entries: [current()], policy: .after(
            Date().addingTimeInterval(3600))))
    }

    private func current() -> ContinueEntry {
        let defaults = UserDefaults(suiteName: "group.com.liujie.muse")
        let title = defaults?.string(forKey: "widgetTitle") ?? "Muse One"
        let episode = defaults?.string(forKey: "widgetEpisode")
            ?? "光影之间 · 发现好电影"
        return ContinueEntry(date: Date(), title: title, episode: episode)
    }
}

struct MuseWidgetView: View {
    var entry: ContinueEntry

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.08, green: 0.07, blue: 0.06),
                         Color(red: 0.16, green: 0.11, blue: 0.05)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "play.circle.fill")
                    .font(.title)
                    .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.25))
                Text(entry.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Text(entry.episode)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
    }
}

struct MuseWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "MuseWidget", provider: Provider()) { entry in
            MuseWidgetView(entry: entry)
        }
        .configurationDisplayName("继续观看")
        .description("显示最近观看的影片")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct MuseWidgetBundle: WidgetBundle {
    var body: some Widget {
        MuseWidget()
    }
}
