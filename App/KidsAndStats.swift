import CryptoKit
import Foundation
import SwiftUI

// MARK: - 儿童模式 / 家长锁
//
// 真生效的锁：开启后（且本次打开 App 还没输对 PIN 时）
// - 底部栏隐藏点播源 / 直播搜索等入口（见 MuseApp 的 tab 过滤）；
// - 设置页整页被 PIN 挡住，源管理、删除订阅都在里面；
// - 本地文件不许删除（LocalMedia.swift 检查 isLocked）。
// PIN 只存 SHA-256 哈希，不存明文。忘了 PIN 只能删 App 重装，
// 设置时已在文案里提醒。

@MainActor
final class ParentalLock: ObservableObject {
    static let shared = ParentalLock()

    @Published var kidsMode: Bool {
        didSet { UserDefaults.standard.set(kidsMode, forKey: "kidsMode") }
    }
    /// 本次运行是否已输对 PIN（不持久化，冷启动重新上锁）。
    @Published var sessionUnlocked = false

    private init() {
        kidsMode = UserDefaults.standard.bool(forKey: "kidsMode")
    }

    var isLocked: Bool { kidsMode && !sessionUnlocked }
    var hasPIN: Bool {
        !(UserDefaults.standard.string(forKey: "kidsPinHash") ?? "").isEmpty
    }

    nonisolated static func hash(pin: String) -> String {
        let digest = SHA256.hash(data: Data("muse-one-pin:\(pin)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func setPIN(_ pin: String) {
        UserDefaults.standard.set(Self.hash(pin: pin), forKey: "kidsPinHash")
    }

    @discardableResult
    func unlock(pin: String) -> Bool {
        guard hasPIN,
              Self.hash(pin: pin)
                == UserDefaults.standard.string(forKey: "kidsPinHash")
        else { return false }
        sessionUnlocked = true
        return true
    }

    /// 退出儿童模式（需先解锁）。
    func turnOff() {
        kidsMode = false
        sessionUnlocked = false
        UserDefaults.standard.removeObject(forKey: "kidsPinHash")
    }
}

/// 4 位数字 PIN 输入（设置 / 解锁共用）。
struct PINEntryView: View {
    let title: String
    let subtitle: String
    let onSubmit: (String) -> Bool
    @State private var pin = ""
    @State private var wrong = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield")
                .font(.largeTitle).foregroundStyle(Theme.amber)
            Text(title).font(.title3.bold())
            Text(subtitle)
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 14) {
                ForEach(0..<4, id: \.self) { index in
                    Circle()
                        .fill(index < pin.count ? Theme.amber
                                                : Color.secondary.opacity(0.3))
                        .frame(width: 16, height: 16)
                }
            }
            if wrong {
                Text("PIN 不对，再试一次。")
                    .font(.footnote).foregroundStyle(.red)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(72)), count: 3),
                      spacing: 14) {
                ForEach(["1", "2", "3", "4", "5", "6", "7", "8", "9",
                         "", "0", "⌫"], id: \.self) { key in
                    if key.isEmpty {
                        Color.clear.frame(width: 72, height: 56)
                    } else {
                        Button {
                            tap(key)
                        } label: {
                            Text(key)
                                .font(.title2.weight(.semibold))
                                .frame(width: 72, height: 56)
                        }
                        .buttonStyle(.droplet)
                        .glassCard(cornerRadius: 16)
                    }
                }
            }
        }
        .padding(24)
    }

    private func tap(_ key: String) {
        wrong = false
        if key == "⌫" {
            if !pin.isEmpty { pin.removeLast() }
            return
        }
        guard pin.count < 4 else { return }
        pin += key
        if pin.count == 4 {
            let entered = pin
            pin = ""
            if !onSubmit(entered) {
                wrong = true
            }
        }
    }
}

struct KidsModeView: View {
    @ObservedObject private var lock = ParentalLock.shared
    @State private var settingPIN = false
    @State private var firstPIN: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("开启后：底部栏隐藏点播源、搜索、直播、网盘、媒体库入口；设置页需要 PIN 才能进；本地文件不能删除。孩子只能看收藏、本地文件和继续观看。")
                    .font(.subheadline).foregroundStyle(.secondary)
                if !lock.kidsMode {
                    Button {
                        settingPIN = true
                        firstPIN = nil
                    } label: {
                        Label("设置 PIN 并开启儿童模式", systemImage: "lock.fill")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    .buttonStyle(.droplet)
                    .glassCard()
                    Text("请记住 PIN：忘了只能删除 App 重装，收藏和历史也会一起没。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if lock.isLocked {
                    PINEntryView(title: "儿童模式已开启",
                                 subtitle: "输入 PIN 解锁本次使用") { pin in
                        lock.unlock(pin: pin)
                    }
                } else {
                    Label("儿童模式已开启（本次已解锁，重启 App 会重新上锁）",
                          systemImage: "checkmark.shield")
                        .foregroundStyle(Theme.amber)
                    Button(role: .destructive) {
                        lock.turnOff()
                    } label: {
                        Label("关闭儿童模式", systemImage: "lock.open")
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    .buttonStyle(.droplet)
                    .glassCard()
                }
            }
            .padding()
        }
        .cinemaBackground()
        .navigationTitle("儿童模式 / 家长锁")
        .sheet(isPresented: $settingPIN) {
            PINEntryView(
                title: firstPIN == nil ? "设置 4 位 PIN" : "再输一次确认",
                subtitle: "家长解锁和关闭儿童模式时要用"
            ) { pin in
                if let firstPIN {
                    guard firstPIN == pin else { return false }
                    lock.setPIN(pin)
                    lock.kidsMode = true
                    lock.sessionUnlocked = true
                    settingPIN = false
                    return true
                }
                firstPIN = pin
                return true
            }
            .cinemaBackground()
        }
    }
}

// MARK: - 更多功能入口（设置页挂这里）

struct MoreFeaturesView: View {
    var body: some View {
        List {
            row("媒体库（Emby / Jellyfin / Plex）", icon: "server.rack") {
                MediaServersView()
            }
            row("本地文件", icon: "folder") { LocalFilesView() }
            row("儿童模式 / 家长锁", icon: "lock.shield") { KidsModeView() }
        }
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .cinemaBackground()
        .navigationTitle("更多功能")
    }

    private func row<Destination: View>(
        _ title: String, icon: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination) {
            Label(title, systemImage: icon)
        }
        .listRowBackground(Color.clear)
    }
}
