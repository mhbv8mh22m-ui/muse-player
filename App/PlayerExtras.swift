import AVKit
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// AVPlayerViewController wrapper: enables Picture in Picture and
/// the system playback UI on iOS / tvOS.
#if os(iOS) || os(tvOS)
struct PiPPlayerView: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        #if os(iOS)
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        #endif
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController,
                                context: Context) {
        if controller.player !== player {
            controller.player = player
        }
    }
}
#endif

// MARK: - Danmaku

struct DanmakuItem: Identifiable {
    var time: Double
    var text: String
    var id: String { "\(time)-\(text)" }
}

enum DanmakuParser {
    /// Bilibili-style XML: <d p="time,mode,size,color,...">text</d>
    static func parseXML(_ data: Data) -> [DanmakuItem] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.items.sorted { $0.time < $1.time }
    }

    /// JSON array: [{"time": 12.3, "text": "..."}] or dandanplay format.
    static func parseJSON(_ data: Data) -> [DanmakuItem] {
        struct Entry: Decodable {
            var time: Double?
            var text: String?
            var p: String?
            var m: String?
        }
        struct Root: Decodable { var comments: [Entry]? }
        let decoder = JSONDecoder()
        let entries = (try? decoder.decode([Entry].self, from: data))
            ?? (try? decoder.decode(Root.self, from: data))?.comments
            ?? []
        return entries.compactMap { entry in
            if let time = entry.time, let text = entry.text {
                return DanmakuItem(time: time, text: text)
            }
            if let p = entry.p, let m = entry.m,
               let time = Double(p.split(separator: ",").first ?? "") {
                return DanmakuItem(time: time, text: m)
            }
            return nil
        }.sorted { $0.time < $1.time }
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var items: [DanmakuItem] = []
        private var currentTime: Double?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            if elementName == "d", let p = attributeDict["p"] {
                currentTime = Double(p.split(separator: ",").first ?? "")
                text = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if currentTime != nil { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?) {
            if elementName == "d", let time = currentTime,
               !text.isEmpty {
                items.append(DanmakuItem(time: time, text: text))
            }
            if elementName == "d" { currentTime = nil }
        }
    }
}

/// Scrolling danmaku overlay: shows items whose time is near `now`.
struct DanmakuOverlay: View {
    let items: [DanmakuItem]
    let now: Double

    var body: some View {
        GeometryReader { geometry in
            let active = items.filter { now - $0.time >= 0 && now - $0.time < 8 }
            ZStack(alignment: .topLeading) {
                ForEach(Array(active.enumerated()), id: \.element.id) { index, item in
                    let progress = (now - item.time) / 8
                    Text(item.text)
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .shadow(color: .black, radius: 2)
                        .offset(
                            x: geometry.size.width * (1 - progress),
                            y: CGFloat(index % 6) * 28 + 12
                        )
                }
            }
        }
        .allowsHitTesting(false)
        .clipped()
    }
}
