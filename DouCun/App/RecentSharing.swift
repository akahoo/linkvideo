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
                        .disabled(entry.assetID == nil)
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
    @State private var progress: String?
    @State private var failure: String?
    @State private var task: Task<Void, Never>?

    init(entries: [RecentSaves.Entry], initialID: String?) {
        self.entries = entries
        _selected = State(initialValue: initialID.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationStack {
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
                        }
                    }
                }.padding(.horizontal, 8)
            }.disabled(task != nil)
            .navigationTitle(selected.isEmpty ? "选择" : "已选 \(selected.count) 项")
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
                    } else {
                        Text("按勾选顺序分享相册原件，实况发送静态图。选微信后，如有「原图」请勾选。")
                            .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        Button(action: prepare) {
                            Label("分享原件", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity).padding(.vertical, 6)
                        }.buttonStyle(.borderedProminent).disabled(selected.isEmpty)
                    }
                }.padding().background(.regularMaterial)
            }
            .alert("无法分享原件", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("好", role: .cancel) {}
                Button("打开设置") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
            } message: { Text(failure ?? "") }
            .sheet(item: $batch) { files in
                OriginalActivity(batch: files).onDisappear { try? FileManager.default.removeItem(at: files.id) }
            }
        }.onDisappear { task?.cancel() }
    }

    private func prepare() {
        guard task == nil, !selected.isEmpty else { return }
        let ids = selected.compactMap { key in entries.first { $0.id == key }?.assetID }
        guard ids.count == selected.count else { failure = "所选项目已变化，请重新选择。"; return }
        progress = "准备原件…"
        task = Task { @MainActor in
            defer { progress = nil; task = nil }
            do {
                batch = try await OriginalBatch.export(ids) { progress = "正在读取 \($0) / \(ids.count)" }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

enum ShareStorage {
    static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("DouCunShareOriginals", isDirectory: true) }
    static func cleanAfterRelaunch() { try? FileManager.default.removeItem(at: root) }
}

private struct OriginalBatch: Identifiable {
    let id: URL
    let files: [URL]

    @MainActor static func export(_ ids: [String], progress: (Int) -> Void) async throws -> OriginalBatch {
        let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard access == .authorized || access == .limited else {
            throw MediaOperationError(message: "请允许 DouCun 读取要分享的照片或视频。仅添加权限仍可正常保存。")
        }
        try Task.checkCancellation()
        let root = ShareStorage.root
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var files: [URL] = []
        do {
            for (index, id) in ids.enumerated() {
                try Task.checkCancellation()
                progress(index + 1)
                guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
                      let resource = PHAssetResource.assetResources(for: asset).first(where: {
                          $0.type == (asset.mediaType == .video ? .video : .photo)
                      }) else {
                    throw MediaOperationError(message: "第 \(index + 1) 项不可用。请确认原件仍在相册且已授权读取，或取消选择此项。")
                }
                let suffix = UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension ?? "dat"
                let url = folder.appendingPathComponent(String(format: "DouCun-%03d", index + 1)).appendingPathExtension(suffix)
                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = true
                try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
                try Task.checkCancellation()
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0 else { throw MediaOperationError(message: "原件读取失败，请重新选择。") }
                files.append(url)
            }
            return OriginalBatch(id: folder, files: files)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}

private struct OriginalActivity: UIViewControllerRepresentable {
    let batch: OriginalBatch

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: batch.files, applicationActivities: nil)
        let folder = batch.id
        controller.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: folder)
        }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
