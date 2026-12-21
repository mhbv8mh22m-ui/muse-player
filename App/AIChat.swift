import AVFoundation
import SwiftUI

/// Built-in AI assistant ("把 Muse 放进播放器").
/// Uses any OpenAI-compatible chat API with the user's own key,
/// configured in Settings. No key is bundled with the app.
struct AIChatView: View {
    @EnvironmentObject private var store: Store
    @AppStorage("aiEndpoint") private var endpoint = "https://api.openai.com/v1/chat/completions"
    @AppStorage("aiKey") private var apiKey = ""
    @AppStorage("aiModel") private var model = "gpt-4o-mini"

    @State private var messages: [(role: String, text: String)] = [
        ("assistant", AIChatView.greeting())
    ]

    static func greeting() -> String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<9: return "早上好呀，刘杰。昨晚睡得好吗？想看点什么开启新一天？"
        case 9..<12: return "上午好。我在这儿陪你，想看片还是聊聊？"
        case 12..<14: return "中午好，吃饭了吗？边吃边看一集怎么样？"
        case 14..<18: return "下午好。累了就歇会儿，我帮你找部好片。"
        case 18..<23: return "晚上好，追剧时间到。想继续上次的，还是换部新的？"
        default: return "这么晚还没睡呀，我陪你。看完一集就休息，好吗？"
        }
    }
    @State private var input = ""
    @State private var sending = false
    @State private var foundItems: [VodItem] = []
    @AppStorage("aiVoiceReply") private var voiceReply = false
    @AppStorage("aiMemory") private var aiMemory = ""
    @StateObject private var voice = VoiceInput()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(messages.enumerated()), id: \.offset) { index, message in
                                HStack {
                                    if message.role == "user" { Spacer() }
                                    Text(message.text)
                                        .font(.body)
                                        .lineSpacing(3)
                                        .padding(.horizontal, 15)
                                        .padding(.vertical, 11)
                                        .background(
                                            message.role == "user"
                                                ? Theme.amber.opacity(0.9)
                                                : Color.white.opacity(0.08),
                                            in: RoundedRectangle(cornerRadius: 16)
                                        )
                                        .foregroundStyle(
                                            message.role == "user" ? .black : .primary)
                                    if message.role != "user" { Spacer() }
                                }
                                .id(index)
                            }
                            if !foundItems.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 12) {
                                        ForEach(foundItems.prefix(10)) { item in
                                            NavigationLink {
                                                DetailView(item: item)
                                            } label: {
                                                PosterCard(item: item)
                                                    .frame(width: 118)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                            if sending {
                                HStack {
                                    ProgressView().tint(Theme.amber)
                                    Text("Muse 思考中…")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding()
                    }
                    .onChange(of: messages.count) { _, count in
                        proxy.scrollTo(count - 1, anchor: .bottom)
                    }
                }

                if apiKey.isEmpty {
                    Text("先在「设置 → 助手与更新」填入你的 API 密钥，就能和我聊天了。")
                        .font(.footnote)
                        .foregroundStyle(Theme.amber)
                        .lineSpacing(2)
                        .padding(.horizontal)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(["推荐点什么", "继续看上次的", "有什么热门", "搜一下"], id: \.self) { chip in
                            Button(chip) {
                                if chip == "搜一下" {
                                    input = "搜一下"
                                } else {
                                    input = chip
                                    Task { await send() }
                                }
                            }
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 13).padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Theme.amber.opacity(0.4)))
                            .buttonStyle(.droplet)
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.bottom, 6)

                HStack(spacing: 10) {
                    TextField(voice.listening ? "正在听… \(voice.transcript)" : "问问 Muse…", text: $input)
                        .font(.body)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 12)
                        .background(.white.opacity(0.07),
                                    in: RoundedRectangle(cornerRadius: 20))
                        .onSubmit { Task { await send() } }
                    Button {
                        voice.toggle { text in
                            input = text
                            Task { await send() }
                        }
                    } label: {
                        Image(systemName: voice.listening ? "mic.fill" : "mic")
                            .font(.title2)
                            .foregroundStyle(voice.listening ? .red : Theme.amber)
                    }
                    .buttonStyle(.droplet)
                    Button {
                        Task { await send() }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .foregroundStyle(Theme.amber)
                    }
                    .buttonStyle(.droplet)
                    .disabled(sending || input.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding()
            }
            .cinemaBackground()
            .navigationTitle("AI 助手")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        voiceReply.toggle()
                    } label: {
                        Image(systemName: voiceReply ? "speaker.wave.2.fill" : "speaker.slash")
                            .foregroundStyle(voiceReply ? Theme.amber : .secondary)
                    }
                }
            }
            .onChange(of: messages.count) { _, _ in
                guard voiceReply, let last = messages.last,
                      last.role == "assistant" else { return }
                let utterance = AVSpeechUtterance(string: last.text)
                utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
                AVSpeechSynthesizer().speak(utterance)
            }
        }
    }

    private func send() async {
        let text = input.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        input = ""
        messages.append(("user", text))

        // Local skills first: search the user's own sources, no API key needed.
        if let keyword = searchKeyword(in: text) {
            sending = true
            foundItems = []
            await withTaskGroup(of: [VodItem].self) { group in
                for site in store.supportedSites where site.searchable != 0 {
                    group.addTask {
                        (try? await APIClient.search(site: site, keyword: keyword)) ?? []
                    }
                }
                for await batch in group { foundItems += batch }
            }
            sending = false
            messages.append(("assistant", foundItems.isEmpty
                ? "在你的源里没搜到「\(keyword)」，换个名字试试？"
                : "帮你搜到了 \(foundItems.count) 个结果，点海报就能看："))
            return
        }
        if text.hasPrefix("记住") {
            let note = String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            if !note.isEmpty {
                aiMemory = aiMemory.isEmpty ? note : aiMemory + "；" + note
                messages.append(("assistant", "记住了：\(note)。以后推荐会参考这个。"))
                return
            }
        }
        if text.contains("继续") {
            if let last = store.history.first {
                foundItems = [last.item]
                messages.append(("assistant",
                    "上次看到「\(last.item.title)」\(last.episodeTitle)，点海报继续："))
            } else {
                messages.append(("assistant", "还没有观看记录，先去点播源挑一部吧。"))
            }
            return
        }
        if text.contains("热门") {
            messages.append(("assistant",
                "去「发现」页有豆瓣热门榜，评分都标好了。看到想看的告诉我片名，我帮你搜源。"))
            return
        }
        if text.contains("推荐") || text.contains("看什么") {
            let watched = store.history.prefix(3).map { $0.item.title }
            let favs = store.favorites.prefix(3).map { $0.title }
            messages.append(("assistant",
                "你最近在看：\(watched.isEmpty ? "暂无" : watched.joined(separator: "、"))。"
                + "收藏里有：\(favs.isEmpty ? "暂无" : favs.joined(separator: "、"))。"
                + "想看新片可以去「发现」页看豆瓣热门，或者直接告诉我片名，我帮你在源里搜。"))
            return
        }

        guard !apiKey.isEmpty else {
            messages.append(("assistant",
                             "我还没连上大脑呢。去「设置 → 助手与更新」填一下 API 密钥，我就能回答了。"))
            return
        }

        sending = true
        defer { sending = false }

        let history = store.history.prefix(5).map { $0.item.title }
            .joined(separator: "、")
        let system = """
        你的名字叫 Muse，是播放器内置助手，性格温暖活泼、懂电影。回答时结合用户看过和收藏的片子，给具体片名和理由，不要泛泛而谈。用户想看某片时提醒他说「搜一下片名」你就能帮他找源。\
        帮用户推荐影视、解答剧情、找片。你知道用户可以让你搜片（说「搜一下片名」）。回答简洁，用中文。\
        用户最近看过：\(history.isEmpty ? "暂无" : history)。用户让你记住的偏好：\(aiMemory.isEmpty ? "暂无" : aiMemory)。
        """

        var payload: [[String: String]] = [["role": "system", "content": system]]
        payload += messages.suffix(10).map {
            ["role": $0.role, "content": $0.text]
        }

        guard let url = URL(string: endpoint) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": model, "messages": payload
        ])

        // Streaming reply, typewriter style.
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": model, "messages": payload, "stream": true
        ])
        messages.append(("assistant", ""))
        let index = messages.count - 1
        do {
            let (bytes, _) = try await URLSession.shared.bytes(for: request)
            struct Chunk: Decodable {
                struct Choice: Decodable {
                    struct Delta: Decodable { var content: String? }
                    var delta: Delta
                }
                var choices: [Choice]
            }
            for try await line in bytes.lines {
                guard line.hasPrefix("data:"),
                      let data = line.dropFirst(5).data(using: .utf8),
                      let chunk = try? JSONDecoder().decode(Chunk.self, from: data),
                      let piece = chunk.choices.first?.delta.content
                else { continue }
                messages[index].text += piece
            }
            if messages[index].text.isEmpty {
                messages[index].text = "我没想好怎么回答，换个问法试试？"
            }
        } catch {
            if messages[index].text.isEmpty {
                messages[index].text = "连接失败了，检查一下密钥和网络再试。"
            }
        }
    }
}


extension AIChatView {
    /// "搜一下流浪地球" / "找找 xxx" / "我想看 xxx" -> keyword
    func searchKeyword(in text: String) -> String? {
        for prefix in ["搜一下", "搜索", "搜", "找一下", "找找", "我想看", "想看", "播放"] {
            if text.hasPrefix(prefix) {
                let rest = String(text.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { return rest }
            }
        }
        return nil
    }
}
