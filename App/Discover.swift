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
    @AppStorage("tmdbKey") private var tmdbKey = ""
    @State private var source = "douban"
    @State private var items: [DiscoverItem] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $source) {
                    Text("豆瓣热门").tag("douban")
                    Text("TMDB 趋势").tag("tmdb")
                }
                .pickerStyle(.segmented)
                .padding()

                if loading {
                    Spacer()
                    ProgressView("加载中…").tint(Theme.amber)
                    Spacer()
                } else if let error {
                    EmptyHint(title: "加载失败", message: error)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 16)],
                                  spacing: 20) {
                            ForEach(items) { item in
                                VStack(alignment: .leading, spacing: 6) {
                                    ZStack(alignment: .topTrailing) {
                                        AsyncImage(url: URL(string: item.poster ?? "")) { image in
                                            image.resizable().scaledToFill()
                                        } placeholder: {
                                            Theme.amberGradient
                                        }
                                        .frame(height: 160)
                                        .clipShape(RoundedRectangle(cornerRadius: 14))
                                        if let rating = item.rating {
                                            Text(rating)
                                                .font(.caption.bold())
                                                .padding(.horizontal, 6).padding(.vertical, 3)
                                                .background(Theme.amber, in: Capsule())
                                                .foregroundStyle(.black)
                                                .padding(6)
                                        }
                                    }
                                    Text(item.title)
                                        .font(.subheadline).lineLimit(1)
                                    if let year = item.year {
                                        Text(year).font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding()
                    }
                }
            }
            .cinemaBackground()
            .navigationTitle("发现")
            .task(id: source) { await load() }
        }
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            items = source == "douban" ? try await doubanHot() : try await tmdbTrending()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func doubanHot() async throws -> [DiscoverItem] {
        let url = "https://movie.douban.com/j/search_subjects?type=movie&tag=%E7%83%AD%E9%97%A8&sort=recommend&page_limit=30&page_start=0"
        let data = try await APIClient.fetchData(url)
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
            DiscoverItem(id: $0.id, title: $0.title, poster: $0.cover,
                         rating: ($0.rate?.isEmpty == false) ? $0.rate : nil)
        }
    }

    private func tmdbTrending() async throws -> [DiscoverItem] {
        guard !tmdbKey.isEmpty else {
            throw PlayerError.message("先在「设置 → 发现」填入你的 TMDB API 密钥。")
        }
        let url = "https://api.themoviedb.org/3/trending/all/week?api_key=\(tmdbKey)&language=zh-CN"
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
        }
        return try JSONDecoder().decode(Response.self, from: data).results.map {
            DiscoverItem(
                id: "\($0.id)",
                title: $0.title ?? $0.name ?? "未命名",
                poster: $0.posterPath.map { "https://image.tmdb.org/t/p/w500\($0)" },
                rating: $0.voteAverage.map { String(format: "%.1f", $0) },
                year: String(($0.releaseDate ?? $0.firstAirDate ?? "").prefix(4)),
                overview: $0.overview
            )
        }
    }
}
