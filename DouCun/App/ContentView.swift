import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var store = VideoStore()
    @StateObject private var browser = BrowserModel()
    @StateObject private var clipboard = ClipboardController()
    @AppStorage("autoSaveCopiedLinks") private var automaticSaving = true
    @State private var showBrowser = false
    @State private var privacyExpanded = false
    @State private var debugStarted = false
    @Environment(\.scenePhase) private var scenePhase

    private var automaticContextAllowed: Bool { !showBrowser && store.resavePrompt == nil && store.imageAudioFallbackPrompt == nil }

    var body: some View {
        NavigationStack {
            List {
                inputSection
                statusSection
                if !store.albumCandidates.isEmpty { resultSection }
                privacySection
            }
            .navigationTitle("DouCun")
            .tint(.teal)
            .sheet(isPresented: $showBrowser, onDismiss: resumePendingClipboard) {
                BrowserView(model: browser, store: store)
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active { becameActive() }
                else if phase == .background { clipboard.suspendAutomaticCheck(); store.enteredBackground() }
            }
            .onChange(of: store.busy) { busy in if !busy { resumePendingClipboard() } }
            .onChange(of: automaticSaving) { enabled in
                clipboard.resetInspection()
                if enabled { becameActive() } else { clipboard.suspendAutomaticCheck() }
            }
            .onChange(of: store.resavePrompt?.id) { _ in
                #if DEBUG && targetEnvironment(simulator)
                if let prompt = store.resavePrompt, ProcessInfo.processInfo.arguments.contains("--test-confirm-resave") {
                    store.confirmResave(prompt)
                    return
                }
                #endif
                if store.resavePrompt != nil { clipboard.suspendAutomaticCheck() }
                else { resumePendingClipboard() }
            }
            .alert("再次保存到相册？", isPresented: Binding(get: { store.resavePrompt != nil }, set: { if !$0 { store.resavePrompt = nil } }), presenting: store.resavePrompt) { prompt in
                Button("取消", role: .cancel) { store.resavePrompt = nil }
                Button("再保存一份") { store.confirmResave(prompt) }
            } message: { prompt in Text(prompt.message) }
            .onChange(of: store.imageAudioFallbackPrompt?.id) { _ in
                #if DEBUG && targetEnvironment(simulator)
                if let prompt = store.imageAudioFallbackPrompt, ProcessInfo.processInfo.arguments.contains("--test-confirm-static-image") {
                    store.confirmStaticImage(prompt)
                    return
                }
                #endif
                if store.imageAudioFallbackPrompt != nil { clipboard.suspendAutomaticCheck() }
                else { resumePendingClipboard() }
            }
            .alert("单图配乐视频尚未保存", isPresented: Binding(get: { store.imageAudioFallbackPrompt != nil }, set: { if !$0 { store.imageAudioFallbackPrompt = nil } }), presenting: store.imageAudioFallbackPrompt) { prompt in
                Button("暂不保存", role: .cancel) { store.imageAudioFallbackPrompt = nil }
                Button("仅保存图片") { store.confirmStaticImage(prompt) }
            } message: { prompt in Text(prompt.message) }
            .task { if scenePhase == .active { becameActive() } }
        }
    }

    private var inputSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                Label("复制链接，自动存相册", systemImage: "photo.badge.plus")
                    .font(.title3.bold()).foregroundStyle(.teal)
                Text("视频 · 单图 · 图集  /  不使用第三方解析服务器")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $store.input)
                    .frame(minHeight: 70, maxHeight: 120)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .disabled(store.busy || clipboard.checking)
                    .accessibilityLabel("抖音分享链接")
                    .overlay(alignment: .topLeading) {
                        if store.input.isEmpty {
                            Text("从抖音复制后回到这里，或长按粘贴链接…")
                                .foregroundStyle(.tertiary).padding(.top, 8).padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
                Button { clipboard.manualSave(store: store, browser: browser) } label: {
                    CenteredSaveLabel(title: store.busy ? "正在保存…" : "保存到相册", systemImage: "photo.badge.plus")
                        .padding(.vertical, 9)
                }.buttonStyle(.borderedProminent).frame(maxWidth: .infinity).disabled(store.busy || clipboard.checking)
                    .accessibilityIdentifier("save-to-photos")
                Text("这个按钮会读取复制的链接、解析并保存；手动修改上面的链接后，也可直接点它保存。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("回到 App 时自动保存", isOn: $automaticSaving).font(.subheadline).disabled(store.busy)
                if clipboard.checking { ProgressView("检查剪贴板…").font(.caption) }
                Text(clipboard.hint).font(.caption2).foregroundStyle(.secondary)
            }.padding(.vertical, 6)
        }
    }

    private var statusSection: some View {
        Section("保存状态") {
            Label(store.status, systemImage: store.isError ? "exclamationmark.circle" : "info.circle")
                .font(.footnote).foregroundStyle(store.isError ? Color.orange : Color.secondary).textSelection(.enabled)
            if store.busy {
                if let progress = store.batchProgress { Text(progress).font(.subheadline.weight(.medium)) }
                TransferProgress(downloader: store.downloader)
                Button("取消当前保存", role: .cancel) { store.cancel() }
            }
            if store.waitingToResume && !store.busy {
                Button("继续未完成的保存") { store.resumePendingSave(using: browser) }
                Button("放弃未完成的保存", role: .destructive) { store.cancel() }
            }
            if store.needsPhotosPermission && !store.busy {
                Button("打开 DouCun 的系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            if store.needsManualWeb && !store.busy {
                Button { openBrowser() } label: { Label("打开网页手动处理", systemImage: "safari") }.buttonStyle(.bordered)
            }
            if !store.diagnostics.isEmpty {
                DisclosureGroup("查看解析 / 保存诊断") {
                    ForEach(Array(store.diagnostics.enumerated()), id: \.offset) { _, diagnostic in
                        Text(diagnostic).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }.font(.footnote)
            }
        }
    }

    private var resultSection: some View {
        Section {
            Text(store.title).font(.headline).lineLimit(4)
            Button {
                clipboard.suspendAutomaticCheck()
                if store.mediaAvailabilityWarning != nil {
                    store.saveLink(store.input, using: browser, automatic: false)
                } else { store.saveCurrentToAlbum() }
            } label: {
                CenteredSaveLabel(title: "保存到我的 iPhone 相册", systemImage: "photo.on.rectangle")
                    .padding(.vertical, 6)
            }.buttonStyle(.borderedProminent).frame(maxWidth: .infinity).disabled(store.busy)
            Text(store.allCurrentItemsSaved ? "本 App 已记录保存成功。若你从系统相册删除了副本，仍可点上方按钮确认再保存。" : "自动保存未完成时，点上方按钮重试；会跳过本版已确认保存成功的项目。")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(store.albumCandidates) { candidate in
                albumRow(candidate)
            }
        } header: {
            Text(store.imageCandidates.isEmpty ? "视频 · \(store.videoCandidates.count) 段" :
                 (store.videoCandidates.isEmpty ? "图集 · \(store.imageCandidates.count) 张" :
                  "混合作品 · \(store.imageCandidates.count) 张图 / \(store.videoCandidates.count) 段视频"))
        } footer: {
            Text("轮播中的独立视频按完整视频保存，不只存封面，也不裁成 3 秒实况。明确的实况照片才配对保存；实况兼容转换最多保留 3 秒动态，照片长边 4096、视频长边 1920 像素。未取得完整媒体会明确提示，临时文件随后清理。")
        }
    }

    private func albumRow(_ candidate: VideoCandidate) -> some View {
        let key = store.itemKey(candidate)
        return HStack(alignment: .top, spacing: 12) {
            Group {
                if let image = store.thumbnails[key] {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        Color.teal.opacity(0.08)
                        Image(systemName: candidate.kind == .image ? "photo" : "film").font(.title2).foregroundStyle(.teal)
                    }
                }
            }.frame(width: 72, height: 90).clipped().clipShape(RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 7) {
                Text(candidate.albumIndex.map { "第 \($0) 项 · \(candidate.kind == .video ? "视频" : "图片")" } ??
                     (candidate.kind == .image ? "第 \(candidate.imageIndex ?? 1) 张" : "视频"))
                    .font(.subheadline.weight(.semibold))
                if candidate.hasPairedVideo {
                    Label("已取得配套动态片段", systemImage: "livephoto").font(.caption2).foregroundStyle(.teal)
                }
                if candidate.isSingleImagePost {
                    Label(candidate.imageAudio == nil ? "单图配乐待检测" : "单图 + 配乐 / 语音 → 有声视频", systemImage: "music.note")
                        .font(.caption2).foregroundStyle(.teal)
                }
                if store.liveFallbackKeys.contains(key) || (candidate.hasPairedVideo && store.savedKeys.contains(key) && !store.liveSavedKeys.contains(key)) {
                    Label("已保留静态图，实况可重试", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                } else if store.liveSavedKeys.contains(key) {
                    Label("实况配对已写入相册", systemImage: "livephoto").font(.caption).foregroundStyle(.teal)
                } else if store.savedKeys.contains(key) {
                    Label(candidate.isSingleImagePost ? "已保存有声视频" : (candidate.kind == .image ? "已保存静态图片" : "已保存到相册"), systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.teal)
                } else if store.hasSavedStaticImage(candidate) {
                    Label("已保存原图，配乐视频可重试", systemImage: "photo").font(.caption).foregroundStyle(.secondary)
                } else if let error = store.failedItems[key] {
                    Text(error).font(.caption).foregroundStyle(.orange).lineLimit(3)
                } else {
                    Text("等待保存 / 可手动重试").font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    clipboard.suspendAutomaticCheck()
                    store.saveCandidateToAlbum(candidate)
                } label: { Label(candidate.isSingleImagePost ? "保存单图配乐视频" : (candidate.kind == .image ? "保存这张到相册" : "保存到我的 iPhone 相册"), systemImage: "photo.badge.plus") }
                    .font(.caption).buttonStyle(.bordered).disabled(store.busy)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 4)
    }

    private var privacySection: some View {
        Section {
            DisclosureGroup("使用与隐私", isExpanded: $privacyExpanded) {
                Text("只在 App 前台检查剪贴板中的链接；非抖音内容不展示、不保存。iOS 可能要求粘贴授权，首次保存需允许添加照片。不会绕过系统授权或网页验证码。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("本版不再提供本机下载文件或文件列表。新媒体只用临时文件，保存、失败或取消后清理；旧版已有文件不会自动删除，仍可自行从系统“文件”导出处理。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("防重只依据本 App 最近 5000 项保存成功记录，不读取相册；不能判断你是否后来删除了照片。旧版本保存过的内容不在新记录中，首次使用可能再次保存。")
                    .font(.caption).foregroundStyle(.secondary)
                Button { openBrowser() } label: { Label("手动网页处理（仅在需要时）", systemImage: "safari") }.disabled(store.busy)
                Button("清空网页会话") { clipboard.suspendAutomaticCheck(); store.clearSession(); browser.clearSession() }.disabled(store.busy)
                Text("保存期间可以切换 App；iOS 允许的后台时间内会继续下载并写入相册。系统要求暂停时保留进度，返回后自动继续。未完成任务仅在本机临时记录作品链接和项目编号，不保存登录 Cookie，完成或主动取消后删除；过期记录会在下次打开时清理。强制退出或系统限制可能中断后台执行。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("usage-and-privacy")
        } footer: {
            Text("DouCun 1.7.1 · 视频保存修复").font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private func becameActive() {
        if store.enteredForeground(using: browser) {
            if !debugHasManualStart {
                clipboard.considerAutomaticSave(store: store, browser: browser, enabled: automaticSaving,
                                                allowed: automaticContextAllowed && !store.hasPendingSave)
            }
            return
        }
        if runDebugStartIfRequested() { return }
        clipboard.considerAutomaticSave(store: store, browser: browser, enabled: automaticSaving, allowed: automaticContextAllowed)
    }

    private func resumePendingClipboard() {
        guard scenePhase == .active, !debugHasManualStart, !store.hasPendingSave else { return }
        clipboard.resumePendingAutomaticSave(store: store, browser: browser, enabled: automaticSaving, allowed: automaticContextAllowed)
    }

    private func openBrowser() {
        guard !store.busy else { return }
        clipboard.suspendAutomaticCheck()
        if store.preparePage(), let url = store.pageURL {
            browser.open(url, revision: store.cookieRevision)
            store.noteManualBrowserPresentation()
            showBrowser = true
        }
    }

    private var debugHasManualStart: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains("--test-manual-input")
        #else
        return false
        #endif
    }

    private func runDebugStartIfRequested() -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "--test-image-audio-scenario"), args.indices.contains(index + 1) {
            if !debugStarted { debugStarted = true; store.testImageAudioScenario(args[index + 1]) }
            return true
        }
        if let index = args.firstIndex(of: "--test-live-scenario"), args.indices.contains(index + 1) {
            if !debugStarted { debugStarted = true; store.testAlbumScenario(args[index + 1]) }
            return true
        }
        if args.contains("--test-livephoto-pair") {
            guard !debugStarted else { return true }
            debugStarted = true
            if let documents = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
                let photo = documents.appendingPathComponent("livephoto-test.jpg")
                let mov = documents.appendingPathComponent("livephoto-test.mov")
                let mp4 = documents.appendingPathComponent("livephoto-test.mp4")
                let video = FileManager.default.fileExists(atPath: mov.path) ? mov : mp4
                if FileManager.default.fileExists(atPath: photo.path), FileManager.default.fileExists(atPath: video.path) {
                    store.testSaveLivePhotoPair(photoURL: photo, videoURL: video)
                } else {
                    store.notify("缺少 Live Photo 测试文件。", error: true)
                }
            }
            return true
        }
        for (flag, automatic) in [("--test-manual-input", false), ("--test-auto-input", true)] {
            if let index = args.firstIndex(of: flag), args.indices.contains(index + 1) {
                if !debugStarted {
                    debugStarted = true
                    store.input = args[index + 1]
                    store.saveLink(args[index + 1], using: browser, automatic: automatic)
                }
                return true
            }
        }
        #endif
        return false
    }
}

private struct CenteredSaveLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Image(systemName: systemImage).accessibilityHidden(true)
                Text(title).multilineTextAlignment(.center)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct TransferProgress: View {
    @ObservedObject var downloader: DownloadManager
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let progress = downloader.progress { ProgressView(value: progress) } else { ProgressView() }
            if downloader.transferred > 0 {
                Text("本项已接收 \(ByteCountFormatter.string(fromByteCount: downloader.transferred, countStyle: .file))").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
