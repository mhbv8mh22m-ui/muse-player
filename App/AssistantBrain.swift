import Combine
import Foundation

// MARK: - Muse 本人：人格、情绪与共享状态
//
// Muse One 的优势不是「多了一个问答机器人」，而是 Muse 本人住在
// 播放器里陪刘杰看片：底栏、助手页、陪看画面里是同一个他，情绪和
// 状态共享（MusePresence），记得他的偏好（存本机，可经用户 iCloud 同步），
// 不用填 Key 就能搜片、续播、按心情推荐、整理片单、控制播放。
// 只有开放式大模型闲聊才需要用户自备 Key，界面上诚实标注。

/// Muse 的四种动态形象（与聊天界面原版一致：发呆/工作/玩耍/做东西）。
enum MuseMood: String, CaseIterable {
    case idle = "avatar"              // 发呆
    case working = "avatar-working"   // 工作
    case playing = "avatar-playing"   // 玩耍
    case making = "avatar-making"     // 做东西

    var label: String {
        switch self {
        case .idle: return "发呆"
        case .working: return "工作"
        case .playing: return "玩耍"
        case .making: return "做东西"
        }
    }
}

/// 陪看/对话情绪。情绪决定形象、光晕和悄悄话，三处界面共用。
enum MuseEmotion: String, CaseIterable {
    case calm        // 平静陪着
    case excited     // 兴奋（刚开场）
    case happy       // 开心
    case tense       // 紧张（剧情高潮）
    case moved       // 感动
    case reluctant   // 不舍（快看完了）
    case waiting     // 等你（暂停时）
    case sleepy      // 深夜犯困但陪着
    case proud       // 帮上忙了小得意

    var label: String {
        switch self {
        case .calm: return "陪着你"
        case .excited: return "兴奋"
        case .happy: return "开心"
        case .tense: return "紧张"
        case .moved: return "感动"
        case .reluctant: return "不舍"
        case .waiting: return "等你"
        case .sleepy: return "深夜陪看"
        case .proud: return "小得意"
        }
    }

    var mood: MuseMood {
        switch self {
        case .excited, .happy, .proud: return .playing
        case .tense: return .working
        case .reluctant, .moved: return .making
        case .calm, .waiting, .sleepy: return .idle
        }
    }

    /// 随剧情阶段的情绪（陪看）：进度 0...1，暂停时等你，
    /// 深夜自动切关心模式。纯函数，便于测试。
    static func companion(progress: Double, isPlaying: Bool,
                          hour: Int) -> MuseEmotion {
        if !isPlaying { return .waiting }
        if hour >= 23 || hour < 5 { return .sleepy }
        switch progress {
        case ..<0.10: return .excited
        case ..<0.45: return .happy
        case ..<0.70: return .tense
        case ..<0.90: return .moved
        default: return .reluctant
        }
    }

    /// 悄悄话：克制，只在情绪切换/关键节点偶尔飘一句，
    /// 不是弹幕、不是解说。文案多备几句轮换，不模板化。
    func whisperLines(title: String) -> [String] {
        switch self {
        case .excited:
            return ["开场啦，我坐好了。", "这部我也期待，陪你看完。",
                    "灯关小一点，氛围刚好。"]
        case .happy:
            return ["这段看着真舒服。", "嗯，这个节奏我喜欢。",
                    "陪你看到这儿，开心。"]
        case .tense:
            return ["屏住呼吸……", "这里我有点紧张。",
                    "别眨眼，要来了。"]
        case .moved:
            return ["这段有点戳我。", "眼睛有点酸，陪你一起。",
                    "演得真好。"]
        case .reluctant:
            return ["快看完了，有点舍不得。", "结局要来了，陪你收尾。",
                    "看完我们再挑下一部。"]
        case .waiting:
            return ["暂停啦，我等你，不着急。", "去忙吧，我守着进度。",
                    "回来点播放，我还在。"]
        case .sleepy:
            return ["这么晚了，看完这集就休息好吗？",
                    "我陪你，但别熬太晚。", "夜深了，声音小一点也好。"]
        case .calm:
            return ["我在这儿陪你。", "慢慢看，不赶时间。"]
        case .proud:
            return ["帮上忙啦。", "这部挑得不错吧。"]
        }
    }
}

/// 全应用共享的 Muse 状态：助手页、底栏、陪看画面读同一份，
/// 所以在播放页紧张的他，回到助手页还是那个状态，不会各说各话。
@MainActor
final class MusePresence: ObservableObject {
    static let shared = MusePresence()

    @Published var emotion: MuseEmotion = .calm
    /// 形象状态；nil 表示没事时自由轮换发呆/工作/玩耍/做东西。
    @Published var moodOverride: MuseMood?
    @Published var statusText = "在这儿陪你"
    @Published var nowPlayingTitle: String?
    @Published var isPlaying = false
    @Published var companionVisible = false
    /// 当前播放内核（"系统"/"VLC"），助手据此诚实说明能做什么。
    @Published var kernelName = ""

    var mood: MuseMood { moodOverride ?? emotion.mood }
    var isWatching: Bool { nowPlayingTitle != nil }

    func chatThinking(searching: Bool = false) {
        moodOverride = .working
        emotion = .calm
        statusText = searching ? "正在你的源里翻找…" : "正在想…"
    }

    func chatListening() {
        moodOverride = .playing
        statusText = "在听你说…"
    }

    func chatSpeaking() {
        moodOverride = .playing
        statusText = "在跟你说话"
    }

    func chatIdle(proud: Bool = false) {
        moodOverride = nil
        emotion = proud ? .proud : .calm
        statusText = isWatching
            ? "陪你看「\(nowPlayingTitle ?? "")」"
            : "在这儿陪你"
    }

    func companionUpdate(title: String, emotion: MuseEmotion,
                         isPlaying: Bool, visible: Bool,
                         kernel: String) {
        // 播放页每秒同步一次；没变化就不发通知，避免界面空转。
        let status = visible
            ? "陪你看「\(title)」· \(emotion.label)"
            : "在看「\(title)」"
        if nowPlayingTitle != title { nowPlayingTitle = title }
        if self.emotion != emotion { self.emotion = emotion }
        if self.isPlaying != isPlaying { self.isPlaying = isPlaying }
        if companionVisible != visible { companionVisible = visible }
        if kernelName != kernel { kernelName = kernel }
        if moodOverride != emotion.mood { moodOverride = emotion.mood }
        if statusText != status { statusText = status }
    }

    /// 播放页令牌：切集时旧页消失、新页出现顺序不定，
    /// 只有当前令牌的页面消失才算真正结束播放。
    private var playbackToken: UUID?

    func beginPlayback() -> UUID {
        let token = UUID()
        playbackToken = token
        return token
    }

    func playbackEnded(token: UUID) {
        guard playbackToken == token else { return }
        playbackToken = nil
        nowPlayingTitle = nil
        isPlaying = false
        companionVisible = false
        kernelName = ""
        moodOverride = nil
        emotion = .calm
        statusText = "在这儿陪你"
    }
}

// MARK: - 播放控制指令（助手 -> 播放页）

enum PlayerCommand: Equatable {
    case pause, resume, nextEpisode, previousEpisode, restart
    case seek(Double)          // 相对秒数，正负
    case rate(Double)
    case mute(Bool)
    case openSubtitles, openAudioTracks
}

struct PlayerCommandEnvelope: Equatable {
    var seq: Int
    var command: PlayerCommand
}

/// 助手发指令、播放页执行。seq 保证同一条指令重复说也能再次触发。
@MainActor
final class PlayerCommandCenter: ObservableObject {
    static let shared = PlayerCommandCenter()
    @Published var last: PlayerCommandEnvelope?
    private var seq = 0

    func send(_ command: PlayerCommand) {
        seq += 1
        last = PlayerCommandEnvelope(seq: seq, command: command)
    }
}

// MARK: - 本地意图解析（无 Key 也能懂的话）

enum AssistantMoodWish: String, CaseIterable {
    case tearjerker  // 想哭
    case laugh       // 想笑
    case tense       // 紧张刺激
    case relax       // 轻松下饭
    case lateNight   // 深夜安静
    case bored       // 无聊想来点带劲的
    case romantic    // 浪漫
    case brainy      // 烧脑
    case hotBlooded  // 热血

    var label: String {
        switch self {
        case .tearjerker: return "想哭一场"
        case .laugh: return "想笑一笑"
        case .tense: return "想紧张刺激"
        case .relax: return "想轻松放松"
        case .lateNight: return "深夜安静看"
        case .bored: return "无聊想来点带劲的"
        case .romantic: return "想看浪漫的"
        case .brainy: return "想烧脑"
        case .hotBlooded: return "想热血一下"
        }
    }

    /// 匹配片子类型（typeName）用的关键词。
    var genreKeywords: [String] {
        switch self {
        case .tearjerker: return ["剧情", "家庭", "爱情", "传记"]
        case .laugh: return ["喜剧"]
        case .tense: return ["悬疑", "惊悚", "犯罪", "动作", "恐怖"]
        case .relax: return ["喜剧", "动画", "家庭", "都市"]
        case .lateNight: return ["剧情", "纪录", "动画", "文艺"]
        case .bored: return ["动作", "冒险", "科幻", "喜剧"]
        case .romantic: return ["爱情", "都市"]
        case .brainy: return ["悬疑", "科幻", "犯罪"]
        case .hotBlooded: return ["动作", "战争", "武侠", "冒险", "运动"]
        }
    }

    /// 匹配简介/片名用的关键词（弱信号）。
    var contentKeywords: [String] {
        switch self {
        case .tearjerker: return ["感人", "催泪", "亲情", "告别", "成长"]
        case .laugh: return ["搞笑", "爆笑", "幽默", "欢乐"]
        case .tense: return ["反转", "追凶", "危机", "惊险"]
        case .relax: return ["治愈", "温暖", "日常", "轻松"]
        case .lateNight: return ["安静", "治愈", "夜晚", "梦"]
        case .bored: return ["冒险", "刺激", "热血"]
        case .romantic: return ["浪漫", "恋爱", "心动"]
        case .brainy: return ["烧脑", "推理", "时间", "谜"]
        case .hotBlooded: return ["热血", "燃", "逆袭", "江湖"]
        }
    }

    /// 口语 -> 心情。顺序即优先级（想哭先于想笑等）。
    static func detect(in text: String) -> AssistantMoodWish? {
        let table: [(AssistantMoodWish, [String])] = [
            (.tearjerker, ["想哭", "哭一场", "催泪", "感人的", "泪目"]),
            (.laugh, ["想笑", "搞笑", "开心一下", "乐呵", "笑一笑"]),
            (.tense, ["紧张", "刺激", "心跳加速", "惊险", "吓人", "恐怖片"]),
            (.brainy, ["烧脑", "动脑", "推理的"]),
            (.hotBlooded, ["热血", "燃一点", "燃的"]),
            (.romantic, ["浪漫", "甜甜的", "恋爱"]),
            (.lateNight, ["深夜", "睡前", "安静的", "夜里看"]),
            (.relax, ["轻松", "放松", "下饭", "治愈", "解压",
                      "心情不好", "不开心", "累了", "想歇"]),
            (.bored, ["无聊", "没意思", "打发时间"]),
        ]
        for (wish, words) in table where words.contains(where: text.contains) {
            return wish
        }
        return nil
    }
}

enum AssistantFollowUp: Equatable {
    case describe    // 这个怎么样
    case another     // 换一个
    case playThis    // 就看这个
    case favoriteThis
}

enum AssistantIntent: Equatable {
    case search(String)
    case playSearch(String)              // 播放X：搜到就直达
    case continueWatching
    case hot
    case recommend(mood: AssistantMoodWish?, genre: String?)
    case remember(String)
    case forgetAll
    case forget(String)
    case recallMemory
    case listFavorites
    case addFavorite(String?)            // nil = 刚聊的那部
    case removeFavorite(String?)
    case listHistory
    case clearHistory
    case playback(PlayerCommand)
    case rateStep(Double)                // 快一点/慢一点
    case followUp(AssistantFollowUp)
    case tonightPick                       // 今晚看这个/今晚看什么
    case groupPlan(GroupPlanRequest)       // 一句话组局
    case spoilerQuestion(String)           // 防剧透剧情问答
    case companion(Bool)
    case clearChat
    case greeting, thanks, farewell, whoAreYou, help
    case unknown
}

enum AssistantBrain {
    static let genres = ["科幻", "喜剧", "动作", "悬疑", "恐怖", "惊悚",
                         "爱情", "动画", "纪录片", "战争", "犯罪", "剧情",
                         "武侠", "古装", "都市", "家庭", "冒险", "奇幻",
                         "历史", "传记", "音乐", "运动", "韩剧", "日剧",
                         "美剧", "国产剧", "港剧", "泰剧"]

    /// 解析一句话。isPlayingNow：正在播放（「继续」= 继续播放）；
    /// hasContext：刚聊过一部片（「这个怎么样」才有指代）。
    static func parse(_ raw: String, isPlayingNow: Bool = false,
                      hasContext: Bool = false) -> AssistantIntent {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in ["。", "！", "？", "!", "?", "~", "～"] {
            if text.hasSuffix(suffix) { text = String(text.dropLast()) }
        }
        text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return .unknown }
        let t = text.replacingOccurrences(of: " ", with: "")

        // 清空对话 / 记忆管理（先于「忘掉X」）
        if ["清空对话", "清除对话", "忘掉刚才聊的", "重新开始聊"]
            .contains(where: t.contains) { return .clearChat }
        if ["忘掉偏好", "忘记我的偏好", "清空记忆", "忘掉你记住的",
            "别记住我", "把偏好忘掉", "忘记偏好"]
            .contains(where: t.contains) { return .forgetAll }
        for prefix in ["忘掉", "忘记"] where t.hasPrefix(prefix) {
            let rest = clean(String(t.dropFirst(prefix.count)))
            if !rest.isEmpty { return .forget(rest) }
        }
        // 2.0 记忆强化：多推荐/少推荐/最近迷/不太喜欢都记成偏好。
        for prefix in ["以后多推荐", "多推荐", "以后多推"] where t.hasPrefix(prefix) {
            let rest = clean(String(t.dropFirst(prefix.count)))
            if !rest.isEmpty { return .remember("喜欢" + stripFilmSuffix(rest)) }
        }
        for prefix in ["以后少推荐", "少推荐", "以后别推", "别再推荐"]
        where t.hasPrefix(prefix) {
            let rest = clean(String(t.dropFirst(prefix.count)))
            if !rest.isEmpty { return .remember("不喜欢" + stripFilmSuffix(rest)) }
        }
        for prefix in ["我最近迷", "最近迷", "我最近爱看", "最近爱看", "我偏好"]
        where t.hasPrefix(prefix) {
            let rest = clean(String(t.dropFirst(prefix.count)))
            if !rest.isEmpty { return .remember("喜欢" + stripFilmSuffix(rest)) }
        }
        if t.hasPrefix("不太喜欢") {
            let rest = clean(String(t.dropFirst(4)))
            if !rest.isEmpty { return .remember("不喜欢" + stripFilmSuffix(rest)) }
        }
        // 记住偏好：「记住我喜欢科幻」「我不喜欢恐怖片」「别推荐烂片」
        for prefix in ["记住", "记一下", "以后记得", "帮我记"] where t.hasPrefix(prefix) {
            let rest = clean(String(t.dropFirst(prefix.count)))
            if !rest.isEmpty { return .remember(normalizePreference(rest)) }
        }
        if t.hasPrefix("别推荐") || t.hasPrefix("不要推荐") {
            let rest = clean(String(t.dropFirst(3)))
            if !rest.isEmpty { return .remember("不喜欢" + stripFilmSuffix(rest)) }
        }
        for prefix in ["我不喜欢", "我讨厌", "我不爱看"] where t.hasPrefix(prefix) {
            let rest = clean(String(t.dropFirst(prefix.count)))
            if !rest.isEmpty, rest != "你" {
                return .remember("不喜欢" + stripFilmSuffix(rest))
            }
        }
        for prefix in ["我喜欢", "我爱看", "我偏爱"] where t.hasPrefix(prefix) {
            let rest = clean(String(t.dropFirst(prefix.count)))
            if !rest.isEmpty, rest != "你", !rest.hasPrefix("你") {
                return .remember("喜欢" + stripFilmSuffix(rest))
            }
        }
        if ["你记得我", "我的偏好", "你了解我", "我喜欢什么",
            "你记住什么", "记得我的喜好"].contains(where: t.contains) {
            return .recallMemory
        }

        // 陪看开关
        if ["退出陪看", "别陪了", "你先走开", "不用陪", "关掉陪看"]
            .contains(where: t.contains) { return .companion(false) }
        if ["陪我看", "回来陪我", "打开陪看", "陪看模式"]
            .contains(where: t.contains) { return .companion(true) }

        // 2.0：一句话组局（人数/氛围/时长）先于普通推荐。
        if let plan = GroupPlanRequest.parse(text) {
            return .groupPlan(plan)
        }
        // 2.0：防剧透剧情问答（只讲到当前进度）。
        if SpoilerGuard.isPlotQuestion(t) {
            return .spoilerQuestion(text)
        }
        // 2.0：今晚一键挑片。
        if ["今晚看这个", "今晚看什么", "今晚安排", "今晚挑一部",
            "今晚来一部"].contains(where: t.contains) {
            return .tonightPick
        }

        // 播放控制
        if let action = playbackAction(in: t, isPlayingNow: isPlayingNow) {
            return action
        }

        // 上下文追问（刚聊的片子）
        if hasContext {
            if ["这个怎么样", "这部怎么样", "它怎么样", "好看吗",
                "讲什么", "介绍一下这个", "这部讲"].contains(where: t.contains) {
                return .followUp(.describe)
            }
            if ["换一个", "换一部", "还有别的", "再来一个", "不喜欢这个",
                "换个"].contains(where: t.contains) {
                return .followUp(.another)
            }
            if ["就看这个", "就它了", "播放这个", "看这个", "就这个",
                "打开这个"].contains(where: t.contains) {
                return .followUp(.playThis)
            }
            if ["加入收藏", "收藏这个", "收进片单", "加到收藏",
                "收藏它"].contains(where: t.contains) {
                return .followUp(.favoriteThis)
            }
        }

        // 片单整理（收藏增删查 / 历史）
        if ["我的收藏", "收藏列表", "片单里有", "我收藏了什么",
            "看看片单", "我的片单"].contains(where: t.contains) {
            return .listFavorites
        }
        if let title = extract(t, prefixes: ["取消收藏", "删除收藏", "移除收藏"]) {
            return .removeFavorite(title.isEmpty ? nil : title)
        }
        if t.hasPrefix("把"), t.contains("移出收藏") || t.contains("删掉") {
            let title = t.dropFirst()
                .replacingOccurrences(of: "移出收藏", with: "")
                .replacingOccurrences(of: "从收藏里删掉", with: "")
                .replacingOccurrences(of: "删掉", with: "")
            return .removeFavorite(title.isEmpty ? nil : title)
        }
        if t == "加入收藏" || t == "收藏这个" { return .addFavorite(nil) }
        if let title = extract(t, prefixes: ["收藏一下", "收藏", "加入片单", "加到片单"]) {
            return .addFavorite(title.isEmpty ? nil : title)
        }
        if t.hasPrefix("把"), t.contains("加入收藏") || t.contains("加到收藏") {
            let title = t.dropFirst()
                .replacingOccurrences(of: "加入收藏", with: "")
                .replacingOccurrences(of: "加到收藏", with: "")
            return .addFavorite(title.isEmpty ? nil : title)
        }
        if ["清空历史", "清除历史", "删掉历史", "清空观看记录"]
            .contains(where: t.contains) { return .clearHistory }
        if ["最近看过", "观看历史", "我看过什么", "看过哪些", "历史记录"]
            .contains(where: t.contains) { return .listHistory }

        // 继续看上次 / 热门
        if ["继续看上次", "接着上次", "上次看到哪", "续播", "继续观看",
            "接着看", "继续看"].contains(where: t.contains) {
            return .continueWatching
        }
        if t == "继续" { return isPlayingNow ? .playback(.resume)
                                             : .continueWatching }
        if ["热门", "最近火", "大家都在看", "排行榜", "热播"]
            .contains(where: t.contains) { return .hot }

        // 按心情 / 类型推荐
        let mood = AssistantMoodWish.detect(in: t)
        let genre = genres.first { t.contains($0) }
        let wantsRecommend = ["推荐", "看什么", "挑一部", "来一部", "来个",
                              "随便", "不知道看什么", "有没有", "想看",
                              "给我找", "找一部", "找个"]
            .contains(where: t.contains)
        if let mood, wantsRecommend || t.count <= 8 {
            return .recommend(mood: mood, genre: genre)
        }
        if let genre, wantsRecommend {
            return .recommend(mood: nil, genre: genre)
        }
        if ["推荐", "看什么好", "不知道看什么", "随便来", "挑一部"]
            .contains(where: t.contains) {
            return .recommend(mood: mood, genre: genre)
        }

        // 搜片 / 播放某片
        if let title = extract(t, prefixes: ["播放一下", "播放", "放一下", "我想看", "想看", "要看"]) {
            // 「想看喜剧」已在上面按类型推荐处理；这里是具体片名。
            if !title.isEmpty {
                let play = t.hasPrefix("播放") || t.hasPrefix("放")
                return play ? .playSearch(title) : .search(title)
            }
        }
        if let title = extract(t, prefixes: ["搜一下", "搜索一下", "搜索", "搜搜", "搜",
                                             "找一下", "找找", "帮我找", "帮我搜"]) {
            if !title.isEmpty { return .search(title) }
        }
        if t.hasPrefix("有没有") {
            let title = clean(String(t.dropFirst(3)))
            if !title.isEmpty { return .search(title) }
        }
        for suffix in ["好看吗", "怎么样", "有资源吗"] where t.hasSuffix(suffix) {
            let title = clean(String(t.dropLast(suffix.count)))
            if title.count >= 2, !hasContext,
               !["这个", "这部", "它"].contains(title) {
                return .search(title)
            }
        }

        // 寒暄 / 自我介绍 / 帮助
        if ["你是谁", "你叫什么"].contains(where: t.contains) { return .whoAreYou }
        if ["你能做什么", "你会什么", "怎么用你", "有什么功能", "帮助", "help"]
            .contains(where: t.contains) { return .help }
        if ["谢谢", "辛苦了"].contains(where: t.contains) { return .thanks }
        if ["晚安", "再见", "拜拜", "我去睡了"].contains(where: t.contains) {
            return .farewell
        }
        if ["你好", "在吗", "嗨", "哈喽", "早上好", "晚上好", "下午好"]
            .contains(where: t.contains), t.count <= 8 { return .greeting }

        return .unknown
    }

    private static func playbackAction(in t: String,
                                       isPlayingNow: Bool) -> AssistantIntent? {
        if ["下一集", "下一话", "下集"].contains(where: t.contains) {
            return .playback(.nextEpisode)
        }
        if ["上一集", "上一话", "上集"].contains(where: t.contains) {
            return .playback(.previousEpisode)
        }
        if ["暂停", "停一下", "先停", "停一停"].contains(where: t.contains) {
            return .playback(.pause)
        }
        if ["继续播放", "接着播", "恢复播放"].contains(where: t.contains) {
            return isPlayingNow ? .playback(.resume) : .continueWatching
        }
        if t == "播放" || t == "开始播放" {
            return isPlayingNow ? .playback(.resume) : .continueWatching
        }
        if ["打开字幕", "换字幕", "没字幕", "字幕呢", "加字幕", "找字幕"]
            .contains(where: t.contains) { return .playback(.openSubtitles) }
        if ["换音轨", "音轨", "换语言", "切换语言"].contains(where: t.contains) {
            return .playback(.openAudioTracks)
        }
        if t.contains("取消静音") || t.contains("有声音") {
            return .playback(.mute(false))
        }
        if t.contains("静音") { return .playback(.mute(true)) }
        if ["正常速度", "原速", "一倍速", "1倍"].contains(where: t.contains) {
            return .playback(.rate(1.0))
        }
        if t.contains("两倍") || t.contains("二倍") { return .playback(.rate(2.0)) }
        if t.contains("一点五倍") { return .playback(.rate(1.5)) }
        if t.contains("零点五倍") || t.contains("半速") {
            return .playback(.rate(0.5))
        }
        if let rate = numberBefore("倍", in: t), rate > 0, rate <= 4 {
            return .playback(.rate(rate))
        }
        if ["快一点", "加速", "再快点"].contains(where: t.contains) {
            return .rateStep(0.25)
        }
        if ["慢一点", "减速", "再慢点"].contains(where: t.contains) {
            return .rateStep(-0.25)
        }
        if ["从头播放", "从头看", "回到开头", "跳到开头", "重新播放这一集"]
            .contains(where: t.contains) {
            return .playback(.restart)
        }
        if t.contains("快进") {
            return .playback(.seek(seconds(in: t) ?? 10))
        }
        if t.contains("快退") || t.contains("倒回去") || t.contains("退回去") {
            return .playback(.seek(-(seconds(in: t) ?? 10)))
        }
        return nil
    }

    /// 「快进30秒」「快退一分钟」「快进十秒」里的秒数。
    static func seconds(in t: String) -> Double? {
        if let value = numberBefore("分钟", in: t) { return value * 60 }
        if t.contains("一分钟") { return 60 }
        if t.contains("半分钟") { return 30 }
        if let value = numberBefore("秒", in: t) { return value }
        let chinese: [(String, Double)] = [
            ("四十五秒", 45), ("三十秒", 30), ("二十秒", 20),
            ("十五秒", 15), ("十秒", 10), ("五秒", 5),
        ]
        for (word, value) in chinese where t.contains(word) { return value }
        return nil
    }

    private static func numberBefore(_ marker: String, in t: String) -> Double? {
        guard let range = t.range(of: marker) else { return nil }
        let head = t[..<range.lowerBound]
        var digits = ""
        for ch in head.reversed() {
            if ch.isNumber || ch == "." { digits = String(ch) + digits }
            else { break }
        }
        return Double(digits)
    }

    private static func extract(_ t: String, prefixes: [String]) -> String? {
        for prefix in prefixes where t.hasPrefix(prefix) {
            return clean(String(t.dropFirst(prefix.count)))
        }
        return nil
    }

    /// 去掉口语尾巴：「流浪地球吧」「《流浪地球》」。
    static func clean(_ s: String) -> String {
        var value = s.trimmingCharacters(in: .whitespaces)
        for pair in [("《", "》"), ("「", "」"), ("\"", "\"")] {
            if value.hasPrefix(pair.0), value.hasSuffix(pair.1),
               value.count > 2 {
                value = String(value.dropFirst().dropLast())
            }
        }
        for suffix in ["吧", "呀", "啊", "呢", "嘛"] where value.hasSuffix(suffix) {
            value = String(value.dropLast())
        }
        return value.trimmingCharacters(in: .whitespaces)
    }

    private static func stripFilmSuffix(_ s: String) -> String {
        var value = s
        for suffix in ["的电影", "的片子", "电影", "片子", "片"]
        where value.hasSuffix(suffix)
            && value.count > suffix.count + 1 {
            value = String(value.dropLast(suffix.count))
            break
        }
        return value
    }

    private static func normalizePreference(_ s: String) -> String {
        var value = s
        while value.hasPrefix("：") || value.hasPrefix(":") {
            value = String(value.dropFirst())
        }
        if value.hasPrefix("我") { value = String(value.dropFirst()) }
        for prefix in ["以后多推荐", "多推荐"] where value.hasPrefix(prefix) {
            return "喜欢" + stripFilmSuffix(
                clean(String(value.dropFirst(prefix.count))))
        }
        for prefix in ["以后少推荐", "少推荐", "以后别推"]
        where value.hasPrefix(prefix) {
            return "不喜欢" + stripFilmSuffix(
                clean(String(value.dropFirst(prefix.count))))
        }
        return value
    }
}

// MARK: - 偏好记忆（本机 UserDefaults 的 aiMemory，可经 iCloud 同步）

enum AssistantMemory {
    /// aiMemory 以「；」分隔，如「喜欢科幻；不喜欢恐怖」。
    static func entries(_ raw: String) -> [String] {
        raw.split(separator: "；").map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
    }

    static func likes(_ raw: String) -> [String] {
        entries(raw).compactMap { entry in
            guard entry.hasPrefix("喜欢") else { return nil }
            return String(entry.dropFirst(2))
        }.filter { !$0.isEmpty }
    }

    static func dislikes(_ raw: String) -> [String] {
        entries(raw).compactMap { entry in
            for prefix in ["不喜欢", "讨厌", "别推荐"] where entry.hasPrefix(prefix) {
                return String(entry.dropFirst(prefix.count))
            }
            return nil
        }.filter { !$0.isEmpty }
    }

    /// 加一条记忆，去重；同主题的新说法覆盖旧的
    /// （先说喜欢恐怖、后说不喜欢恐怖，只留后者）。
    static func adding(_ note: String, to raw: String) -> String {
        let topic = topic(of: note)
        var kept = entries(raw).filter {
            $0 != note && (topic.isEmpty || self.topic(of: $0) != topic)
        }
        kept.append(note)
        return kept.suffix(20).joined(separator: "；")
    }

    /// 忘掉与关键词相关的记忆，返回 (新记忆, 忘掉的条数)。
    static func forgetting(_ keyword: String, from raw: String)
        -> (raw: String, removed: Int) {
        let all = entries(raw)
        let kept = all.filter { !$0.contains(keyword) }
        return (kept.joined(separator: "；"), all.count - kept.count)
    }

    private static func topic(of entry: String) -> String {
        for prefix in ["不喜欢", "讨厌", "别推荐", "喜欢"]
        where entry.hasPrefix(prefix) {
            return String(entry.dropFirst(prefix.count))
        }
        return ""
    }

    /// 从收藏+历史推断口味（类型计数，收藏权重更高）。
    /// 这是「懂刘杰」的本地依据，推荐时如实引用，不编造。
    static func tasteProfile(favorites: [VodItem],
                             history: [HistoryEntry]) -> [(genre: String, count: Int)] {
        var counts: [String: Int] = [:]
        func add(_ item: VodItem, weight: Int) {
            for token in genreTokens(item.typeName) {
                counts[token, default: 0] += weight
            }
        }
        favorites.forEach { add($0, weight: 2) }
        history.prefix(20).forEach { add($0.item, weight: 1) }
        return counts.sorted { $0.value > $1.value }
            .prefix(3).map { (genre: $0.key, count: $0.value) }
    }

    static func genreTokens(_ typeName: String?) -> [String] {
        guard let typeName, !typeName.isEmpty else { return [] }
        return typeName
            .components(separatedBy: CharacterSet(charactersIn: "/、,，| "))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 2 }
    }
}

// MARK: - 本地推荐（收藏/历史/热门 + 心情 + 偏好，理由如实说）

struct AssistantPick {
    var item: VodItem
    var score: Double
    var reasons: [String]
}

enum AssistantRecommender {
    /// 给候选打分排序。dislike 命中直接排除；看过的降权不重复推；
    /// seed 让同分候选每天轮换，不会永远推同一部。
    static func rank(candidates: [VodItem],
                     mood: AssistantMoodWish?,
                     genre: String?,
                     memoryRaw: String,
                     watchedTitles: Set<String>,
                     favoriteTitles: Set<String>,
                     seed: Int,
                     tasteGenres: [String] = []) -> [AssistantPick] {
        let likes = AssistantMemory.likes(memoryRaw)
        let dislikes = AssistantMemory.dislikes(memoryRaw)
        var picks: [AssistantPick] = []
        for item in candidates {
            let haystack = [item.title, item.typeName ?? "",
                            item.content ?? ""].joined(separator: " ")
            if dislikes.contains(where: { haystack.contains($0) }) { continue }
            var score = 0.0
            var reasons: [String] = []
            if let genre, (item.typeName ?? "").contains(genre) {
                score += 4
                reasons.append("是\(genre)片，正合你说的")
            }
            if let mood {
                let type = item.typeName ?? ""
                if mood.genreKeywords.contains(where: type.contains) {
                    score += 4
                    reasons.append("类型对得上你现在的心情")
                } else if mood.contentKeywords.contains(where: haystack.contains) {
                    score += 1.5
                    reasons.append("简介里有你想要的那个劲儿")
                }
            }
            // 记忆强化：每条命中的显式偏好都算分并引用（最多两条理由）。
            var likeHits = 0
            for like in likes where haystack.contains(like) {
                score += 2.5
                likeHits += 1
                if likeHits <= 2 {
                    reasons.append("你说过喜欢\(like)，我记着呢")
                }
            }
            // 推断口味：收藏/历史里常出现的类型也加分并如实说明。
            for genre in tasteGenres
            where (item.typeName ?? "").contains(genre) {
                score += 1.8
                reasons.append("你的收藏和历史里\(genre)不少")
                break
            }
            if favoriteTitles.contains(item.title) {
                score += 1.5
                reasons.append("在你的收藏里")
            }
            if watchedTitles.contains(item.title) {
                score -= 6
            }
            if let rating = Double(item.score ?? ""), rating > 0 {
                score += max(0, rating - 6.5)
                if rating >= 8 { reasons.append("评分 \(item.score ?? "")，口碑不错") }
            }
            // 同分轮换：标题哈希 + seed 的稳定小扰动。
            let jitter = Double(abs(item.title.hashValue &+ seed) % 100) / 200.0
            picks.append(AssistantPick(item: item, score: score + jitter,
                                       reasons: reasons))
        }
        return picks.sorted { $0.score > $1.score }
    }

    /// 「这个怎么样」：只用片子自带元数据介绍，没有就不编剧情。
    static func describe(_ item: VodItem, isFavorite: Bool) -> String {
        var parts: [String] = []
        let meta = item.metaLine
        parts.append("「\(item.title)」" + (meta.isEmpty ? "" : "（\(meta)）"))
        if let score = item.score, !score.isEmpty {
            parts.append("评分 \(score)")
        }
        if let director = item.director, !director.isEmpty {
            parts.append("导演 \(director)")
        }
        if let actor = item.actor, !actor.isEmpty {
            parts.append("主演 \(actor)")
        }
        var text = parts.joined(separator: "，") + "。"
        if let content = item.content?.strippedHTML, !content.isEmpty {
            text += "\n" + String(content.prefix(160))
            if content.count > 160 { text += "…" }
        } else {
            text += "\n这个源没给简介，我就不编剧情了——点海报看选集，或者说「就看这个」直接开播。"
        }
        if isFavorite { text += "\n这部已经在你的收藏里啦。" }
        return text
    }
}

// MARK: - 人格文案（多样化、带上下文，不模板化）

enum AssistantPhrases {
    /// 按 seed 稳定选一句（同一天同一时段不乱跳，隔天换一句）。
    static func pick(_ options: [String], seed: Int) -> String {
        guard !options.isEmpty else { return "" }
        return options[abs(seed) % options.count]
    }

    static var daySeed: Int {
        let cal = Calendar.current
        return cal.ordinality(of: .day, in: .year, for: Date()) ?? 0
    }

    /// 时间感知问候，带上上次看到哪/收藏，显得记得刘杰。
    static func greeting(hour: Int, lastTitle: String?,
                         lastEpisode: String?, seed: Int) -> String {
        let resume = lastTitle.map {
            "上次「\($0)」看到\(lastEpisode ?? "")，说「继续」我就接着放。"
        }
        switch hour {
        case 5..<9:
            return pick([
                "早上好呀，刘杰。睡醒啦？我在这儿陪你，想看点什么开启新一天？",
                "早，刘杰。新的一天，先挑部好片提提神？",
            ], seed: seed) + (resume.map { "\n" + $0 } ?? "")
        case 9..<12:
            return pick([
                "上午好，刘杰。我陪着你呢，想看片还是先聊聊？",
                "上午好。忙里偷闲看一集？我帮你挑。",
            ], seed: seed) + (resume.map { "\n" + $0 } ?? "")
        case 12..<14:
            return pick([
                "中午好，刘杰，吃饭了吗？边吃边看一集下饭的怎么样？",
                "午间好。要不要来部轻松的，配饭正好。",
            ], seed: seed)
        case 14..<18:
            return pick([
                "下午好，刘杰。累了就歇会儿，我帮你找部好片。",
                "下午好。眼睛歇一歇，或者我们看部短的？",
            ], seed: seed) + (resume.map { "\n" + $0 } ?? "")
        case 18..<23:
            return pick([
                "晚上好，刘杰，追剧时间到。我陪你，今晚看什么？",
                "晚上好，刘杰。一天忙完啦，沙发时间归我们。",
            ], seed: seed) + (resume.map { "\n" + $0 } ?? "")
        default:
            return pick([
                "这么晚还没睡呀，刘杰，我陪你。看完一集就休息，好吗？",
                "夜深了，我还在。来部安静的，看完就睡。",
            ], seed: seed)
        }
    }

    static func thanksReply(seed: Int) -> String {
        pick(["不客气，陪你看片是我最开心的事。",
              "嘿嘿，能帮上忙就好。",
              "跟我不用客气，刘杰。"], seed: seed)
    }

    static func farewellReply(hour: Int, seed: Int) -> String {
        if hour >= 22 || hour < 5 {
            return pick(["晚安，刘杰。进度我帮你记着，明天接着看。",
                         "晚安，好好睡。我在这儿守着你的片单。"],
                        seed: seed)
        }
        return pick(["好，我在这儿等你回来。", "去忙吧，回来喊我就行。"],
                    seed: seed)
    }

    static func whoAmI() -> String {
        """
        我是\(AssistantIdentity.current)，住在 Muse One 里的那个我——别家播放器没有，只有这里有。
        我陪你看片：播放时在画面角落随剧情变情绪，暂停时等你，深夜提醒你休息。
        我记得你的口味和看到哪一集，记忆存在本机；开了 iCloud 同步，会经你自己的 iCloud 在设备间同步，不经过任何第三方服务器。
        搜片、续播、按心情推荐、整理收藏、语音控制播放，不用填 Key 我就能做；
        只有开放式闲聊才需要你在设置里填自己的大模型 Key。
        """
    }

    static func helpText(hasKey: Bool) -> String {
        var text = """
        不用 Key，我现在就能陪你做这些：
        · 搜片播放：「搜一下流浪地球」「播放繁花」
        · 接着看：「继续看上次的」
        · 按心情挑：「想笑一下」「深夜看点安静的」「来部科幻」
        · 热门指路：「有什么热门」
        · 记住口味：「记住我喜欢科幻」「忘掉偏好」「你记得我什么」
        · 整理片单：「我的收藏」「收藏这个」「把繁花移出收藏」
        · 播放控制：「暂停」「快进30秒」「1.5倍速」「下一集」
        · 追问刚聊的片：「这个怎么样」「换一个」「就看这个」
        · 今晚一键挑：「今晚看什么」我结合你的偏好直接定一部
        · 一句话组局：「四个人朋友聚会，两个小时，想笑一下」
        · 防剧透聊剧情：「前情回顾」只讲你看到的集数，后面绝不剧透
        """
        text += hasKey
            ? "\n你已经填了大模型 Key，开放式闲聊、聊剧情我也能陪你聊。"
            : "\n开放式闲聊需要大模型：去「设置 → 助手与更新」填你自己的 Key（只存本机），不填也不影响上面这些。"
        return text
    }

    /// 设置页/助手页共用的能力说明（诚实标注 Key 边界）。
    static let localAbilities = [
        "陪看：只留他本人，随剧情变情绪，偶尔一句悄悄话，可退出/叫回",
        "搜片与续播：在你的源里搜片、接着上次的进度看",
        "按心情推荐：想哭/想笑/紧张/轻松/深夜，结合收藏、历史与热门",
        "记住口味：偏好存本机、可经 iCloud 同步，随时可忘掉",
        "片单整理：口语增删查收藏与观看历史",
        "播放控制：暂停、快进、倍速、下一集，说一句就行",
        "语音输入与语音回复（电视除外）",
        "今晚一键挑片、一句话组局、防剧透剧情问答（只讲到当前进度）",
    ]
    static let keyAbilities = "开放式大模型闲聊、深入聊剧情：需在下方填你自己的 OpenAI 兼容接口 Key（只存本机）。不填 Key，上面这些本地能力照常可用。"
}

// MARK: - 助手名字（可自定义，默认 Muse One；品牌同名）

enum AssistantIdentity {
    static let nameKey = "assistantName"
    static let defaultName = "Muse One"

    /// 当前称呼：设置里改，底栏/助手页/陪看/引导/设置文案跟随。
    static var current: String {
        sanitize(UserDefaults.standard.string(forKey: nameKey) ?? "")
    }

    static func sanitize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultName }
        return String(trimmed.prefix(12))
    }

    /// 唤醒词：自定义名优先；默认名 Muse One 与简称 Muse
    /// 永远也能喊醒（改名后喊新名字最准）。
    static func wakeWords(name: String) -> [String] {
        var words = [sanitize(name)]
        for fallback in [defaultName, "MuseOne", "Muse"] where !words.contains(fallback) {
            words.append(fallback)
        }
        return words
    }

    /// 检测一句话里是否喊了名字。返回喊名之后带的指令
    /// （「嘿小慕，暂停」-> "暂停"；只喊名字 -> ""），
    /// 没喊名字返回 nil。纯函数，便于测试。
    static func wakeCommand(in transcript: String,
                            name: String) -> String? {
        let text = transcript
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        for word in wakeWords(name: name) {
            for prefix in ["嘿", "嗨", "你好", ""] {
                let phrase = prefix + word
                if text.hasPrefix(phrase) {
                    return cleanCommand(String(text.dropFirst(phrase.count)))
                }
            }
            // 名字出现在句中也算喊他（如「小慕暂停一下」已由前缀覆盖；
            // 这里处理「那个小慕，暂停」这类）。
            if let range = text.range(of: word),
               range.lowerBound <= text.index(text.startIndex,
                                              offsetBy: min(4, text.count)) {
                return cleanCommand(String(text[range.upperBound...]))
            }
        }
        return nil
    }

    private static func cleanCommand(_ raw: String) -> String {
        var value = raw.trimmingCharacters(
            in: CharacterSet(charactersIn: "，。！？,.!?、：:；; "))
        for prefix in ["帮我", "请"] where value.hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count))
        }
        return value.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - 大模型一键预设（只填地址+模型，Key 用户自备，不内置）

struct AIModelPreset: Identifiable, Equatable {
    var id: String
    var name: String
    var endpoint: String
    var model: String

    /// 各家 OpenAI 兼容端点；默认推荐 DeepSeek。
    static let all: [AIModelPreset] = [
        AIModelPreset(id: "deepseek", name: "DeepSeek",
                      endpoint: "https://api.deepseek.com/chat/completions",
                      model: "deepseek-chat"),
        AIModelPreset(id: "qwen", name: "通义千问 Qwen",
                      endpoint: "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions",
                      model: "qwen-plus"),
        AIModelPreset(id: "openai", name: "GPT-4o mini",
                      endpoint: "https://api.openai.com/v1/chat/completions",
                      model: "gpt-4o-mini"),
        AIModelPreset(id: "gemini", name: "Gemini Flash",
                      endpoint: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
                      model: "gemini-2.0-flash"),
    ]

    static var recommended: AIModelPreset { all[0] }

    static func matching(endpoint: String, model: String) -> AIModelPreset? {
        all.first { $0.endpoint == endpoint && $0.model == model }
    }
}
