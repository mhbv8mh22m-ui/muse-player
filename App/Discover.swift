import SwiftUI

/// 发现页: Douban hot lists + TMDB trending (user's own TMDB API key).
struct DiscoverItem: Identifiable {
    var id: String
    var title: String
    var poster: String?
    var rating: String?
    var year: String?
    var overview: String?
}

struct DiscoverView: View {
    @EnvironmentObject private var store: Store
    @AppStorage("tmdbKey") private var tmdbKey = ""
    @State private var source = "douban"
    @State private var items: [DiscoverItem] = []
    @State private var loading = false
    @State private var error: String?
    @AppStorage("discoverLayout") private var layout = "grid3"
    @AppStorage("discoverSort") private var sort = "hot"
    @State private var heroIndex = 0
    @State private var posterPage = 0
    @State private var page = 1
    @State private var loadingMore = false
    @State private var hasMore = true
    @State private var palette: PosterRGB?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 沉浸式头图（真机反馈）：大海报填满上部，
    /// 手机 480 高贴顶铺满（含状态栏下），「发现」透明大字
    /// 与控件浮在海报上；电视保持大图。
    private var heroHeight: CGFloat {
        #if os(tvOS)
        return 430
        #elseif os(macOS)
        return 420
        #else
        return 560
        #endif
    }

    private var heroItem: DiscoverItem? {
        guard !sortedItems.isEmpty else { return nil }
        return sortedItems[min(heroIndex, min(8, sortedItems.count) - 1)]
    }

    /// 全屏氛围色随当前头图海报走，轮播换图整页换光。
    private var ambience: PosterRGB {
        (palette ?? PosterRGB.fallback(
            forTitle: heroItem?.title ?? "发现")).ambience
    }

    /// Large-poster wall pages: 4 posters (2 x 2) per page,
    /// matching the web demo's paging poster wall.
    private var posterPages: [[DiscoverItem]] {
        stride(from: 0, to: sortedItems.count, by: 4).map {
            Array(sortedItems[$0..<min($0 + 4, sortedItems.count)])
        }
    }

    private var sortedItems: [DiscoverItem] {
        switch sort {
        case "rating":
            return items.sorted {
                (Double($0.rating ?? "") ?? 0) > (Double($1.rating ?? "") ?? 0)
            }
        case "year":
            return items.sorted { ($0.year ?? "") > ($1.year ?? "") }
        default:
            return items
        }
    }

    private var columns: [GridItem] {
        #if os(tvOS)
        // 电视上海报墙铺满：约 7 列大海报，焦点放大不挤。
        return [GridItem(.adaptive(minimum: 230), spacing: 18)]
        #else
        switch layout {
        case "grid2":
            return [GridItem(.flexible(), spacing: 6),
                    GridItem(.flexible(), spacing: 6)]
        case "grid4":
            return Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)
        default:
            return Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
        }
        #endif
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
              // 海报还没出来时垫一层暖色底，透明大字不浮在白底上
              if sortedItems.isEmpty {
                  Theme.amberGradient
                      .frame(height: 340)
                      #if os(iOS)
                      .ignoresSafeArea(.container, edges: .top)
                      #endif
              }
              Group {
                if loading {
                    ScrollView {
                        PosterWallSkeleton(label: "海报加载中…")
                            .padding(.top, 170)
                    }
                } else if let error {
                    EmptyHint(title: "加载失败", message: error)
                        .padding(.top, 170)
                } else {
                    ScrollView {
                      LazyVStack(spacing: 0) {
                        if !sortedItems.isEmpty {
                            TabView(selection: $heroIndex) {
                                ForEach(Array(sortedItems.prefix(8).enumerated()),
                                        id: \.offset) { index, item in
                                    ZStack(alignment: .bottom) {
                                        CachedPosterImage(url: URL(string: item.poster ?? "")) { image in
                                            image.resizable().scaledToFill()
                                        } placeholder: { Theme.amberGradient }
                                        .frame(maxWidth: .infinity)
                                        .frame(height: heroHeight)
                                        .clipped()
                                        LinearGradient(
                                            colors: [.clear, .black.opacity(0.82)],
                                            startPoint: .center, endPoint: .bottom)
                                        // 顶部压暗：「发现」透明大字与
                                        // 玻璃控件浮在海报上也看得清
                                        LinearGradient(
                                            colors: [.black.opacity(0.5), .clear],
                                            startPoint: .top, endPoint: .center)
                                        VStack(spacing: 8) {
                                            Text(item.title)
                                                .font(.system(
                                                    size: 46, weight: .black,
                                                    design: .rounded))
                                                .foregroundStyle(.white)
                                                .multilineTextAlignment(.center)
                                                .lineLimit(2)
                                                .minimumScaleFactor(0.6)
                                                .shadow(color: .black.opacity(0.5),
                                                        radius: 10, y: 3)
                                                .padding(.horizontal, 18)
                                            if let overview = item.overview,
                                               !overview.isEmpty {
                                                Text(overview)
                                                    .font(.subheadline)
                                                    .foregroundStyle(
                                                        .white.opacity(0.88))
                                                    .multilineTextAlignment(.center)
                                                    .lineLimit(2)
                                                    .padding(.horizontal, 28)
                                            }
                                            // 真实评分玻璃行，不编匹配度
                                            HStack(spacing: 8) {
                                                if let rating = item.rating {
                                                    Label(rating,
                                                          systemImage: "star.fill")
                                                        .foregroundStyle(Theme.amber)
                                                }
                                                if let year = item.year,
                                                   !year.isEmpty {
                                                    Text(year)
                                                        .foregroundStyle(.white)
                                                }
                                                Text(source == "douban"
                                                     ? "豆瓣热门" : "TMDB 趋势")
                                                    .foregroundStyle(
                                                        .white.opacity(0.85))
                                            }
                                            .font(.subheadline.bold())
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 7)
                                            .liquidGlassCapsule(onDark: true)
                                            Text(museLine(for: item))
                                                .font(.subheadline)
                                                .foregroundStyle(
                                                    .white.opacity(0.92))
                                                .multilineTextAlignment(.center)
                                                .lineLimit(2)
                                                .padding(.horizontal, 24)
                                        }
                                        .padding(.bottom, 26)
                                    }
                                    .tag(index)
                                }
                            }
                            #if os(macOS)
                            .tabViewStyle(.automatic)
                            #else
                            .tabViewStyle(.page(indexDisplayMode: .always))
                            #endif
                            .frame(height: heroHeight)
                        }
                      if layout == "grid2" && !sortedItems.isEmpty {
                        pagedPosterWall
                      } else if layout == "list" {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(sortedItems.enumerated()),
                                    id: \.element.id) { index, item in
                                HStack(spacing: 12) {
                                    CachedPosterImage(url: URL(string: item.poster ?? "")) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: { Theme.amberGradient }
                                    .frame(width: 84, height: 120)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title).font(.headline)
                                            .lineLimit(2)
                                        Text([item.year, item.rating.map { "评分 " + $0 }]
                                            .compactMap { $0 }.joined(separator: " · "))
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(8)
                                .glassCard()
                                .posterReveal(seed: item.title)
                                .onAppear { autoLoadIfNearEnd(index) }
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.top, 2)
                        .padding(.bottom, 6)
                      } else {
                        LazyVGrid(columns: columns,
                                  spacing: 6) {
                            ForEach(Array(sortedItems.enumerated()),
                                    id: \.element.id) { index, item in
                                DiscoverCard(item: item)
                                    .onAppear { autoLoadIfNearEnd(index) }
                            }
                        }
                        .padding(.horizontal, 4)
                        .padding(.top, 2)
                        .padding(.bottom, 6)
                      }
                      if loadingMore {
                        PosterWallSkeleton(label: "海报加载中…",
                                           compact: true)
                            .padding(.bottom, 10)
                      }
                      }
                    }
                    #if os(iOS)
                    // 头图贴顶铺满，连状态栏下一起填
                    .ignoresSafeArea(.container, edges: .top)
                    #endif
                }
              }
              headerOverlay
            }
            .background { AmbienceSpillBackground(ambience: ambience) }
            .navigationTitle("发现")
            #if os(iOS)
            // 不要标题栏：「发现」透明大字直接浮在海报墙里
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .onChange(of: layout) { _, _ in posterPage = 0 }
            .onChange(of: source) { _, _ in posterPage = 0 }
            .onChange(of: sort) { _, _ in posterPage = 0 }
            .onChange(of: posterPage) { _, newPage in
                // 翻到接近最后一页时自动续载下一批海报
                if newPage >= posterPages.count - 2 {
                    Task { await loadMore() }
                }
            }
            .task {
                // 头图自动轮播（轮播感），不用手动滑；
                // 减少动态效果时不自动换。
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard !reduceMotion, sortedItems.count > 1 else {
                        continue
                    }
                    withAnimation(.easeInOut(duration: 0.55)) {
                        heroIndex = (heroIndex + 1)
                            % min(8, sortedItems.count)
                    }
                }
            }
            .task(id: source) { await load() }
            .task(id: heroItem?.poster) {
                palette = await PosterPalette.load(
                    urlString: heroItem?.poster)
            }
        }
    }

    /// Muse 一句话：只引用真实评分/年份，不编造匹配度。
    private func museLine(for item: DiscoverItem) -> String {
        if let rating = item.rating, let value = Double(rating) {
            if value >= 8.5 {
                return "Muse：评分 \(rating)，这部值得今晚留给它。"
            }
            if value >= 7.5 {
                return "Muse：评分 \(rating)，口碑稳，想看就点海报墙找源。"
            }
            return "Muse：评分 \(rating)，先看看简介合不合口味。"
        }
        return "Muse：这部正在热播，点开海报墙就能找源开看。"
    }

    /// 浮在海报墙上的头部：「发现」透明大字 + 玻璃控件。
    /// 不占布局高度，头图从屏幕最顶端开始铺；
    /// 滚动时它浮在海报上（玻璃底保证可读）。
    private var headerOverlay: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Text("发现")
                    .font(.system(size: 56, weight: .black,
                                  design: .rounded))
                    .tracking(8)
                    .foregroundStyle(.white.opacity(0.38))
                    .shadow(color: .black.opacity(0.35),
                            radius: 6, y: 2)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                HStack(spacing: 4) {
                    NavigationLink {
                        AIChatView().environmentObject(store)
                    } label: {
                        Image(systemName: "sparkles")
                            .font(.headline)
                            .foregroundStyle(Theme.amber)
                            .frame(width: 42, height: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.droplet)
                    .accessibilityLabel("问 Muse")
                    Menu {
                        Button("热度排序") { sort = "hot" }
                        Button("评分排序") { sort = "rating" }
                        Button("年份排序") { sort = "year" }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(width: 42, height: 38)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("排序")
                    Button {
                        Task { await load() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(width: 42, height: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.droplet)
                    .accessibilityLabel("刷新")
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .liquidGlassCapsule(onDark: true)
                .padding(.top, 14)
            }
            Picker("", selection: $source) {
                Text("豆瓣热门").tag("douban")
                Text("TMDB 趋势").tag("tmdb")
            }
            .pickerStyle(.segmented)
            .padding(4)
            .liquidGlass(cornerRadius: 14, onDark: true)
            HStack(spacing: 8) {
                ForEach([("grid2", "大海报"), ("grid3", "三列"),
                         ("grid4", "四列"), ("list", "列表")],
                        id: \.0) { value, label in
                    Button(label) { layout = value }
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(layout == value
                                    ? AnyShapeStyle(Theme.amber)
                                    : AnyShapeStyle(Color.clear),
                                    in: Capsule())
                        .liquidGlassCapsule(tint: layout == value
                                            ? Theme.amber : nil,
                                            onDark: true)
                        .foregroundStyle(layout == value
                                         ? .black : .white)
                        .buttonStyle(.droplet)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
        // 玻璃控件在深色海报上按深色渲染，字才看得清
        .environment(\.colorScheme, .dark)
    }

    /// Large-poster wall as pages: swipe, tap prev/next, or tap a dot.
    @ViewBuilder
    private var pagedPosterWall: some View {
        VStack(spacing: 10) {
            TabView(selection: $posterPage) {
                ForEach(Array(posterPages.enumerated()),
                        id: \.offset) { pageIndex, pageItems in
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(pageItems) { item in
                            DiscoverCard(item: item)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .top)
                    .tag(pageIndex)
                }
            }
            #if os(macOS)
            .tabViewStyle(.automatic)
            #else
            .tabViewStyle(.page(indexDisplayMode: .never))
            #endif
            #if os(tvOS)
            .frame(height: 780)
            #else
            .frame(height: 620)
            #endif

            HStack(spacing: 14) {
                Button {
                    withAnimation { posterPage = max(0, posterPage - 1) }
                } label: {
                    Label("上一页", systemImage: "chevron.left")
                        .font(.subheadline.bold())
                }
                .disabled(posterPage <= 0)
                .opacity(posterPage <= 0 ? 0.35 : 1)

                HStack(spacing: 6) {
                    ForEach(0..<max(posterPages.count, 1), id: \.self) { index in
                        Button {
                            withAnimation { posterPage = index }
                        } label: {
                            Circle()
                                .fill(index == posterPage
                                      ? Theme.amber
                                      : Color.black.opacity(0.18))
                                .frame(width: 7, height: 7)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Text("第 \(min(posterPage + 1, max(posterPages.count, 1))) / \(max(posterPages.count, 1)) 页 · 共 \(sortedItems.count) 部")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Button {
                    withAnimation {
                        posterPage = min(max(posterPages.count - 1, 0),
                                         posterPage + 1)
                    }
                } label: {
                    Label("下一页", systemImage: "chevron.right")
                        .font(.subheadline.bold())
                }
                .disabled(posterPage >= posterPages.count - 1)
                .opacity(posterPage >= posterPages.count - 1 ? 0.35 : 1)
            }
            .foregroundStyle(Theme.amber)
            .padding(.bottom)
        }
    }

    /// 滚动接近墙底（最后几张海报出现）时自动续载。
    private func autoLoadIfNearEnd(_ index: Int) {
        if index >= sortedItems.count - 6 {
            Task { await loadMore() }
        }
    }

    private func load() async {
        loading = true
        error = nil
        page = 1
        hasMore = true
        defer { loading = false }
        do {
            let (fetched, more) = try await fetchPage(1)
            items = fetched
            hasMore = more
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// 自动续载下一批：去重追加，新海报浮现呈现；
    /// 拉空/重复/失败即停，避免自动重试打转。
    private func loadMore() async {
        guard !loading, !loadingMore, hasMore, !items.isEmpty else {
            return
        }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let (fetched, more) = try await fetchPage(page + 1)
            let known = Set(items.map(\.id))
            let fresh = fetched.filter { !known.contains($0.id) }
            if fresh.isEmpty {
                hasMore = false
            } else {
                withAnimation(.easeInOut(duration: 0.4)) {
                    items += fresh
                }
                page += 1
                hasMore = more
            }
        } catch {
            hasMore = false
        }
    }

    private func fetchPage(_ page: Int) async throws
        -> (items: [DiscoverItem], hasMore: Bool) {
        if source == "douban" {
            let fetched = try await DiscoverFeed.doubanHot(
                pageStart: (page - 1) * 30)
            return (fetched, fetched.count >= 30)
        }
        return try await tmdbTrending(page: page)
    }

    private func tmdbTrending(page: Int) async throws
        -> (items: [DiscoverItem], hasMore: Bool) {
        guard !tmdbKey.isEmpty else {
            throw PlayerError.message("先在「设置 → 订阅源与网盘」填入你的 TMDB API 密钥。")
        }
        let url = "https://api.themoviedb.org/3/trending/all/week?api_key=\(tmdbKey)&language=zh-CN&page=\(page)"
        let data = try await APIClient.fetchData(url)
        struct Response: Decodable {
            struct Result: Decodable {
                var id: Int
                var title: String?
                var name: String?
                var posterPath: String?
                var voteAverage: Double?
                var releaseDate: String?
                var firstAirDate: String?
                var overview: String?
                enum CodingKeys: String, CodingKey {
                    case id, title, name, overview
                    case posterPath = "poster_path"
                    case voteAverage = "vote_average"
                    case releaseDate = "release_date"
                    case firstAirDate = "first_air_date"
                }
            }
            var results: [Result]
            var totalPages: Int?
            enum CodingKeys: String, CodingKey {
                case results
                case totalPages = "total_pages"
            }
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        let mapped = decoded.results.map {
            DiscoverItem(
                id: "\($0.id)",
                title: $0.title ?? $0.name ?? "未命名",
                poster: $0.posterPath.map { "https://image.tmdb.org/t/p/w500\($0)" },
                rating: $0.voteAverage.map { String(format: "%.1f", $0) },
                year: String(($0.releaseDate ?? $0.firstAirDate ?? "").prefix(4)),
                overview: $0.overview
            )
        }
        return (mapped, page < (decoded.totalPages ?? page))
    }
}


/// 豆瓣热门（免配置）：发现页与助手推荐共用同一份数据。
enum DiscoverFeed {
    static func doubanHot(pageStart: Int = 0, pageLimit: Int = 30)
        async throws -> [DiscoverItem] {
        let url = "https://movie.douban.com/j/search_subjects?type=movie&tag=%E7%83%AD%E9%97%A8&sort=recommend&page_limit=\(pageLimit)&page_start=\(pageStart)"
        // 带 Referer 更稳（豆瓣图床无 Referer 直接 418，
        // 图片侧在 PosterImageLoader 里同样补了）。
        let text = try await APIClient.fetchText(
            url, headers: ["Referer": "https://movie.douban.com/"])
        guard let data = text.data(using: .utf8) else {
            throw PlayerError.emptyResponse
        }
        struct Response: Decodable {
            struct Subject: Decodable {
                var id: String
                var title: String
                var cover: String?
                var rate: String?
            }
            var subjects: [Subject]
        }
        return try JSONDecoder().decode(Response.self, from: data).subjects.map {
            // 接口给的 s_ratio_poster 只有 270px，头图/大海报会糊；
            // 换 m_ratio_poster（540px）仍轻量且清楚。
            let cover = $0.cover?.replacingOccurrences(
                of: "s_ratio_poster", with: "m_ratio_poster")
            return DiscoverItem(id: $0.id, title: $0.title, poster: cover,
                                rating: ($0.rate?.isEmpty == false) ? $0.rate : nil)
        }
    }
}

/// Discover poster with tvOS remote-focus zoom + amber ring.
/// Focusable on tvOS so the remote can land on it even though
/// tapping through to a source is not wired up yet.
struct DiscoverCard: View {
    let item: DiscoverItem
    @Environment(\.isFocused) private var focused

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CachedPosterImage(url: URL(string: item.poster ?? "")) { image in
                image.resizable().aspectRatio(2 / 3, contentMode: .fill)
            } placeholder: {
                Theme.amberGradient
                    .aspectRatio(2 / 3, contentMode: .fill)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.78)],
                           startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
            // 大标题叠在海报上，只留主字
            Text(item.title)
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                .padding(10)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(Theme.amber,
                          lineWidth: focused ? 3.5 : 0))
        .overlay(alignment: .topTrailing) {
            if let rating = item.rating {
                Label(rating, systemImage: "star.fill")
                    .font(.caption.bold())
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .liquidGlassCapsule(tint: Theme.amber, onDark: true)
                    .foregroundStyle(Theme.amber)
                    .padding(6)
            }
        }
        .posterReveal(seed: item.title)
        #if os(tvOS)
        .focusable()
        .scaleEffect(focused ? 1.07 : 1)
        .shadow(color: focused ? Theme.amber.opacity(0.7) : .clear,
                radius: focused ? 22 : 0, y: 8)
        .animation(.spring(response: 0.28, dampingFraction: 0.8),
                   value: focused)
        #endif
    }
}
