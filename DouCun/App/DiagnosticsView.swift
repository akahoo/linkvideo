import SwiftUI
import UIKit

struct SaveStageProgress: View {
    @AppStorage("palette") private var palette = Palette.defaultTheme
    @Environment(\.colorScheme) private var scheme
    let stage: SaveStage
    private var position: Int {
        switch stage {
        case .parsing, .ready: return 0
        case .downloading, .preparing: return 1
        case .writing: return 2
        case .completed: return 3
        default: return -1
        }
    }
    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(["解析", "下载", "存入 App"].enumerated()), id: \.offset) { index, title in
                Label(title, systemImage: position > index ? "checkmark.circle.fill" : (position == index ? "circle.inset.filled" : "circle"))
                    .font(.caption.weight(position == index ? .semibold : .regular))
                    .foregroundStyle(position >= index ? palette.accent(scheme) : Color.secondary)
                if index < 2 { Spacer(minLength: 2) }
            }
        }.accessibilityElement(children: .ignore).accessibilityLabel(stage.rawValue)
    }
}

import UniformTypeIdentifiers

@MainActor
final class FailureJournal: ObservableObject {
    @Published private(set) var log = FailureLog()
    @Published private(set) var exportStatus = ""
    @Published private(set) var localWarning = ""
    @Published private(set) var connected = false
    @Published private var export = FailureExport()
    var writing: Bool { export.writing }
    private var retryTask: Task<Void, Never>?
    private var backgroundID: UIBackgroundTaskIdentifier = .invalid
    @Published var enabled = UserDefaults.standard.object(forKey: "collectFailures") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "collectFailures")
            if !enabled { disconnect() }
        }
    }
    private let root = URL.applicationSupportDirectory.appendingPathComponent("DouCun", isDirectory: true)
    private var local: URL { root.appendingPathComponent("errors-v1.json") }
    private var bookmark: URL { root.appendingPathComponent("report-folder.bookmark") }
    private var dirty: Bool {
        get { UserDefaults.standard.bool(forKey: "pendingErrorExport") }
        set { UserDefaults.standard.set(newValue, forKey: "pendingErrorExport") }
    }
    private var filename: String {
        let key = "reportFileID"
        let id = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return "DouCun-errors-" + id.uuidString + ".txt"
    }

    init() {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var folder = root
            try folder.setResourceValues(values)
            if FileManager.default.fileExists(atPath: local.path) {
                log = try JSONDecoder().decode(FailureLog.self, from: Data(contentsOf: local))
            }
            connected = enabled && FileManager.default.fileExists(atPath: bookmark.path)
        } catch { localWarning = "无法读取本机记录。" }
    }

    func record(stage: SaveStage, permission: Bool, live: Bool, web: Bool,
                images: Int, videos: Int, failed: Int, messages: [String], page: URL?, input: URL?,
                redirect: FailureLog.Redirect? = nil, trace: FailureLog.Trace = .init()) {
        append(stage: stage.rawValue, reason: FailureLog.classify(messages, permission: permission, live: live),
               web: web, images: images, videos: videos, failed: failed, page: page, input: input, redirect: redirect, trace: trace)
    }

    enum MediaAction: String { case share = "分享", album = "存入相册" }

    enum MotionIssue: String {
        case separated = "实况写入失败，已分开保存"
        case recognition = "系统未识别为实况"
        case unchecked = "无法确认系统实况识别结果"
        case write = "实况相册写入失败"
    }

    func recordFailure(_ action: MediaAction, items: [RecentSaves.Entry], permission: Bool = false,
                       motion: MotionIssue? = nil, error: Error? = nil, automatic: Bool = false) {
        guard enabled, !items.isEmpty else { return }
        let videos = items.filter(\.isVideo).count
        var page: URL?
        if let work = items.first?.workID, items.allSatisfy({ $0.workID == work }),
           work.range(of: #"^[0-9]{10,32}$"#, options: .regularExpression) != nil {
            let route = items.allSatisfy { $0.isVideo && $0.position == nil } ? "video" : "note"
            page = URL(string: "https://www.douyin.com/\(route)/\(work)")
        }
        let reason = permission ? "相册权限" : motion?.rawValue ?? (action == .album ? "相册导出未完成" : "分享未完成")
        var trace = FailureLog.Trace()
        trace.page((automatic ? "自动" : "手动") + action.rawValue + " · 选择 \(items.count) 项 · 实况 \(items.filter(\.live).count) 项")
        if let error { trace.failure(FailureLog.Trace.code(error)) }
        append(stage: action.rawValue, reason: reason, web: false, images: items.count - videos,
               videos: videos, failed: 1, page: page, input: nil, redirect: nil, trace: trace)
    }

    private func append(stage: String, reason: String, web: Bool, images: Int, videos: Int, failed: Int,
                        page: URL?, input: URL?, redirect: FailureLog.Redirect?, trace: FailureLog.Trace = .init()) {
        guard enabled else { return }
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        log.record(.init(build: version + " (" + build + ")", system: UIDevice.current.systemVersion,
                         stage: stage, reason: reason, web: web, images: images, videos: videos, failed: failed, redirect: redirect),
                   page: page, input: input, trace: trace)
        if connected { dirty = true }
        persist()
        if connected { retry() }
    }

    func gifFailure(_ stage: String, error: Error, video: Bool) {
        var trace = FailureLog.Trace()
        let ns = error as NSError
        trace.failure("GIF · " + stage + " · " + FailureLog.Trace.code(error) + " · 错误码 " + String(ns.code))
        append(stage: "制作 GIF", reason: stage, web: false, images: video ? 0 : 1, videos: video ? 1 : 0,
               failed: 1, page: nil, input: nil, redirect: nil, trace: trace)
    }

    func removalFailure(photos: Int, videos: Int, error: Error, stage: String) {
        let ns = error as NSError
        guard !(ns.domain == "PHPhotosErrorDomain" && ns.code == 3072) else { return }
        var trace = FailureLog.Trace()
        trace.failure("操作阶段 " + stage + " · " + FailureLog.Trace.code(error))
        append(stage: "删除下载内容", reason: stage, web: false, images: photos, videos: videos,
               failed: 1, page: nil, input: nil, redirect: nil, trace: trace)
    }

    private func persist() {
        do {
            try JSONEncoder().encode(log).write(to: local, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            localWarning = ""
        } catch { localWarning = "本机记录写入失败，请检查可用空间。" }
    }

    func clear() {
        guard !writing else { return }
        cancelPendingExport()
        log = FailureLog()
        persist()
        exportStatus = "已导出的文件需在“文件”中单独删除。"
    }

    func foreground() {
        guard !writing else { return }
        let previous = log
        log.prune()
        if previous != log { persist(); dirty = connected }
        if dirty { retry() }
    }

    func connect(_ folder: URL) {
        guard enabled, !writing else { return }
        guard folder.startAccessingSecurityScopedResource() else {
            exportStatus = "无法访问该文件夹，请重新授权。"; return
        }
        defer { folder.stopAccessingSecurityScopedResource() }
        do {
            let data = try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            try data.write(to: bookmark, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            connected = true
            retry()
        } catch { exportStatus = "无法保存文件夹授权，请重新选择。" }
    }

    func disconnect() {
        do {
            if FileManager.default.fileExists(atPath: bookmark.path) { try FileManager.default.removeItem(at: bookmark) }
            connected = false
            cancelPendingExport()
            exportStatus = "已停止自动导出，原文件仍保留。"
        } catch { exportStatus = "移除文件夹授权失败，请重试。" }
    }

    private func cancelPendingExport() {
        retryTask?.cancel()
        retryTask = nil
        dirty = false
        export = FailureExport()
    }

    func retry() {
        guard enabled, connected else { return }
        retryTask?.cancel()
        retryTask = nil
        dirty = true
        export.request()
        exportIfNeeded()
    }

    private func endBackgroundWrite() {
        guard backgroundID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundID)
        backgroundID = .invalid
    }

    private func exportIfNeeded() {
        guard enabled, connected, dirty, export.begin() else { return }
        let url = bookmark, name = filename, content = log.report
        exportStatus = "正在更新故障汇总…"
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "DouCun report") { [weak self] in
            Task { @MainActor in self?.endBackgroundWrite() }
        }
        Task {
            let success: Bool
            do {
                try await Task.detached(priority: .utility) {
                    try Self.write(content, using: url, filename: name)
                }.value
                success = true
            } catch { success = false }
            endBackgroundWrite()
            guard enabled, connected else { return }
            let next = export.finish(success: success)
            dirty = export.pending
            switch next {
            case .idle:
                exportStatus = "已更新所选文件夹中的汇总。iCloud 云盘由系统同步。"
            case .now:
                exportIfNeeded()
            case .after(let delay):
                exportStatus = "暂时无法写入，\(delay) 秒后自动重试。"
                retryTask = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: delay * 1_000_000_000) } catch { return }
                    guard !Task.isCancelled else { return }
                    self?.exportIfNeeded()
                }
            case .foreground:
                exportStatus = "待自动更新，回到 App 时重试。若授权失效，请重新选择文件夹。"
            }
        }
    }

    private nonisolated static func write(_ content: String, using bookmark: URL, filename: String) throws {
        var stale = false
        let folder = try URL(resolvingBookmarkData: Data(contentsOf: bookmark), options: [.withoutUI],
                             relativeTo: nil, bookmarkDataIsStale: &stale)
        guard folder.startAccessingSecurityScopedResource() else { throw CocoaError(.fileWriteNoPermission) }
        defer { folder.stopAccessingSecurityScopedResource() }
        if stale {
            let renewed = try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            try renewed.write(to: bookmark, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        let target = folder.appendingPathComponent(filename)
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { file in
            do { try Data(content.utf8).write(to: file, options: .atomic) }
            catch { writeError = error }
        }
        if let error = coordinationError { throw error }
        if let error = writeError { throw error }
    }
}

struct DiagnosticsSection: View {
    @ObservedObject var journal: FailureJournal
    @State private var picking = false
    @State private var confirmClear = false
    @State private var pickerError = false

    var body: some View {
        Section {
            Toggle(isOn: $journal.enabled) { SettingLabel("自动记录失败", "stethoscope") }
            if !journal.log.groups.isEmpty {
                DisclosureGroup("查看汇总（\(journal.log.groups.count) 类）") {
                    Text(journal.log.report).font(.footnote).textSelection(.enabled)
                }
                SwiftUI.ShareLink(item: journal.log.report) { Label("分享故障汇总", systemImage: "square.and.arrow.up") }
                Button("清空本机故障记录", role: .destructive) { confirmClear = true }
                    .confirmationDialog("仅清空本机记录，已导出的文件会保留。", isPresented: $confirmClear, titleVisibility: .visible) {
                        Button("清空本机记录", role: .destructive) { journal.clear() }
                    }
            }
            if journal.enabled {
                Button(journal.connected ? "更换自动导出文件夹" : "选择自动导出文件夹") { picking = true }
                    .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                        switch result {
                        case .success(let url): pickerError = false; journal.connect(url)
                        case .failure: pickerError = true
                        }
                    }
                if journal.connected {
                    Label("出现故障时自动更新汇总", systemImage: "arrow.triangle.2.circlepath")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("立即更新汇总") { journal.retry() }
                    Button("停止自动导出", role: .destructive) { journal.disconnect() }
                }
            }
            if pickerError { Text("无法打开文件夹，请重新选择。").font(.caption) }
            if !journal.exportStatus.isEmpty { Text(journal.exportStatus).font(.caption) }
            if !journal.localWarning.isEmpty { Text(journal.localWarning).font(.caption) }
        } header: { Text("故障记录") } footer: {
            Text("本机保留最近 30 天内的 50 组故障。新记录包含对应的作品链接和可识别的分享短链，长按可复制。选择 iCloud 云盘中的文件夹后，每次记录故障都会更新同一份汇总。汇总包含作品链接、网页检测、重试域名、错误码和耗时，不包含媒体请求路径、签名或 Cookie。")
        }.disabled(journal.writing)
    }
}
