#if os(tvOS)
import SwiftUI

// MARK: - Muse One tvOS 版（大屏专属布局）
//
// 学的是大屏播放器的结构感觉（左竖导航 + 顶部搜索/时间 +
// 大 hero + 海报横排/墙），品牌、配色、素材全部原创：
// 琥珀强调、ONE 字标、Muse 本人头像入口。
//
// 白底与深色的取舍：电视在客厅暗光里看，纯白底在 65/75 寸上
// 刺眼，海报在黑底上也更出片、焦点光晕更醒目，所以 tvOS
// 整体走深色影院（导航深色玻璃、列表深色底、hero/详情/
// 播放器大图沉浸）；2.0 白底简约保留给 iPhone/iPad/Mac。
// Theme.isLight 在 tvOS 恒为 false（见 Views.swift），
// 设置/助手/搜索等复用页在电视上自动同一套深色。

enum TVSection: String, CaseIterable, Hashable {
    case home, movie, series, anime, variety
    case favorites, history, live, sources
    case assistant, settings, search

    var title: String {
        switch self {
        case .home: return "首页"
        case .movie: return "电影"
        case .series: return "电视剧"
        case .anime: return "动漫"
        case .variety: return "综艺"
        case .favorites: return "收藏"
        case .history: return "历史"
        case .live: return "直播"
        case .sources: return "点播源"
        case .assistant: return "Muse 助手"
        case .settings: return "设置"
        case .search: return "搜索"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .movie: return "film.fill"
        case .series: return "tv.fill"
        case .anime: return "wand.and.stars"
        case .variety: return "theatermasks.fill"
        case .favorites: return "heart.fill"
        case .history: return "clock.arrow.circlepath"
        case .live: return "antenna.radiowaves.left.and.right"
        case .sources: return "square.stack.3d.up.fill"
        case .assistant: return "sparkles"
        case .settings: return "gearshape.fill"
        case .search: return "magnifyingglass"
        }
    }

    /// 分类页在源分类里匹配的关键词（按优先顺序）。
    var categoryKeywords: [String] {
        switch self {
        case .movie: return ["电影"]
        case .series: return ["电视剧", "连续剧", "剧集"]
        case .anime: return ["动漫", "动画"]
        case .variety: return ["综艺"]
        default: return []
        }
    }
}

/// 电视页数据缓存：左导航焦点扫过就会切页，回来不能每次
/// 重新拉一遍海报墙；缓存住，进程内有效。
/// 只在主线程（SwiftUI 视图）读写，不加 actor 隔离，
/// 避免视图初始化里读缓存触发隔离错误。
enum TVCache {
    static var discover: [DiscoverItem] = []
    static var catalog: [VodItem] = []
    static var categoryItems: [String: [VodItem]] = [:]
    static var siteCategories: [String: [VodCategory]] = [:]
}

/// 统一的电视卡片数据：源内影片可直达详情/播放；
/// 发现页影片没有播放源，点开先跨源搜同名再进详情。
struct TVMedia: Identifiable {
    var id: String
    var title: String
    var poster: String?
    var rating: String?
    var meta: String
    var overview: String?
    var vod: VodItem?

    init(vod: VodItem) {
        id = "vod-" + vod.id
        title = vod.title
        poster = vod.pic
        rating = (vod.score?.isEmpty == false && vod.score != "0.0")
            ? vod.score : nil
        meta = vod.metaLine
        overview = vod.content?.strippedHTML
        self.vod = vod
    }

    init(discover: DiscoverItem) {
        id = "discover-" + discover.id
        title = discover.title
        poster = discover.poster
        rating = discover.rating
        meta = [discover.year, discover.rating.map { "评分 " + $0 }]
            .compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: " · ")
        overview = discover.overview
        vod = nil
    }

    /// 借 PosterCard 的海报+标题+焦点放大呈现。
    var posterItem: VodItem {
        if let vod { return vod }
        return VodItem(siteKey: "discover", siteName: "发现",
                       vodId: id, title: title, pic: poster,
                       remarks: nil, year: nil, area: nil,
                       typeName: nil, actor: nil, director: nil,
                       content: overview, playFrom: nil,
                       playURL: nil, score: rating)
    }
}

enum TVTheme {
    static let background = LinearGradient(
        colors: [Color(red: 0.09, green: 0.075, blue: 0.06),
                 Color(red: 0.045, green: 0.045, blue: 0.055),
                 Color.black],
        startPoint: .topLeading, endPoint: .bottomTrailing)
    static let panel = Color.white.opacity(0.07)
    static let panelBorder = Color.white.opacity(0.12)
}

extension View {
    func tvBackground() -> some View {
        background {
            ZStack {
                TVTheme.background
                Circle()
                    .fill(Theme.amber.opacity(0.16))
                    .frame(width: 620, height: 620)
                    .blur(radius: 160)
                    .offset(x: 620, y: -380)
            }
            .ignoresSafeArea()
        }
    }
}

// MARK: - 根布局：左竖导航（可置顶/收起）+ 顶部搜索时间 + 内容

struct TVRootView: View {
    @EnvironmentObject private var store: Store
    @State private var section: TVSection = .home
    /// 置顶 = 固定展开；取消置顶后收起只剩图标，
    /// 焦点移入导航自动展开、移出自动收起。
    @AppStorage("tvRailPinned") private var railPinned = true
    @FocusState private var railFocus: TVSection?
    @FocusState private var pinFocused: Bool
    @FocusState private var searchFocused: Bool

    private var railExpanded: Bool {
        railPinned || railFocus != nil || pinFocused
    }

    private var railWidth: CGFloat { railExpanded ? 258 : 96 }
    /// 内容让位宽度：只随置顶变化。自动展开是浮层，
    /// 不挤压 hero/海报墙，焦点来回不跳版。
    private var contentInset: CGFloat { railPinned ? 258 : 96 }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .leading) {
                VStack(spacing: 0) {
                    if section != .assistant && section != .settings
                        && section != .search {
                        topBar
                    }
                    content
                        .frame(maxWidth: .infinity,
                               maxHeight: .infinity)
                }
                .padding(.leading, contentInset)
                .animation(.spring(response: 0.38,
                                   dampingFraction: 0.86),
                           value: contentInset)

                rail
                    .frame(width: railWidth)
                    .animation(.spring(response: 0.38,
                                       dampingFraction: 0.86),
                               value: railWidth)
            }
            .tvBackground()
            .toolbar(.hidden, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
        .onChange(of: railFocus) { _, focused in
            // 焦点扫到哪一栏就切到哪一页，大屏导航的直觉操作，
            // 不用再按一次确认。
            if let focused, focused != section {
                section = focused
            }
        }
        .onAppear {
            // 只在首次进首页时把焦点落到导航；从详情返回时
            // 不能把焦点抢回首页、把当前分类切掉。
            if railFocus == nil && section == .home {
                railFocus = .home
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch section {
        case .home:
            TVHomePage()
        case .movie, .series, .anime, .variety:
            TVCategoryPage(section: section)
                .id(section)
        case .favorites:
            TVFavoritesPage()
        case .history:
            TVHistoryPage()
        case .live:
            LiveView()
        case .sources:
            SourcesView()
        case .assistant:
            AIChatView()
        case .settings:
            SettingsView()
        case .search:
            SearchView()
        }
    }

    // MARK: 顶部：搜索 + 时间

    private var topBar: some View {
        HStack(spacing: 28) {
            Button {
                section = .search
                railFocus = nil
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "magnifyingglass")
                        .font(.title3.weight(.bold))
                    Text("搜索片名")
                        .font(.title3.weight(.semibold))
                    Spacer()
                }
                .foregroundStyle(searchFocused ? .black : .white)
                .padding(.horizontal, 26)
                .padding(.vertical, 16)
                .frame(width: 460)
                .background(searchFocused
                            ? AnyShapeStyle(Theme.amberGradient)
                            : AnyShapeStyle(TVTheme.panel),
                            in: Capsule())
                .overlay(Capsule().strokeBorder(
                    searchFocused ? Theme.amber : TVTheme.panelBorder,
                    lineWidth: searchFocused ? 2.5 : 1))
                .scaleEffect(searchFocused ? 1.04 : 1)
                .shadow(color: searchFocused
                        ? Theme.amber.opacity(0.55) : .clear,
                        radius: 18, y: 6)
            }
            .buttonStyle(.plain)
            .focused($searchFocused)
            .animation(.spring(response: 0.28, dampingFraction: 0.8),
                       value: searchFocused)

            Spacer()

            // 时间：每 30 秒刷新，沙发上抬头就能看。
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(alignment: .trailing, spacing: 2) {
                    Text(context.date, format: .dateTime
                        .hour().minute())
                        .font(.system(size: 40, weight: .bold,
                                      design: .rounded))
                        .monospacedDigit()
                    Text(context.date, format: .dateTime
                        .month().day().weekday(.wide))
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
        }
        .padding(.horizontal, 52)
        .padding(.top, 34)
        .padding(.bottom, 10)
        .focusSection()
    }

    // MARK: 左侧竖导航

    private var rail: some View {
        VStack(alignment: .leading, spacing: 6) {
            // ONE 字标 + 探头 Muse（原创品牌钩子，收起时只留他）
            HStack(spacing: 10) {
                if railExpanded {
                    Text("ONE")
                        .font(.system(size: 44, weight: .black,
                                      design: .rounded))
                        .foregroundStyle(.white)
                        .kerning(1)
                        .lineLimit(1)
                        .fixedSize()
                }
                AvatarVideoView(fixedMood: MuseMood.playing.rawValue)
                    .frame(width: railExpanded ? 44 : 52,
                           height: railExpanded ? 44 : 52)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(
                        Theme.amber, lineWidth: 2.5))
                    .shadow(color: Theme.amber.opacity(0.5),
                            radius: 10)
            }
            .padding(.horizontal, railExpanded ? 26 : 22)
            .padding(.top, 40)
            .padding(.bottom, 22)
            .animation(.spring(response: 0.38,
                               dampingFraction: 0.86),
                       value: railExpanded)

            ForEach([TVSection.home, .movie, .series, .anime,
                     .variety, .favorites, .history],
                    id: \.self) { item in
                railButton(item)
            }

            Divider()
                .overlay(Color.white.opacity(0.14))
                .padding(.horizontal, 24)
                .padding(.vertical, 10)

            // 直播/点播源是电视刚需，收在次级组，不抢主导航。
            ForEach([TVSection.live, .sources], id: \.self) { item in
                railButton(item)
            }

            Spacer()

            railButton(.assistant)
            railButton(.settings)
            pinButton
                .padding(.bottom, 34)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Rectangle().fill(Color.black.opacity(0.52))
            }
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(LinearGradient(
                        colors: [Theme.amber.opacity(0.55),
                                 Color.white.opacity(0.10),
                                 Theme.amber.opacity(0.30)],
                        startPoint: .top, endPoint: .bottom))
                    .frame(width: 1.5)
            }
            .shadow(color: .black.opacity(0.55), radius: 24, x: 8)
            .ignoresSafeArea()
        }
        .focusSection()
    }

    private func railButton(_ item: TVSection) -> some View {
        Button {
            section = item
        } label: {
            TVRailItem(item: item,
                       selected: section == item,
                       expanded: railExpanded)
        }
        .buttonStyle(.plain)
        .focused($railFocus, equals: item)
        .padding(.horizontal, 14)
        .accessibilityLabel(item.title)
    }

    /// 置顶开关：固定展开 / 自动收起（只剩图标，焦点移入展开）。
    private var pinButton: some View {
        Button {
            withAnimation(.spring(response: 0.38,
                                  dampingFraction: 0.86)) {
                railPinned.toggle()
            }
        } label: {
            HStack(spacing: 16) {
                Image(systemName: railPinned ? "pin.fill" : "pin.slash")
                    .font(.title3.weight(.bold))
                    .frame(width: 34)
                if railExpanded {
                    Text(railPinned ? "已置顶" : "自动收起")
                        .font(.headline.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                    Spacer()
                }
            }
            .foregroundStyle(pinFocused ? .black
                             : .white.opacity(0.75))
            .padding(.horizontal, railExpanded ? 18 : 14)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity,
                   alignment: railExpanded ? .leading : .center)
            .background(pinFocused
                        ? AnyShapeStyle(Theme.amberGradient)
                        : AnyShapeStyle(Color.clear),
                        in: RoundedRectangle(cornerRadius: 16))
            .scaleEffect(pinFocused ? 1.05 : 1)
        }
        .buttonStyle(.plain)
        .focused($pinFocused)
        .padding(.horizontal, 14)
        .animation(.spring(response: 0.28, dampingFraction: 0.8),
                   value: pinFocused)
        .accessibilityLabel(railPinned
                            ? "导航已置顶固定展开，点按改为自动收起"
                            : "导航自动收起，点按置顶固定展开")
    }
}

/// 导航项：焦点高亮放大 + 琥珀填充，选中态留一条琥珀底；
/// 收起时只剩图标居中。
private struct TVRailItem: View {
    let item: TVSection
    let selected: Bool
    let expanded: Bool
    @Environment(\.isFocused) private var focused

    var body: some View {
        HStack(spacing: 16) {
            if item == .assistant {
                AvatarVideoView(fixedMood: MuseMood.idle.rawValue)
                    .frame(width: 36, height: 36)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(
                        focused ? Color.black.opacity(0.35)
                                : Theme.amber.opacity(0.85),
                        lineWidth: 2))
                    .frame(width: 34)
            } else {
                Image(systemName: item.icon)
                    .font(.title3.weight(.bold))
                    .frame(width: 34)
            }
            if expanded {
                Text(item.title)
                    .font(.title3.weight(focused || selected
                                         ? .black : .semibold))
                    .lineLimit(1)
                    .fixedSize()
                Spacer()
                if selected && !focused {
                    Circle().fill(Theme.amber)
                        .frame(width: 9, height: 9)
                }
            }
        }
        .foregroundStyle(focused ? .black
                         : selected ? .white
                         : .white.opacity(0.72))
        .padding(.horizontal, expanded ? 18 : 14)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity,
               alignment: expanded ? .leading : .center)
        .background {
            if focused {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Theme.amberGradient)
            } else if selected {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.white.opacity(0.13))
                    .overlay(RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(Theme.amber.opacity(0.45),
                                      lineWidth: 1))
            }
        }
        .scaleEffect(focused ? 1.06 : 1)
        .shadow(color: focused ? Theme.amber.opacity(0.6) : .clear,
                radius: focused ? 18 : 0, y: 6)
        .animation(.spring(response: 0.28, dampingFraction: 0.8),
                   value: focused)
        .animation(.spring(response: 0.38, dampingFraction: 0.86),
                   value: expanded)
    }
}

// MARK: - 海报按钮（焦点放大，点开详情）

struct TVPosterLink: View {
    let media: TVMedia
    var width: CGFloat? = nil
    var focusBinding: FocusState<String?>.Binding? = nil

    var body: some View {
        NavigationLink {
            TVMediaDestination(media: media)
        } label: {
            PosterCard(item: media.posterItem)
                .frame(width: width)
        }
        .buttonStyle(.plain)
        .modifier(TVFocusBinding(binding: focusBinding, id: media.id))
    }
}

private struct TVFocusBinding: ViewModifier {
    var binding: FocusState<String?>.Binding?
    let id: String
    func body(content: Content) -> some View {
        if let binding {
            content.focused(binding, equals: id)
        } else {
            content
        }
    }
}

/// 详情落点：源内影片进详情；发现影片先跨源搜同名。
struct TVMediaDestination: View {
    let media: TVMedia
    var body: some View {
        if let vod = media.vod {
            DetailView(item: vod)
        } else {
            TVSearchResolveView(title: media.title)
        }
    }
}

/// 立即播放落点：有选集直达播放（续上次那集），
/// 没选集先进详情补拉，发现影片先搜同名。
struct TVPlayDestination: View {
    @EnvironmentObject private var store: Store
    let media: TVMedia
    var body: some View {
        if let vod = media.vod,
           let episode = store.resumeEpisode(for: vod)
               ?? vod.episodeGroups.first?.episodes.first {
            ResolvePlayView(item: vod, episode: episode)
        } else {
            TVMediaDestination(media: media)
        }
    }
}

/// 发现页影片的播放入口：跨源搜同名，结果海报墙点开详情。
struct TVSearchResolveView: View {
    @EnvironmentObject private var store: Store
    let title: String
    @State private var results: [VodItem] = []
    @State private var searching = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                Text(title)
                    .font(.system(size: 48, weight: .black))
                    .foregroundStyle(.white)
                if searching && results.isEmpty {
                    PosterWallSkeleton(label: "正在你的来源里找这部…",
                                       onDark: true)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                } else if results.isEmpty {
                    EmptyHint(
                        title: store.supportedSites.isEmpty
                            ? "还没有点播源" : "来源里没找到这部",
                        message: store.supportedSites.isEmpty
                            ? "去「设置」导入你自己的订阅，就能直接播放。"
                            : "换个来源或稍后再试，也可以去搜索页手动找。")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                } else {
                    Text("在你的来源里找到 \(results.count) 个结果")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.7))
                    TVPosterGrid(items: results.map(TVMedia.init(vod:)))
                }
            }
            .padding(.horizontal, 52)
            .padding(.vertical, 40)
        }
        .tvBackground()
        .toolbar(.hidden, for: .navigationBar)
        .task {
            searching = true
            let found = await SearchEngine.search(
                sites: store.supportedSites, keyword: title,
                earlyExactCount: 3) { streamed in
                results = SearchEngine.ranked(streamed, keyword: title)
            }
            results = SearchEngine.ranked(found, keyword: title)
            searching = false
        }
    }
}

/// 分类/收藏/搜索共用的海报墙：铺满、焦点放大不挤。
struct TVPosterGrid: View {
    let items: [TVMedia]
    var onNearEnd: ((Int) -> Void)? = nil

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 205, maximum: 245),
                               spacing: 34)],
            spacing: 38
        ) {
            ForEach(Array(items.enumerated()),
                    id: \.element.id) { index, media in
                TVPosterLink(media: media)
                    .onAppear { onNearEnd?(index) }
            }
        }
        .padding(.vertical, 16)
    }
}

// MARK: - 首页：大 hero + 热门推荐横排 + 继续观看/收藏

struct TVHomePage: View {
    @EnvironmentObject private var store: Store
    @State private var catalog: [VodItem] = TVCache.catalog
    @State private var discover: [DiscoverItem] = TVCache.discover
    @State private var loading = false
    /// 焦点落在热门海报上时，hero 跟着换成那一部（大屏直觉）。
    @FocusState private var focusedMediaID: String?

    private var hot: [TVMedia] {
        if !catalog.isEmpty {
            return catalog.prefix(18).map(TVMedia.init(vod:))
        }
        return discover.prefix(18).map(TVMedia.init(discover:))
    }

    private var hero: TVMedia? {
        if let focusedMediaID,
           let match = hot.first(where: { $0.id == focusedMediaID }) {
            return match
        }
        return hot.first
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if let hero {
                    TVHero(media: hero)
                        .animation(.easeInOut(duration: 0.45),
                                   value: hero.id)
                } else if loading {
                    PosterWallSkeleton(label: "海报加载中…",
                                       onDark: true)
                        .frame(height: 520)
                        .frame(maxWidth: .infinity)
                } else {
                    TVHeroPlaceholder()
                }

                if !hot.isEmpty {
                    tvRowTitle("热门推荐")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 30) {
                            ForEach(hot) { media in
                                TVPosterLink(
                                    media: media, width: 205,
                                    focusBinding: $focusedMediaID)
                            }
                        }
                        .padding(.horizontal, 52)
                        .padding(.vertical, 22)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                }

                if !store.history.isEmpty {
                    tvRowTitle("继续观看")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 30) {
                            ForEach(store.history.prefix(18)) { entry in
                                NavigationLink {
                                    PlayerView(
                                        title: "\(entry.item.title) · \(entry.episodeTitle)",
                                        urlString: entry.episodeURL,
                                        vodItem: entry.item,
                                        episode: Episode(
                                            sourceName: "",
                                            title: entry.episodeTitle,
                                            urlString: entry.episodeURL))
                                } label: {
                                    VStack(alignment: .leading,
                                           spacing: 8) {
                                        PosterCard(item: entry.item)
                                            .frame(width: 205)
                                        Text(entry.episodeTitle)
                                            .font(.headline)
                                            .foregroundStyle(
                                                .white.opacity(0.75))
                                            .lineLimit(1)
                                        if entry.positionSeconds > 5 {
                                            Label(
                                                "看到 \(Int(entry.positionSeconds) / 60) 分钟",
                                                systemImage: "play.fill")
                                                .font(.subheadline.bold())
                                                .foregroundStyle(Theme.amber)
                                        }
                                    }
                                    .frame(width: 205, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 52)
                        .padding(.vertical, 22)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                }

                if !store.favorites.isEmpty {
                    tvRowTitle("我的收藏")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 30) {
                            ForEach(store.favorites.prefix(18)) { item in
                                TVPosterLink(
                                    media: TVMedia(vod: item),
                                    width: 205)
                            }
                        }
                        .padding(.horizontal, 52)
                        .padding(.vertical, 22)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                }

                if !catalog.isEmpty && !discover.isEmpty {
                    tvRowTitle("豆瓣热门")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 30) {
                            ForEach(discover.prefix(18)
                                .map(TVMedia.init(discover:))) { media in
                                TVPosterLink(media: media, width: 205)
                            }
                        }
                        .padding(.horizontal, 52)
                        .padding(.vertical, 22)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                }
            }
            .padding(.bottom, 60)
        }
        .task { await load() }
    }

    private func tvRowTitle(_ text: String) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 3)
                .fill(Theme.amberGradient)
                .frame(width: 7, height: 34)
            Text(text)
                .font(.system(size: 34, weight: .black))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 52)
        .padding(.top, 26)
    }

    private func load() async {
        if catalog.isEmpty && discover.isEmpty { loading = true }
        defer { loading = false }
        async let discoverTask: [DiscoverItem] =
            (try? await DiscoverFeed.doubanHot(pageLimit: 30)) ?? []
        var catalogItems: [VodItem] = []
        if let site = store.supportedSites.first {
            catalogItems = (try? await APIClient.catalog(
                site: site, categoryId: nil, page: 1)) ?? []
        }
        let fetchedDiscover = await discoverTask
        if !fetchedDiscover.isEmpty {
            discover = fetchedDiscover
            TVCache.discover = fetchedDiscover
        }
        if !catalogItems.isEmpty {
            catalog = catalogItems
            TVCache.catalog = catalogItems
        }
    }
}

/// 大 hero 横幅：海报沉浸铺满 + 左下标题/简介/立即播放/更多详情。
struct TVHero: View {
    let media: TVMedia
    @FocusState private var playFocused: Bool
    @FocusState private var detailFocused: Bool

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CachedPosterImage(
                url: media.poster.flatMap(URL.init(string:)),
                maxPixel: 1400) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Theme.amberGradient
            }
            .frame(height: 560)
            .frame(maxWidth: .infinity)
            .clipped()
            .overlay(LinearGradient(
                colors: [.black.opacity(0.72), .clear],
                startPoint: .leading, endPoint: .center))
            .overlay(LinearGradient(
                colors: [.clear, .black.opacity(0.88)],
                startPoint: .center, endPoint: .bottom))

            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Text("今晚看这个")
                        .font(.headline.weight(.black))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(Theme.amberGradient, in: Capsule())
                    if let rating = media.rating {
                        Label(rating, systemImage: "star.fill")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(Theme.amber)
                    }
                    if !media.meta.isEmpty {
                        Text(media.meta)
                            .font(.headline)
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                    }
                }
                Text(media.title)
                    .font(.system(size: 62, weight: .black))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .shadow(color: .black.opacity(0.6),
                            radius: 10, y: 3)
                if let overview = media.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(2)
                        .frame(maxWidth: 900, alignment: .leading)
                }
                HStack(spacing: 20) {
                    NavigationLink {
                        TVPlayDestination(media: media)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "play.fill")
                            Text("立即播放").fontWeight(.black)
                        }
                        .font(.title2)
                        .foregroundStyle(.black)
                        .padding(.horizontal, 38)
                        .padding(.vertical, 18)
                        .background(Theme.amberGradient,
                                    in: Capsule())
                        .overlay(Capsule().strokeBorder(
                            .white, lineWidth: playFocused ? 3.5 : 0))
                        .scaleEffect(playFocused ? 1.08 : 1)
                        .shadow(color: Theme.amber.opacity(
                            playFocused ? 0.75 : 0.35),
                                radius: playFocused ? 24 : 12, y: 6)
                    }
                    .buttonStyle(.plain)
                    .focused($playFocused)
                    .animation(.spring(response: 0.28,
                                       dampingFraction: 0.8),
                               value: playFocused)

                    NavigationLink {
                        TVMediaDestination(media: media)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "info.circle.fill")
                            Text("更多详情").fontWeight(.bold)
                        }
                        .font(.title2)
                        .foregroundStyle(detailFocused
                                         ? .black : .white)
                        .padding(.horizontal, 34)
                        .padding(.vertical, 18)
                        .background(detailFocused
                                    ? AnyShapeStyle(Color.white)
                                    : AnyShapeStyle(
                                        Color.white.opacity(0.16)),
                                    in: Capsule())
                        .overlay(Capsule().strokeBorder(
                            Color.white.opacity(0.35), lineWidth: 1))
                        .scaleEffect(detailFocused ? 1.08 : 1)
                    }
                    .buttonStyle(.plain)
                    .focused($detailFocused)
                    .animation(.spring(response: 0.28,
                                       dampingFraction: 0.8),
                               value: detailFocused)
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, 52)
            .padding(.bottom, 42)
        }
        .frame(height: 560)
        .focusSection()
    }
}

private struct TVHeroPlaceholder: View {
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Theme.amberGradient.opacity(0.55)
            VStack(alignment: .leading, spacing: 14) {
                Text("光影之间 · 发现好电影")
                    .font(.system(size: 54, weight: .black))
                    .foregroundStyle(.white)
                Text("去「设置」导入你自己的订阅，海报墙马上铺满。")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.85))
            }
            .padding(.horizontal, 52)
            .padding(.bottom, 48)
        }
        .frame(height: 560)
    }
}

// MARK: - 分类页：海报墙铺满 + 子分类 chips + 自动续载

struct TVCategoryPage: View {
    @EnvironmentObject private var store: Store
    let section: TVSection
    @State private var items: [VodItem] = []
    @State private var discoverFallback: [DiscoverItem] = []
    @State private var chips: [VodCategory] = []
    @State private var site: Site?
    @State private var selectedCategory: VodCategory?
    @State private var page = 1
    @State private var loading = false
    @State private var loadingMore = false
    @State private var hasMore = true
    @State private var loaded = false

    private var medias: [TVMedia] {
        if !items.isEmpty { return items.map(TVMedia.init(vod:)) }
        return discoverFallback.map(TVMedia.init(discover:))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    Text(section.title)
                        .font(.system(size: 52, weight: .black))
                        .foregroundStyle(.white)
                    if let site {
                        Text(site.name)
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                .padding(.horizontal, 52)
                .padding(.top, 18)

                if chips.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 16) {
                            ForEach(chips) { chip in
                                TVChip(
                                    title: chip.name,
                                    selected: selectedCategory?.id
                                        == chip.id
                                ) {
                                    selectedCategory = chip
                                    Task { await loadCategory(chip) }
                                }
                            }
                        }
                        .padding(.horizontal, 52)
                        .padding(.vertical, 14)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                }

                if loading && medias.isEmpty {
                    PosterWallSkeleton(label: "海报加载中…",
                                       onDark: true)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 50)
                } else if medias.isEmpty && loaded {
                    EmptyHint(
                        title: store.supportedSites.isEmpty
                            ? "还没有点播源"
                            : "这个分类暂时没有内容",
                        message: store.supportedSites.isEmpty
                            ? "去「设置」导入你自己的订阅，这里就会铺满海报。"
                            : "你的来源里没找到「\(section.title)」分类，换个来源或去点播源里看看。")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 50)
                } else {
                    TVPosterGrid(items: medias) { index in
                        if index >= medias.count - 8 {
                            Task { await loadMore() }
                        }
                    }
                    .padding(.horizontal, 52)
                    if loadingMore {
                        PosterWallSkeleton(label: "海报加载中…",
                                           compact: true,
                                           onDark: true)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.bottom, 60)
        }
        .task { await load() }
    }

    /// 在前几个源里找匹配分类（电影/电视剧/动漫/综艺），
    /// 子分类（动作片/国产剧…）做 chips；找不到时电影
    /// 用豆瓣热门兜底，其余诚实空态。
    private func load() async {
        guard !loaded else { return }
        loading = true
        defer { loading = false; loaded = true }
        let keywords = section.categoryKeywords
        for candidate in store.supportedSites.prefix(4) {
            let categories: [VodCategory]
            if let cached = TVCache.siteCategories[candidate.key] {
                categories = cached
            } else {
                categories = (try? await APIClient.categories(
                    site: candidate)) ?? []
                if !categories.isEmpty {
                    TVCache.siteCategories[candidate.key] = categories
                }
            }
            // 优先精确同名，其次包含关键词（避开「电影解说」这类
            // 以关键词开头但不是正片分类的，排到最后）。
            let matched = categories.first {
                keywords.contains($0.name)
            } ?? categories.first {
                name in keywords.contains { name.name.hasSuffix($0) }
            } ?? categories.first {
                name in keywords.contains { name.name.contains($0) }
            }
            guard let matched else { continue }
            site = candidate
            chips = relatedChips(in: categories, main: matched)
            selectedCategory = matched
            await loadCategory(matched)
            if !items.isEmpty { return }
        }
        // 没有匹配分类：拉首页片单按类型名过滤兜底。
        if let first = store.supportedSites.first {
            let home = (try? await APIClient.catalog(
                site: first, categoryId: nil, page: 1)) ?? []
            let filtered = home.filter { item in
                keywords.contains {
                    (item.typeName ?? "").contains($0)
                }
            }
            if !filtered.isEmpty {
                site = first
                items = filtered
                hasMore = false
                return
            }
        }
        if section == .movie {
            discoverFallback = TVCache.discover.isEmpty
                ? ((try? await DiscoverFeed.doubanHot(
                    pageLimit: 30)) ?? [])
                : TVCache.discover
            if !discoverFallback.isEmpty {
                TVCache.discover = discoverFallback
            }
        }
    }

    private func relatedChips(in categories: [VodCategory],
                              main: VodCategory) -> [VodCategory] {
        let suffix: String
        switch section {
        case .movie: suffix = "片"
        case .series: suffix = "剧"
        case .anime: suffix = "漫"
        case .variety: suffix = "艺"
        default: suffix = ""
        }
        var related = categories.filter {
            $0.id == main.id
                || (!suffix.isEmpty && $0.name.hasSuffix(suffix)
                    && $0.name.count <= 5)
        }
        if related.first?.id != main.id {
            related.insert(main, at: 0)
        }
        return Array(related.prefix(14))
    }

    private func loadCategory(_ category: VodCategory) async {
        guard let site else { return }
        let cacheKey = site.key + "|" + category.id
        if let cached = TVCache.categoryItems[cacheKey],
           !cached.isEmpty {
            items = cached
            page = max(1, cached.count / 24)
            hasMore = true
            return
        }
        loading = true
        defer { loading = false }
        let fetched = (try? await APIClient.catalog(
            site: site, categoryId: category.id, page: 1)) ?? []
        items = fetched
        page = 1
        hasMore = !fetched.isEmpty
        if !fetched.isEmpty {
            TVCache.categoryItems[cacheKey] = fetched
        }
    }

    private func loadMore() async {
        guard !loading, !loadingMore, hasMore,
              let site, let selectedCategory,
              !items.isEmpty else { return }
        loadingMore = true
        defer { loadingMore = false }
        let fetched = (try? await APIClient.catalog(
            site: site, categoryId: selectedCategory.id,
            page: page + 1)) ?? []
        let known = Set(items.map(\.id))
        let fresh = fetched.filter { !known.contains($0.id) }
        if fresh.isEmpty {
            hasMore = false
        } else {
            items += fresh
            page += 1
            TVCache.categoryItems[site.key + "|" + selectedCategory.id]
                = items
        }
    }
}

struct TVChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.isFocused) private var focused

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.title3.weight(selected || focused
                                     ? .black : .semibold))
                .foregroundStyle(focused ? .black
                                 : selected ? .black
                                 : .white.opacity(0.85))
                .padding(.horizontal, 26)
                .padding(.vertical, 13)
                .background {
                    if focused {
                        Capsule().fill(Color.white)
                    } else if selected {
                        Capsule().fill(Theme.amberGradient)
                    } else {
                        Capsule().fill(TVTheme.panel)
                            .overlay(Capsule().strokeBorder(
                                TVTheme.panelBorder))
                    }
                }
                .scaleEffect(focused ? 1.09 : 1)
                .shadow(color: focused
                        ? Color.white.opacity(0.45) : .clear,
                        radius: focused ? 16 : 0, y: 5)
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.28, dampingFraction: 0.8),
                   value: focused)
    }
}

// MARK: - 收藏 / 历史（海报墙版）

struct TVFavoritesPage: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("收藏")
                    .font(.system(size: 52, weight: .black))
                    .foregroundStyle(.white)
                    .padding(.top, 18)
                if store.favorites.isEmpty
                    && store.favoriteChannels.isEmpty {
                    EmptyHint(title: "还没有收藏",
                              message: "在详情页点「收藏」，就会出现在这里。")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 50)
                } else {
                    if !store.favorites.isEmpty {
                        TVPosterGrid(
                            items: store.favorites.map(TVMedia.init(vod:)))
                    }
                    if !store.favoriteChannels.isEmpty {
                        Text("收藏的频道")
                            .font(.system(size: 34, weight: .black))
                            .foregroundStyle(.white)
                            .padding(.top, 16)
                        LazyVGrid(
                            columns: [GridItem(
                                .adaptive(minimum: 320, maximum: 420),
                                spacing: 26)],
                            spacing: 26
                        ) {
                            ForEach(store.favoriteChannels) { channel in
                                NavigationLink {
                                    let lineup = LiveLineup.entries(
                                        from: store.allChannels)
                                    if let index = LiveLineup.index(
                                        of: channel, in: lineup) {
                                        LivePlayerView(
                                            entries: lineup,
                                            startIndex: index)
                                    } else {
                                        LivePlayerView(
                                            entries: LiveLineup.entries(
                                                from: [channel]),
                                            startIndex: 0)
                                    }
                                } label: {
                                    HStack(spacing: 16) {
                                        Image(systemName: "tv.fill")
                                            .foregroundStyle(Theme.amber)
                                        VStack(alignment: .leading,
                                               spacing: 3) {
                                            Text(channel.name)
                                                .font(.title3.bold())
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                            Text(channel.group)
                                                .font(.headline)
                                                .foregroundStyle(
                                                    .white.opacity(0.6))
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                    .padding(22)
                                    .background(TVTheme.panel,
                                                in: RoundedRectangle(
                                                    cornerRadius: 20))
                                    .overlay(RoundedRectangle(
                                        cornerRadius: 20)
                                        .strokeBorder(TVTheme.panelBorder))
                                }
                                .buttonStyle(.droplet)
                            }
                        }
                        .padding(.vertical, 16)
                    }
                }
            }
            .padding(.horizontal, 52)
            .padding(.bottom, 60)
        }
    }
}

struct TVHistoryPage: View {
    @EnvironmentObject private var store: Store
    @State private var confirmingClear = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .firstTextBaseline, spacing: 24) {
                    Text("历史")
                        .font(.system(size: 52, weight: .black))
                        .foregroundStyle(.white)
                    Spacer()
                    if !store.history.isEmpty {
                        TVChip(title: "清空历史", selected: false) {
                            confirmingClear = true
                        }
                    }
                }
                .padding(.top, 18)

                if store.history.isEmpty {
                    EmptyHint(title: "还没有播放历史",
                              message: "看过的影片会自动记在这里，点一下就能接着看。")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 50)
                } else {
                    LazyVGrid(
                        columns: [GridItem(
                            .adaptive(minimum: 205, maximum: 245),
                            spacing: 34)],
                        spacing: 38
                    ) {
                        ForEach(store.history) { entry in
                            NavigationLink {
                                PlayerView(
                                    title: "\(entry.item.title) · \(entry.episodeTitle)",
                                    urlString: entry.episodeURL,
                                    vodItem: entry.item,
                                    episode: Episode(
                                        sourceName: "",
                                        title: entry.episodeTitle,
                                        urlString: entry.episodeURL))
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    PosterCard(item: entry.item)
                                    Text(entry.episodeTitle)
                                        .font(.headline)
                                        .foregroundStyle(
                                            .white.opacity(0.75))
                                        .lineLimit(1)
                                    if entry.positionSeconds > 5 {
                                        Label(
                                            "看到 \(Int(entry.positionSeconds) / 60) 分钟",
                                            systemImage: "play.fill")
                                            .font(.subheadline.bold())
                                            .foregroundStyle(Theme.amber)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    store.removeHistory(entry)
                                } label: {
                                    Label("删除这条记录",
                                          systemImage: "trash")
                                }
                            }
                        }
                    }
                    .padding(.vertical, 16)
                }
            }
            .padding(.horizontal, 52)
            .padding(.bottom, 60)
        }
        .confirmationDialog("清空全部播放历史？",
                            isPresented: $confirmingClear,
                            titleVisibility: .visible) {
            Button("清空全部", role: .destructive) {
                store.clearHistory()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("共 \(store.history.count) 条记录，清空后无法恢复。")
        }
    }
}

// MARK: - 详情页：左海报右信息 + 线路 + 选集格子

struct TVDetailView: View {
    @EnvironmentObject private var store: Store
    @Binding var item: VodItem
    var loadingDetail: Bool
    @State private var selectedSource: String?
    @State private var reversed = false
    @FocusState private var playFocused: Bool
    @FocusState private var favoriteFocused: Bool

    private var resume: Episode? { store.resumeEpisode(for: item) }

    private var playEpisode: Episode? {
        resume ?? item.episodeGroups.first?.episodes.first
    }

    private var currentGroup:
        (source: String, episodes: [Episode])? {
        if let selectedSource,
           let group = item.episodeGroups.first(
               where: { $0.source == selectedSource }) {
            return group
        }
        return item.episodeGroups.first
    }

    private var tags: [String] {
        var result: [String] = []
        for raw in [item.year, item.area, item.typeName] {
            guard let raw, !raw.isEmpty else { continue }
            result += raw.components(
                separatedBy: CharacterSet(charactersIn: "/,、| "))
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    var body: some View {
        ZStack {
            // 背景：海报放大模糊压暗，沉浸但不抢前景文字。
            CachedPosterImage(
                url: item.pic.flatMap(URL.init(string:)),
                maxPixel: 900) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                TVTheme.background
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .ignoresSafeArea()
            .blur(radius: 60)
            .overlay(Color.black.opacity(0.72).ignoresSafeArea())
            .overlay(LinearGradient(
                colors: [.clear, .black.opacity(0.85)],
                startPoint: .center, endPoint: .bottom)
                .ignoresSafeArea())

            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    HStack(alignment: .top, spacing: 52) {
                        CachedPosterImage(
                            url: item.pic.flatMap(URL.init(string:)),
                            maxPixel: 800) { image in
                            image.resizable()
                                .aspectRatio(2 / 3, contentMode: .fill)
                        } placeholder: {
                            Theme.amberGradient
                                .aspectRatio(2 / 3, contentMode: .fill)
                        }
                        .frame(width: 360)
                        .clipShape(RoundedRectangle(cornerRadius: 22))
                        .overlay(RoundedRectangle(cornerRadius: 22)
                            .strokeBorder(
                                Color.white.opacity(0.22),
                                lineWidth: 1))
                        .shadow(color: .black.opacity(0.7),
                                radius: 34, y: 16)
                        .posterReveal(seed: item.title)

                        VStack(alignment: .leading, spacing: 18) {
                            Text(item.title)
                                .font(.system(size: 58,
                                              weight: .black))
                                .foregroundStyle(.white)
                                .lineLimit(3)

                            HStack(spacing: 14) {
                                if let score = item.score,
                                   !score.isEmpty, score != "0.0" {
                                    Label(score, systemImage: "star.fill")
                                        .font(.title3.weight(.black))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 8)
                                        .background(Theme.amberGradient,
                                                    in: Capsule())
                                }
                                ForEach(tags.prefix(6), id: \.self) { tag in
                                    Text(tag)
                                        .font(.headline.weight(.semibold))
                                        .foregroundStyle(
                                            .white.opacity(0.88))
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 8)
                                        .background(
                                            Color.white.opacity(0.12),
                                            in: Capsule())
                                        .overlay(Capsule().strokeBorder(
                                            Color.white.opacity(0.18)))
                                }
                                if let remarks = item.remarks,
                                   !remarks.isEmpty {
                                    Text(remarks)
                                        .font(.headline.weight(.bold))
                                        .foregroundStyle(Theme.amber)
                                }
                            }

                            if let director = item.director,
                               !director.isEmpty {
                                Text("导演：\(director)")
                                    .font(.title3)
                                    .foregroundStyle(
                                        .white.opacity(0.75))
                                    .lineLimit(1)
                            }
                            if let actor = item.actor, !actor.isEmpty {
                                Text("主演：\(actor)")
                                    .font(.title3)
                                    .foregroundStyle(
                                        .white.opacity(0.75))
                                    .lineLimit(2)
                            }
                            if let content = item.content?.strippedHTML,
                               !content.isEmpty {
                                Text(content)
                                    .font(.title3)
                                    .foregroundStyle(
                                        .white.opacity(0.85))
                                    .lineSpacing(6)
                                    .lineLimit(5)
                            }

                            HStack(spacing: 22) {
                                if let playEpisode {
                                    NavigationLink {
                                        ResolvePlayView(
                                            item: item,
                                            episode: playEpisode)
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: "play.fill")
                                            Text(resume.map {
                                                "继续播放 · \($0.title)"
                                            } ?? "立即播放")
                                                .fontWeight(.black)
                                                .lineLimit(1)
                                        }
                                        .font(.title2)
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 40)
                                        .padding(.vertical, 19)
                                        .background(Theme.amberGradient,
                                                    in: Capsule())
                                        .overlay(Capsule().strokeBorder(
                                            .white,
                                            lineWidth: playFocused
                                                ? 3.5 : 0))
                                        .scaleEffect(playFocused
                                                     ? 1.08 : 1)
                                        .shadow(color: Theme.amber.opacity(
                                            playFocused ? 0.75 : 0.35),
                                                radius: playFocused
                                                    ? 24 : 12, y: 6)
                                    }
                                    .buttonStyle(.plain)
                                    .focused($playFocused)
                                    .animation(.spring(
                                        response: 0.28,
                                        dampingFraction: 0.8),
                                        value: playFocused)
                                }

                                Button {
                                    store.toggleFavorite(item)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName:
                                            store.isFavorite(item)
                                                ? "heart.fill" : "heart")
                                        Text(store.isFavorite(item)
                                             ? "已收藏" : "收藏")
                                            .fontWeight(.bold)
                                    }
                                    .font(.title2)
                                    .foregroundStyle(favoriteFocused
                                                     ? .black : .white)
                                    .padding(.horizontal, 34)
                                    .padding(.vertical, 19)
                                    .background(favoriteFocused
                                                ? AnyShapeStyle(Color.white)
                                                : AnyShapeStyle(
                                                    Color.white
                                                        .opacity(0.16)),
                                                in: Capsule())
                                    .overlay(Capsule().strokeBorder(
                                        Color.white.opacity(0.35),
                                        lineWidth: 1))
                                    .scaleEffect(favoriteFocused
                                                 ? 1.08 : 1)
                                }
                                .buttonStyle(.plain)
                                .focused($favoriteFocused)
                                .animation(.spring(response: 0.28,
                                                   dampingFraction: 0.8),
                                           value: favoriteFocused)
                            }
                            .padding(.top, 8)
                            .focusSection()
                        }
                        Spacer(minLength: 0)
                    }

                    episodeSection
                }
                .padding(.horizontal, 64)
                .padding(.vertical, 52)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { playFocused = true }
    }

    @ViewBuilder
    private var episodeSection: some View {
        if loadingDetail {
            PosterWallSkeleton(label: "正在获取剧集…",
                               compact: true, onDark: true)
                .frame(maxWidth: .infinity)
        } else if item.episodeGroups.isEmpty {
            EmptyHint(title: "没有可播放的剧集",
                      message: "这个来源没有返回播放地址。")
                .frame(maxWidth: .infinity)
        } else if let group = currentGroup {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 16) {
                    Text("播放线路")
                        .font(.system(size: 32, weight: .black))
                        .foregroundStyle(.white)
                    ForEach(item.episodeGroups, id: \.source) { entry in
                        TVChip(title: entry.source,
                               selected: entry.source == group.source) {
                            selectedSource = entry.source
                        }
                    }
                    Spacer()
                    TVChip(title: reversed ? "正序" : "倒序",
                           selected: false) {
                        reversed.toggle()
                    }
                }
                .focusSection()

                Text("选集 · 共 \(group.episodes.count) 集")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 158,
                                                 maximum: 210),
                                       spacing: 22)],
                    spacing: 22
                ) {
                    ForEach(reversed
                            ? Array(group.episodes.reversed())
                            : group.episodes) { episode in
                        NavigationLink {
                            ResolvePlayView(item: item,
                                            episode: episode)
                        } label: {
                            EpisodeChip(
                                title: episode.title,
                                watched: store.savedPosition(
                                    itemTitle: item.title,
                                    episode: episode) > 5)
                        }
                        .buttonStyle(.droplet)
                    }
                }
                .padding(.vertical, 10)
                .focusSection()
            }
        }
    }
}

// MARK: - 播放器底部控制条（全屏沉浸 + 进度/快退快进/倍速字幕音轨更多）

enum TVPlayerFocus: Hashable {
    case video, back, play, forward, rate, subtitles, audio, more
}

struct TVPlayerControlBar: View {
    let title: String
    let isPlaying: Bool
    let position: Double
    let duration: Double
    let rate: Double
    let isLive: Bool
    var focus: FocusState<TVPlayerFocus?>.Binding
    let onPlayPause: () -> Void
    let onSeek: (Double) -> Void
    let onRate: (Double) -> Void
    let onSubtitles: () -> Void
    let onAudio: () -> Void
    let onMore: () -> Void

    private var fraction: Double {
        duration > 0 ? min(max(position / duration, 0), 1) : 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                Text(title)
                    .font(.system(size: 36, weight: .black))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if isLive {
                    Text("直播")
                        .font(.headline.weight(.black))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Theme.amberGradient, in: Capsule())
                }
                Spacer()
                if duration > 0 {
                    Text("\(Self.timeText(position)) / \(Self.timeText(duration))")
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                }
            }

            if !isLive {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.25))
                        Capsule().fill(Theme.amberGradient)
                            .frame(width: geo.size.width * fraction)
                        Circle().fill(Color.white)
                            .frame(width: 22, height: 22)
                            .shadow(color: Theme.amber.opacity(0.8),
                                    radius: 8)
                            .offset(x: geo.size.width * fraction - 11)
                    }
                }
                .frame(height: 10)
            }

            HStack(spacing: 22) {
                controlButton(.back, icon: "gobackward.10",
                              label: "快退 10 秒") { onSeek(-10) }
                Button(action: onPlayPause) {
                    TVControlLabel(
                        icon: isPlaying ? "pause.fill" : "play.fill",
                        text: isPlaying ? "暂停" : "播放",
                        prominent: true)
                }
                .buttonStyle(.plain)
                .focused(focus, equals: .play)
                controlButton(.forward, icon: "goforward.10",
                              label: "快进 10 秒") { onSeek(10) }

                Spacer()

                Menu {
                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0],
                            id: \.self) { value in
                        Button {
                            onRate(value)
                        } label: {
                            if rate == value {
                                Label("\(value, specifier: "%g")×",
                                      systemImage: "checkmark")
                            } else {
                                Text("\(value, specifier: "%g")×")
                            }
                        }
                    }
                } label: {
                    TVControlLabel(
                        icon: "gauge.with.dots.needle.50percent",
                        text: "\(rate, specifier: "%g")× 倍速")
                }
                .focused(focus, equals: .rate)

                controlButton(.subtitles, icon: "captions.bubble",
                              label: "字幕") { onSubtitles() }
                controlButton(.audio, icon: "waveform",
                              label: "音轨") { onAudio() }
                controlButton(.more, icon: "ellipsis",
                              label: "更多") { onMore() }
            }
            .focusSection()
        }
        .padding(.horizontal, 64)
        .padding(.top, 90)
        .padding(.bottom, 44)
        .background(LinearGradient(
            colors: [.clear, .black.opacity(0.88)],
            startPoint: .top, endPoint: .bottom))
    }

    private func controlButton(_ target: TVPlayerFocus,
                               icon: String, label: String,
                               action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            TVControlLabel(icon: icon, text: label)
        }
        .buttonStyle(.plain)
        .focused(focus, equals: target)
        .accessibilityLabel(label)
    }

    static func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        if total >= 3600 {
            return "\(total / 3600):\(String(format: "%02d", (total % 3600) / 60)):\(String(format: "%02d", total % 60))"
        }
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}

private struct TVControlLabel: View {
    let icon: String
    let text: String
    var prominent = false
    @Environment(\.isFocused) private var focused

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title2.weight(.bold))
            Text(text)
                .font(.title3.weight(.bold))
                .lineLimit(1)
        }
        .foregroundStyle(focused || prominent ? .black : .white)
        .padding(.horizontal, prominent ? 36 : 26)
        .padding(.vertical, prominent ? 18 : 15)
        .background {
            if focused {
                Capsule().fill(Color.white)
            } else if prominent {
                Capsule().fill(Theme.amberGradient)
            } else {
                Capsule().fill(Color.white.opacity(0.16))
                    .overlay(Capsule().strokeBorder(
                        Color.white.opacity(0.28)))
            }
        }
        .scaleEffect(focused ? 1.1 : 1)
        .shadow(color: focused
                ? Color.white.opacity(0.5)
                : prominent ? Theme.amber.opacity(0.45) : .clear,
                radius: focused ? 20 : 12, y: 6)
        .animation(.spring(response: 0.26, dampingFraction: 0.8),
                   value: focused)
    }
}
#endif
