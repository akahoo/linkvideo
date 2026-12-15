import SwiftUI
import Photos
import UniformTypeIdentifiers

struct RecentRow: View {
    let entries: [RecentSaves.Entry]
    let selected: [String]?
    var tap: ((RecentSaves.Entry) -> Void)? = nil

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
            ForEach(entries) { entry in
                let number = selected?.firstIndex(of: entry.id).map { $0 + 1 }
                let tile =
                    RoundedRectangle(cornerRadius: 10).fill(.tint.opacity(0.1)).aspectRatio(5.0 / 6.0, contentMode: .fit)
                        .overlay {
                            if let data = entry.cover, let image = UIImage(data: data) {
                                Image(uiImage: image).resizable().scaledToFill()
                            } else {
                                Image(systemName: entry.video ? "film" : "photo").foregroundStyle(.secondary)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(alignment: .bottomTrailing) {
                            if entry.keys.count > 1 || entry.live || entry.video || entry.assetID == nil {
                                Text(badge(entry)).font(.caption2.bold()).monospacedDigit()
                                    .foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 3)
                                    .background(.black.opacity(0.68), in: Capsule()).padding(5)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if selected != nil && entry.assetID != nil {
                                ZStack {
                                    Circle().fill(number == nil ? AnyShapeStyle(Color.black.opacity(0.28)) : AnyShapeStyle(.tint))
                                    Circle().strokeBorder(.white, lineWidth: 1.6)
                                    if let number { Text(String(number)).font(.caption.bold()).foregroundStyle(.white) }
                                }.frame(width: 26, height: 26).padding(6)
                            }
                        }
                        .overlay { if number != nil { RoundedRectangle(cornerRadius: 10).strokeBorder(.tint, lineWidth: 3) } }
                        .contentShape(Rectangle())
                if let tap {
                    Button { tap(entry) } label: { tile }
                        .buttonStyle(.plain)
                        .disabled(selected != nil && entry.assetID == nil)
                        .accessibilityHint(selected == nil ? "进入分享并选中这个作品" : "切换选择")
                        .accessibilityLabel("\(badge(entry))，\(entry.date.formatted())")
                        .accessibilityValue(number.map { "已选，第 \($0) 项" } ?? "")
                } else {
                    tile.accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(badge(entry))，\(entry.date.formatted())")
                }
            }
        }
    }

    private func badge(_ item: RecentSaves.Entry) -> String {
        if item.keys.count > 1 { return "\(item.keys.count) 项" }
        if item.assetID == nil { return item.workID == nil ? "旧版封面" : "仅预览" }
        if item.live { return "实况" }
        if let seconds = item.duration { return String(format: "▶ %d:%02d", seconds / 60, seconds % 60) }
        return item.video ? "视频" : "图片"
    }
}

struct RecentSharing: View {
    let entries: [RecentSaves.Entry]
    @Environment(\.dismiss) private var dismiss
    @State private var selected: [String]
    @State private var batch: OriginalBatch?
    @State private var chooseFileMode = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var continuation: ShareContinuation?
    @State private var promptNext: Int?
    @State private var fileIndex: Int?
    @State private var showShareOptions = false
    @State private var notice: String?
    @State private var activeFolder: URL?
    @State private var progress: String?
    @State private var failure: String?
    @State private var task: Task<Void, Never>?

    private let focusIndex: Int?

    init(session: RecentSaves.SharingSession) {
        entries = session.entries
        focusIndex = session.focusIndex
        _selected = State(initialValue: session.selection)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        if entries.contains(where: { $0.assetID == nil }) {
                            Text("旧版封面和仅预览项目没有相册标识，请到“照片”中选择原件分享。")
                                .font(.footnote).foregroundStyle(.secondary).padding(.bottom, 8)
                        }
                        ForEach(Array(stride(from: 0, to: entries.count, by: 3)), id: \.self) { offset in
                            RecentRow(entries: Array(entries.dropFirst(offset).prefix(3)), selected: selected) { item in
                                if let index = selected.firstIndex(of: item.id) { selected.remove(at: index) }
                                else { selected.append(item.id) }
                            }.id(offset)
                        }
                    }.padding(.horizontal, 8)
                }.disabled(task != nil)
                .onAppear {
                    if let focusIndex, focusIndex >= 3 {
                        reader.scrollTo(focusIndex - focusIndex % 3, anchor: .top)
                    }
                }
            }
            .navigationTitle(selected.isEmpty ? "分享" : "已选 \(selected.count) 项")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { task?.cancel(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("清空选择") { selected.removeAll() }.disabled(selected.isEmpty || task != nil)
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    if let progress {
                        HStack { ProgressView(); Text(progress); Spacer(); Button("停止") { task?.cancel() } }
                    } else if let index = fileIndex, selected.indices.contains(index) {
                        Text(notice ?? "原文件逐个分享 · 第 \(index + 1) / \(selected.count) 项")
                            .font(.footnote).foregroundStyle(.secondary)
                        HStack {
                            Button("结束") { endSequence() }
                            Spacer()
                            Button("重试本项") { prepare(.singleFile, index: index) }
                            if index + 1 < selected.count {
                                Button("分享下一项") { prepare(.singleFile, index: index + 1) }
                                    .buttonStyle(.borderedProminent)
                            }
                        }
                    } else {
                        Text(notice ?? "按勾选顺序分享，实况仅发送静态图。")
                            .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        Button { showShareOptions = true } label: {
                            Text("分享").font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(.borderedProminent).disabled(selected.isEmpty)
                        .confirmationDialog("", isPresented: $showShareOptions, titleVisibility: .hidden) {
                            Button("分享原文件") {
                                if selected.count > 1 { chooseFileMode = true }
                                else { prepare(.files) }
                            }
                            Button("分享到微信") { prepare(.media) }
                            Button("取消", role: .cancel) {}
                        }
                        .alert("分享原文件", isPresented: $chooseFileMode) {
                            Button("逐个分享（微信兼容）") { prepare(.singleFile) }
                            Button("一次分享全部") { prepare(.files) }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("部分应用一次只接收一个文件。逐个分享可按顺序确认每一项。")
                        }
                    }
                }.padding().background(.regularMaterial)
            }
            .alert("无法分享原件", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("好", role: .cancel) {}
                Button("打开设置") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
            } message: { Text(failure ?? "") }
            .alert("继续分享下一项？", isPresented: Binding(
                get: { promptNext != nil }, set: { if !$0 { promptNext = nil } }
            ), presenting: promptNext) { next in
                Button("分享下一项") { prepare(.singleFile, index: next) }
                Button("稍后", role: .cancel) {}
            } message: { next in
                Text("下一项是第 \(next + 1) 项，共 \(selected.count) 项。还剩 \(selected.count - next) 项。")
            }
            .onChange(of: selected) { _ in endSequence() }
            .onChange(of: scenePhase) { _ in offerNext() }
            .sheet(item: $batch, onDismiss: {
                if let activeFolder { ShareStorage.retire(activeFolder) }
                activeFolder = nil
                continuation?.sheetClosed()
                offerNext()
            }) { files in
                OriginalActivity(batch: files) { completed, error in
                    guard continuation?.id == files.id else { return }
                    continuation?.finish(completed: completed, failed: error != nil, index: fileIndex, count: selected.count)
                    if let error { notice = "分享未完成：" + error.localizedDescription }
                    batch = nil
                    offerNext()
                }
            }
        }.onDisappear { task?.cancel() }
    }

    private func offerNext() {
        if let next = continuation?.takeNext(active: scenePhase == .active) {
            promptNext = next
        }
    }

    private func endSequence() {
        continuation = nil
        promptNext = nil
        fileIndex = nil
        notice = nil
    }

    private enum Route { case files, media, singleFile }

    private func prepare(_ route: Route, index: Int = 0) {
        guard task == nil, !selected.isEmpty else { return }
        guard let ids = ShareSelection.assetIDs(selected, in: entries) else {
            failure = "部分项目已变化或缺少原件，请重新选择。"; return
        }
        guard ids.indices.contains(index) else { return }
        let items = route == .singleFile ? [ids[index]] : ids
        continuation = nil
        progress = "准备原件…"
        notice = nil
        task = Task { @MainActor in
            defer { progress = nil; task = nil }
            do {
                let files = try await OriginalBatch.export(items, media: route == .media, offset: index) {
                    progress = "正在读取 \($0 + index) / \(ids.count)"
                }
                if route == .singleFile && ids.count > 1 { fileIndex = index }
                continuation = ShareContinuation(id: files.id)
                activeFolder = files.id
                batch = files
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

enum ShareStorage {
    static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("DouCunShareOriginals", isDirectory: true) }
    // The receiving extension can still be reading after the share sheet closes.
    static func retire(_ folder: URL) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 600) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    static func cleanAfterRelaunch() {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders {
            if let date = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date.timeIntervalSinceNow < -600 { try? manager.removeItem(at: folder) }
            else { retire(folder) }
        }
    }
}

private struct OriginalBatch: Identifiable {
    let id: URL
    struct File {
        let url: URL
        let type: String
        let isImage: Bool
    }
    let files: [File]
    let media: Bool

    @MainActor static func assets(_ ids: [String]) async throws -> [PHAsset] {
        let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard access == .authorized || access == .limited else {
            throw MediaOperationError(message: "请允许 DouCun 读取要分享的照片或视频。仅添加权限仍可正常保存。")
        }
        try Task.checkCancellation()
        let result = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var byID: [String: PHAsset] = [:]
        for i in 0..<result.count {
            let asset = result.object(at: i)
            byID[asset.localIdentifier] = asset
        }
        return try ids.enumerated().map { index, id in
            guard let asset = byID[id] else {
                throw MediaOperationError(message: "第 \(index + 1) 项不可用。请确认原件仍在相册且已授权读取，或取消选择此项。")
            }
            return asset
        }
    }

    @MainActor static func export(_ ids: [String], media: Bool, offset: Int, progress: (Int) -> Void) async throws -> OriginalBatch {
        let ordered = try await assets(ids)
        let root = ShareStorage.root
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var files: [File] = []
        do {
            for (index, asset) in ordered.enumerated() {
                try Task.checkCancellation()
                progress(index + 1)
                guard let resource = PHAssetResource.assetResources(for: asset).first(where: {
                          $0.type == (asset.mediaType == .video ? .video : .photo)
                      }) else {
                    throw MediaOperationError(message: "第 \(index + 1) 项不可用。请确认原件仍在相册且已授权读取，或取消选择此项。")
                }
                let suffix = UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension ?? "dat"
                let url = folder.appendingPathComponent(String(format: "DouCun-%03d", offset + index + 1)).appendingPathExtension(suffix)
                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = true
                try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
                try Task.checkCancellation()
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0 else { throw MediaOperationError(message: "原件读取失败，请重新选择。") }
                files.append(File(url: url, type: resource.uniformTypeIdentifier, isImage: asset.mediaType == .image))
            }
            return OriginalBatch(id: folder, files: files, media: media)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}

private struct OriginalActivity: UIViewControllerRepresentable {
    let batch: OriginalBatch

    let finished: (Bool, Error?) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller: UIActivityViewController
        if !batch.media {
            // Let UIKit vend a native file URL. Some extensions reject file-only custom providers.
            controller = UIActivityViewController(activityItems: batch.files.map(\.url), applicationActivities: nil)
        } else {
            let config = UIActivityItemsConfiguration(itemProviders: Self.providers(for: batch))
            controller = UIActivityViewController(activityItemsConfiguration: config)
        }
        controller.completionWithItemsHandler = { _, completed, _, error in
            DispatchQueue.main.async { finished(completed, error) }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private extension OriginalActivity {
    nonisolated static func providers(for batch: OriginalBatch) -> [NSItemProvider] {
        let providers = batch.files.map { file in
            let provider = NSItemProvider()
            provider.suggestedName = file.url.lastPathComponent
            if file.isImage {
                // Offer original image bytes, without decoding or re-encoding a batch of UIImages.
                provider.registerDataRepresentation(forTypeIdentifier: file.type, visibility: .all) { callback in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let result = Result { try Data(contentsOf: file.url, options: .mappedIfSafe) }
                        DispatchQueue.main.async {
                            switch result {
                            case .success(let data): callback(data, nil)
                            case .failure(let error): callback(nil, error)
                            }
                        }
                    }
                    return nil
                }
            } else {
                provider.registerFileRepresentation(forTypeIdentifier: file.type, fileOptions: [], visibility: .all) { callback in
                    callback(file.url, false, nil)
                    return nil
                }
            }
            return provider
        }
        return providers
    }
}
