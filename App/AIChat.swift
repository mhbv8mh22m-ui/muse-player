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
        ("assistant", "你好，我是 Muse。想看什么？我可以帮你推荐影片、找片，或者聊聊剧情。")
    ]
    @State private var input = ""
    @State private var sending = false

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
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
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
                            if sending {
                                HStack {
                                    ProgressView().tint(Theme.amber)
                                    Text("Muse 思考中…")
                                        .font(.caption)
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
                    Text("先在「设置 → AI 助手」填入你的 API 密钥，就能和我聊天了。")
                        .font(.caption)
                        .foregroundStyle(Theme.amber)
                        .padding(.horizontal)
                }

                HStack(spacing: 10) {
                    TextField("问问 Muse…", text: $input)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.white.opacity(0.07),
                                    in: RoundedRectangle(cornerRadius: 20))
                        .onSubmit { Task { await send() } }
                    Button {
                        Task { await send() }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .foregroundStyle(Theme.amber)
                    }
                    .buttonStyle(.plain)
                    .disabled(sending || input.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding()
            }
            .cinemaBackground()
            .navigationTitle("AI 助手")
        }
    }

    private func send() async {
        let text = input.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        input = ""
        messages.append(("user", text))

        guard !apiKey.isEmpty else {
            messages.append(("assistant",
                             "我还没连上大脑呢。去「设置 → AI 助手」填一下 API 密钥，我就能回答了。"))
            return
        }

        sending = true
        defer { sending = false }

        let history = store.history.prefix(5).map { $0.item.title }
            .joined(separator: "、")
        let system = """
        你是 Muse 播放器内置的 AI 助手，名字叫 Muse，性格温暖活泼。\
        帮用户推荐影视、解答剧情、找片。回答简洁，用中文。\
        用户最近看过：\(history.isEmpty ? "暂无" : history)。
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

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            struct Response: Decodable {
                struct Choice: Decodable {
                    struct Message: Decodable { var content: String }
                    var message: Message
                }
                var choices: [Choice]
            }
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            let reply = decoded.choices.first?.message.content
                ?? "我没想好怎么回答，换个问法试试？"
            messages.append(("assistant", reply))
        } catch {
            messages.append(("assistant",
                             "连接失败了，检查一下密钥和网络再试。"))
        }
    }
}
