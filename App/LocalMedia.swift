import Foundation
import SwiftUI
#if !os(tvOS)
import UniformTypeIdentifiers
#endif

// MARK: - Local files
//
// Import video files from Files / Finder into the app's Documents
// (LocalMedia folder) and play them with the normal player, so MKV
// etc. still route to VLC on iPhone/Apple TV. tvOS has no file picker,
// so there it just lists whatever is already in Documents (usually
// nothing — use the media library / drives on TV instead).

struct LocalFile: Identifiable, Hashable {
    var url: URL
    var size: Int64
    var modified: Date?
    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

enum LocalMediaStore {
    static var folder: URL {
        let docs = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("LocalMedia", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "avi", "ts", "m2ts", "flv", "wmv",
        "webm", "mpg", "mpeg", "3gp", "rmvb", "vob", "f4v"
    ]

    static func list() -> [LocalFile] {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(
            at: folder, includingPropertiesForKeys:
                [.fileSizeKey, .contentModificationDateKey])) ?? []
        return urls
            .filter { videoExtensions.contains($0.pathExtension.lowercased()) }
            .map { url in
                let values = try? url.resourceValues(
                    forKeys: [.fileSizeKey, .contentModificationDateKey])
                return LocalFile(
                    url: url,
                    size: Int64(values?.fileSize ?? 0),
                    modified: values?.contentModificationDate)
            }
            .sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
    }

    /// Copy a picked file into LocalMedia, de-duplicating the name.
    @discardableResult
    static func importFile(from source: URL) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var destination = folder.appendingPathComponent(source.lastPathComponent)
        if FileManager.default.fileExists(atPath: destination.path) {
            let stem = source.deletingPathExtension().lastPathComponent
            let ext = source.pathExtension
            var counter = 2
            repeat {
                destination = folder.appendingPathComponent(
                    ext.isEmpty ? "\(stem) \(counter)"
                                : "\(stem) \(counter).\(ext)")
                counter += 1
            } while FileManager.default.fileExists(atPath: destination.path)
        }
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    static func remove(_ file: LocalFile) {
        try? FileManager.default.removeItem(at: file.url)
    }
}

struct LocalFilesView: View {
    @State private var files: [LocalFile] = []
    @State private var showingImporter = false
    @State private var message: String?
    @ObservedObject private var lock = ParentalLock.shared

    var body: some View {
        Group {
            if files.isEmpty {
                EmptyHint(
                    title: "还没有本地文件",
                    message: emptyMessage)
            } else {
                List {
                    ForEach(files) { file in
                        NavigationLink {
                            PlayerView(title: file.name,
                                       urlString: file.url.absoluteString)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "film")
                                    .foregroundStyle(Theme.amber)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.name).lineLimit(2)
                                    Text(file.sizeText)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .listRowBackground(Color.clear)
                    }
                    .onDelete { offsets in
                        // 家长锁开启时不许删（见 KidsAndStats.swift）。
                        guard !lock.isLocked else {
                            message = "儿童模式已开启，删除文件需要先在设置里输入 PIN 解锁。"
                            return
                        }
                        for index in offsets {
                            LocalMediaStore.remove(files[index])
                        }
                        reload()
                    }
                }
                #if !os(tvOS)
                .scrollContentBackground(.hidden)
                #endif
            }
        }
        .cinemaBackground()
        .navigationTitle("本地文件")
        .toolbar {
            #if !os(tvOS)
            ToolbarItem(placement: .primaryAction) {
                Button { showingImporter = true } label: {
                    Label("导入", systemImage: "square.and.arrow.down")
                }
            }
            #endif
        }
        #if !os(tvOS)
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: Self.importTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                var imported = 0
                for url in urls {
                    if (try? LocalMediaStore.importFile(from: url)) != nil {
                        imported += 1
                    }
                }
                reload()
                message = imported > 0
                    ? "已导入 \(imported) 个文件，点开就能播放。"
                    : "导入失败，这个文件可能读不了，换一个试试。"
            case .failure(let error):
                message = "导入失败：\(error.localizedDescription)"
            }
        }
        #endif
        .alert("提示", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("好") { message = nil }
        } message: {
            Text(message ?? "")
        }
        .onAppear(perform: reload)
    }

    private var emptyMessage: String {
        #if os(tvOS)
        return "Apple TV 没有文件选择器，没法直接导入。请在 iPhone 上导入，或用媒体库（Emby/Jellyfin/Plex）和网盘在电视上看。"
        #else
        return "点右上角「导入」，从文件 App 里选视频（MP4、MKV、MOV 等），会复制进 Muse One，没网也能看。"
        #endif
    }

    #if !os(tvOS)
    private static var importTypes: [UTType] {
        var types: [UTType] = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        for ext in ["mkv", "avi", "ts", "flv", "wmv", "webm", "rmvb"] {
            if let type = UTType(filenameExtension: ext) {
                types.append(type)
            }
        }
        return types
    }
    #endif

    private func reload() {
        files = LocalMediaStore.list()
    }
}
