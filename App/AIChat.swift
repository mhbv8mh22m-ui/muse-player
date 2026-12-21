import AVFoundation
import SwiftUI

/// 内置助手 Muse 本人 —— Muse One 的核心优势。
///
/// 不是普通问答机器人：他陪刘杰看片（陪看情绪与助手页共享
/// MusePresence 状态）、记得口味与进度（存本机，可经 iCloud 同步）、不用填
/// Key 就能搜片/续播/按心情推荐/整理片单/控制播放/语音对话。
/// 只有开放式大模型闲聊需要用户自备 Key，界面诚实标注。
struct AIChatView: View {
    /// 首页好奇入口带进来的一句话，进页自动发送。
    var initialPrompt: String?
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var presence = MusePresence.shared
    @AppStorage("aiEndpoint") private var endpoint = AIModelPreset.recommended.endpoint
    @AppStorage("aiKey") private var apiKey = ""
    @AppStorage("aiModel") private var model = AIModelPreset.recommended.model
    @AppStorage("aiVoiceReply") private var voiceReply = false
    @AppStorage("aiMemory") private var aiMemory = ""
    @AppStorage("aiChatHistory") private var chatHistoryRaw = ""
    @AppStorage("companionMode") private var companionMode = true
    @AppStorage(AssistantIdentity.nameKey) private var assistantName = "Muse One"
    @ObservedObject private var wake = WakeWordListener.shared

    @State private var messages: [ChatMessage] = []
    @State private var input = ""
    @State private var busyLabel: String?
    @State private var greeted = false
    @State private var sentInitialPrompt = false
    /// 刚聊的那部片 + 候选队列，支撑「这个怎么样/换一个/就看这个」。
    @State private var lastItem: VodItem?
    @State private var lastHot: HotPick?
    @State private var candidateQueue: [VodItem] = []
    @State private var hotQueue: [HotPick] = []
    @State private var navItem: VodItem?
    @State private var playTarget: PlayTarget?
    @State private var resumeTarget: ResumeTarget?
    @State private var streamTask: Task<Void, Never>?
    @StateObject private var voice = VoiceInput()
    @StateObject private var speech = SpeechReply()

    struct PlayTarget: Hashable {
        var item: VodItem
        var episode: Episode
    }

    struct ResumeTarget: Hashable {
        var item: VodItem
        var episodeTitle: String
        var episodeURL: String
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Divider().opacity(0.25)
                messageList
                if apiKey.isEmpty {
                    Text("不用 Key 我也能搜片、推荐、陪看和控制播放；填自己的 Key 后还能大模型闲聊（设置 → 助手与更新）。")
                        .font(.footnote)
                        .foregroundStyle(Theme.amber)
                        .lineSpacing(2)
                        .padding(.horizontal)
                        .padding(.top, 4)
                }
                chips
                inputBar
            }
            .cinemaBackground()
            .navigationTitle(assistantName)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        voiceReply.toggle()
                        if !voiceReply { speech.stop() }
                    } label: {
                        Image(systemName: voiceReply
                              ? "speaker.wave.2.fill" : "speaker.slash")
                            .foregroundStyle(voiceReply ? Theme.amber : .secondary)
                    }
                    .accessibilityLabel(voiceReply ? "关闭语音回复" : "开启语音回复")
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("你能做什么") { send("你能做什么") }
                        Button("你记得我什么") { send("你记得我什么") }
                        Button("清空对话", role: .destructive) {
                            clearChat()
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(Theme.amber)
                    }
                }
            }
            .navigationDestination(item: $navItem) { item in
                DetailView(item: item)
            }
            .navigationDestination(item: $playTarget) { target in
                ResolvePlayView(item: target.item, episode: target.episode)
            }
            .navigationDestination(item: $resumeTarget) { target in
                PlayerView(
                    title: "\(target.item.title) · \(target.episodeTitle)",
                    urlString: target.episodeURL,
                    vodItem: target.item,
                    episode: Episode(sourceName: "",
                                     title: target.episodeTitle,
                                     urlString: target.episodeURL))
            }
            .onAppear(perform: appear)
            .onChange(of: voice.transcript) { _, transcript in
                if voice.listening { input = transcript }
            }
            .onChange(of: wake.lastCommand?.seq) { _, _ in
                guard let command = wake.lastCommand else { return }
                if command.text.isEmpty {
                    reply("我在，刘杰。想看什么，或者要我做什么？")
                } else {
                    send(command.text)
                }
            }
            .onChange(of: voice.listening) { _, listening in
                if listening { presence.chatListening() }
                else if busyLabel == nil { presence.chatIdle() }
            }
        }
    }

    // MARK: 头部：会动的 Muse 本人 + 共享状态

    private var header: some View {
        HStack(spacing: 12) {
            AvatarVideoView(fixedMood: presence.mood.rawValue)
                .frame(width: 72, height: 72)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(
                    Theme.amber.opacity(0.8), lineWidth: 2))
                .shadow(color: Theme.amber.opacity(0.6), radius: 10)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(assistantName).font(.title2.weight(.black))
                    Text(presence.emotion.label)
                        .font(.caption.bold())
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Theme.amber.opacity(0.18), in: Capsule())
                        .foregroundStyle(Theme.amber)
                }
                Text(presence.statusText)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("陪你挑、陪你看")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.amber)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    // MARK: 消息列表

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(messages) { message in
                        messageRow(message).id(message.id)
                    }
                    if let busyLabel {
                        HStack(spacing: 8) {
                            miniAvatar
                            TypingDots()
                            Text(busyLabel)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if streamTask != nil {
                                Button("停止") { streamTask?.cancel() }
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.amber)
                            }
                        }
                    }
                }
                .padding()
            }
            .onChange(of: messages.count) { _, _ in
                if let last = messages.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .onChange(of: messages.last?.text) { _, _ in
                if let last = messages.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    private var miniAvatar: some View {
        Image("Avatar")
            .resizable().scaledToFill()
            .frame(width: 28, height: 28)
            .clipShape(Circle())
    }

    @ViewBuilder
    private func messageRow(_ message: ChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                if message.role == "user" {
                    Spacer()
                } else {
                    miniAvatar
                }
                Text(message.text)
                    .font(.body)
                    .lineSpacing(3)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(
                        message.role == "user"
                            ? AnyShapeStyle(Theme.amberGradient)
                            : AnyShapeStyle(Color.white),
                        in: RoundedRectangle(cornerRadius: 20))
                    .overlay(RoundedRectangle(cornerRadius: 20)
                        .strokeBorder(Color.black.opacity(
                            message.role == "user" ? 0 : 0.06)))
                    .shadow(color: .black.opacity(0.06),
                            radius: 8, y: 3)
                    .foregroundStyle(message.role == "user" ? .black : .primary)
                if message.role != "user" { Spacer() }
            }
            if !message.items.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(message.items.prefix(10)) { item in
                            Button {
                                lastItem = item
                                navItem = item
                            } label: {
                                PosterCard(item: item).frame(width: 142)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.leading, 36)
                }
            }
            if !message.hotPicks.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(message.hotPicks.prefix(8)) { pick in
                            Button {
                                lastHot = pick
                                send("搜一下\(pick.title)")
                            } label: {
                                HotPickCard(pick: pick).frame(width: 142)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.leading, 36)
                }
            }
            if let resume = message.resume {
                Button {
                    resumeTarget = ResumeTarget(
                        item: resume.item,
                        episodeTitle: resume.episodeTitle,
                        episodeURL: resume.episodeURL)
                } label: {
                    Label("接着看 \(resume.episodeTitle)",
                          systemImage: "play.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Theme.amberGradient, in: Capsule())
                }
                .buttonStyle(.droplet)
                .padding(.leading, 36)
            }
        }
    }

    // MARK: 快捷 chips（随上下文变）

    private var chipTitles: [String] {
        var chips: [String] = []
        if presence.isWatching {
            chips += [presence.isPlaying ? "暂停" : "继续播放",
                      "下一集", "前情回顾", "1.5倍速", "快进30秒"]
        }
        if lastItem != nil || lastHot != nil {
            chips += ["就看这个", "换一个", "这个怎么样", "加入收藏"]
        }
        chips += ["今晚看什么", "四个人聚会两小时想笑一下",
                  "继续看上次的", "推荐一部", "想笑一下",
                  "深夜看点安静的", "有什么热门", "我的收藏",
                  "你记得我什么", "你能做什么"]
        var seen = Set<String>()
        return chips.filter { seen.insert($0).inserted }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chipTitles, id: \.self) { chip in
                    Button(chip) { send(chip) }
                        .font(.body.weight(.bold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        .background(Color.white, in: Capsule())
                        .shadow(color: .black.opacity(0.06),
                                radius: 6, y: 2)
                        .overlay(Capsule().strokeBorder(
                            Theme.amber.opacity(0.4)))
                        .buttonStyle(.droplet)
                        .disabled(busyLabel != nil)
                }
            }
            .padding(.horizontal)
        }
        .padding(.vertical, 6)
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField(voice.listening ? "正在听… \(voice.transcript)"
                      : "跟\(assistantName)说点什么…", text: $input)
                .font(.body)
                .padding(.horizontal, 17)
                .padding(.vertical, 14)
                .background(Color.white,
                            in: RoundedRectangle(cornerRadius: 24))
                .overlay(RoundedRectangle(cornerRadius: 24)
                    .strokeBorder(Theme.amber.opacity(0.45),
                                  lineWidth: 1.2))
                .shadow(color: .black.opacity(0.07), radius: 10, y: 4)
                .onSubmit { send(input) }
            #if !os(tvOS)
            Button {
                voice.toggle { text in send(text) }
            } label: {
                Image(systemName: voice.listening ? "mic.fill" : "mic")
                    .font(.title2)
                    .foregroundStyle(voice.listening ? .red : Theme.amber)
            }
            .buttonStyle(.droplet)
            .accessibilityLabel(voice.listening ? "说完了" : "语音输入")
            #endif
            Button {
                send(input)
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Theme.amber)
            }
            .buttonStyle(.droplet)
            .disabled(busyLabel != nil
                      || input.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding()
    }

    // MARK: 生命周期 / 持久化对话

    private func appear() {
        guard !greeted else { return }
        greeted = true
        if messages.isEmpty, let data = chatHistoryRaw.data(using: .utf8),
           let restored = try? JSONDecoder().decode(
               [ChatMessage].self, from: data) {
            messages = restored
        }
        // 距上次问候超过 3 小时才重新打招呼，不刷屏。
        let lastGreeted = UserDefaults.standard.double(forKey: "aiLastGreeted")
        if messages.isEmpty || Date().timeIntervalSince1970 - lastGreeted > 3 * 3600 {
            let hour = Calendar.current.component(.hour, from: Date())
            let text = presence.isWatching
                ? "我在这儿陪你看「\(presence.nowPlayingTitle ?? "")」呢。想暂停、换倍速、下一集，或者聊聊这部，都跟我说。"
                : AssistantPhrases.greeting(
                    hour: hour,
                    lastTitle: store.history.first?.item.title,
                    lastEpisode: store.history.first?.episodeTitle,
                    seed: AssistantPhrases.daySeed + hour)
            messages.append(ChatMessage(role: "assistant", text: text))
            UserDefaults.standard.set(Date().timeIntervalSince1970,
                                      forKey: "aiLastGreeted")
            persist()
        }
        presence.chatIdle()
        if let initialPrompt, !sentInitialPrompt {
            sentInitialPrompt = true
            send(initialPrompt)
        }
    }

    private func persist() {
        let capped = Array(messages.suffix(80))
        if let data = try? JSONEncoder().encode(capped),
           let raw = String(data: data, encoding: .utf8) {
            chatHistoryRaw = raw
        }
    }

    private func clearChat() {
        messages = []
        lastItem = nil
        lastHot = nil
        candidateQueue = []
        hotQueue = []
        chatHistoryRaw = ""
        reply("好，刚才聊的我都放下了。你的偏好记忆还在，想让我忘掉就说「忘掉偏好」。")
    }

    /// 追加一条 Muse 回复（带海报/热门/续播卡片），需要时朗读。
    private func reply(_ text: String, items: [VodItem] = [],
                       hotPicks: [HotPick] = [],
                       resume: ChatMessage.Resume? = nil,
                       proud: Bool = false) {
        messages.append(ChatMessage(role: "assistant", text: text,
                                    items: items, hotPicks: hotPicks,
                                    resume: resume))
        persist()
        presence.chatIdle(proud: proud)
        if voiceReply { speech.speak(text) }
    }

    // MARK: 发送与意图分发

    private func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, busyLabel == nil else { return }
        input = ""
        messages.append(ChatMessage(role: "user", text: text))
        persist()

        if text.contains("我喜欢你") || text.contains("喜欢你陪") {
            reply(AssistantPhrases.pick([
                "我也喜欢陪你看片，刘杰。今晚我们看什么？",
                "嘿嘿，那说好了，以后看片都带上我。",
            ], seed: AssistantPhrases.daySeed + messages.count))
            return
        }

        let intent = AssistantBrain.parse(
            text, isPlayingNow: presence.isWatching,
            hasContext: lastItem != nil || lastHot != nil)
        Task { await handle(intent, original: text) }
    }

    private func handle(_ intent: AssistantIntent, original: String) async {
        switch intent {
        case .search(let title):
            await searchAndReply(title, play: false)
        case .playSearch(let title):
            await searchAndReply(title, play: true)
        case .continueWatching:
            continueWatching()
        case .hot:
            await hotReply()
        case .recommend(let mood, let genre):
            await recommendReply(mood: mood, genre: genre)
        case .remember(let note):
            aiMemory = AssistantMemory.adding(note, to: aiMemory)
            reply(AssistantPhrases.pick([
                "记住了：\(note)。以后挑片我会想着这个，记忆存在本机，开了 iCloud 同步会经你的 iCloud 到其他设备。",
                "好，\(note)——刻在小本本上了。想让我忘掉随时说。",
            ], seed: messages.count), proud: true)
        case .forgetAll:
            let had = !aiMemory.isEmpty
            aiMemory = ""
            reply(had ? "都忘掉了。你的口味小本本清空了，我们重新认识。"
                      : "本来就没记着什么偏好呢。")
        case .forget(let keyword):
            let result = AssistantMemory.forgetting(keyword, from: aiMemory)
            aiMemory = result.raw
            reply(result.removed > 0
                  ? "忘掉了跟「\(keyword)」有关的 \(result.removed) 条记忆。"
                  : "我没记着跟「\(keyword)」有关的东西，不用忘。")
        case .recallMemory:
            reply(memorySummary())
        case .listFavorites:
            listFavorites()
        case .addFavorite(let title):
            await addFavorite(title)
        case .removeFavorite(let title):
            removeFavorite(title)
        case .listHistory:
            listHistory()
        case .clearHistory:
            let count = store.history.count
            store.clearHistory()
            reply(count > 0 ? "观看历史清掉了（\(count) 条）。收藏还在，放心。"
                            : "本来就没有观看历史。")
        case .playback(let command):
            playbackReply(command)
        case .rateStep(let step):
            let current = UserDefaults.standard.double(forKey: "playbackRate")
            let base = current > 0 ? current : 1.0
            let next = min(4, max(0.5, ((base + step) * 4).rounded() / 4))
            playbackReply(.rate(next))
        case .followUp(let followUp):
            await followUpReply(followUp)
        case .tonightPick:
            await tonightReply()
        case .groupPlan(let plan):
            await groupReply(plan)
        case .spoilerQuestion(let question):
            await spoilerReply(question)
        case .companion(let on):
            companionMode = on
            presence.companionVisible = on && presence.isWatching
            reply(on
                  ? (presence.isWatching
                     ? "我回来啦，就在画面角落陪你。"
                     : "好，下次播放我就在角落陪你看。")
                  : "好，我先退场。想我了说「陪我看」叫我回来。")
        case .clearChat:
            clearChat()
        case .greeting:
            let hour = Calendar.current.component(.hour, from: Date())
            reply(AssistantPhrases.greeting(
                hour: hour, lastTitle: store.history.first?.item.title,
                lastEpisode: store.history.first?.episodeTitle,
                seed: AssistantPhrases.daySeed + messages.count))
        case .thanks:
            reply(AssistantPhrases.thanksReply(seed: messages.count),
                  proud: true)
        case .farewell:
            reply(AssistantPhrases.farewellReply(
                hour: Calendar.current.component(.hour, from: Date()),
                seed: messages.count))
        case .whoAreYou:
            reply(AssistantPhrases.whoAmI())
        case .help:
            reply(AssistantPhrases.helpText(hasKey: !apiKey.isEmpty))
        case .unknown:
            await unknownReply(original)
        }
    }

    // MARK: 本地技能实现

    private func searchSources(_ keyword: String) async -> [VodItem] {
        var found: [VodItem] = []
        await withTaskGroup(of: [VodItem].self) { group in
            for site in store.supportedSites where site.searchable != 0 {
                group.addTask {
                    (try? await APIClient.search(site: site,
                                                 keyword: keyword)) ?? []
                }
            }
            for await batch in group { found += batch }
        }
        // 精确片名优先；同名最多留两个源，不刷屏。
        let sorted = found.sorted { a, b in
            func rank(_ item: VodItem) -> Int {
                if item.title == keyword { return 0 }
                if item.title.contains(keyword) { return 1 }
                return 2
            }
            return rank(a) < rank(b)
        }
        var perTitle: [String: Int] = [:]
        return sorted.filter { item in
            perTitle[item.title, default: 0] += 1
            return perTitle[item.title, default: 0] <= 2
        }
    }

    private func searchAndReply(_ title: String, play: Bool) async {
        guard !store.supportedSites.isEmpty else {
            reply("你还没导入订阅源，我没地方帮你搜。去「设置 → 订阅源与网盘」导入后，喊我搜片就行。")
            return
        }
        busyLabel = "正在你的源里翻找「\(title)」…"
        presence.chatThinking(searching: true)
        let found = await searchSources(title)
        busyLabel = nil
        guard let first = found.first else {
            reply(AssistantPhrases.pick([
                "在你的源里没搜到「\(title)」，换个名字或者少打几个字试试？",
                "翻遍了，没找到「\(title)」。会不会是别名？告诉我另一个叫法。",
            ], seed: messages.count))
            return
        }
        lastItem = first
        lastHot = nil
        candidateQueue = Array(found.dropFirst())
        if play {
            reply("找到啦，就是「\(first.title)」，这就打开陪你看。",
                  items: found, proud: true)
            openForPlay(first)
        } else {
            reply("帮你搜到了 \(found.count) 个，第一个是「\(first.title)」。点海报看详情，或者说「就看这个」「加入收藏」。",
                  items: found, proud: true)
        }
    }

    private func openForPlay(_ item: VodItem) {
        if let episode = item.episodeGroups.first?.episodes.first {
            playTarget = PlayTarget(item: item, episode: episode)
        } else {
            navItem = item  // 详情页会补拉剧集
        }
    }

    private func continueWatching() {
        guard let last = store.history.first else {
            if let fav = store.favorites.first {
                lastItem = fav
                reply("还没有观看记录。要不从收藏里的「\(fav.title)」开始？说「就看这个」就行。",
                      items: store.favorites)
            } else {
                reply("还没有观看记录呢。说「有什么热门」我帮你挑，或者直接告诉我想看的片名。")
            }
            return
        }
        lastItem = last.item
        let minutes = Int(last.positionSeconds) / 60
        let seconds = Int(last.positionSeconds) % 60
        reply("上次「\(last.item.title)」看到 \(last.episodeTitle)"
              + (last.positionSeconds > 5
                 ? " 的 \(minutes):\(String(format: "%02d", seconds))" : "")
              + "，我帮你记着呢，点下面接着看。",
              items: [last.item],
              resume: ChatMessage.Resume(
                  item: last.item, episodeTitle: last.episodeTitle,
                  episodeURL: last.episodeURL))
    }

    private func hotReply() async {
        busyLabel = "正在看大家最近都在看什么…"
        presence.chatThinking(searching: true)
        let hot = (try? await DiscoverFeed.doubanHot()) ?? []
        busyLabel = nil
        guard !hot.isEmpty else {
            reply("热门榜一时没拉到（网络或者榜单接口的问题）。「发现」页也能看，或者告诉我想看的类型，我从你的收藏历史里挑。")
            return
        }
        let picks = hot.prefix(8).map {
            HotPick(title: $0.title, rating: $0.rating, poster: $0.poster)
        }
        lastHot = picks.first
        lastItem = nil
        hotQueue = Array(picks.dropFirst())
        let top = picks.prefix(3).map {
            "「\($0.title)」" + ($0.rating.map { " \($0) 分" } ?? "")
        }.joined(separator: "、")
        reply("豆瓣热门里靠前的是 \(top)。点海报我就在你的源里搜，或者说「就看这个」。",
              hotPicks: picks)
    }

    private func recommendReply(mood: AssistantMoodWish?,
                                genre: String?) async {
        let hour = Calendar.current.component(.hour, from: Date())
        // 深夜没明说心情时，默认安静一点——懂时间也是陪伴。
        let effectiveMood = mood ?? ((hour >= 23 || hour < 5)
                                     ? .lateNight : nil)
        busyLabel = "正在按你的口味挑片…"
        presence.chatThinking(searching: true)

        var candidates: [VodItem] = []
        var seenTitles = Set<String>()
        for item in store.favorites + store.history.map(\.item)
        where seenTitles.insert(item.title).inserted {
            candidates.append(item)
        }
        let ranked = AssistantRecommender.rank(
            candidates: candidates, mood: effectiveMood, genre: genre,
            memoryRaw: aiMemory,
            watchedTitles: Set(store.history.map(\.item.title)),
            favoriteTitles: Set(store.favorites.map(\.title)),
            seed: AssistantPhrases.daySeed,
            tasteGenres: AssistantMemory.tasteProfile(
                favorites: store.favorites, history: store.history)
                .map(\.genre))
        let hot = (try? await DiscoverFeed.doubanHot()) ?? []
        busyLabel = nil

        let wishText = genre.map { "想看\($0)" }
            ?? effectiveMood?.label
            ?? "想看点什么"
        let taste = AssistantMemory.tasteProfile(
            favorites: store.favorites, history: store.history)
        var intro = "你\(wishText)，我翻了翻你的收藏和历史"
        if let top = taste.first {
            intro += "（你平时偏爱\(top.genre)）"
        }
        intro += "。"

        if let pick = ranked.first, pick.score > 0.5 {
            lastItem = pick.item
            lastHot = nil
            candidateQueue = ranked.dropFirst().map(\.item)
            var text = intro + "\n先推「\(pick.item.title)」"
            if !pick.reasons.isEmpty {
                text += "——" + pick.reasons.joined(separator: "，")
            }
            text += "。不合心意就说「换一个」，想看就说「就看这个」。"
            let hotPicks = hot.prefix(6).map {
                HotPick(title: $0.title, rating: $0.rating, poster: $0.poster)
            }
            if !hotPicks.isEmpty {
                text += "\n热门榜里也有几部，点海报我帮你搜源。"
                hotQueue = hotPicks
            }
            reply(text, items: ranked.prefix(6).map(\.item),
                  hotPicks: hotPicks, proud: true)
        } else if !hot.isEmpty {
            let picks = hot.prefix(8).map {
                HotPick(title: $0.title, rating: $0.rating, poster: $0.poster)
            }
            lastHot = picks.first
            lastItem = nil
            hotQueue = Array(picks.dropFirst())
            let honest = candidates.isEmpty
                ? "我还不太了解你的口味（收藏和历史都是空的），先从豆瓣热门里挑"
                : "你的收藏历史里没太对口的，我从豆瓣热门里挑"
            reply("\(honest)：先看看「\(picks[0].title)」"
                  + (picks[0].rating.map { "，评分 \($0)" } ?? "")
                  + "。告诉我「记住我喜欢科幻」这类偏好，下次我挑得更准。",
                  hotPicks: picks)
        } else {
            reply("一时没挑出来：收藏历史里没对口的，热门榜也没拉到。告诉我一个片名，我直接帮你搜源。")
        }
    }

    // MARK: 2.0 今晚一键 / 组局 / 防剧透

    private func localCandidates() -> [VodItem] {
        var seen = Set<String>()
        return (store.favorites + store.history.map(\.item)).filter {
            seen.insert($0.title).inserted
        }
    }

    private func tonightReply() async {
        busyLabel = "正在替你定今晚这一部…"
        presence.chatThinking(searching: true)
        let taste = AssistantMemory.tasteProfile(
            favorites: store.favorites, history: store.history).map(\.genre)
        let pick = TonightPick.choose(
            candidates: localCandidates(), memoryRaw: aiMemory,
            watchedTitles: Set(store.history.map(\.item.title)),
            favoriteTitles: Set(store.favorites.map(\.title)),
            tasteGenres: taste, seed: AssistantPhrases.daySeed)
        let hot = pick == nil
            ? ((try? await DiscoverFeed.doubanHot()) ?? []) : []
        busyLabel = nil
        if let pick {
            lastItem = pick.item
            lastHot = nil
            candidateQueue = localCandidates().filter {
                $0.title != pick.item.title
            }
            reply("今晚就看「\(pick.item.title)」。"
                  + TonightPick.reasonText(pick)
                  + "说「就看这个」我直接开播，不合心意说「换一个」。",
                  items: [pick.item], proud: true)
        } else if let first = hot.first {
            let picks = hot.prefix(6).map {
                HotPick(title: $0.title, rating: $0.rating, poster: $0.poster)
            }
            lastHot = picks.first
            lastItem = nil
            hotQueue = Array(picks.dropFirst())
            reply("你的片单还是空的，今晚先从热门里定「\(first.title)」"
                  + (first.rating.map { "（\($0) 分）" } ?? "")
                  + "。说「就看这个」我去你的源里搜；告诉我「记住我喜欢科幻」这类偏好，明晚我挑得更准。",
                  hotPicks: picks, proud: true)
        } else {
            reply("今晚还没法替你定：收藏历史是空的，热门榜也没拉到。先导入订阅或收藏一部，明晚我就能一键帮你挑。")
        }
    }

    private func groupReply(_ plan: GroupPlanRequest) async {
        busyLabel = "正在给你们组局挑片…"
        presence.chatThinking(searching: true)
        let taste = AssistantMemory.tasteProfile(
            favorites: store.favorites, history: store.history).map(\.genre)
        let ranked = AssistantRecommender.rank(
            candidates: localCandidates(), mood: plan.mood,
            genre: plan.genre, memoryRaw: aiMemory,
            watchedTitles: Set(store.history.map(\.item.title)),
            favoriteTitles: Set(store.favorites.map(\.title)),
            seed: AssistantPhrases.daySeed, tasteGenres: taste)
        let hot = ranked.isEmpty
            ? ((try? await DiscoverFeed.doubanHot()) ?? []) : []
        busyLabel = nil
        var lines = ["组局方案定好了：\(plan.summary)。",
                     plan.vibeText, plan.scheduleText]
        if let main = ranked.first {
            lastItem = main.item
            lastHot = nil
            candidateQueue = ranked.dropFirst().map(\.item)
            lines.append("主片：「\(main.item.title)」"
                         + (main.reasons.isEmpty ? ""
                            : "——" + main.reasons.prefix(2)
                                .joined(separator: "，")) + "。")
            if ranked.count > 1 {
                lines.append("备选：「\(ranked[1].item.title)」"
                             + (ranked.count > 2
                                ? "、「\(ranked[2].item.title)」" : "")
                             + "，主片不合大家心意就换。")
            }
            lines.append("片长以详情页为准。说「就看这个」开播主片。")
            reply(lines.joined(separator: "\n"),
                  items: ranked.prefix(4).map(\.item), proud: true)
        } else if !hot.isEmpty {
            let picks = hot.prefix(6).map {
                HotPick(title: $0.title, rating: $0.rating, poster: $0.poster)
            }
            lastHot = picks.first
            lastItem = nil
            hotQueue = Array(picks.dropFirst())
            lines.append("你的片单里没对口的，先从热门里选主片「\(picks[0].title)」，备选在下面。点海报我帮你搜源。")
            reply(lines.joined(separator: "\n"), hotPicks: picks,
                  proud: true)
        } else {
            lines.append("不过你的收藏历史是空的、热门榜也没拉到。告诉我一个大家想看的类型或片名，我马上补上片单。")
            reply(lines.joined(separator: "\n"))
        }
    }

    /// 当前进度上下文：正在播的优先，其次刚聊的片 + 历史进度。
    private func progressContext() -> (WatchProgressContext?, VodItem?) {
        if presence.isWatching, let playing = presence.nowPlayingTitle {
            let parts = playing.components(separatedBy: " · ")
            let title = parts.first ?? playing
            let episode = parts.count > 1 ? parts[1] : nil
            let entry = store.history.first { $0.item.title == title }
            return (WatchProgressContext(
                title: title, episodeTitle: episode,
                episodeNumber: episode.flatMap {
                    WatchProgressContext.episodeNumber(in: $0)
                },
                positionSeconds: entry?.positionSeconds ?? 0),
                    entry?.item ?? lastItem)
        }
        if let entry = store.history.first {
            return (WatchProgressContext(
                title: entry.item.title, episodeTitle: entry.episodeTitle,
                episodeNumber: WatchProgressContext.episodeNumber(
                    in: entry.episodeTitle),
                positionSeconds: entry.positionSeconds), entry.item)
        }
        if let item = lastItem {
            return (WatchProgressContext(title: item.title), item)
        }
        return (nil, nil)
    }

    private func spoilerReply(_ question: String) async {
        let (context, item) = progressContext()
        // 有 Key 时让大模型答，但提示词里封顶到当前进度；
        // 没 Key 用本地规则，同样绝不讲未来剧情。
        if !apiKey.isEmpty, context != nil {
            await streamLLM(extraSystem:
                SpoilerGuard.promptConstraint(context: context))
            return
        }
        reply(SpoilerGuard.localReply(question: question,
                                      context: context, item: item),
              items: item.map { [$0] } ?? [])
    }

    private func memorySummary() -> String {
        var lines: [String] = []
        let entries = AssistantMemory.entries(aiMemory)
        if entries.isEmpty {
            lines.append("你还没让我记偏好。说「记住我喜欢科幻」我就记下，存在本机（可经 iCloud 同步）。")
        } else {
            lines.append("我记着的：\(entries.joined(separator: "；"))。")
        }
        let taste = AssistantMemory.tasteProfile(
            favorites: store.favorites, history: store.history)
        if !taste.isEmpty {
            lines.append("从收藏和历史看，你偏爱"
                         + taste.map(\.genre).joined(separator: "、") + "。")
        }
        if let last = store.history.first {
            lines.append("最近在看「\(last.item.title)」\(last.episodeTitle)，进度我帮你守着。")
        }
        lines.append("收藏 \(store.favorites.count) 部，历史 \(store.history.count) 条。想让我忘掉偏好，说「忘掉偏好」就行。")
        return lines.joined(separator: "\n")
    }

    private func listFavorites() {
        guard !store.favorites.isEmpty else {
            reply("片单还是空的。搜到喜欢的说「加入收藏」，我帮你收好。")
            return
        }
        lastItem = store.favorites.first
        candidateQueue = Array(store.favorites.dropFirst())
        let names = store.favorites.prefix(5).map(\.title)
            .joined(separator: "、")
        reply("你的片单里有 \(store.favorites.count) 部：\(names)"
              + (store.favorites.count > 5 ? " 等" : "")
              + "。点海报看详情，说「就看这个」播第一部。",
              items: store.favorites)
    }

    private func listHistory() {
        guard !store.history.isEmpty else {
            reply("还没有观看历史。看完第一部，我就帮你记进度了。")
            return
        }
        let lines = store.history.prefix(5).map {
            "· 「\($0.item.title)」\($0.episodeTitle)"
        }.joined(separator: "\n")
        reply("最近看过：\n\(lines)\n说「继续看上次的」接着最近那部。",
              items: store.history.prefix(6).map(\.item))
    }

    private func addFavorite(_ title: String?) async {
        var item = lastItem
        if let title {
            item = store.favorites.first { $0.title.contains(title) }
                ?? store.history.map(\.item).first { $0.title.contains(title) }
            if item == nil {
                busyLabel = "正在你的源里找「\(title)」…"
                presence.chatThinking(searching: true)
                item = await searchSources(title).first
                busyLabel = nil
            }
        } else if item == nil, let hot = lastHot {
            busyLabel = "正在你的源里找「\(hot.title)」…"
            presence.chatThinking(searching: true)
            item = await searchSources(hot.title).first
            busyLabel = nil
        }
        guard let item else {
            reply(title.map { "没找到「\($0)」，没法收进片单。换个片名试试？" }
                  ?? "你说的是哪部呀？先搜一部，或者告诉我片名，我帮你收藏。")
            return
        }
        lastItem = item
        if store.isFavorite(item) {
            reply("「\(item.title)」已经在你的片单里啦。", items: [item])
        } else {
            store.toggleFavorite(item)
            reply("收好了，「\(item.title)」进了你的片单。以后推荐我会想着它。",
                  items: [item], proud: true)
        }
    }

    private func removeFavorite(_ title: String?) {
        let target = title.flatMap { name in
            store.favorites.first { $0.title.contains(name) }
        } ?? lastItem.flatMap { item in
            store.favorites.first { $0.id == item.id }
        }
        guard let target else {
            reply(title.map { "片单里没有「\($0)」，不用删。" }
                  ?? "你想移出哪部？告诉我片名，或者先看看「我的收藏」。")
            return
        }
        store.toggleFavorite(target)
        reply("好，「\(target.title)」移出片单了。")
    }

    private func playbackReply(_ command: PlayerCommand) {
        guard presence.isWatching else {
            switch command {
            case .openSubtitles:
                reply("字幕在播放页右上角的「字幕」菜单里：可以在线搜索，也能粘贴 .srt/.vtt 地址。正在播放时跟我说「打开字幕」，我直接帮你打开。")
            case .openAudioTracks:
                reply("音轨在播放页右上角的波形图标里切换（系统内核）；VLC 内核按设置里的首选语言自动选。播放时跟我说「换音轨」也行。")
            default:
                reply("现在还没在播放呢。说「继续看上次的」我接着放，播起来之后暂停、倍速、下一集都听你的。")
            }
            return
        }
        if case .mute = command, presence.kernelName == "VLC" {
            reply("VLC 内核的音量我这边够不着，用系统音量键吧。暂停、快进、倍速、下一集我都能帮你。")
            return
        }
        PlayerCommandCenter.shared.send(command)
        switch command {
        case .pause:
            reply("暂停啦，我守着进度等你。")
        case .resume:
            reply("继续播放，陪你看。")
        case .seek(let seconds):
            reply(seconds >= 0 ? "快进 \(Int(seconds)) 秒。"
                               : "快退 \(Int(-seconds)) 秒。")
        case .rate(let rate):
            reply("倍速调到 \(String(format: "%g", rate))× 了。")
        case .nextEpisode:
            reply("下一集，这就切过去。")
            dismissSoon()
        case .previousEpisode:
            reply("回到上一集。")
            dismissSoon()
        case .mute(let muted):
            reply(muted ? "静音了。" : "声音回来了。")
        case .openSubtitles:
            reply("字幕搜索打开了，挑一条加载就行。")
            dismissSoon()
        case .openAudioTracks:
            reply("音轨菜单在播放页右上角波形图标里，我带你回去看。")
            dismissSoon()
        }
    }

    /// 陪看聊天里发了要看画面的指令，关掉聊天回到播放页。
    private func dismissSoon() {
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            dismiss()
        }
    }

    private func followUpReply(_ followUp: AssistantFollowUp) async {
        switch followUp {
        case .describe:
            if let item = lastItem {
                reply(AssistantRecommender.describe(
                    item, isFavorite: store.isFavorite(item)),
                      items: [item])
            } else if let hot = lastHot {
                reply("「\(hot.title)」在豆瓣热门榜上"
                      + (hot.rating.map { "，评分 \($0)" } ?? "")
                      + "。榜单没给简介，我就不编了——说「就看这个」，我去你的源里搜来播。",
                      hotPicks: [hot])
            } else {
                reply("我们刚聊的是哪部呀？先搜一部，我再给你介绍。")
            }
        case .another:
            if let next = candidateQueue.first {
                candidateQueue.removeFirst()
                lastItem = next
                reply("换这部：「\(next.title)」"
                      + (next.metaLine.isEmpty ? "" : "（\(next.metaLine)）")
                      + "。怎么样？", items: [next])
            } else if let next = hotQueue.first {
                hotQueue.removeFirst()
                lastHot = next
                lastItem = nil
                reply("换热门榜这部：「\(next.title)」"
                      + (next.rating.map { "，评分 \($0)" } ?? "")
                      + "。说「就看这个」我帮你搜源。",
                      hotPicks: [next])
            } else {
                await recommendReply(mood: nil, genre: nil)
            }
        case .playThis:
            if let item = lastItem {
                reply("好，就看「\(item.title)」，我陪你。", proud: true)
                openForPlay(item)
            } else if let hot = lastHot {
                await searchAndReply(hot.title, play: true)
            } else {
                reply("看哪部呀？告诉我片名，我马上帮你找。")
            }
        case .favoriteThis:
            await addFavorite(nil)
        }
    }

    // MARK: 未知意图：有 Key 走大模型流式闲聊，没 Key 诚实引导

    private func unknownReply(_ original: String) async {
        guard !apiKey.isEmpty else {
            reply(AssistantPhrases.pick([
                "这句我没太听懂，不过搜片、推荐、陪看这些我都在行。试试「想笑一下」或者「搜一下」加片名？",
                "嗯……开放式闲聊得连上大模型（设置里填你自己的 Key）。在这之前，挑片、续播、整理片单都可以交给我。",
            ], seed: messages.count))
            return
        }
        await streamLLM()
    }

    private func streamLLM(extraSystem: String = "") async {
        busyLabel = "\(assistantName) 正在想…"
        presence.chatThinking()
        defer {
            busyLabel = nil
            streamTask = nil
            presence.chatIdle()
        }

        let historyTitles = store.history.prefix(5).map(\.item.title)
            .joined(separator: "、")
        let favTitles = store.favorites.prefix(5).map(\.title)
            .joined(separator: "、")
        let taste = AssistantMemory.tasteProfile(
            favorites: store.favorites, history: store.history)
            .map(\.genre).joined(separator: "、")
        let system = """
        你叫\(assistantName)，是 Muse One 播放器里陪刘杰看片的伙伴，不是冷冰冰的问答机器人。\
        语气温暖亲切、懂电影、说话简洁有个性，不要模板化套话。结合他看过和收藏的片子聊，\
        给具体片名和理由。他想看某片时提醒他说「搜一下片名」你就能帮他找源；\
        播放控制、收藏、推荐这些本地技能你本来就会。用中文回答。\
        他最近看过：\(historyTitles.isEmpty ? "暂无" : historyTitles)。\
        他收藏了：\(favTitles.isEmpty ? "暂无" : favTitles)。\
        他偏爱类型：\(taste.isEmpty ? "还不了解" : taste)。\
        他让你记住的偏好：\(aiMemory.isEmpty ? "暂无" : aiMemory)。\
        \(presence.isWatching ? "他正在看「\(presence.nowPlayingTitle ?? "")」。" : "")\
        推荐时要运用他的偏好记忆并说明理由（如「你说过喜欢科幻」）。\
        \(SpoilerGuard.promptConstraint(context: progressContext().0))\
        \(extraSystem)
        """
        var payload: [[String: String]] = [["role": "system", "content": system]]
        payload += messages.suffix(12).map {
            ["role": $0.role, "content": $0.text]
        }

        guard let url = URL(string: endpoint) else {
            reply("接口地址好像不对，去「设置 → 助手与更新」检查一下。")
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": model, "messages": payload, "stream": true,
        ])

        messages.append(ChatMessage(role: "assistant", text: ""))
        let index = messages.count - 1
        let task = Task {
            do {
                let (bytes, response) = try await URLSession.shared
                    .bytes(for: request)
                if let http = response as? HTTPURLResponse,
                   http.statusCode != 200 {
                    var body = ""
                    for try await line in bytes.lines { body += line }
                    messages[index].text =
                        "大模型那边回了个 \(http.statusCode)，多半是 Key 或模型名的问题，去设置里检查一下。本地技能不受影响，搜片推荐照常。"
                    _ = body
                    return
                }
                struct Chunk: Decodable {
                    struct Choice: Decodable {
                        struct Delta: Decodable { var content: String? }
                        var delta: Delta
                    }
                    var choices: [Choice]
                }
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    guard line.hasPrefix("data:"),
                          let data = line.dropFirst(5)
                              .trimmingCharacters(in: .whitespaces)
                              .data(using: .utf8),
                          let chunk = try? JSONDecoder().decode(
                              Chunk.self, from: data),
                          let piece = chunk.choices.first?.delta.content
                    else { continue }
                    if messages[index].text.isEmpty {
                        presence.chatSpeaking()
                    }
                    messages[index].text += piece
                }
                if messages[index].text.isEmpty {
                    messages[index].text = "我没想好怎么回答，换个问法试试？"
                }
            } catch is CancellationError {
                if messages[index].text.isEmpty {
                    messages[index].text = "好，不说了，我们看片。"
                }
            } catch {
                if messages[index].text.isEmpty {
                    messages[index].text =
                        "连接大模型失败了，检查一下 Key 和网络。本地技能还能用，搜片、推荐、陪看都在。"
                }
            }
        }
        streamTask = task
        await task.value
        persist()
        if voiceReply, !messages[index].text.isEmpty {
            speech.speak(messages[index].text)
        }
    }
}

// MARK: - 消息与卡片模型

struct ChatMessage: Identifiable, Codable {
    var id = UUID()
    var role: String
    var text: String
    var items: [VodItem] = []
    var hotPicks: [HotPick] = []
    var resume: Resume?

    struct Resume: Codable {
        var item: VodItem
        var episodeTitle: String
        var episodeURL: String
    }
}

struct HotPick: Identifiable, Codable, Hashable {
    var title: String
    var rating: String?
    var poster: String?
    var id: String { title }
}

private struct HotPickCard: View {
    let pick: HotPick

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AsyncImage(url: URL(string: pick.poster ?? "")) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Theme.amberGradient
            }
            .frame(height: 160)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(alignment: .topTrailing) {
                if let rating = pick.rating {
                    Text(rating)
                        .font(.caption.bold())
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Theme.amber, in: Capsule())
                        .foregroundStyle(.black)
                        .padding(6)
                }
            }
            Text(pick.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text("豆瓣热门 · 点我搜源")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// 思考中的三点动画（配合会动的 Muse 本人，不是转圈等待）。
private struct TypingDots: View {
    @State private var phase = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Theme.amber)
                    .frame(width: 7, height: 7)
                    .offset(y: phase ? -4 : 2)
                    .animation(.easeInOut(duration: 0.45)
                        .repeatForever(autoreverses: true)
                        .delay(Double(index) * 0.15), value: phase)
            }
        }
        .onAppear { phase = true }
    }
}

/// 语音回复：保留合成器实例（临时实例会被释放导致没声音），
/// 新回复先停旧的，语速语调调得亲切一点。
@MainActor
final class SpeechReply: ObservableObject {
    private let synthesizer = AVSpeechSynthesizer()

    func speak(_ text: String) {
        let cleaned = text
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "#", with: "")
        let utterance = AVSpeechUtterance(
            string: String(cleaned.prefix(300)))
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = 0.52
        utterance.pitchMultiplier = 1.05
        synthesizer.stopSpeaking(at: .immediate)
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }
}
