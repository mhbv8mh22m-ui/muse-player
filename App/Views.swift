import AVFoundation
import AVKit
import SwiftUI

// MARK: - Shared bits
// MARK: - Cinema theme

enum Theme {
    /// Accent color chosen in Settings (amber/blue/purple/green/pink).
    static var accentName: String {
        UserDefaults.standard.string(forKey: "accentColor") ?? "amber"
    }
    static var amber: Color {
        switch accentName {
        case "blue": return Color(red: 0.30, green: 0.65, blue: 1.0)
        case "purple": return Color(red: 0.72, green: 0.45, blue: 1.0)
        case "green": return Color(red: 0.35, green: 0.90, blue: 0.55)
        case "pink": return Color(red: 1.0, green: 0.45, blue: 0.65)
        default: return Color(red: 1.0, green: 0.72, blue: 0.25)
        }
    }
    static var amberDeep: Color {
        switch accentName {
        case "blue": return Color(red: 0.10, green: 0.35, blue: 0.95)
        case "purple": return Color(red: 0.45, green: 0.20, blue: 0.90)
        case "green": return Color(red: 0.05, green: 0.65, blue: 0.35)
        case "pink": return Color(red: 0.90, green: 0.20, blue: 0.45)
        default: return Color(red: 0.95, green: 0.45, blue: 0.10)
        }
    }
    /// 2.0 基调：白底简约（默认）；深色影院仍可在设置里选。
    /// tvOS 例外：客厅暗光大屏走深色影院（白底刺眼、海报
    /// 在黑底更出片），导航/列表/设置/助手统一深色玻璃，
    /// 白底简约保留给 iPhone/iPad/Mac。
    static var isLight: Bool {
        #if os(tvOS)
        return false
        #else
        return (UserDefaults.standard.string(forKey: "appearanceV2")
            ?? "light") != "dark"
        #endif
    }
    static var background: LinearGradient {
        if isLight {
            return LinearGradient(
                colors: [Color.white,
                         Color(red: 0.985, green: 0.98, blue: 0.965),
                         Color(red: 0.96, green: 0.955, blue: 0.94)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        return LinearGradient(
            colors: [Color(red: 0.10, green: 0.08, blue: 0.06),
                     Color(red: 0.04, green: 0.04, blue: 0.05),
                     Color.black],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }
    static var amberGradient: LinearGradient {
        LinearGradient(colors: [amber, amberDeep],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

extension View {
    /// 液态玻璃卡片：统一走 LiquidGlass 材质（iOS 26+ 系统
    /// glassEffect，旧系统高仿回退）。此前浅色模式是纯白实底，
    /// 没有玻璃感；现在半透明通透、边缘聚光，背景氛围色能
    /// 透进来，文字靠底色浓度保可读。
    func glassCard(cornerRadius: CGFloat = 22) -> some View {
        liquidGlass(cornerRadius: cornerRadius)
    }

    /// 真机反馈整体字体过大（2026-12-22）：不再抬高 Dynamic
    /// Type 下限，回到系统默认 large 起；用户在系统里调大仍
    /// 按用户的来。tvOS 本来字就大，同样不抬。
    func museReadableTextSize() -> some View {
        #if os(tvOS)
        return AnyView(self)
        #else
        return AnyView(dynamicTypeSize(
            DynamicTypeSize.large...DynamicTypeSize.accessibility5))
        #endif
    }

    func cinemaBackground() -> some View {
        background {
            ZStack {
                Theme.background
                Circle()
                    .fill(Theme.amber.opacity(
                        Theme.isLight ? 0.10 : 0.20))
                    .frame(width: 340, height: 340)
                    .blur(radius: 90)
                    .offset(x: -140, y: -260)
                Circle()
                    .fill(Theme.amberDeep.opacity(
                        Theme.isLight ? 0.07 : 0.16))
                    .frame(width: 300, height: 300)
                    .blur(radius: 90)
                    .offset(x: 160, y: 300)
                // 液态玻璃需要有颜色可折射：再铺两团柔和的
                // 冷/暖氛围色，玻璃卡片压上去才有通透层次，
                // 浓度压得很低，不抢海报、不伤可读。
                Circle()
                    .fill(Color(red: 0.45, green: 0.65, blue: 1.0)
                        .opacity(Theme.isLight ? 0.10 : 0.14))
                    .frame(width: 320, height: 320)
                    .blur(radius: 100)
                    .offset(x: 150, y: -180)
                Circle()
                    .fill(Color(red: 1.0, green: 0.55, blue: 0.65)
                        .opacity(Theme.isLight ? 0.08 : 0.12))
                    .frame(width: 280, height: 280)
                    .blur(radius: 100)
                    .offset(x: -160, y: 180)
                // Tech grid overlay (tech style)
                if UserDefaults.standard.string(forKey: "uiStyle") == "tech" {
                Canvas { context, size in
                    let step: CGFloat = 44
                    var path = Path()
                    stride(from: 0, through: size.width, by: step).forEach { x in
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: size.height))
                    }
                    stride(from: 0, through: size.height, by: step).forEach { y in
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    context.stroke(path, with: .color(Theme.amber.opacity(0.05)),
                                   lineWidth: 0.5)
                }
                }
            }
            .ignoresSafeArea()
        }
    }
}


// MARK: - Droplet press effect （水滴状按键）

/// Water-droplet button feedback: on press the label squashes like a
/// droplet (wider + flatter, anchored at the bottom), a glossy bead
/// highlight appears, and elliptical ripples spread out and fade.
/// On release it springs back with a soft wobble (low damping).
/// Usage: `.buttonStyle(.droplet)` — drop-in replacement for `.plain`.
struct DropletButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        DropletPressLabel(isPressed: configuration.isPressed) {
            configuration.label
        }
    }
}

extension ButtonStyle where Self == DropletButtonStyle {
    static var droplet: DropletButtonStyle { DropletButtonStyle() }
}

private struct DropletPressLabel<Label: View>: View {
    let isPressed: Bool
    @ViewBuilder let label: () -> Label
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isFocused) private var focused
    @State private var ripples: [Int] = []
    @State private var nextRipple = 0

    var body: some View {
        label()
            // Droplet squash: spread sideways, flatten, settle down.
            .scaleEffect(x: isPressed ? 1.07 : 1,
                         y: isPressed ? 0.90 : 1,
                         anchor: .bottom)
            .offset(y: isPressed ? 2 : 0)
            .brightness(isPressed ? 0.08 : 0)
            // tvOS 遥控焦点：自定义按钮样式没有系统焦点高亮，
            // 这里统一放大 + 琥珀光晕，沙发上看得清焦点在哪。
            .scaleEffect(focused && !isPressed ? 1.05 : 1)
            .shadow(color: focused ? Theme.amber.opacity(0.75) : .clear,
                    radius: focused ? 18 : 0, y: 6)
            .animation(.spring(response: 0.28, dampingFraction: 0.8),
                       value: focused)
            .overlay {
                GeometryReader { geo in
                    ZStack {
                        ForEach(ripples, id: \.self) { _ in
                            DropletRipple(diameter: rippleDiameter(geo.size))
                        }
                        if isPressed {
                            // Glossy bead highlight on top of the droplet.
                            Ellipse()
                                .fill(RadialGradient(
                                    colors: [.white.opacity(0.55),
                                             Theme.amber.opacity(0.18),
                                             .clear],
                                    center: .center,
                                    startRadius: 1,
                                    endRadius: rippleDiameter(geo.size) / 2))
                                .frame(width: rippleDiameter(geo.size),
                                       height: rippleDiameter(geo.size) * 0.62)
                                .blur(radius: 3)
                                .transition(.opacity)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                .allowsHitTesting(false)
            }
            // Low damping = jelly wobble as the droplet rebounds.
            .animation(.spring(response: 0.34, dampingFraction: 0.42),
                       value: isPressed)
            .onChange(of: isPressed) { _, pressed in
                guard pressed, !reduceMotion else { return }
                let id = nextRipple
                nextRipple += 1
                ripples.append(id)
                Task {
                    try? await Task.sleep(for: .milliseconds(700))
                    ripples.removeAll { $0 == id }
                }
            }
    }

    private func rippleDiameter(_ size: CGSize) -> CGFloat {
        // Big enough to read as a ripple, capped so wide buttons
        // (e.g. full-width 立即播放） don't get a giant ring.
        min(max(size.width * 1.15, 52), 190)
    }
}

/// One expanding elliptical ripple ring (plus a delayed echo ring),
/// like a droplet landing on water.
private struct DropletRipple: View {
    let diameter: CGFloat
    @State private var expanded = false

    var body: some View {
        ZStack {
            ring(delay: 0)
            ring(delay: 0.14)
        }
        .onAppear { expanded = true }
    }

    private func ring(delay: Double) -> some View {
        Ellipse()
            .strokeBorder(
                LinearGradient(colors: [.white.opacity(0.9),
                                        Theme.amber.opacity(0.85),
                                        Theme.amberDeep.opacity(0.4)],
                               startPoint: .topLeading,
                               endPoint: .bottomTrailing),
                lineWidth: expanded ? 1 : 3)
            .frame(width: diameter, height: diameter * 0.62)
            .scaleEffect(expanded ? 1.45 : 0.35)
            .opacity(expanded ? 0 : 0.9)
            .animation(.easeOut(duration: 0.62).delay(delay),
                       value: expanded)
    }
}

/// 海报墙铺满：大图、少留白（iPhone 约两列大海报贴边排）。
private var posterColumns: [GridItem] {
    #if os(tvOS)
    [GridItem(.adaptive(minimum: 230), spacing: 18)]
    #else
    [GridItem(.adaptive(minimum: 150), spacing: 6)]
    #endif
}

/// 海报浮现动画：新海报自动淡入上浮落位（错峰），不用手动触发；
/// 尊重「减少动态效果」，开启时直接显示。
struct PosterReveal: ViewModifier {
    var delay: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 26)
            .scaleEffect(shown || reduceMotion ? 1 : 0.96)
            .onAppear {
                guard !reduceMotion, !shown else { shown = true; return }
                withAnimation(.spring(response: 0.55, dampingFraction: 0.85)
                    .delay(delay)) { shown = true }
            }
    }
}

extension View {
    /// 按片名错峰浮现，整墙海报依次落位。
    func posterReveal(seed: String) -> some View {
        modifier(PosterReveal(
            delay: Double(abs(seed.hashValue) % 8) * 0.055))
    }
}

/// 加载指示以海报浮现为主：海报骨架块错峰呼吸浮现 + 一行主字，
/// 不是单独的加载菊花秀。compact 用于海报墙底部自动续载时。
struct PosterWallSkeleton: View {
    var label: String? = nil
    var compact = false
    var onDark = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 14) {
            if compact {
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { tile($0) }
                }
                .frame(height: 92)
            } else {
                LazyVGrid(columns: Array(
                    repeating: GridItem(.flexible(), spacing: 6), count: 3),
                    spacing: 6) {
                    ForEach(0..<6, id: \.self) { tile($0) }
                }
            }
            if let label {
                Text(label)
                    .font(.headline)
                    .foregroundStyle(onDark ? .white : .primary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label ?? "加载中")
        .onAppear { if !reduceMotion { pulse = true } }
    }

    private func tile(_ index: Int) -> some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(LinearGradient(
                colors: [Theme.amber.opacity(0.35),
                         Theme.amberDeep.opacity(0.18),
                         Color.black.opacity(onDark ? 0.35 : 0.06)],
                startPoint: .topLeading, endPoint: .bottomTrailing))
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                Image(systemName: "film")
                    .font(.title3)
                    .foregroundStyle(Theme.amber.opacity(0.7))
            }
            .opacity(pulse || reduceMotion ? 1 : 0.35)
            .offset(y: pulse || reduceMotion ? 0 : 18)
            .animation(reduceMotion ? nil
                       : .easeInOut(duration: 0.7)
                           .repeatForever(autoreverses: true)
                           .delay(Double(index) * 0.12),
                       value: pulse)
    }
}

struct PosterCard: View {
    let item: VodItem
    /// tvOS remote focus (reflects the enclosing NavigationLink/Button).
    @Environment(\.isFocused) private var focused

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CachedPosterImage(url: item.pic.flatMap(URL.init(string:))) { image in
                image.resizable().aspectRatio(2 / 3, contentMode: .fill)
            } placeholder: {
                ZStack {
                    LinearGradient(
                        colors: [Theme.amber.opacity(0.45),
                                 Theme.amberDeep.opacity(0.30)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "film")
                        .font(.largeTitle)
                        .foregroundStyle(.white.opacity(0.85))
                }
                .aspectRatio(2 / 3, contentMode: .fill)
            }
            // 底部渐变托住大标题，只留主字、不再有海报下方小字行
            LinearGradient(colors: [.clear, .black.opacity(0.78)],
                           startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
            Text(item.title)
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                .padding(10)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    LinearGradient(
                        colors: [Theme.amber.opacity(0.7),
                                 .white.opacity(0.15),
                                 Theme.amberDeep.opacity(0.5)],
                        startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: focused ? 3.5 : 1))
        .overlay(alignment: .topTrailing) {
            if let score = item.score, !score.isEmpty, score != "0.0" {
                Text(score)
                    .font(.caption.bold())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .liquidGlassCapsule(tint: Theme.amber, onDark: true)
                    .foregroundStyle(Theme.amber)
                    .padding(6)
            }
        }
        .overlay(alignment: .topLeading) {
            if let remarks = item.remarks, !remarks.isEmpty {
                Text(remarks)
                    .font(.caption.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Theme.amberGradient, in: Capsule())
                    .foregroundStyle(.white)
                    .padding(6)
            }
        }
        #if os(tvOS)
        .scaleEffect(focused ? 1.07 : 1)
        .shadow(color: focused ? Theme.amber.opacity(0.8) : .clear,
                radius: focused ? 24 : 0, y: 10)
        .animation(.spring(response: 0.28, dampingFraction: 0.8),
                   value: focused)
        #endif
        .posterReveal(seed: item.title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(posterAccessibilityLabel)
    }

    private var posterAccessibilityLabel: String {
        var parts = [item.title]
        if let remarks = item.remarks, !remarks.isEmpty {
            parts.append(remarks)
        }
        if let score = item.score, !score.isEmpty, score != "0.0" {
            parts.append("评分 \(score)")
        }
        return parts.joined(separator: "，")
    }
}


// MARK: - 氛围随海报 + 进度组件（首页/发现/历史共用）
//
// 学成熟播放器的结构感觉、原创实现：整屏氛围色跟着当前
// 海报走，海报色像光一样漫到整页；Muse 的不同在于氛围
// 里始终有他本人——耳语卡、问 Muse 胶囊、防剧透陪聊。

enum WatchTime {
    static func text(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        if total >= 3600 {
            return "\(total / 3600):\(String(format: "%02d", (total % 3600) / 60)):\(String(format: "%02d", total % 60))"
        }
        return "\(String(format: "%02d", total / 60)):\(String(format: "%02d", total % 60))"
    }
}

/// 全屏氛围背景：顶部是海报主色，向下漫开渐淡，
/// 浅色模式落回近白保可读，深色模式落回影院黑。
struct AmbienceSpillBackground: View {
    let ambience: PosterRGB

    var body: some View {
        ZStack {
            if Theme.isLight {
                LinearGradient(
                    colors: [ambience.scaled(1.55).color.opacity(0.55),
                             ambience.scaled(1.8).color.opacity(0.28),
                             ambience.scaled(2.1).color.opacity(0.10),
                             Color.white],
                    startPoint: .top, endPoint: .bottom)
            } else {
                LinearGradient(
                    colors: [ambience.color.opacity(0.85),
                             ambience.scaled(0.55).color.opacity(0.75),
                             Color.black],
                    startPoint: .top, endPoint: .bottom)
            }
            Circle()
                .fill(ambience.scaled(1.7).color.opacity(0.35))
                .frame(width: 380, height: 380)
                .blur(radius: 100)
                .offset(x: 150, y: -320)
            Circle()
                .fill(Theme.amber.opacity(0.16))
                .frame(width: 300, height: 300)
                .blur(radius: 100)
                .offset(x: -170, y: 260)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.7), value: ambience)
    }
}

/// 进度环 + 百分比玻璃小胶囊（压在海报右下）。
struct ProgressRingPill: View {
    let fraction: Double

    var body: some View {
        HStack(spacing: 5) {
            ZStack {
                Circle().stroke(.white.opacity(0.35), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: max(0.02, fraction))
                    .stroke(Theme.amber,
                            style: StrokeStyle(lineWidth: 3,
                                               lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 15, height: 15)
            Text("\(Int((fraction * 100).rounded()))%")
                .font(.caption.bold())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .liquidGlassCapsule(onDark: true)
        .accessibilityLabel("已看 \(Int((fraction * 100).rounded()))%")
    }
}

/// 历史海报卡（三列墙）：海报 + 收藏心 + 进度% +
/// 片名/集名/从几点继续。点按续播，长按删除。
struct HistoryGridCard: View {
    @EnvironmentObject private var store: Store
    let entry: HistoryEntry
    var onResume: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .bottomTrailing) {
                CachedPosterImage(
                    url: entry.item.pic.flatMap(URL.init(string:))) { image in
                    image.resizable().aspectRatio(2 / 3, contentMode: .fill)
                } placeholder: {
                    ZStack {
                        LinearGradient(
                            colors: [Theme.amber.opacity(0.45),
                                     Theme.amberDeep.opacity(0.30)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing)
                        Image(systemName: "film")
                            .font(.title2)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .aspectRatio(2 / 3, contentMode: .fill)
                }
                if let fraction = entry.progressFraction {
                    ProgressRingPill(fraction: fraction)
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .topLeading) {
                Button {
                    store.toggleFavorite(entry.item)
                } label: {
                    Image(systemName: store.isFavorite(entry.item)
                          ? "heart.fill" : "heart")
                        .font(.subheadline.bold())
                        .foregroundStyle(store.isFavorite(entry.item)
                                         ? Theme.amber : .white)
                        .padding(7)
                        .liquidGlassCircle(onDark: true)
                }
                .buttonStyle(.droplet)
                .padding(6)
                .accessibilityLabel(store.isFavorite(entry.item)
                                    ? "取消收藏" : "收藏")
            }
            Text(entry.item.title)
                .font(.subheadline.bold())
                .lineLimit(1)
            Text(entry.episodeTitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if entry.positionSeconds > 5 {
                Text("从 \(WatchTime.text(entry.positionSeconds)) 继续")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onResume() }
        .contextMenu {
            Button(role: .destructive) {
                store.removeHistory(entry)
            } label: {
                Label("删除这条历史", systemImage: "trash")
            }
        }
        .posterReveal(seed: entry.item.title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
    }

    private var accessibilityText: String {
        var parts = [entry.item.title, entry.episodeTitle]
        if let percent = entry.progressPercentText {
            parts.append("已看 \(percent)")
        }
        if entry.positionSeconds > 5 {
            parts.append("从 \(WatchTime.text(entry.positionSeconds)) 继续")
        }
        return parts.joined(separator: "，")
    }
}

struct EmptyHint: View {
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle().fill(Theme.amberGradient)
                    .frame(width: 64, height: 64)
                    .shadow(color: Theme.amber.opacity(0.5), radius: 16)
                Image(systemName: "play.fill")
                    .font(.title2.bold())
                    .foregroundStyle(.black)
                    .offset(x: 2)
            }
            Text(title).font(.title3.bold())
                .multilineTextAlignment(.center)
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Watch Now（播放历史首页）
//
// 真机反馈：撤掉大字字体区（ONE / 今晚看点不一样 / 现在观看），
// 首页直接显示播放历史——顶部最近播放大海报沉浸式铺满，
// 下方历史大海报墙；问 Muse / 今晚看这个只留紧凑入口。
// 还没有历史时，顶部用今晚推荐大海报兜底，不留空白大字区。

struct NowView: View {
    @EnvironmentObject private var store: Store
    @AppStorage("aiMemory") private var aiMemory = ""
    @State private var heroIndex = 0
    @State private var palette: PosterRGB?
    @State private var catalogCandidates: [VodItem] = []
    @State private var catalogPage = 0
    @State private var loadingMoreCatalog = false
    @State private var catalogExhausted = false
    @State private var resumeEntry: HistoryEntry?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 最近播放：历史第一条（Store 保证最新在前）。
    private var recentEntry: HistoryEntry? { store.history.first }

    /// 历史海报墙：同片只留最新一条，顶部那部不在墙里重复。
    private var historyWallEntries: [HistoryEntry] {
        var seen = Set<String>()
        let deduped = store.history.filter {
            seen.insert($0.item.title).inserted
        }
        return Array(deduped.dropFirst())
    }

    /// 候选：收藏 + 历史优先，不够时补第一个源的首页片单。
    private var candidates: [VodItem] {
        var seen = Set<String>()
        return (store.favorites + store.history.map(\.item)
                + catalogCandidates).filter {
            seen.insert($0.title).inserted
        }
    }

    private var tasteGenres: [String] {
        AssistantMemory.tasteProfile(favorites: store.favorites,
                                     history: store.history).map(\.genre)
    }

    /// 今晚这一部：偏好/口味打分第一；换一部时顺位往后。
    private var tonightPicks: [AssistantPick] {
        AssistantRecommender.rank(
            candidates: candidates, mood: nil, genre: nil,
            memoryRaw: aiMemory,
            watchedTitles: Set(store.history.map(\.item.title)),
            favoriteTitles: Set(store.favorites.map(\.title)),
            seed: AssistantPhrases.daySeed, tasteGenres: tasteGenres)
    }

    private var featured: AssistantPick? {
        let picks = tonightPicks
        guard !picks.isEmpty else { return nil }
        return picks[heroIndex % picks.count]
    }

    /// 顶部大海报：有历史用最近播放，没有用今晚推荐。
    private var heroItem: VodItem? {
        recentEntry?.item ?? featured?.item
    }

    private var ambience: PosterRGB {
        (palette ?? PosterRGB.fallback(
            forTitle: heroItem?.title ?? "Muse One")).ambience
    }

    private var heroHeight: CGFloat {
        #if os(macOS)
        return 460
        #else
        // 沉浸大图占满上部大半屏，氛围色漫到整页。
        return 580
        #endif
    }

    private var historyTitleCount: Int {
        Set(store.history.map(\.item.title)).count
    }

    /// 继续观看横排：同片只留最新一条，最多 10 部。
    private var continueEntries: [HistoryEntry] {
        var seen = Set<String>()
        return Array(store.history.filter {
            seen.insert($0.item.title).inserted
        }.prefix(10))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    topHero
                        .overlay(alignment: .topTrailing) { heroToolbar }
                    museWhisperCard
                        .padding(.horizontal, 10)
                        .padding(.top, -36)
                        .zIndex(1)

                    if !continueEntries.isEmpty {
                        HStack {
                            sectionTitle("继续观看")
                            Spacer()
                            NavigationLink {
                                PlaybackHistoryView()
                                    .environmentObject(store)
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.headline.bold())
                                    .foregroundStyle(.secondary)
                                    .padding(8)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.droplet)
                            .accessibilityLabel("全部播放历史")
                        }
                        .padding(.trailing, 6)
                        continueRow
                    }

                    if store.subscriptions.isEmpty && store.playlists.isEmpty {
                        EmptyHint(
                            title: "还没有订阅",
                            message: "去「设置」导入你自己的 TVBox 订阅或直播列表，Muse One 本身不提供任何内容。"
                        )
                        .padding(.horizontal, 6)
                    }

                    if !historyWallEntries.isEmpty {
                        sectionTitle("播放历史 · \(historyTitleCount) 部")
                        LazyVGrid(columns: historyColumns, spacing: 12) {
                            ForEach(historyWallEntries) { entry in
                                HistoryGridCard(entry: entry) {
                                    resumeEntry = entry
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                    }

                    if !store.favorites.isEmpty {
                        sectionTitle("我的收藏")
                        LazyVGrid(columns: posterColumns, spacing: 6) {
                            ForEach(store.favorites) { item in
                                NavigationLink {
                                    DetailView(item: item)
                                } label: {
                                    PosterCard(item: item)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 6)
                    }

                    // 海报墙：铺满屏幕，滚动接近底部自动续载下一批
                    // 海报并浮现呈现，不用手动点加载。
                    if !catalogCandidates.isEmpty || loadingMoreCatalog {
                        sectionTitle("海报墙")
                        LazyVGrid(columns: posterColumns, spacing: 6) {
                            ForEach(Array(catalogCandidates.enumerated()),
                                    id: \.element.id) { index, item in
                                NavigationLink {
                                    DetailView(item: item)
                                } label: {
                                    PosterCard(item: item)
                                }
                                .buttonStyle(.plain)
                                .onAppear {
                                    // 预取后面两屏海报，滚动到时已在缓存
                                    let next = catalogCandidates
                                        .dropFirst(index + 1).prefix(18)
                                        .compactMap { $0.pic.flatMap(URL.init(string:)) }
                                    PosterImageLoader.prefetch(urls: next)
                                    // 接近墙底（最后几张）自动续载
                                    if index >= catalogCandidates.count - 6 {
                                        Task { await loadMoreCatalog() }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 6)
                        if loadingMoreCatalog {
                            PosterWallSkeleton(
                                label: "海报加载中…", compact: true)
                        }
                    }

                    if !store.allSites.isEmpty {
                        sectionTitle("来源")
                        VStack(spacing: 10) {
                            ForEach(store.allSites) { site in
                                NavigationLink {
                                    CatalogView(site: site)
                                } label: {
                                    HStack {
                                        Text(site.name)
                                        Spacer()
                                        Text(site.kind.label)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Image(systemName: "chevron.right")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 14)
                                    .padding(.horizontal, 16)
                                    .background(Color.black.opacity(0.04),
                                                in: RoundedRectangle(cornerRadius: 16))
                                    .overlay(RoundedRectangle(cornerRadius: 16)
                                        .strokeBorder(Color.black.opacity(0.05)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 6)
                    }
                }
                .padding(.bottom, 8)
            }
            #if os(iOS)
            // 顶部大海报贴顶铺满，连状态栏下一起填，不留大字区
            .ignoresSafeArea(.container, edges: .top)
            #endif
            .background { ambienceBackground }
            .navigationTitle("现在播放")
            #if os(iOS)
            // 不要标题栏：最近播放海报直接占满上部
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .navigationDestination(isPresented: Binding(
                get: { resumeEntry != nil },
                set: { if !$0 { resumeEntry = nil } })) {
                if let resumeEntry {
                    playerDestination(resumeEntry)
                }
            }
            .task(id: heroItem?.id) {
                palette = await PosterPalette.load(
                    urlString: heroItem?.pic)
            }
            .task {
                // 海报墙自动加载第一批（也补今晚候选），不用手动触发。
                await loadMoreCatalog()
            }
            .task {
                // 今晚推荐自动轮播：每 6 秒换一部（无历史时
                // 顶部大海报跟着换），减少动态效果时不自动换。
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(6))
                    guard !reduceMotion, tonightPicks.count > 1 else {
                        continue
                    }
                    withAnimation(.easeInOut(duration: 0.55)) {
                        heroIndex += 1
                    }
                }
            }
        }
    }

    /// 全屏氛围色随海报：海报主色从顶部漫开整页，
    /// 换一部片整页换一种光，浅色落回近白保可读。
    private var ambienceBackground: some View {
        AmbienceSpillBackground(ambience: ambience)
    }

    /// 顶部沉浸式大海报：最近播放（点按续播），
    /// 没有历史时是今晚推荐（点按开播）。
    @ViewBuilder
    private var topHero: some View {
        if let entry = recentEntry {
            NavigationLink {
                playerDestination(entry)
            } label: {
                heroPoster(
                    item: entry.item,
                    badge: "最近播放",
                    subtitle: historySubtitle(entry),
                    actionTitle: "继续",
                    progress: entry.progressFraction)
            }
            .buttonStyle(.plain)
        } else if let pick = featured {
            NavigationLink {
                tonightDestination(pick.item)
            } label: {
                heroPoster(
                    item: pick.item,
                    badge: "今晚看这个",
                    subtitle: TonightPick.reasonText(pick),
                    actionTitle: "今晚看这个")
            }
            .buttonStyle(.plain)
        } else {
            // 还没订阅也没有历史：暖色大海报占位，不留大字区
            ZStack(alignment: .bottomLeading) {
                LinearGradient(
                    colors: [ambience.scaled(1.7).color,
                             ambience.scaled(1.1).color],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "play.fill")
                        .font(.title.bold())
                        .foregroundStyle(.white)
                    Text("导入订阅后，最近播放的大海报会出现在这里")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 52)
            }
            .frame(maxWidth: .infinity)
            .frame(height: heroHeight)
            .clipped()
        }
    }

    private func heroPoster(item: VodItem, badge: String,
                            subtitle: String,
                            actionTitle: String,
                            progress: Double? = nil) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let pic = item.pic, let picURL = URL(string: pic) {
                CachedPosterImage(url: picURL, maxPixel: 1100) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    LinearGradient(
                        colors: [ambience.scaled(1.7).color,
                                 ambience.scaled(1.1).color],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing)
                }
                .frame(maxWidth: .infinity)
                .frame(height: heroHeight)
                .clipped()
            } else {
                LinearGradient(
                    colors: [ambience.scaled(1.7).color,
                             ambience.scaled(1.1).color],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing)
                    .frame(maxWidth: .infinity)
                    .frame(height: heroHeight)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.82)],
                           startPoint: .center, endPoint: .bottom)
            // 顶部压暗：状态栏浮在海报上也看得清
            LinearGradient(colors: [.black.opacity(0.45), .clear],
                           startPoint: .top, endPoint: .center)

            VStack(alignment: .leading, spacing: 10) {
                Text(badge)
                    .font(.subheadline.bold())
                    .foregroundStyle(Theme.amber)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .liquidGlassCapsule(tint: Theme.amber, onDark: true)
                Text(item.title)
                    .font(.system(size: 44, weight: .black,
                                  design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.65)
                    .shadow(color: .black.opacity(0.5), radius: 8, y: 2)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(2)
                }
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        if let progress {
                            ZStack {
                                Circle().stroke(.black.opacity(0.25),
                                                lineWidth: 3.5)
                                Circle()
                                    .trim(from: 0,
                                          to: max(0.02, progress))
                                    .stroke(.black,
                                            style: StrokeStyle(
                                                lineWidth: 3.5,
                                                lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                            }
                            .frame(width: 20, height: 20)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text(actionTitle).fontWeight(.bold)
                        if let progress {
                            Text("\(Int((progress * 100).rounded()))%")
                                .fontWeight(.bold)
                        }
                    }
                    .font(.headline)
                    .foregroundStyle(.black)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 11)
                    .background(Theme.amberGradient, in: Capsule())
                    .shadow(color: Theme.amber.opacity(0.45), radius: 12)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 52)
            .padding(.top, 16)
        }
        .frame(maxWidth: .infinity)
        .frame(height: heroHeight)
        .clipped()
        .animation(.easeInOut(duration: 0.5), value: item.id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(badge)，\(item.title)，\(subtitle)")
    }

    /// 头图右上玻璃胶囊工具栏：问 Muse / 换一部 / 播放历史。
    /// 别人只有工具，Muse 这颗胶囊里住着助手本人。
    private var heroToolbar: some View {
        HStack(spacing: 4) {
            NavigationLink {
                AIChatView().environmentObject(store)
            } label: {
                Image(systemName: "sparkles")
                    .font(.headline)
                    .foregroundStyle(Theme.amber)
                    .frame(width: 40, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.droplet)
            .accessibilityLabel("问 Muse")
            if tonightPicks.count > 1 {
                Button {
                    withAnimation(.easeInOut(duration: 0.45)) {
                        heroIndex += 1
                    }
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.droplet)
                .accessibilityLabel("换一部")
            }
            NavigationLink {
                PlaybackHistoryView().environmentObject(store)
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.droplet)
            .accessibilityLabel("播放历史")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .liquidGlassCapsule(onDark: true)
        .padding(.top, 54)
        .padding(.trailing, 12)
        .environment(\.colorScheme, .dark)
    }

    /// Muse 耳语卡：压在头图下沿的玻璃卡，Muse 本人
    /// 记得你看到哪——前情回顾只讲已看的，绝不剧透。
    private var museWhisperCard: some View {
        NavigationLink {
            AIChatView().environmentObject(store)
        } label: {
            HStack(spacing: 12) {
                AvatarVideoView(fixedMood: MuseMood.idle.rawValue)
                    .frame(width: 46, height: 46)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(
                        Theme.amber.opacity(0.85), lineWidth: 2))
                VStack(alignment: .leading, spacing: 3) {
                    Text(whisperTitle)
                        .font(.headline)
                        .foregroundStyle(Theme.isLight ? .black : .white)
                        .lineLimit(1)
                    Text(whisperText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.subheadline.bold())
                    .foregroundStyle(Theme.amber)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(cornerRadius: 22, tint: Theme.amber,
                         interactive: true, strong: true)
        }
        .buttonStyle(.droplet)
        .accessibilityLabel("\(whisperTitle)。\(whisperText)")
    }

    private var whisperTitle: String {
        if recentEntry != nil {
            return "Muse 记得你看到哪了"
        }
        return "问 Muse，今晚看什么"
    }

    private var whisperText: String {
        if let entry = recentEntry {
            var text = "《\(entry.item.title)》\(entry.episodeTitle)"
            if entry.positionSeconds > 5 {
                text += "，从 \(WatchTime.text(entry.positionSeconds)) 接着看"
            }
            return text + "。前情回顾问我，只讲你看过的，不剧透。"
        }
        if let pick = featured {
            return "今晚我替你挑了《\(pick.item.title)》——\(TonightPick.reasonText(pick))"
        }
        return "导入订阅后，我陪你挑片、陪你看，还记得你的口味。"
    }

    /// 继续观看横排大卡：宽幅海报 + 进度条 + 百分比。
    private var continueRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(continueEntries) { entry in
                    continueCard(entry)
                        .onTapGesture { resumeEntry = entry }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
        }
    }

    private func continueCard(_ entry: HistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                CachedPosterImage(
                    url: entry.item.pic.flatMap(URL.init(string:)),
                    maxPixel: 700) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    ZStack {
                        LinearGradient(
                            colors: [Theme.amber.opacity(0.45),
                                     Theme.amberDeep.opacity(0.30)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing)
                        Image(systemName: "film")
                            .font(.title)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .frame(width: 252, height: 142)
                .clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.65)],
                               startPoint: .center, endPoint: .bottom)
                if let fraction = entry.progressFraction {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.35))
                            Capsule().fill(Theme.amber)
                                .frame(width: geo.size.width
                                       * max(0.02, fraction))
                        }
                    }
                    .frame(height: 4)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }
            }
            .frame(width: 252, height: 142)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(alignment: .topLeading) {
                Button {
                    store.toggleFavorite(entry.item)
                } label: {
                    Image(systemName: store.isFavorite(entry.item)
                          ? "heart.fill" : "heart")
                        .font(.subheadline.bold())
                        .foregroundStyle(store.isFavorite(entry.item)
                                         ? Theme.amber : .white)
                        .padding(7)
                        .liquidGlassCircle(onDark: true)
                }
                .buttonStyle(.droplet)
                .padding(8)
                .accessibilityLabel(store.isFavorite(entry.item)
                                    ? "取消收藏" : "收藏")
            }
            .overlay(alignment: .bottomTrailing) {
                if let fraction = entry.progressFraction {
                    ProgressRingPill(fraction: fraction)
                        .padding(8)
                        .padding(.bottom, 6)
                }
            }
            Text(entry.item.title)
                .font(.headline)
                .lineLimit(1)
            Text(continueSubtitle(entry))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 252, alignment: .leading)
        .posterReveal(seed: entry.item.title)
    }

    private func continueSubtitle(_ entry: HistoryEntry) -> String {
        var parts = [entry.episodeTitle]
        if entry.positionSeconds > 5 {
            parts.append("从 \(WatchTime.text(entry.positionSeconds)) 继续")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 历史三列墙（电视自适应大列）。
    private var historyColumns: [GridItem] {
        #if os(tvOS)
        [GridItem(.adaptive(minimum: 230), spacing: 18)]
        #else
        Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
        #endif
    }

    private func historySubtitle(_ entry: HistoryEntry) -> String {
        var parts = [entry.episodeTitle]
        if entry.positionSeconds > 5 {
            let total = Int(entry.positionSeconds)
            parts.append("看到 \(total / 60):\(String(format: "%02d", total % 60))")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func playerDestination(_ entry: HistoryEntry) -> some View {
        PlayerView(
            title: "\(entry.item.title) · \(entry.episodeTitle)",
            urlString: entry.episodeURL,
            vodItem: entry.item,
            episode: Episode(
                sourceName: "",
                title: entry.episodeTitle,
                urlString: entry.episodeURL
            )
        )
    }

    /// 一键开播：有剧集直达播放，没有先去详情补拉选集。
    @ViewBuilder
    private func tonightDestination(_ item: VodItem) -> some View {
        // 看过就续上次那集，没看过才从第一集，避免跳集回去。
        if let episode = store.resumeEpisode(for: item)
            ?? item.episodeGroups.first?.episodes.first {
            ResolvePlayView(item: item, episode: episode)
        } else {
            DetailView(item: item)
        }
    }

    /// 海报墙自动续载：接近墙底时拉下一页源首页片单，
    /// 去重后追加，海报以浮现动画呈现；拉空/重复/失败即停，
    /// 避免自动重试打转。续播/收藏/历史不受影响。
    private func loadMoreCatalog() async {
        guard !loadingMoreCatalog, !catalogExhausted,
              let site = store.supportedSites.first else { return }
        loadingMoreCatalog = true
        defer { loadingMoreCatalog = false }
        let next = catalogPage + 1
        do {
            let fetched = try await APIClient.catalog(
                site: site, categoryId: nil, page: next)
            let known = Set(catalogCandidates.map(\.id))
            let fresh = fetched.filter { !known.contains($0.id) }
            if fresh.isEmpty {
                catalogExhausted = true
            } else {
                withAnimation(.easeInOut(duration: 0.4)) {
                    catalogCandidates += fresh
                }
                catalogPage = next
            }
        } catch {
            catalogExhausted = true
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 3)
                .fill(Theme.amberGradient)
                .frame(width: 5, height: 22)
            Text(text).font(.headline.weight(.black))
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
    }
}

// MARK: - Sources (点播源)

struct SourcesView: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        NavigationStack {
            Group {
                if store.allSites.isEmpty {
                    EmptyHint(title: "还没有点播源",
                              message: "先在「设置」导入 TVBox 订阅。")
                } else {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(store.allSites) { site in
                                NavigationLink {
                                    CatalogView(site: site)
                                } label: {
                                    HStack {
                                        Image(systemName: "antenna.radiowaves.left.and.right")
                                            .foregroundStyle(Theme.amber)
                                        Text(site.name)
                                        Spacer()
                                        Text(site.kind.label)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Image(systemName: "chevron.right")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 14)
                                    .padding(.horizontal, 16)
                                    .glassCard(cornerRadius: 16)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding()
                    }
                }
            }
            .cinemaBackground()
            .navigationTitle("点播源")
        }
    }
}

// MARK: - Catalog (one source)

struct CatalogView: View {
    let site: Site
    @State private var categories: [VodCategory] = []
    @State private var selectedCategory: String?
    @State private var items: [VodItem] = []
    @State private var page = 1
    @State private var loading = false
    @State private var hasMore = true
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !categories.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            categoryChip(name: "全部", id: nil)
                            ForEach(categories) { category in
                                categoryChip(name: category.name, id: category.id)
                            }
                        }
                        .padding(.horizontal)
                    }
                }

                if let error {
                    EmptyHint(title: "加载失败", message: error)
                } else if items.isEmpty && loading {
                    PosterWallSkeleton(label: "海报加载中…")
                } else if items.isEmpty {
                    EmptyHint(title: "这里还没有内容", message: "换个分类试试。")
                } else {
                    LazyVGrid(columns: posterColumns, spacing: 6) {
                        ForEach(Array(items.enumerated()),
                                id: \.element.id) { index, item in
                            NavigationLink {
                                DetailView(item: item)
                            } label: {
                                PosterCard(item: item)
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                // 接近墙底自动续载，不用手动点
                                if index >= items.count - 6, hasMore,
                                   !loading {
                                    Task { await load(page: page + 1) }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    if loading {
                        PosterWallSkeleton(label: "海报加载中…",
                                           compact: true)
                    }
                }
            }
            .padding(.vertical)
        }
        .cinemaBackground()
        .navigationTitle(site.name)
        .task {
            guard site.isSupported else {
                error = PluginError.unsupportedKind(site.kind, site.name)
                    .localizedDescription
                return
            }
            categories = (try? await APIClient.categories(site: site)) ?? []
            await load(page: 1)
        }
    }

    private func categoryChip(name: String, id: String?) -> some View {
        Button(name) {
            selectedCategory = id
            Task { await load(page: 1) }
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 15).padding(.vertical, 8)
        .background(selectedCategory == id ? AnyShapeStyle(Theme.amberGradient)
                                           : AnyShapeStyle(Color.black.opacity(0.05)),
                    in: Capsule())
        .foregroundStyle(selectedCategory == id ? .black : .primary)
        .buttonStyle(.droplet)
    }

    private func load(page newPage: Int) async {
        loading = true
        error = nil
        do {
            let fetched = try await APIClient.catalog(
                site: site, categoryId: selectedCategory, page: newPage
            )
            if newPage == 1 {
                items = fetched
                hasMore = !fetched.isEmpty
            } else {
                let known = Set(items.map(\.id))
                let fresh = fetched.filter { !known.contains($0.id) }
                items += fresh
                hasMore = !fresh.isEmpty
            }
            page = newPage
        } catch {
            if newPage == 1 {
                self.error = error.localizedDescription
            } else {
                hasMore = false
            }
        }
        loading = false
    }
}

/// Episode cell with a clear tvOS remote-focus state: amber fill,
/// dark text and a slight zoom so focus is obvious from the sofa.
struct EpisodeChip: View {
    let title: String
    let watched: Bool
    @Environment(\.isFocused) private var focused

    var body: some View {
        Text(title)
            .font(.headline)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .fontWeight(focused ? .bold : .semibold)
            .foregroundStyle(focused ? .black
                             : watched ? Theme.amber : .primary)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 6)
            .padding(.vertical, 15)
            .background {
                if focused {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(Theme.amberGradient)
                } else {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(.thinMaterial)
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .fill(Theme.isLight
                                  ? Color.white.opacity(0.45)
                                  : Color.white.opacity(0.06)))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(focused ? Theme.amber
                              : watched ? Theme.amber.opacity(0.6)
                              : Color.black.opacity(0.05),
                              lineWidth: focused ? 2 : 1))
            #if os(tvOS)
            .scaleEffect(focused ? 1.07 : 1)
            .shadow(color: focused ? Theme.amber.opacity(0.65) : .clear,
                    radius: focused ? 14 : 0, y: 5)
            .animation(.spring(response: 0.25, dampingFraction: 0.8),
                       value: focused)
            #endif
    }
}

// MARK: - Detail & episodes

struct DetailView: View {
    @EnvironmentObject private var store: Store
    @State var item: VodItem
    @State private var loadingDetail = false
    @State private var reversed = false

    /// 上次看到的那集（有则「继续播放」续它，不跳回第一集）。
    private var resume: Episode? { store.resumeEpisode(for: item) }

    var body: some View {
        #if os(tvOS)
        // 电视版详情：左海报右信息 + 线路 + 选集格子（TVHome.swift）。
        TVDetailView(item: $item, loadingDetail: loadingDetail)
            .task { await loadDetailIfNeeded() }
        #else
        phoneBody
        #endif
    }

    private var phoneBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 详情头图铺满屏幕宽度（2.0 大改，不再是内缩小卡）
                if let pic = item.pic, let picURL = URL(string: pic) {
                    CachedPosterImage(url: picURL, maxPixel: 1100) { image in
                        image.resizable().aspectRatio(4 / 3, contentMode: .fill)
                    } placeholder: {
                        Theme.amberGradient.aspectRatio(4 / 3, contentMode: .fill)
                    }
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .overlay(LinearGradient(
                        colors: [.clear, .black.opacity(0.55)],
                        startPoint: .center, endPoint: .bottom))
                    .overlay(alignment: .bottomLeading) {
                        Text(item.title)
                            .font(.largeTitle.weight(.black))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .shadow(color: .black.opacity(0.5),
                                    radius: 6, y: 2)
                            .padding(14)
                    }
                    .posterReveal(seed: item.title)
                }
                HStack(alignment: .top, spacing: 16) {
                    CachedPosterImage(url: item.pic.flatMap(URL.init(string:))) { image in
                        image.resizable().aspectRatio(2 / 3, contentMode: .fill)
                    } placeholder: {
                        Color.secondary.opacity(0.15)
                            .aspectRatio(2 / 3, contentMode: .fill)
                    }
                    .frame(width: 138)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .shadow(color: .black.opacity(0.6), radius: 12, y: 8)

                    VStack(alignment: .leading, spacing: 10) {
                        Text(item.title).font(.title.weight(.black))
                            .lineSpacing(2)
                        if !item.metaLine.isEmpty {
                            Text(item.metaLine)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if let director = item.director, !director.isEmpty {
                            Text("导演：\(director)").font(.subheadline)
                        }
                        if let actor = item.actor, !actor.isEmpty {
                            Text("主演：\(actor)")
                                .font(.subheadline)
                                .lineLimit(2)
                        }
                        Button {
                            store.toggleFavorite(item)
                        } label: {
                            Label(
                                store.isFavorite(item) ? "已收藏" : "收藏",
                                systemImage: store.isFavorite(item) ? "heart.fill" : "heart"
                            )
                        }
                        .buttonStyle(.droplet)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)

                if let content = item.content?.strippedHTML, !content.isEmpty {
                    Text(content)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineSpacing(4)
                        .padding(.horizontal, 12)
                }

                if loadingDetail {
                    PosterWallSkeleton(label: "正在获取剧集…", compact: true)
                } else if item.episodeGroups.isEmpty {
                    EmptyHint(title: "没有可播放的剧集", message: "这个来源没有返回播放地址。")
                } else {

                    // 看过就续上次那集并写明集名，没看过才第一集。
                    if let playEpisode = resume
                        ?? item.episodeGroups.first?.episodes.first {
                        NavigationLink {
                            ResolvePlayView(item: item, episode: playEpisode)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "play.fill")
                                Text(resume.map {
                                    "继续播放 · \($0.title)"
                                } ?? "立即播放")
                                    .fontWeight(.bold)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .font(.title3)
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 17)
                            .background(Theme.amberGradient,
                                        in: RoundedRectangle(cornerRadius: 18))
                            .shadow(color: Theme.amber.opacity(0.45), radius: 14)
                        }
                        .buttonStyle(.droplet)
                        .padding(.horizontal, 12)
                    }

                    ForEach(item.episodeGroups, id: \.source) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(group.source).font(.title3.weight(.black))
                                Spacer()
                                Button(reversed ? "正序" : "倒序") {
                                    reversed.toggle()
                                }
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.amber)
                                .buttonStyle(.droplet)
                            }
                            LazyVGrid(
                                columns: [GridItem(.adaptive(
                                        minimum: {
                                            #if os(tvOS)
                                            return 150
                                            #else
                                            return 96
                                            #endif
                                        }()), spacing: 10)],
                                spacing: 10
                            ) {
                                ForEach(reversed ? group.episodes.reversed() : group.episodes) { episode in
                                    NavigationLink {
                                        ResolvePlayView(item: item, episode: episode)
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
                        }
                        .padding(.horizontal, 12)
                    }
                }
            }
            .padding(.bottom, 18)
        }
        .cinemaBackground()
        .navigationTitle(item.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await loadDetailIfNeeded() }
    }

    /// Search results sometimes lack play URLs; fetch the full detail.
    private func loadDetailIfNeeded() async {
        guard item.episodeGroups.isEmpty,
              let site = store.site(forKey: item.siteKey) else { return }
        loadingDetail = true
        if let full = try? await APIClient.detail(site: site, vodId: item.vodId) {
            item = full
        }
        loadingDetail = false
    }
}

// MARK: - Global search

struct SearchView: View {
    @EnvironmentObject private var store: Store
    @State private var keyword = ""
    @State private var results: [VodItem] = []
    @State private var searching = false
    @State private var searched = false
    @State private var searchTask: Task<Void, Never>?
    @AppStorage("searchHistory") private var historyRaw = ""

    private var history: [String] {
        historyRaw.split(separator: "\n").map(String.init)
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.supportedSites.isEmpty {
                    EmptyHint(
                        title: "还没有可搜索的来源",
                        message: "先在「设置」导入 TVBox 订阅。支持 JSON 接口源和 JS 插件源。"
                    )
                } else if !searched && !history.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text("搜索历史").font(.headline)
                                Spacer()
                                Button("清空") { historyRaw = "" }
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 102), spacing: 10)],
                                      alignment: .leading, spacing: 10) {
                                ForEach(history, id: \.self) { term in
                                    Button(term) {
                                        keyword = term
                                        startSearch()
                                    }
                                    .font(.subheadline)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .padding(.horizontal, 15).padding(.vertical, 9)
                                    .liquidGlassCapsule()
                                    .buttonStyle(.droplet)
                                }
                            }
                        }
                        .padding()
                    }
                } else if searching && results.isEmpty {
                    ScrollView {
                        PosterWallSkeleton(label: "正在所有来源中搜索…")
                            .padding(.top, 12)
                    }
                } else if searched && results.isEmpty {
                    EmptyHint(title: "没有找到", message: "换个关键词试试。")
                } else {
                    ScrollView {
                        LazyVGrid(columns: posterColumns, spacing: 6) {
                            ForEach(results) { item in
                                NavigationLink {
                                    DetailView(item: item)
                                } label: {
                                    PosterCard(item: item)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                    }
                }
            }
            .cinemaBackground()
            .navigationTitle("搜索")
            .searchable(text: $keyword, prompt: "片名")
            .onSubmit(of: .search) { startSearch() }
            // 防抖：停打 400ms 自动搜，连续输入只发最后一轮；
            // 新一轮会取消上一轮，慢源结果不会串到新关键词。
            .task(id: keyword) {
                let query = keyword.trimmingCharacters(in: .whitespaces)
                guard query.count >= 2 else { return }
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                startSearch()
            }
        }
    }

    private func startSearch() {
        searchTask?.cancel()
        searchTask = Task { await search() }
    }

    private func search() async {
        let query = keyword.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        searching = true
        searched = true
        results = []
        var terms = history.filter { $0 != query }
        terms.insert(query, at: 0)
        historyRaw = terms.prefix(12).joined(separator: "\n")
        // 限流并发+流式出结果+12 秒截止，不等最慢的源。
        _ = await SearchEngine.search(
            sites: store.supportedSites, keyword: query
        ) { streamed in
            if !Task.isCancelled { results = streamed }
        }
        if !Task.isCancelled { searching = false }
    }
}

// MARK: - Live TV
//
// 频道带编号（同名多线路合并成一个编号），列表/播放页都能
// 数字换台；播放页卡顿/失败自动换同频道其他线路，手动换线保留。

struct LiveView: View {
    @EnvironmentObject private var store: Store
    @State private var keyword = ""
    @State private var showPad = false
    @State private var tunedEntry: LiveChannelEntry?

    /// 带编号的频道表（编号与数字换台、播放页一致）。
    private var entries: [LiveChannelEntry] {
        LiveLineup.entries(from: store.allChannels)
    }

    private var grouped: [(group: String, entries: [LiveChannelEntry])] {
        let filtered = keyword.isEmpty
            ? entries
            : entries.filter {
                $0.name.localizedCaseInsensitiveContains(keyword)
                    || String($0.number) == keyword
            }
        return Dictionary(grouping: filtered, by: \.group)
            .map { (group: $0.key, entries: $0.value) }
            .sorted { $0.group < $1.group }
    }

    var body: some View {
        NavigationStack {
            Group {
                if entries.isEmpty {
                    EmptyHint(
                        title: "还没有直播频道",
                        message: "在「设置」导入 M3U / TXT 直播列表，或从已导入的订阅里拉取直播。"
                    )
                } else {
                    List {
                        ForEach(grouped, id: \.group) { section in
                            Section(section.group) {
                                ForEach(section.entries) { entry in
                                    HStack {
                                        NavigationLink {
                                            LivePlayerView(
                                                entries: entries,
                                                startIndex: entry.number - 1
                                            )
                                        } label: {
                                            HStack(spacing: 10) {
                                                Text("\(entry.number)")
                                                    .font(.headline.monospacedDigit())
                                                    .foregroundStyle(Theme.amber)
                                                    .frame(minWidth: 34,
                                                           alignment: .trailing)
                                                VStack(alignment: .leading,
                                                       spacing: 2) {
                                                    Label(entry.name,
                                                          systemImage: "tv")
                                                    if entry.lineCount > 1 {
                                                        Text("\(entry.lineCount) 条线路 · 卡顿自动换")
                                                            .font(.caption)
                                                            .foregroundStyle(.secondary)
                                                    }
                                                    if let tvgId = entry.tvgId,
                                                       let now = EPGParser.nowPlaying(
                                                           store.epgPrograms, channel: tvgId) {
                                                        Text("正在播：\(now.title)")
                                                            .font(.caption)
                                                            .foregroundStyle(Theme.amber)
                                                            .lineLimit(1)
                                                    }
                                                }
                                            }
                                        }
                                        Spacer()
                                        Button {
                                            store.toggleFavoriteChannel(
                                                entry.asChannel)
                                        } label: {
                                            Image(systemName: store.isFavoriteChannel(entry.asChannel)
                                                ? "heart.fill" : "heart")
                                                .foregroundStyle(store.isFavoriteChannel(entry.asChannel)
                                                    ? Theme.amber : .secondary)
                                        }
                                        .buttonStyle(.droplet)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .cinemaBackground()
            .navigationTitle("直播")
            .searchable(text: $keyword, prompt: "频道名或编号")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showPad = true
                    } label: {
                        Label("数字换台", systemImage: "number.square")
                    }
                    .disabled(entries.isEmpty)
                }
            }
            .sheet(isPresented: $showPad) {
                LiveNumberPadView(entries: entries) { number in
                    guard let entry = LiveLineup.entry(
                        number: number, in: entries) else { return false }
                    tunedEntry = entry
                    return true
                }
            }
            .navigationDestination(item: $tunedEntry) { entry in
                LivePlayerView(entries: entries,
                               startIndex: entry.number - 1)
            }
        }
    }
}

// MARK: - Favorites

struct FavoritesView: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        NavigationStack {
            Group {
                if store.favorites.isEmpty && store.favoriteChannels.isEmpty {
                    EmptyHint(title: "还没有收藏", message: "在详情页或直播列表里点爱心就能收藏。")
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            if !store.favorites.isEmpty {
                                LazyVGrid(columns: posterColumns, spacing: 6) {
                                    ForEach(store.favorites) { item in
                                        NavigationLink {
                                            DetailView(item: item)
                                        } label: {
                                            PosterCard(item: item)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal)
                            }
                            if !store.favoriteChannels.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("收藏的频道").font(.headline)
                                    ForEach(store.favoriteChannels) { channel in
                                        NavigationLink {
                                            // 收藏频道也走数字换台/自动换源：
                                            // 在频道表里就从它的编号开始播，
                                            // 不在（列表已删）就单频道播放。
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
                                            Label(
                                                "\(channel.name) · \(channel.group)",
                                                systemImage: "tv"
                                            )
                                        }
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }
                        .padding(.vertical)
                    }
                }
            }
            .cinemaBackground()
            .navigationTitle("收藏")
        }
    }
}

// MARK: - Settings
//
// 设置首页只按类合成七大板块（大卡片 + 每行摘要），点进副页看详细项：
// 1 订阅源与网盘  2 界面与交互  3 声音与视频  4 数据与缓存
// 5 助手与更新    6 积分与 Pro  7 关于 Muse One
// 现有功能全部保留可达；重复入口已合并（底部栏只在「界面与交互」、
// 媒体库/本地文件/儿童模式不再藏在「更多功能」里、重看引导只在
// 「助手与更新」）。不含观影统计 / 剧集提醒 / 手机遥控。

/// 懒构建导航目的地：NavigationLink 默认会急切构建 destination，
/// 设置页 7 大板块若全量预建（连带嵌套的播放器/扫码登录/媒体库
/// 等页面及其单例初始化），真机点进设置就可能秒退。包一层后
/// 只在真正点进副页时才构建那一页。
struct LazyDestinationView<Content: View>: View {
    let build: () -> Content
    var body: some View { build() }
}

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @State private var subscriptionURL = ""
    @State private var playlistURL = ""
    @State private var playlistName = ""
    @State private var busy = false
    @State private var message: String?
    @State private var speedResults: [(name: String, ms: Int?)] = []
    @State private var testing = false
    @State private var showingAddDrive = false
    @AppStorage("skipIntroSeconds") private var skipIntro: Double = 0
    @AppStorage("skipOutroSeconds") private var skipOutro: Double = 0
    @AppStorage("aiEndpoint") private var aiEndpoint = AIModelPreset.recommended.endpoint
    @AppStorage("aiKey") private var aiKey = ""
    @AppStorage("aiModel") private var aiModel = AIModelPreset.recommended.model
    @AppStorage("playbackKernel") private var kernel = "auto"
    @AppStorage("appearanceV2") private var appearance = "light"
    @AppStorage("accentColor") private var accentColor = "amber"
    @AppStorage("glassIntensity") private var glassIntensity = 0.5
    @AppStorage("uiStyle") private var uiStyle = "glass"
    @AppStorage("tmdbKey") private var tmdbKey = ""
    @AppStorage("visibleTabs") private var visibleTabs = AppTab.defaultTabs
    @AppStorage(CachePreferences.wifiOnlyKey) private var wifiOnlyCache = true
    @ObservedObject private var network = NetworkMonitor.shared
    @State private var cacheSizeText = "计算中…"
    @State private var clearingCache = false
    @State private var confirmingClearCache = false
    @ObservedObject private var parentalLock = ParentalLock.shared
    @ObservedObject private var cloudSync = CloudSyncManager.shared
    @ObservedObject private var wake = WakeWordListener.shared
    @AppStorage(AssistantIdentity.nameKey) private var assistantName = "Muse One"
    @State private var nameDraft = ""
    @AppStorage(Onboarding.seenKey) private var hasSeenOnboarding = false
    @AppStorage("playbackRate") private var playbackRate: Double = 1.0
    @AppStorage("companionMode") private var companionMode = true
    @AppStorage("aiVoiceReply") private var aiVoiceReply = false
    @AppStorage("aiMemory") private var aiMemory = ""
    @AppStorage("companionWhisper") private var companionWhisper = true
    @AppStorage("openSubtitlesKey") private var openSubtitlesKey = ""
    @AppStorage(AVPlaybackPreferences.hdrToneMappingKey)
    private var hdrToneMapping = "auto"
    @AppStorage(AVPlaybackPreferences.hdrEnhancementKey)
    private var hdrEnhancement = "auto"
    @AppStorage(AVPlaybackPreferences.preferredAudioLanguageKey)
    private var preferredAudioLanguage = "default"
    @AppStorage(AVPlaybackPreferences.sdrToHDRBetaKey)
    private var sdrToHDRBeta = false
    @AppStorage(AVPlaybackPreferences.hdrToSDRBetaKey)
    private var hdrToSDRBeta = false
    @AppStorage(AVPlaybackPreferences.frameInterpolationKey)
    private var frameInterpolation = false

    var body: some View {
        NavigationStack {
            if parentalLock.isLocked {
                // 儿童模式：设置整页（含源管理/删除）被 PIN 挡住，行为不变。
                PINEntryView(title: "儿童模式已开启",
                             subtitle: "输入 PIN 才能进入设置") { pin in
                    parentalLock.unlock(pin: pin)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .cinemaBackground()
                .navigationTitle("设置")
            } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    brandHeader
                    sectionCard("订阅源与网盘",
                                "antenna.radiowaves.left.and.right",
                                sourcesSummary) { sourcesPage }
                    sectionCard("界面与交互", "paintbrush",
                                interfaceSummary) { interfacePage }
                    sectionCard("声音与视频", "play.rectangle",
                                avSummary) { avPage }
                    sectionCard("数据与缓存", "internaldrive",
                                dataSummary) { dataPage }
                    sectionCard("助手与更新", "sparkles",
                                assistantSummary) { assistantPage }
                    sectionCard("积分与 Pro", "crown",
                                "积分 0 · Pro 未开通，敬请期待") { proPage }
                    sectionCard("关于 Muse One", "info.circle",
                                "版本 \(appVersionText) · 光影之间 · 发现好电影") { aboutPage }
                    Text("Muse One 不提供内容；片源、网盘与媒体库都来自你自己的配置。")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .cinemaBackground()
            .navigationTitle("设置")
            .task { await refreshCacheSize() }
            .sheet(isPresented: $showingAddDrive) { AddDriveView() }
            .alert("提示", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button("好") { message = nil }
            } message: {
                Text(message ?? "")
            }
            }
        }
    }

    // MARK: 首页大板块卡片 + 摘要

    private var brandHeader: some View {
        // 设置首页（Rex 式清爽结构感觉、原创实现）：大 ONE +
        // 探头 Muse + 一行主字，下面 7 大板块大卡片进副页。
        HStack(alignment: .center, spacing: 14) {
            ZStack(alignment: .topTrailing) {
                Text("ONE")
                    .font(.system(size: 40, weight: .black,
                                  design: .rounded))
                    .foregroundStyle(.primary)
                    .kerning(1)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                AvatarVideoView(fixedMood: MuseMood.idle.rawValue)
                    .frame(width: 30, height: 30)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(
                        Theme.amber, lineWidth: 2.5))
                    .shadow(color: Theme.amber.opacity(0.45), radius: 8)
                    .offset(x: 14, y: -10)
                    .rotationEffect(.degrees(8))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("设置").font(.largeTitle.weight(.black))
                Text("光影之间 · 发现好电影")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.amber)
            }
            Spacer()
            Label(network.statusText, systemImage: "wifi")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.black.opacity(0.04), in: Capsule())
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
    }

    private func sectionCard<Dest: View>(_ title: String, _ icon: String,
                                         _ summary: String,
                                         @ViewBuilder dest: @escaping () -> Dest) -> some View {
        // 只留主字：大图标块 + 大标题，不堆小字说明
        NavigationLink { LazyDestinationView { dest() } } label: {
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Theme.amberGradient)
                        .frame(width: 58, height: 58)
                        .shadow(color: Theme.amber.opacity(0.4),
                                radius: 10, y: 4)
                    Image(systemName: icon)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.black)
                }
                Text(title).font(.title3.weight(.black))
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.black))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(Color.black.opacity(0.04), in: Circle())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18).glassCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.droplet)
        .accessibilityLabel("\(title)。\(summary)")
    }

    private var sourcesSummary: String {
        if store.subscriptions.isEmpty && store.drives.isEmpty
            && store.mediaServers.isEmpty {
            return "添加订阅源、扫码登录网盘、连接媒体库"
        }
        return "\(store.subscriptions.count) 个订阅 · \(store.allSites.count) 个来源 · "
            + "\(store.drives.count) 个网盘 · \(store.mediaServers.count) 个媒体库"
    }

    private var interfaceSummary: String {
        let mode = appearance == "light" ? "白底简约"
            : appearance == "auto" ? "跟随系统" : "深色影院"
        let tabs = visibleTabs.split(separator: ",").count
        return "\(mode) · 玻璃 \(Int(glassIntensity * 100))% · 底部栏 \(tabs) 项 · 大字体"
    }

    private var avSummary: String {
        let kernelText = kernel == "av" ? "系统" : kernel == "vlc" ? "VLC" : kernel == "strong" ? "强核 mpv" : "自动"
        let rateText = playbackRate == 1.0 ? "1.0x"
            : String(format: "%.2gx", playbackRate)
        return "内核 \(kernelText) · 默认倍速 \(rateText) · 画质增强 · 陪看\(companionMode ? "开" : "关")"
    }

    private var dataSummary: String {
        "历史 \(store.history.count) 条 · 缓存 \(cacheSizeText) · "
            + "iCloud 同步\(cloudSync.enabled ? "开" : "关") · "
            + "儿童模式\(parentalLock.kidsMode ? "已开启" : "关")"
    }

    private var assistantSummary: String {
        let ai = aiKey.isEmpty
            ? "\(assistantName) 本地陪看与推荐可用 · 大模型未配置"
            : "\(assistantName) 本地能力 + 大模型 \(aiModel)"
        return "\(ai) · 版本 \(appVersionText)"
    }

    private var appVersionText: String {
        let version = Bundle.main
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "开发版"
        if let build = Bundle.main
            .object(forInfoDictionaryKey: "CFBundleVersion") as? String {
            return "\(version) 开发版（\(build)）"
        }
        return "\(version) 开发版"
    }

    private func subpage<Content: View>(_ title: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(spacing: 16) { content() }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
        }
        .cinemaBackground()
        .navigationTitle(title)
    }

    // MARK: 1 订阅源与网盘

    private var sourcesPage: some View {
        subpage("订阅源与网盘") {
            subscriptionCard
            liveCard
            pluginCard
            speedCard
            driveCard
            libraryCard
            discoverCard
        }
    }

    // MARK: 2 界面与交互

    private var interfacePage: some View {
        subpage("界面与交互") {
            appearanceCard
            bottomBarCard
            interactionCard
        }
    }

    // MARK: 3 声音与视频

    private var avPage: some View {
        subpage("声音与视频") {
            playbackCard
            skipCard
            hdrCard
            subtitleCard
            companionCard
        }
    }

    // MARK: 4 数据与缓存

    private var dataPage: some View {
        subpage("数据与缓存") {
            iCloudCard
            historyCard
            downloadCard
            kidsCard
        }
    }

    // MARK: 5 助手与更新

    private var assistantPage: some View {
        subpage("助手与更新") {
            aiCard
            voiceCard
            updateCard
        }
    }

    // MARK: 6 积分与 Pro（未开通，诚实标注）

    private var proPage: some View {
        subpage("积分与 Pro") {
            pointsCard
            proCard
        }
    }

    // MARK: 7 关于 Muse One

    private var aboutPage: some View {
        subpage("关于 Muse One") {
            header
            aboutCard
        }
    }

    // MARK: 通用小件

    private var header: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(RadialGradient(
                        colors: [Theme.amber.opacity(0.45), .clear],
                        center: .center, startRadius: 14, endRadius: 95))
                    .frame(width: 190, height: 190)
                Circle()
                    .strokeBorder(Theme.amber.opacity(0.5), lineWidth: 1.5)
                    .frame(width: 92, height: 92)
                    .shadow(color: Theme.amber.opacity(0.8), radius: 12)
                Circle()
                    .fill(Theme.amberGradient)
                    .frame(width: 76, height: 76)
                    .shadow(color: Theme.amber.opacity(0.9), radius: 28)
                Image(systemName: "play.fill")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.black)
                    .offset(x: 3)
            }
            Text("MUSE ONE")
                .font(.title2.bold())
                .tracking(6)
            Text("光影之间 · 发现好电影")
                .font(.subheadline)
                .foregroundStyle(Theme.amber)
        }
        .padding(.vertical, 8)
    }

    private func card<Content: View>(_ title: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title3.weight(.black))
                .foregroundStyle(.primary)
            content()
        }
        .lineSpacing(3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .glassCard()
    }

    private func field(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .padding(.horizontal, 13).padding(.vertical, 12)
            .background(Color.black.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func amberButton(_ title: String, disabled: Bool,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "plus.circle")
                Text(title).fontWeight(.semibold)
            }
            .foregroundStyle(disabled ? .secondary : Theme.amber)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        .buttonStyle(.droplet)
        .disabled(disabled)
    }

    private func linkRow<Dest: View>(_ title: String, _ icon: String,
                                     _ detail: String? = nil,
                                     @ViewBuilder dest: @escaping () -> Dest) -> some View {
        NavigationLink { LazyDestinationView { dest() } } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(Theme.amber)
                    .frame(width: 26)
                Text(title).fontWeight(.semibold)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .layoutPriority(1)
                Spacer(minLength: 6)
                if let detail {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Image(systemName: "chevron.right")
                    .font(.subheadline.bold()).foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.droplet)
    }

    // MARK: 1 的卡片

    private var subscriptionCard: some View {
        card("订阅源") {
            field("订阅地址（单仓 / 多仓 JSON）", text: $subscriptionURL)
            amberButton("添加订阅源", disabled: busy || subscriptionURL.isEmpty) {
                run {
                    let warehouses = try await store.importSubscription(
                        urlString: subscriptionURL
                    )
                    subscriptionURL = ""
                    let jsCount = store.allSites.filter(\.isJSPlugin).count
                    let jsonCount = store.allSites.filter(\.isJSONCMS).count
                    let head = warehouses > 1
                        ? "多仓导入成功，共展开 \(warehouses) 个仓库、"
                        : "订阅导入成功，共 "
                    return "\(head)\(store.allSites.count) 个来源：JSON 源 \(jsonCount) 个、JS 插件源 \(jsCount) 个，其余为暂不支持的类型。"
                }
            }
                .foregroundStyle(.secondary)
            if !store.subscriptions.isEmpty {
                amberButton("从订阅拉取直播列表", disabled: busy) {
                    run {
                        let count = await store.importSubscriptionLives()
                        return count > 0
                            ? "已导入 \(count) 个直播列表。"
                            : "订阅里没有可用的直播列表。"
                    }
                }
                Divider().opacity(0.3)
                Text("已导入的订阅").font(.subheadline.bold())
                ForEach(store.subscriptions) { subscription in
                    HStack {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .foregroundStyle(Theme.amber)
                        VStack(alignment: .leading) {
                            Text(subscription.name)
                                .lineLimit(1).truncationMode(.tail)
                            Text("\(subscription.sites.count) 个来源")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            store.subscriptions.removeAll { $0.id == subscription.id }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var liveCard: some View {
        card("直播播放列表") {
            field("名称（可选）", text: $playlistName)
            field("列表地址（M3U / TXT）", text: $playlistURL)
            amberButton("添加直播源", disabled: busy || playlistURL.isEmpty) {
                run {
                    try await store.importPlaylist(
                        urlString: playlistURL, name: playlistName
                    )
                    playlistURL = ""
                    playlistName = ""
                    return "直播列表导入成功，共 \(store.allChannels.count) 个频道。"
                }
            }
            ForEach(store.playlists) { playlist in
                HStack {
                    Image(systemName: "tv")
                        .foregroundStyle(Theme.amber)
                    VStack(alignment: .leading) {
                        Text(playlist.name)
                            .lineLimit(1).truncationMode(.tail)
                        Text("\(playlist.channels.count) 个频道")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        store.playlists.removeAll { $0.id == playlist.id }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var pluginCard: some View {
        card("插件源") {
            amberButton("添加内置示例 JS 插件", disabled: false) {
                store.addSamplePlugin()
                message = "已添加「示例 JS 插件」，回到「现在观看」的来源列表里打开它，可以验证插件管线。"
            }
                .foregroundStyle(.secondary)
        }
    }

    private var speedCard: some View {
        card("源测速") {
            amberButton(testing ? "测速中…" : "测试所有源速度",
                        disabled: testing || store.supportedSites.isEmpty) {
                Task { await testSpeed() }
            }
            ForEach(speedResults, id: \.name) { result in
                HStack {
                    Text(result.name).lineLimit(1)
                    Spacer()
                    if let ms = result.ms {
                        Text("\(ms) ms")
                            .foregroundStyle(ms < 800 ? .green : (ms < 2000 ? Theme.amber : .red))
                            .font(.subheadline.bold())
                    } else {
                        Text("失败").foregroundStyle(.red).font(.subheadline.bold())
                    }
                }
            }
        }
    }

    private func testSpeed() async {
        testing = true
        speedResults = []
        await withTaskGroup(of: (String, Int?).self) { group in
            for site in store.supportedSites {
                group.addTask {
                    let start = Date()
                    do {
                        _ = try await APIClient.catalog(site: site, categoryId: nil, page: 1)
                        return (site.name, Int(Date().timeIntervalSince(start) * 1000))
                    } catch {
                        return (site.name, nil)
                    }
                }
            }
            for await result in group {
                speedResults.append(result)
            }
        }
        speedResults.sort { ($0.ms ?? Int.max) < ($1.ms ?? Int.max) }
        testing = false
    }

    private var driveCard: some View {
        card("网盘") {
            linkRow("扫码登录网盘（阿里云盘 / 夸克 / 115）",
                    "qrcode.viewfinder") { QRDriveLoginView() }
            Button {
                showingAddDrive = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "externaldrive.badge.plus")
                        .foregroundStyle(Theme.amber).frame(width: 26)
                    Text("添加 AList / WebDAV").fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.subheadline.bold()).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.droplet)
            if store.drives.isEmpty {
            }
            ForEach(store.drives) { drive in
                HStack {
                    Image(systemName: "externaldrive.fill")
                        .foregroundStyle(Theme.amber)
                    VStack(alignment: .leading) {
                        Text(drive.name)
                            .lineLimit(1).truncationMode(.tail)
                        Text(drive.kind.isQRLogin ? "\(drive.kind.rawValue) · 扫码登录"
                                                  : drive.kind.rawValue)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        store.drives.removeAll { $0.id == drive.id }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var libraryCard: some View {
        card("媒体库与本地文件") {
            linkRow("媒体库（Emby / Jellyfin / Plex）", "server.rack",
                    store.mediaServers.isEmpty
                        ? "未添加" : "\(store.mediaServers.count) 个服务器") {
                MediaServersView()
            }
            Divider().opacity(0.3)
            linkRow("本地文件", "folder") { LocalFilesView() }
        }
    }

    private var discoverCard: some View {
        card("发现") {
            SecureField("TMDB API 密钥", text: $tmdbKey)
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(Color.black.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.black.opacity(0.05)))
        }
    }

    // MARK: 2 的卡片

    private var appearanceCard: some View {
        card("外观") {
            HStack {
                Text("外观模式")
                Spacer()
                Picker("", selection: $appearance) {
                    Text("白底简约").tag("light")
                    Text("深色影院").tag("dark")
                    Text("跟随系统").tag("auto")
                }
                .pickerStyle(.menu)
                .tint(Theme.amber)
            }
            HStack {
                Text("主题色")
                Spacer()
                ForEach([("amber", Color.orange), ("blue", Color.blue),
                         ("purple", Color.purple), ("green", Color.green),
                         ("pink", Color.pink)], id: \.0) { name, color in
                    Button {
                        accentColor = name
                    } label: {
                        Circle().fill(color).frame(width: 26, height: 26)
                            .overlay(Circle().strokeBorder(
                                .white, lineWidth: accentColor == name ? 2.5 : 0))
                    }
                    .buttonStyle(.droplet)
                }
            }
            HStack {
                Text("界面风格")
                Spacer()
                Picker("", selection: $uiStyle) {
                    Text("白底简约").tag("glass")
                    Text("影院氛围").tag("cinema")
                    Text("科技霓虹").tag("tech")
                }
                .pickerStyle(.menu)
                .tint(Theme.amber)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("玻璃强度")
                    Spacer()
                    Text("\(Int(glassIntensity * 100))%")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Theme.amber)
                }
                #if os(tvOS)
                TVStepper(value: $glassIntensity, range: 0...1, step: 0.1)
                #else
                Slider(value: $glassIntensity, in: 0...1)
                    .tint(Theme.amber)
                #endif
            }
        }
    }

    private var bottomBarCard: some View {
        card("底部栏") {
            ForEach(AppTab.allCases) { tab in
                Toggle(isOn: Binding(
                    get: { visibleTabs.split(separator: ",").contains(Substring(tab.rawValue)) },
                    set: { on in
                        var current = visibleTabs.split(separator: ",").map(String.init)
                        if on {
                            if !current.contains(tab.rawValue) { current.append(tab.rawValue) }
                        } else {
                            current.removeAll { $0 == tab.rawValue }
                        }
                        visibleTabs = current.joined(separator: ",")
                    }
                )) {
                    Label(tab.title, systemImage: tab.icon)
                }
                .tint(Theme.amber)
            }
        }
    }

    private var interactionCard: some View {
        card("字体与手势") {
            Label("大字体", systemImage: "textformat.size")
            Divider().opacity(0.3)
            Label("左滑边缘返回上一页，不用点返回键", systemImage: "hand.draw")
            Label("播放页双击左右快退 / 快进", systemImage: "backward.forward")
            Label("按钮带水滴按压效果", systemImage: "drop")
        }
    }

    // MARK: 3 的卡片

    private var playbackCard: some View {
        card("播放内核与倍速") {
            HStack {
                Text("内核选择")
                Spacer()
                Picker("", selection: $kernel) {
                    Text("自动").tag("auto")
                    Text("系统").tag("av")
                    Text("VLC").tag("vlc")
                    Text("强核 mpv").tag("strong")
                }
                .pickerStyle(.menu)
                .tint(Theme.amber)
            }
            // 格式覆盖只留主字：谁播什么，一眼看清。
            ForEach(PlaybackKernelRegistry.all) { kernelInfo in
                HStack {
                    Text(kernelInfo.name)
                    Spacer()
                    Text(kernelInfo.summary)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("失败自救")
                Spacer()
                Text("断线重连 · 自动换核")
                    .foregroundStyle(.secondary)
            }
            Divider().opacity(0.3)
            HStack {
                Text("默认播放速度")
                Spacer()
                Picker("", selection: $playbackRate) {
                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { r in
                        Text(r == 1.0 ? "1.0x" : String(format: "%.2gx", r)).tag(r)
                    }
                }
                .pickerStyle(.menu).tint(Theme.amber)
            }
        }
    }

    private var skipCard: some View {
        card("片头片尾") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("跳过片头")
                    Spacer()
                    Text(skipIntro > 0 ? "前 \(Int(skipIntro)) 秒" : "关")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Theme.amber)
                }
                #if os(tvOS)
                TVStepper(value: $skipIntro, range: 0...180, step: 5)
                #else
                Slider(value: $skipIntro, in: 0...180, step: 5)
                    .tint(Theme.amber)
                #endif
                HStack {
                    Text("跳过片尾")
                    Spacer()
                    Text(skipOutro > 0 ? "提前 \(Int(skipOutro)) 秒连播" : "关")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Theme.amber)
                }
                #if os(tvOS)
                TVStepper(value: $skipOutro, range: 0...180, step: 5)
                #else
                Slider(value: $skipOutro, in: 0...180, step: 5)
                    .tint(Theme.amber)
                #endif
            }
        }
    }

    /// 画质增强六项合在一张卡里：HDR 动态映射 / HDR 增强层 /
    /// 音频首选语言 / SDR 转 HDR / HDR 转 SDR / 视频补帧。
    private var hdrCard: some View {
        card("画质增强 · HDR 与动态范围") {
            avPickerRow(
                "HDR 动态映射",
                "按画面明暗逐帧调整亮度映射，让高光和暗部尽量不糊成一片。关掉后不再应用逐帧 HDR 元数据。",
                selection: $hdrToneMapping,
                options: [("auto", "自动"), ("on", "开"), ("off", "关")])
            Divider().opacity(0.3)
            avPickerRow(
                "HDR 增强层",
                "使用片源自带的动态元数据增强层（如有）提升峰值亮度表现；关掉后限制峰值，画面更柔和。",
                selection: $hdrEnhancement,
                options: [("auto", "自动"), ("on", "开"), ("off", "关")])
            Divider().opacity(0.3)
            avPickerRow(
                "音频首选语言",
                "多音轨片源开始播放时自动选这一语言；没有对应音轨时用媒体默认。播放中手动切换音轨不受影响。系统与 VLC 内核都生效，下次播放时应用。",
                selection: $preferredAudioLanguage,
                options: [("default", "媒体默认"), ("zh", "中文"),
                          ("yue", "粤语"), ("en", "英文"),
                          ("ja", "日文"), ("ko", "韩文")])
            Divider().opacity(0.3)
            avToggleRow(
                "SDR 转 HDR（Beta）",
                "把普通动态范围画面按高动态范围方式呈现，并轻微提亮增艳。文件型片源做色彩转换，流媒体走系统兼容方式；不会凭空增加真实细节。与下面一项互斥。",
                isOn: Binding(
                    get: { sdrToHDRBeta },
                    set: { sdrToHDRBeta = $0; if $0 { hdrToSDRBeta = false } }))
            Divider().opacity(0.3)
            avToggleRow(
                "HDR 转 SDR（Beta）",
                "把 HDR 画面压到普通动态范围，适合屏幕发灰、过曝或想省电时。文件型片源做色彩转换，流媒体走系统兼容方式。与上面一项互斥。",
                isOn: Binding(
                    get: { hdrToSDRBeta },
                    set: { hdrToSDRBeta = $0; if $0 { sdrToHDRBeta = false } }))
            Divider().opacity(0.3)
            avToggleRow(
                "视频补帧",
                "系统播放器没有真正的插帧接口；开启后请求屏幕以高刷新率呈现（支持的设备，如 ProMotion），动作更跟手，但不会生成中间帧。下次播放时生效。",
                isOn: $frameInterpolation)
        }
    }

    private func avPickerRow(_ title: String, _ detail: String,
                             selection: Binding<String>,
                             options: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Picker("", selection: selection) {
                    ForEach(options, id: \.0) { value, label in
                        Text(label).tag(value)
                    }
                }
                .pickerStyle(.menu)
                .tint(Theme.amber)
            }
        }
    }

    private func avToggleRow(_ title: String, _ detail: String,
                             isOn: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: isOn) { Text(title) }
                .tint(Theme.amber)
        }
    }

    private var subtitleCard: some View {
        card("字幕与音轨") {
            SecureField("OpenSubtitles API Key", text: $openSubtitlesKey)
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(Color.black.opacity(0.04),
                            in: RoundedRectangle(cornerRadius: 12))
            Divider().opacity(0.3)
        }
    }

    private var companionCard: some View {
        card("陪看") {
            Toggle(isOn: $companionMode) {
                Label("\(assistantName) 陪看", systemImage: "eyes")
            }.tint(Theme.amber)
            Toggle(isOn: $companionWhisper) {
                Label("陪看悄悄话", systemImage: "text.bubble")
            }.tint(Theme.amber)
        }
    }

    // MARK: 4 的卡片

    private var iCloudCard: some View {
        card("iCloud 同步") {
            Toggle(isOn: $cloudSync.enabled) {
                Label("iCloud 同步", systemImage: "icloud")
            }.tint(Theme.amber)
            HStack(spacing: 6) {
                Image(systemName: cloudSync.enabled && cloudSync.isAvailable
                      ? "checkmark.icloud.fill" : "icloud.slash")
                    .foregroundStyle(cloudSync.enabled && cloudSync.isAvailable
                                     ? Theme.amber : .secondary)
                Text(cloudSync.statusText)
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if let last = cloudSync.lastSyncRequestAt {
                Text("上次同步 \(syncTimeText(last))")
            }
            if let received = cloudSync.lastReceivedAt {
                Text("上次收到更新 \(syncTimeText(received))")
            }
            Button {
                let accepted = cloudSync.synchronizeNow()
                message = accepted
                    ? "已请求同步。iCloud 由系统调度，到达其他设备可能需要一点时间。"
                    : "同步请求没被系统接受：确认已登录 iCloud，且开发者账号已开启 iCloud 能力。"
            } label: {
                Label("立即同步", systemImage: "arrow.triangle.2.circlepath.icloud")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.droplet)
            .disabled(!cloudSync.enabled)
        }
    }

    private func syncTimeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }

    private var historyCard: some View {
        card("播放历史") {
            linkRow("播放历史", "clock.arrow.circlepath",
                    store.history.isEmpty ? "暂无记录" : "\(store.history.count) 条") {
                PlaybackHistoryView()
            }
        }
    }

    private var downloadCard: some View {
        card("下载与缓存") {
            linkRow("我的下载", "arrow.down.circle.fill") { DownloadsView() }
            Toggle(isOn: $wifiOnlyCache) {
                Label("仅 Wi-Fi 下缓存", systemImage: "wifi")
            }
            .tint(Theme.amber)
            HStack {
                Label("缓存大小", systemImage: "internaldrive")
                Spacer()
                Text(cacheSizeText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Button(role: .destructive) {
                confirmingClearCache = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash")
                    Text(clearingCache ? "清除中…" : "清除缓存")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.droplet)
            .disabled(clearingCache)
                .foregroundStyle(.secondary)
        }
        .task { await refreshCacheSize() }
        .confirmationDialog("清除全部缓存？", isPresented: $confirmingClearCache,
                            titleVisibility: .visible) {
            Button("清除缓存", role: .destructive) {
                Task {
                    clearingCache = true
                    await CacheManager.clearCache()
                    await refreshCacheSize()
                    clearingCache = false
                    message = "缓存已清除。"
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前缓存约 \(cacheSizeText)，清除后图片会重新加载。")
        }
    }

    private func refreshCacheSize() async {
        let size = await CacheManager.cacheSize()
        cacheSizeText = CacheManager.formattedSize(size)
    }

    private var kidsCard: some View {
        card("家庭与儿童") {
            linkRow("儿童模式 / 家长锁", "lock.shield",
                    parentalLock.kidsMode ? "已开启" : "关") {
                KidsModeView()
            }
        }
    }

    // MARK: 5 的卡片

    private var aiCard: some View {
        card("\(assistantName) 本人 · Muse One 独有") {
            VStack(alignment: .leading, spacing: 8) {
                Text("他的名字")
                    .font(.subheadline.bold()).foregroundStyle(Theme.amber)
                HStack(spacing: 10) {
                    TextField("默认 Muse One", text: $nameDraft)
                        .padding(.horizontal, 13).padding(.vertical, 11)
                        .background(Color.black.opacity(0.04),
                                    in: RoundedRectangle(cornerRadius: 10))
                    Button("保存") {
                        assistantName = AssistantIdentity.sanitize(nameDraft)
                        nameDraft = assistantName
                        message = "好，以后就叫他「\(assistantName)」，喊这个名字能叫醒他。"
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.amber)
                    .buttonStyle(.droplet)
                }
                HStack(spacing: 12) {
                    Spacer()
                    Button("恢复默认") {
                        assistantName = AssistantIdentity.defaultName
                        nameDraft = assistantName
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.amber)
                    .buttonStyle(.droplet)
                }
            }
            .onAppear { nameDraft = assistantName }
            Divider().opacity(0.3)
            HStack {
                Label(aiKey.isEmpty ? "大模型未配置" : "大模型已配置",
                      systemImage: aiKey.isEmpty
                          ? "key.slash" : "key.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(aiKey.isEmpty ? .secondary : Theme.amber)
                Spacer()
                if !aiKey.isEmpty {
                    Text(aiModel)
                        .foregroundStyle(.secondary).lineLimit(1)
                }
            }
            // 大模型一键预设：点选自动填地址+模型，只需填自己的 Key。
            VStack(alignment: .leading, spacing: 8) {
                Text("大模型").fontWeight(.bold)
                ForEach(AIModelPreset.all) { preset in
                    Button {
                        aiEndpoint = preset.endpoint
                        aiModel = preset.model
                    } label: {
                        HStack {
                            Text(preset.name).fontWeight(.semibold)
                            if preset.id == AIModelPreset.recommended.id {
                                Text("推荐").fontWeight(.bold)
                                    .foregroundStyle(Theme.amber)
                            }
                            Spacer()
                            if AIModelPreset.matching(
                                endpoint: aiEndpoint, model: aiModel)?.id
                                == preset.id {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Theme.amber)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.droplet)
                }
                HStack {
                    Text("自定义").fontWeight(.semibold)
                    Spacer()
                    if AIModelPreset.matching(
                        endpoint: aiEndpoint, model: aiModel) == nil {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Theme.amber)
                    }
                }
            }
            field("接口地址", text: $aiEndpoint)
            SecureField("API Key（你自己的）", text: $aiKey)
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(Color.black.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.black.opacity(0.05)))
            field("模型", text: $aiModel)
            Divider().opacity(0.3)
            VStack(alignment: .leading, spacing: 6) {
                Text("他记得的偏好")
                    .font(.subheadline.bold()).foregroundStyle(Theme.amber)
                Text(aiMemory.isEmpty
                     ? "还没有"
                     : aiMemory)
                if !aiMemory.isEmpty {
                    Button(role: .destructive) {
                        aiMemory = ""
                        message = "偏好记忆已清除，\(assistantName) 不记得你的口味了。"
                    } label: {
                        Label("让他忘掉偏好", systemImage: "trash")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.droplet)
                }
            }
        }
    }

    private var voiceCard: some View {
        card("语音与唤醒") {
            Toggle(isOn: $aiVoiceReply) {
                Label("语音回复", systemImage: "speaker.wave.2")
            }.tint(Theme.amber)
            Divider().opacity(0.3)
            Toggle(isOn: $wake.enabled) {
                Label("喊名字唤醒", systemImage: "waveform")
            }
            .tint(Theme.amber)
            .disabled(!WakeWordListener.available)
            Text(wake.statusText)
        }
    }

    private var updateCard: some View {
        card("更新与引导") {
            HStack {
                Label("当前版本", systemImage: "number.circle")
                Spacer()
                Text(appVersionText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Button {
                message = "当前是 \(appVersionText)。应用内暂无更新通道，新版本会通过 TestFlight / App Store 推送，到时在那里更新即可。"
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .foregroundStyle(Theme.amber).frame(width: 26)
                    Text("检查更新").fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.subheadline.bold()).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.droplet)
            Divider().opacity(0.3)
            Button {
                hasSeenOnboarding = false
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(Theme.amber).frame(width: 26)
                    Text("重看新手引导").fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.subheadline.bold()).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.droplet)
        }
    }

    // MARK: 6 的卡片（未开通付费，不做假支付）

    private var pointsCard: some View {
        card("积分") {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("0").font(.largeTitle.bold()).foregroundStyle(Theme.amber)
                Text("积分余额")
                Spacer()
                Text("未开通").fontWeight(.bold)
                    .foregroundStyle(Theme.amber)
            }
        }
    }

    private var proCard: some View {
        card("Muse One Pro") {
            Button {} label: {
                Text("敬请期待").fontWeight(.semibold)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            .buttonStyle(.droplet)
            .disabled(true)
        }
    }

    // MARK: 7 的卡片

    private var aboutCard: some View {
        card("关于") {
            HStack {
                Label("版本", systemImage: "number.circle")
                Spacer()
                Text(appVersionText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            linkRow("播放 Apple 官方 HLS 示例流", "play.circle") {
                PlayerView(
                    title: "Apple 示例流",
                    urlString: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8"
                )
            }
                .foregroundStyle(.secondary)
            HStack {
                Label("开源内核", systemImage: "cpu")
                Spacer()
                Text("VLCKit · MPVKit (LGPL)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func run(_ action: @escaping () async throws -> String) {
        busy = true
        Task {
            do {
                message = try await action()
            } catch {
                message = "失败：\(error.localizedDescription)"
            }
            busy = false
        }
    }
}


/// 播放历史：氛围色随最近一部海报，玻璃搜索胶囊，
/// 三列海报墙 + 进度% + 从几点继续，点按续播。
/// Muse 的不同：顶部耳语卡记得你看到哪，前情回顾不剧透。
struct PlaybackHistoryView: View {
    @EnvironmentObject private var store: Store
    @State private var confirmingClear = false
    @State private var query = ""
    @State private var sort = "recent"
    @State private var palette: PosterRGB?
    @State private var resumeEntry: HistoryEntry?

    /// 同片只留最新一条。
    private var deduped: [HistoryEntry] {
        var seen = Set<String>()
        return store.history.filter {
            seen.insert($0.item.title).inserted
        }
    }

    private var visible: [HistoryEntry] {
        var list = deduped
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            list = list.filter {
                $0.item.title.localizedCaseInsensitiveContains(q)
                    || $0.episodeTitle.localizedCaseInsensitiveContains(q)
            }
        }
        switch sort {
        case "progress":
            list.sort {
                ($0.progressFraction ?? -1) > ($1.progressFraction ?? -1)
            }
        case "title":
            list.sort { $0.item.title < $1.item.title }
        default:
            break
        }
        return list
    }

    private var ambience: PosterRGB {
        (palette ?? PosterRGB.fallback(
            forTitle: deduped.first?.item.title ?? "Muse One")).ambience
    }

    var body: some View {
        Group {
            if store.history.isEmpty {
                EmptyHint(title: "还没有播放历史",
                          message: "看过的影片会自动记在这里，点一下就能接着看。")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        header
                        searchCapsule
                        museNote
                        Text("\(visible.count) 部影片")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                        if visible.isEmpty {
                            EmptyHint(title: "没找到",
                                      message: "换个片名再搜搜。")
                        } else {
                            LazyVGrid(columns: columns, spacing: 14) {
                                ForEach(visible) { entry in
                                    HistoryGridCard(entry: entry) {
                                        resumeEntry = entry
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 12)
                }
            }
        }
        .background { AmbienceSpillBackground(ambience: ambience) }
        .navigationTitle("播放历史")
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .navigationDestination(isPresented: Binding(
            get: { resumeEntry != nil },
            set: { if !$0 { resumeEntry = nil } })) {
            if let resumeEntry {
                PlayerView(
                    title: "\(resumeEntry.item.title) · \(resumeEntry.episodeTitle)",
                    urlString: resumeEntry.episodeURL,
                    vodItem: resumeEntry.item,
                    episode: Episode(
                        sourceName: "",
                        title: resumeEntry.episodeTitle,
                        urlString: resumeEntry.episodeURL))
            }
        }
        .task(id: deduped.first?.item.pic) {
            palette = await PosterPalette.load(
                urlString: deduped.first?.item.pic)
        }
        .confirmationDialog("清空全部播放历史？", isPresented: $confirmingClear,
                            titleVisibility: .visible) {
            Button("清空全部", role: .destructive) {
                store.clearHistory()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("共 \(store.history.count) 条记录，清空后无法恢复。")
        }
    }

    private var columns: [GridItem] {
        #if os(tvOS)
        [GridItem(.adaptive(minimum: 230), spacing: 18)]
        #else
        Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
        #endif
    }

    /// 大标题 + 玻璃胶囊工具栏（排序 / 清空）。
    private var header: some View {
        HStack(alignment: .center) {
            Text("播放历史")
                .font(.system(size: 34, weight: .black, design: .rounded))
            Spacer()
            HStack(spacing: 4) {
                Menu {
                    Button("最近观看") { sort = "recent" }
                    Button("进度最高") { sort = "progress" }
                    Button("片名排序") { sort = "title" }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.headline)
                        .foregroundStyle(Theme.amber)
                        .frame(width: 42, height: 38)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("排序")
                Menu {
                    Button("清空全部", role: .destructive) {
                        confirmingClear = true
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .frame(width: 42, height: 38)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多")
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .liquidGlassCapsule(interactive: true, strong: true)
        }
        .padding(.top, 6)
    }

    private var searchCapsule: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索播放历史", text: $query)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .font(.headline)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .liquidGlassCapsule(interactive: true, strong: true)
    }

    /// Muse 耳语：记得最近看到哪，点进去问前情回顾。
    private var museNote: some View {
        NavigationLink {
            AIChatView().environmentObject(store)
        } label: {
            HStack(spacing: 12) {
                AvatarVideoView(fixedMood: MuseMood.idle.rawValue)
                    .frame(width: 42, height: 42)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(
                        Theme.amber.opacity(0.85), lineWidth: 2))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Muse 记得你看到哪了")
                        .font(.headline)
                        .foregroundStyle(Theme.isLight ? .black : .white)
                    Text(noteText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "sparkles")
                    .foregroundStyle(Theme.amber)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(cornerRadius: 20, tint: Theme.amber,
                         interactive: true, strong: true)
        }
        .buttonStyle(.droplet)
    }

    private var noteText: String {
        guard let entry = deduped.first else {
            return "看过的我都记着，回来接着看。"
        }
        var text = "《\(entry.item.title)》\(entry.episodeTitle)"
        if let percent = entry.progressPercentText {
            text += "，已看 \(percent)"
        } else if entry.positionSeconds > 5 {
            text += "，从 \(WatchTime.text(entry.positionSeconds)) 继续"
        }
        return text + "。前情回顾问我，不剧透。"
    }
}

/// Resolves an episode through the spider's play() when needed, then
/// hands the direct URL (and any required headers) to the player.
struct ResolvePlayView: View {
    @EnvironmentObject private var store: Store
    let item: VodItem
    @State var episode: Episode

    @State private var resolved: APIClient.PlayResult?
    @State private var error: String?

    var body: some View {
        Group {
            if let resolved {
              VStack {
                PlayerView(
                    title: "\(item.title) · \(episode.title)",
                    urlString: resolved.url,
                    vodItem: item,
                    episode: Episode(
                        sourceName: episode.sourceName,
                        title: episode.title,
                        urlString: resolved.url
                    ),
                    headers: resolved.headers,
                    nextEpisodeURLString: nextEpisode?.urlString,
                    onEnded: { playNext() },
                    onPrevious: { playPrevious() }
                )
                .id(episode.urlString)
              }
            } else if let error {
                EmptyHint(title: "播放地址解析失败", message: error)
            } else {
                PosterWallSkeleton(label: "正在解析播放地址…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: episode.urlString) {
            resolved = nil
            error = nil
            do {
                var result = try await APIClient.resolvePlay(
                    site: store.site(forKey: item.siteKey),
                    flag: episode.sourceName,
                    episodeURL: episode.urlString
                )
                if result.needsSniffing {
                    result.url = try await Sniffer.sniff(
                        pageURL: result.url, headers: result.headers
                    )
                    result.needsSniffing = false
                }
                resolved = result
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
    /// 当前集在选集里的位置：先按线路+地址精确找，找不到
    /// （历史续播进来时线路名为空、地址是解析后直链）再按
    /// 集名兜底，避免上下集失效、连播跳集或停住。
    private var currentPosition:
        (group: (source: String, episodes: [Episode]), index: Int)? {
        if let group = item.episodeGroups.first(where: {
            $0.source == episode.sourceName
        }), let index = group.episodes.firstIndex(where: {
            $0.urlString == episode.urlString
        }) {
            return (group, index)
        }
        for group in item.episodeGroups {
            if let index = group.episodes.firstIndex(where: {
                $0.title == episode.title
            }) {
                return (group, index)
            }
        }
        return nil
    }

    /// 助手「上一集」：同线路往前一集。
    private func playPrevious() {
        guard let (group, index) = currentPosition, index > 0
        else { return }
        episode = group.episodes[index - 1]
    }

    /// 下一集（同线路）：给播放页片尾预热用。
    private var nextEpisode: Episode? {
        guard let (group, index) = currentPosition,
              index + 1 < group.episodes.count else { return nil }
        return group.episodes[index + 1]
    }

    /// Auto-play the next episode in the same source group.
    private func playNext() {
        guard let next = nextEpisode else { return }
        episode = next
    }

}


/// tvOS has neither Slider nor Stepper: − / + buttons the remote
/// can focus, used for glass intensity and skip intro/outro.
struct TVStepper: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        HStack(spacing: 24) {
            Button {
                value = max(range.lowerBound, value - step)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.title2)
            }
            .buttonStyle(.droplet)
            .disabled(value <= range.lowerBound)
            ProgressView(value: value - range.lowerBound,
                         total: range.upperBound - range.lowerBound)
                .tint(Theme.amber)
            Button {
                value = min(range.upperBound, value + step)
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.title2)
            }
            .buttonStyle(.droplet)
            .disabled(value >= range.upperBound)
        }
        .foregroundStyle(Theme.amber)
    }
}

/// The living Muse: looping avatar video (the character itself moves,
/// like in the chat interface), muted and cropped to a circle.
struct AvatarVideoView: View {
    /// When set ("avatar" idle / "avatar-playing" / "avatar-working"),
    /// stay in this mood instead of rotating (companion mode linkage).
    var fixedMood: String? = nil
    @ObservedObject private var presence = MusePresence.shared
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
        .onChange(of: presence.mood) { _, _ in
            // 底栏的 Muse 与助手页/陪看是同一个他：思考、陪看
            // 紧张时，底栏形象跟着变；没事时自由轮换。
            if fixedMood == nil { playMood() }
        }
        .task {
            // Switch mood every ~20 seconds, like the chat avatar.
            while !Task.isCancelled && fixedMood == nil {
                try? await Task.sleep(for: .seconds(20))
                guard presence.moodOverride == nil else { continue }
                moodIndex = (moodIndex + 1) % moods.count
                playMood()
            }
        }
        .onDisappear { player?.pause() }
    }

    private func playMood() {
        let resource = fixedMood
            ?? presence.moodOverride?.rawValue
            ?? moods[moodIndex]
        guard let url = Bundle.main.url(forResource: resource,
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
        VStack(spacing: 1) {
            Image(systemName: tab.icon)
                .font(.system(size: 18, weight: .semibold))
                .frame(height: 21)
            Text(tab.title)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(selected && !focused ? .black
                         : focused ? Theme.amber
                         : Color.primary.opacity(0.92))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .background {
            if focused {
                Capsule()
                    .fill(Theme.amber.opacity(0.30))
                    .overlay(Capsule().strokeBorder(
                        Theme.amber, lineWidth: 1.6))
                    .padding(.horizontal, 4)
            } else if selected {
                Capsule()
                    .fill(Theme.amberGradient)
                    .shadow(color: Theme.amber.opacity(0.45),
                            radius: 8, y: 3)
                    .padding(.horizontal, 4)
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
        // 与其他图标单层对齐（真机反馈上下两层错位）：头像
        // 缩到与图标同高一排，不再向上突出。
        VStack(spacing: 1) {
            ZStack {
                Circle()
                    .strokeBorder(
                        AngularGradient(
                            colors: [Theme.amber, .clear, Theme.amberDeep,
                                     .clear, Theme.amber],
                            center: .center),
                        lineWidth: focused ? 3 : 2)
                    .frame(width: 25, height: 25)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                AvatarVideoView()
                    .frame(width: 21, height: 21)
                    .clipShape(Circle())
                    .shadow(color: Theme.amber.opacity(0.65),
                            radius: breathe ? 8 : 4)
            }
            .frame(height: 21)
            Text("助手")
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(focused || selected
                                 ? Theme.amber : Color.primary.opacity(0.92))
        }
        .padding(.vertical, 4)
        #if os(tvOS)
        .scaleEffect(focused ? 1.16 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.8),
                   value: focused)
        #endif
    }
}
