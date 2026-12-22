import SwiftUI

// MARK: - 直播数字换台 + 自动换源
//
// 频道编号：同组同名的多条线路（M3U 里重复条目 / TXT 里 # 分隔的
// 多个地址）合并成一个频道、编号只占一个，线路按出现顺序排好。
// 编号顺序与直播列表一致：先按分组名排序，组内按导入顺序，1 起。
//
// 自动换源：当前线路播放失败立刻切下一条没试过的线路；
// 60 秒内卡顿 3 次也自动切。所有线路都试过就停在原地，
// 交回播放器原有的重连/换核逻辑，不无限循环换线。
// 手动换线随时可用，手动选的线路重新计入自动换源的轮换。

/// 合并后的一个频道：一个编号、多条线路。
struct LiveChannelEntry: Identifiable, Hashable {
    var number: Int
    var name: String
    var group: String
    var lines: [String]
    var logo: String?
    var tvgId: String?

    var id: String { group + "|" + name }
    var lineCount: Int { lines.count }

    /// 收藏等旧接口仍用单条 LiveChannel（取第一条线路）。
    var asChannel: LiveChannel {
        LiveChannel(name: name, group: group,
                    urlString: lines.first ?? "",
                    logo: logo, tvgId: tvgId)
    }
}

enum LiveLineup {
    /// 把原始频道条目合并成带编号的频道表。
    static func entries(from channels: [LiveChannel]) -> [LiveChannelEntry] {
        var order: [String] = []
        var merged: [String: LiveChannelEntry] = [:]
        for channel in channels {
            let name = channel.name.trimmingCharacters(in: .whitespaces)
            let group = channel.group.trimmingCharacters(in: .whitespaces)
            let url = channel.urlString.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !url.isEmpty else { continue }
            let key = group + "|" + name
            if var entry = merged[key] {
                if !entry.lines.contains(url) { entry.lines.append(url) }
                if entry.logo == nil { entry.logo = channel.logo }
                if entry.tvgId == nil { entry.tvgId = channel.tvgId }
                merged[key] = entry
            } else {
                order.append(key)
                merged[key] = LiveChannelEntry(
                    number: 0, name: name, group: group,
                    lines: [url], logo: channel.logo, tvgId: channel.tvgId)
            }
        }
        // 与直播列表同样的顺序：分组名排序，组内保持导入顺序。
        let firstSeen = Dictionary(
            uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let sortedKeys = order.sorted { a, b in
            let ga = merged[a]?.group ?? ""
            let gb = merged[b]?.group ?? ""
            if ga != gb { return ga < gb }
            return (firstSeen[a] ?? 0) < (firstSeen[b] ?? 0)
        }
        return sortedKeys.enumerated().compactMap { index, key in
            guard var entry = merged[key] else { return nil }
            entry.number = index + 1
            return entry
        }
    }

    static func entry(number: Int,
                      in entries: [LiveChannelEntry]) -> LiveChannelEntry? {
        guard number >= 1, number <= entries.count else { return nil }
        return entries[number - 1]
    }

    /// 收藏的单条频道在频道表里的位置（按组+名，或任一线路命中）。
    static func index(of channel: LiveChannel,
                      in entries: [LiveChannelEntry]) -> Int? {
        entries.firstIndex {
            ($0.group == channel.group && $0.name == channel.name)
                || $0.lines.contains(channel.urlString)
        }
    }
}

/// 数字输入缓冲：像电视一样，输满位数（或再输一位必然超范围）
/// 就自动跳台，不用按确定。
struct DigitTuningBuffer: Equatable {
    private(set) var digits = ""

    var value: Int? { digits.isEmpty ? nil : Int(digits) }

    static func maxDigits(channelCount: Int) -> Int {
        String(max(channelCount, 1)).count
    }

    /// 输入一位数字；超范围/前导零会被拒绝（返回 false）。
    @discardableResult
    mutating func append(_ digit: Int, channelCount: Int) -> Bool {
        guard (0...9).contains(digit), channelCount > 0 else { return false }
        if digits.isEmpty, digit == 0 { return false }
        let candidate = digits + String(digit)
        guard candidate.count <= Self.maxDigits(channelCount: channelCount),
              let value = Int(candidate), value <= channelCount
        else { return false }
        digits = candidate
        return true
    }

    mutating func deleteLast() {
        if !digits.isEmpty { digits.removeLast() }
    }

    mutating func clear() { digits = "" }

    /// 是否已经能确定频道：位数输满，或再加一位必然超过频道总数。
    func isReadyToTune(channelCount: Int) -> Bool {
        guard let value, value >= 1, value <= channelCount else {
            return false
        }
        return digits.count >= Self.maxDigits(channelCount: channelCount)
            || value * 10 > channelCount
    }
}

enum LiveFailoverEvent {
    case stall
    case failure
}

enum LiveFailoverDecision: Equatable {
    case stay
    case switchTo(Int)
    case exhausted
}

enum LiveFailoverPlanner {
    /// 卡顿窗口与触发次数：60 秒内卡 3 次就换线。
    static let stallWindowSeconds: TimeInterval = 60
    static let stallThreshold = 3

    /// 下一条没试过的线路（从当前线路往后轮换）；没有则 nil。
    static func nextLine(current: Int, lineCount: Int,
                         triedLines: Set<Int>) -> Int? {
        guard lineCount > 1 else { return nil }
        for offset in 1..<lineCount {
            let candidate = (current + offset) % lineCount
            if !triedLines.contains(candidate) { return candidate }
        }
        return nil
    }

    /// 决定要不要自动换线，并返回更新后的卡顿时间表。
    /// - 失败：立刻换（没得换就 exhausted，交回原有重连逻辑）
    /// - 卡顿：窗口内达到阈值才换；只有一条线路时 stay，
    ///   继续走播放器原有的降码率/换核自救。
    static func decide(event: LiveFailoverEvent,
                       currentLine: Int, lineCount: Int,
                       triedLines: Set<Int>,
                       stallTimes: [Date], now: Date)
        -> (decision: LiveFailoverDecision, stallTimes: [Date]) {
        switch event {
        case .failure:
            if let next = nextLine(current: currentLine,
                                   lineCount: lineCount,
                                   triedLines: triedLines) {
                return (.switchTo(next), [])
            }
            return (.exhausted, stallTimes)
        case .stall:
            let recent = stallTimes.filter {
                now.timeIntervalSince($0) <= stallWindowSeconds
            } + [now]
            guard recent.count >= stallThreshold else {
                return (.stay, recent)
            }
            if let next = nextLine(current: currentLine,
                                   lineCount: lineCount,
                                   triedLines: triedLines) {
                return (.switchTo(next), [])
            }
            return (lineCount > 1 ? .exhausted : .stay, [])
        }
    }
}

// MARK: - 直播播放控制（换台 / 换线状态）

@MainActor
final class LivePlaybackController: ObservableObject {
    let entries: [LiveChannelEntry]
    @Published private(set) var channelIndex: Int
    @Published private(set) var lineIndex = 0
    @Published var banner = ""

    private var triedLines: Set<Int> = [0]
    private var stallTimes: [Date] = []
    // 起播也算一次切换：首屏缓冲不误判卡顿自动换线。
    private var lastSwitchAt = Date()
    private var exhaustedBannerShown = false

    init(entries: [LiveChannelEntry], startIndex: Int) {
        self.entries = entries
        self.channelIndex = entries.isEmpty
            ? 0 : min(max(startIndex, 0), entries.count - 1)
    }

    var current: LiveChannelEntry? {
        entries.indices.contains(channelIndex)
            ? entries[channelIndex] : nil
    }

    var currentURLString: String {
        guard let current, current.lines.indices.contains(lineIndex)
        else { return current?.lines.first ?? "" }
        return current.lines[lineIndex]
    }

    /// 换台/换线后播放器重建的标识；旧播放器的迟到回调靠它过滤。
    var generation: String { "\(channelIndex)-\(lineIndex)" }

    @discardableResult
    func tune(number: Int) -> Bool {
        guard let entry = LiveLineup.entry(number: number, in: entries)
        else { return false }
        channelIndex = entry.number - 1
        lineIndex = 0
        resetLineState()
        banner = "\(entry.number) · \(entry.name)"
        return true
    }

    func stepChannel(_ delta: Int) {
        guard !entries.isEmpty else { return }
        let next = (channelIndex + delta + entries.count) % entries.count
        tune(number: entries[next].number)
    }

    /// 手动换线：永远可用；换过去后自动换源从这条线重新轮换。
    func switchLineManually(_ index: Int) {
        guard let current, current.lines.indices.contains(index),
              index != lineIndex else { return }
        lineIndex = index
        resetLineState()
        banner = "已切到线路 \(index + 1)"
    }

    /// 卡顿回调。返回 true 表示已处理（自动换线或换线冷却中），
    /// 播放器不用再走降码率自救；单线路返回 false 走原有逻辑。
    func handleStall(generation: String) -> Bool {
        guard generation == self.generation,
              let current, current.lineCount > 1 else { return false }
        // 刚换线/换台的起播缓冲不算卡顿，给新线路 8 秒站稳。
        guard Date().timeIntervalSince(lastSwitchAt) > 8 else {
            return true
        }
        let result = LiveFailoverPlanner.decide(
            event: .stall, currentLine: lineIndex,
            lineCount: current.lineCount, triedLines: triedLines,
            stallTimes: stallTimes, now: Date())
        stallTimes = result.stallTimes
        switch result.decision {
        case .stay:
            return false
        case .switchTo(let next):
            let from = lineIndex
            applyAutoSwitch(to: next)
            banner = "线路 \(from + 1) 有点卡，已自动切到线路 \(next + 1)"
            return true
        case .exhausted:
            if !exhaustedBannerShown {
                exhaustedBannerShown = true
                banner = "所有线路都试过了，先在这条线上继续"
            }
            return false
        }
    }

    /// 播放失败回调。返回 true 表示已自动换线，
    /// 播放器不用再走重连/换核；无线路可换时返回 false 交回原逻辑。
    func handleFailure(generation: String) -> Bool {
        guard generation == self.generation,
              let current, current.lineCount > 1 else { return false }
        let result = LiveFailoverPlanner.decide(
            event: .failure, currentLine: lineIndex,
            lineCount: current.lineCount, triedLines: triedLines,
            stallTimes: stallTimes, now: Date())
        stallTimes = result.stallTimes
        switch result.decision {
        case .switchTo(let next):
            let from = lineIndex
            applyAutoSwitch(to: next)
            banner = "线路 \(from + 1) 连不上，已自动切到线路 \(next + 1)"
            return true
        case .exhausted:
            if !exhaustedBannerShown {
                exhaustedBannerShown = true
                banner = "所有线路都试过了，正在按原线路重试"
            }
            return false
        case .stay:
            return false
        }
    }

    private func applyAutoSwitch(to next: Int) {
        triedLines.insert(lineIndex)
        lineIndex = next
        triedLines.insert(next)
        stallTimes = []
        lastSwitchAt = Date()
    }

    private func resetLineState() {
        triedLines = [lineIndex]
        stallTimes = []
        exhaustedBannerShown = false
        lastSwitchAt = Date()
    }
}

// MARK: - 直播播放页（数字换台 + 手动/自动换线）

struct LivePlayerView: View {
    @StateObject private var controller: LivePlaybackController
    @State private var showPad = false
    @State private var padInitialDigits = ""

    init(entries: [LiveChannelEntry], startIndex: Int) {
        _controller = StateObject(wrappedValue: LivePlaybackController(
            entries: entries, startIndex: startIndex))
    }

    var body: some View {
        Group {
            if let entry = controller.current {
                player(entry)
            } else {
                EmptyHint(title: "还没有直播频道",
                          message: "在「设置」导入 M3U / TXT 直播列表。")
            }
        }
        .sheet(isPresented: $showPad) {
            LiveNumberPadView(
                entries: controller.entries,
                initialDigits: padInitialDigits
            ) { number in
                controller.tune(number: number)
            }
        }
        .task(id: controller.banner) {
            guard !controller.banner.isEmpty else { return }
            let shown = controller.banner
            try? await Task.sleep(for: .seconds(4))
            if controller.banner == shown { controller.banner = "" }
        }
        // tvOS 遥控/外接键盘直接按数字键开键盘并预填；
        // 手机上点「数字换台」按钮用屏幕数字键盘。
        .focusable()
        .onKeyPress(characters: .decimalDigits) { press in
            guard !showPad, let digit = Int(press.characters) else {
                return .ignored
            }
            padInitialDigits = String(digit)
            showPad = true
            return .handled
        }
    }

    private func player(_ entry: LiveChannelEntry) -> some View {
        let generation = controller.generation
        return PlayerView(
            title: "\(entry.number) · \(entry.name)",
            urlString: controller.currentURLString,
            isLive: true,
            onLiveStall: { controller.handleStall(generation: generation) },
            onLiveFailure: {
                controller.handleFailure(generation: generation)
            },
            onLiveChannelStep: { controller.stepChannel($0) }
        )
        .id(generation)
        .overlay(alignment: .topTrailing) { channelBadge(entry) }
        .overlay(alignment: .top) { bannerView }
        .overlay(alignment: .bottomLeading) { controls(entry) }
    }

    private func channelBadge(_ entry: LiveChannelEntry) -> some View {
        Text(entry.lineCount > 1
             ? "\(entry.number) 台 · 线路 \(controller.lineIndex + 1)/\(entry.lineCount)"
             : "\(entry.number) 台")
            .font(.caption.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.black.opacity(0.45), in: Capsule())
            .overlay(Capsule().strokeBorder(
                Theme.amber.opacity(0.7), lineWidth: 1.2))
            .padding(12)
    }

    @ViewBuilder
    private var bannerView: some View {
        if !controller.banner.isEmpty {
            Text(controller.banner)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Color.black.opacity(0.72),
                            in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Theme.amber.opacity(0.6)))
                .padding(.top, 108).padding(.horizontal)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func controls(_ entry: LiveChannelEntry) -> some View {
        HStack(spacing: 10) {
            controlButton("上一台", systemImage: "chevron.up") {
                controller.stepChannel(-1)
            }
            controlButton("下一台", systemImage: "chevron.down") {
                controller.stepChannel(1)
            }
            controlButton("数字换台", systemImage: "number.square") {
                padInitialDigits = ""
                showPad = true
            }
            if entry.lineCount > 1 {
                Menu {
                    ForEach(0..<entry.lineCount, id: \.self) { index in
                        Button {
                            controller.switchLineManually(index)
                        } label: {
                            if index == controller.lineIndex {
                                Label("线路 \(index + 1)",
                                      systemImage: "checkmark")
                            } else {
                                Text("线路 \(index + 1)")
                            }
                        }
                    }
                } label: {
                    Label("换线", systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Color.black.opacity(0.55), in: Capsule())
                        .overlay(Capsule().strokeBorder(
                            Theme.amber.opacity(0.7), lineWidth: 1.2))
                }
            }
        }
        .padding(14)
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private func controlButton(_ title: String, systemImage: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color.black.opacity(0.55), in: Capsule())
                .overlay(Capsule().strokeBorder(
                    Theme.amber.opacity(0.7), lineWidth: 1.2))
        }
        .buttonStyle(.droplet)
    }
}

// MARK: - 数字键盘（手机屏幕键盘 / tvOS 遥控点选都用它）

struct LiveNumberPadView: View {
    let entries: [LiveChannelEntry]
    var initialDigits = ""
    var onTune: (Int) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var buffer = DigitTuningBuffer()
    @State private var errorText = ""
    @State private var seeded = false

    private var preview: LiveChannelEntry? {
        guard let value = buffer.value else { return nil }
        return LiveLineup.entry(number: value, in: entries)
    }

    var body: some View {
        VStack(spacing: 18) {
            Text("数字换台")
                .font(.title3.bold())
            VStack(spacing: 4) {
                Text(buffer.digits.isEmpty ? "—" : buffer.digits)
                    .font(.system(size: 52, weight: .black,
                                  design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Theme.amber)
                Text(preview.map { "\($0.number) · \($0.name)" }
                     ?? "共 \(entries.count) 个频道，输入编号")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !errorText.isEmpty {
                    Text(errorText)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                }
            }
            .frame(minHeight: 104)

            VStack(spacing: 12) {
                ForEach([[1, 2, 3], [4, 5, 6], [7, 8, 9]], id: \.self) { row in
                    HStack(spacing: 12) {
                        ForEach(row, id: \.self) { digit in
                            padButton(String(digit)) { tap(digit) }
                        }
                    }
                }
                HStack(spacing: 12) {
                    padButton("删除", systemImage: "delete.left") {
                        buffer.deleteLast()
                        errorText = ""
                    }
                    padButton("0") { tap(0) }
                    padButton("确定", systemImage: "checkmark") { submit() }
                }
            }
            Button("取消") { dismiss() }
                .font(.body.weight(.semibold))
        }
        .padding(24)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
        .onAppear {
            guard !seeded else { return }
            seeded = true
            for character in initialDigits {
                if let digit = Int(String(character)) {
                    buffer.append(digit, channelCount: entries.count)
                }
            }
        }
        // 输满位数自动跳台（电视习惯），留 0.6 秒看清频道名。
        .task(id: buffer.digits) {
            guard buffer.isReadyToTune(channelCount: entries.count)
            else { return }
            try? await Task.sleep(for: .milliseconds(600))
            if buffer.isReadyToTune(channelCount: entries.count) {
                submit()
            }
        }
        .focusable()
        .onKeyPress(characters: .decimalDigits) { press in
            guard let digit = Int(press.characters) else { return .ignored }
            tap(digit)
            return .handled
        }
        .onKeyPress(.delete) {
            buffer.deleteLast()
            errorText = ""
            return .handled
        }
        .onKeyPress(.return) {
            submit()
            return .handled
        }
    }

    private func padButton(_ title: String, systemImage: String? = nil,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                        .font(.title3.bold())
                } else {
                    Text(title)
                        .font(.system(size: 30, weight: .bold,
                                      design: .rounded))
                        .monospacedDigit()
                }
            }
            .frame(width: 92, height: 62)
            .background(Color.black.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Theme.amber.opacity(0.45), lineWidth: 1.2))
        }
        .buttonStyle(.plain)
    }

    private func tap(_ digit: Int) {
        if buffer.append(digit, channelCount: entries.count) {
            errorText = ""
        } else if !buffer.digits.isEmpty {
            errorText = "没有这个频道，共 \(entries.count) 个"
        }
    }

    private func submit() {
        guard let value = buffer.value,
              LiveLineup.entry(number: value, in: entries) != nil,
              onTune(value) else {
            errorText = "没有这个频道，共 \(entries.count) 个"
            return
        }
        dismiss()
    }
}
