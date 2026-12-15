import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var store = AppServices.shared.store
    @StateObject private var browser = AppServices.shared.browser
    @StateObject private var clipboard = ClipboardController()
    @AppStorage("autoSaveCopiedLinks") private var automaticSaving = true
    @State private var showBrowser = false
    @State private var privacyExpanded = false
    @State private var copiedDiagnostics = false
    @State private var debugStarted = false
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("appearance") private var appearance = 0
    @AppStorage("palette") private var palette = Palette.sea
    @AppStorage("haptics") private var haptics = true
    @AppStorage("askAgain") private var askAgain = true
    @AppStorage("preferLive") private var preferLive = true
    @AppStorage("historyEnabled") private var historyEnabled = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSettings = false
    @State private var browserAfterSettings = false
    @State private var showHistory = false
    @State private var confirmClear = false
    @State private var inputChanged = false
    @FocusState private var editing: Bool

    private var preferredScheme: ColorScheme? { appearance == 1 ? .light : appearance == 2 ? .dark : nil }
    private var accent: Color { palette.accent(preferredScheme ?? scheme) }
    private var success: Bool {
        store.inputWarning == nil && !inputChanged && !store.busy && !store.isError && store.stage == .completed && store.savedThisOperation > 0
    }
    private var automaticContextAllowed: Bool { !store.choosingAlbum && !showSettings && !browserAfterSettings && !showHistory && !showBrowser && !store.userPaused && store.resavePrompt == nil }

    var body: some View {
        NavigationStack {
            List {
                inputSection
                if store.busy || store.waitingToResume || !store.backgroundSchedulingNotice.isEmpty || (store.inputWarning == nil && !inputChanged && (store.isError || store.stage != .ready || !store.diagnostics.isEmpty)) {
                    statusSection
                }
                if !store.historyWarning.isEmpty {
                    Text(store.historyWarning).font(.footnote).foregroundStyle(.secondary)
                }
                if historyEnabled { recentSection }
                if !store.albumCandidates.isEmpty && store.inputWarning == nil && !store.busy && !inputChanged { resultSection }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .background(scheme == .dark ? Color(red: 0.063, green: 0.067, blue: 0.075) : Color(red: 0.96, green: 0.965, blue: 0.975))
            .navigationTitle("DouCun")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { clipboard.suspendAutomaticCheck(); showSettings = true } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                }
            }
            .sheet(isPresented: $showSettings, onDismiss: {
                if browserAfterSettings {
                    browserAfterSettings = false
                    openBrowser()
                    if !showBrowser { resumePendingClipboard() }
                } else { resumePendingClipboard() }
            }) { settings }
            .sheet(isPresented: $showHistory, onDismiss: resumePendingClipboard) {
                NavigationStack {
                    ScrollView { RecentGrid(entries: store.recent.entries, expanded: true).padding() }
                        .navigationTitle("最近保存").navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("完成") { showHistory = false } }
                }
            }
            .onChange(of: store.input) { _ in inputChanged = !store.busy; store.inputWarning = nil }
            .sheet(isPresented: Binding(get: {
                store.choosingAlbum && !showBrowser && !showHistory && !showSettings && !store.busy
            }, set: { if !$0 { store.choosingAlbum = false } }), onDismiss: resumePendingClipboard) {
                AlbumChoiceView(store: store)
            }
            .onChange(of: store.choosingAlbum) { choosing in
                if choosing { clipboard.suspendAutomaticCheck(); showBrowser = false }
            }
            .sheet(isPresented: $showBrowser, onDismiss: resumePendingClipboard) {
                BrowserView(model: browser, store: store)
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active { becameActive() }
                else if phase == .background { clipboard.suspendAutomaticCheck(); store.enteredBackground() }
            }
            .onChange(of: store.busy) { busy in if busy { inputChanged = false; editing = false } else { resumePendingClipboard() } }
            .onChange(of: store.status) { _ in copiedDiagnostics = false; if store.isError { inputChanged = false } }
            .onChange(of: store.diagnostics) { _ in copiedDiagnostics = false }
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
            .task { if scenePhase == .active { becameActive() } }
            .onOpenURL { url in
                guard url.scheme == "doucun", url.host == "save",
                      let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value else { return }
                clipboard.suspendAutomaticCheck()
                store.receiveSingleLink(text, using: browser)
            }
        }.tint(accent).preferredColorScheme(preferredScheme)
    }

    private var inputSection: some View {
        Section {
            VStack(spacing: 16) {
                VStack(spacing: 6) {
                    Image(systemName: success ? "checkmark.circle.fill" : "arrow.down.to.line")
                        .font(.system(size: 29, weight: .semibold))
                        .foregroundStyle(success ? Color.green : accent)
                        .frame(width: 60, height: 60)
                        .background((success ? Color.green : accent).opacity(0.12), in: Circle())
                        .id(success).transition(.scale.combined(with: .opacity)).accessibilityHidden(true)
                    Text(success ? "已保存到相册" : "保存抖音作品").font(.title3.bold())
                    Text(success ? (store.movieSaved ? "已合成 1 个配乐视频" : "本次已保存 \(store.savedThisOperation) 项") : "视频 · 图集 · 实况照片")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.8), value: success)
                HStack(spacing: 8) {
                    Image(systemName: "link").foregroundStyle(.secondary)
                    TextField("粘贴链接或分享文案", text: $store.input, axis: .vertical)
                        .lineLimit(1...3).font(.callout).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().accessibilityLabel("抖音分享链接")
                        .focused($editing)
                    if store.input.isEmpty {
                        PasteButton(payloadType: String.self) { strings in
                            clipboard.paste(strings.joined(separator: " "), into: store)
                        }.labelStyle(.titleOnly).buttonBorderShape(.capsule).controlSize(.small).tint(palette.button)
                    } else {
                        Button { store.input = ""; editing = true } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                        }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清空链接")
                    }
                }.disabled(store.busy || clipboard.checking || store.waitingToResume)
                    .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 4)
                    .frame(minHeight: 50).background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14))
                if let warning = store.inputWarning {
                    Label(warning, systemImage: "exclamationmark.circle").font(.footnote)
                }
                Button {
                    editing = false
                    clipboard.manualSave(store: store, browser: browser)
                } label: {
                    Group {
                        if store.busy && store.stage == .downloading {
                            DownloadAction(downloader: store.downloader)
                        } else if store.busy || clipboard.checking {
                            HStack {
                                ProgressView().tint(.white)
                                Text(clipboard.checking ? "检查剪贴板" : store.stage.rawValue)
                            }
                        } else {
                            Label("保存到相册", systemImage: "photo.badge.plus")
                        }
                    }.font(.headline).frame(maxWidth: .infinity).padding(.horizontal, 16).frame(minHeight: 54)
                        .foregroundStyle(.white).background(palette.button, in: RoundedRectangle(cornerRadius: 15))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.stage)
                }.buttonStyle(.plain).disabled(store.busy || clipboard.checking || store.waitingToResume)
                    .accessibilityIdentifier("save-to-photos")
                if store.busy {
                    SaveStageProgress(stage: store.stage)
                }
            }.padding(.vertical, 12)
            Toggle("回到 App 时自动保存", isOn: $automaticSaving).font(.subheadline).disabled(store.busy)
                .tint(palette.button)
        } footer: {
            if store.inputWarning == nil && !store.busy && !store.isError && !clipboard.checking && !success && automaticSaving && store.input.isEmpty {
                Text(clipboard.hint).font(.caption)
            }
        }
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("回到 App 时自动保存", isOn: $automaticSaving)
                    Toggle("重复保存提醒", isOn: $askAgain)
                    Toggle("优先保存实况照片", isOn: $preferLive)
                } header: { Text("保存") } footer: {
                    Text("关闭重复提醒后，已保存的项目将直接跳过。实况照片需要作品提供动态片段。")
                }.disabled(store.busy)
                Section("外观与反馈") {
                    Picker("显示模式", selection: $appearance) {
                        Text("跟随系统").tag(0)
                        Text("浅色").tag(1)
                        Text("深色").tag(2)
                    }
                    Picker("主题色", selection: $palette) {
                        ForEach(Palette.allCases, id: \.self) { color in
                            Label(color.rawValue, systemImage: "circle.fill").foregroundStyle(color.accent(scheme)).tag(color)
                        }
                    }
                    Toggle("保存成功时轻触反馈", isOn: $haptics)
                }
                Section {
                    Toggle("显示最近保存", isOn: $historyEnabled)
                        .onChange(of: historyEnabled) { enabled in if !enabled { store.clearHistory() } }
                    Button("清空最近记录与封面", role: .destructive) { confirmClear = true }
                        .disabled(store.recent.entries.isEmpty && store.historyWarning.isEmpty)
                        .confirmationDialog("清空最近保存？", isPresented: $confirmClear, titleVisibility: .visible) {
                            Button("清空记录", role: .destructive) { store.clearHistory() }
                        } message: { Text("相册内容和防重复记录会保留。") }
                    if !store.historyWarning.isEmpty { Text(store.historyWarning).foregroundStyle(.secondary) }
                } header: { Text("本机缓存") } footer: {
                    Text("仅在本机缓存最近 20 个作品的缩略图与保存信息。关闭后清空缓存，不影响相册和防重复记录。")
                }.disabled(store.busy)
                DiagnosticsSection(journal: store.journal)
                privacySection
            }.navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showSettings = false } }
        }.tint(accent).preferredColorScheme(preferredScheme)
    }

    private var recentSection: some View {
        Section {
            if store.recent.entries.isEmpty {
                Label("保存后，作品封面会出现在这里", systemImage: "photo.on.rectangle.angled")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 12)
            } else {
                RecentGrid(entries: store.recent.entries).padding(.vertical, 6)
            }
        } header: {
            HStack {
                Text("最近保存").font(.headline).foregroundStyle(Color.primary)
                Spacer()
                if !store.recent.entries.isEmpty {
                    Button("查看全部") { clipboard.suspendAutomaticCheck(); showHistory = true }.font(.subheadline)
                }
            }
        } footer: {
            Label("本机解析 · 无第三方解析服务器", systemImage: "lock.shield")
                .font(.caption).frame(maxWidth: .infinity).padding(.top, 8)
        }
    }

    private var statusSection: some View {
        Section {
            if store.isError && !store.busy {
                Label(errorSummary, systemImage: "exclamationmark.circle.fill")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.primary)
            } else if !store.busy && !success {
                Text(store.status).font(.subheadline).foregroundStyle(.secondary)
            }
            if store.busy {
                if let progress = store.batchProgress { Text(progress).font(.subheadline.weight(.medium)) }
                if store.stage == .downloading { TransferProgress(downloader: store.downloader) }
                if !store.makingMovie { Button("暂停保存") { store.pauseCurrentSave() } }
                Button("取消当前保存", role: .cancel) { store.cancel() }
            }
            if store.waitingToResume && !store.busy {
                Button("继续保存") { store.resumePendingSave(using: browser, userInitiated: true) }
                Button("放弃未完成的保存", role: .destructive) { store.cancel() }
            }
            if store.needsPhotosPermission && !store.busy {
                Button("打开 DouCun 的系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            if !store.backgroundSchedulingNotice.isEmpty {
                Text(store.backgroundSchedulingNotice).font(.caption).foregroundStyle(.secondary)
            }
            if store.canMakeMovie && !store.busy && !store.waitingToResume {
                Button("选择图集保存方式") { store.choosingAlbum = true }
            }
            if store.canRetryCurrentSave && !store.movieFailure {
                Button {
                    clipboard.suspendAutomaticCheck()
                    store.retryCurrentSave(using: browser)
                } label: { Label("重新尝试", systemImage: "arrow.clockwise") }
                .accessibilityIdentifier("retry-current-save")
            }
            if store.needsManualWeb && !store.busy {
                Button { openBrowser() } label: { Label("打开网页手动处理", systemImage: "safari") }.buttonStyle(.bordered)
            }
            if !store.busy && (store.isError || !store.diagnostics.isEmpty) {
                DisclosureGroup("技术详情") {
                    Text(store.status).textSelection(.enabled)
                    ForEach(Array(store.diagnostics.enumerated()), id: \.offset) { _, diagnostic in
                        Text(diagnostic).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Button {
                        UIPasteboard.general.string = store.supportReport
                        copiedDiagnostics = true
                    } label: {
                        Label(copiedDiagnostics ? "已复制诊断" : "复制诊断信息", systemImage: copiedDiagnostics ? "checkmark" : "doc.on.doc")
                    }.accessibilityIdentifier("copy-save-diagnostics")
                }.font(.footnote)
            }
        }
    }

    private var errorSummary: String {
        if store.needsPhotosPermission { return "请允许 DouCun 向相册添加照片" }
        if store.movieFailure { return store.status }
        if !store.failedItems.isEmpty { return "已保存 \(store.savedThisOperation) 项，\(store.failedItems.count) 项下载或保存失败" }
        if store.staticFallbackCount > 0 { return "静态图片已保留，部分实况照片可重试" }
        if store.motionInspectionIncomplete || store.mediaAvailabilityWarning != nil { return "部分媒体未获取完整，请重试" }
        if store.needsManualWeb { return "暂时无法解析，可打开网页手动处理" }
        if store.status.contains("HTTP") || store.status.contains("://") || store.status.count > 90 { return "暂时无法保存，请查看技术详情" }
        return store.status
    }

    private var resultSection: some View {
        Section {
            DisclosureGroup("作品详情与单项保存") {
                Text(store.title).font(.headline).lineLimit(4)
                Button {
                    clipboard.suspendAutomaticCheck()
                    if store.mediaAvailabilityWarning != nil {
                        store.saveLink(store.input, using: browser, automatic: false)
                    } else { store.saveCurrentToAlbum(using: browser) }
                } label: {
                    CenteredSaveLabel(title: !store.failedItems.isEmpty || !store.liveFallbackKeys.isEmpty ? "重试未完成项目" : "保存到我的 iPhone 相册", systemImage: "photo.on.rectangle")
                        .padding(.vertical, 6)
                }.buttonStyle(.borderedProminent).frame(maxWidth: .infinity).disabled(store.busy)
                Text(store.allCurrentItemsSaved ? "已保存的项目会自动跳过。开启重复保存提醒后可确认再存一份。" : "保存未完成时，可点上方按钮重试；只补完未完成的项目。")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(store.albumCandidates) { candidate in
                    albumRow(candidate)
                }
            }
        } header: {
            Text(store.imageCandidates.isEmpty ? "视频 · \(store.videoCandidates.count) 段" :
                 (store.videoCandidates.isEmpty ? "图集 · \(store.imageCandidates.count) 张" :
                  "混合作品 · \(store.imageCandidates.count) 张图 / \(store.videoCandidates.count) 段视频"))
        } footer: {
            Text("已保存的项目保留在系统相册，临时媒体文件会自动清理。")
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
                        accent.opacity(0.08)
                        Image(systemName: candidate.kind == .image ? "photo" : "film").font(.title2).foregroundStyle(accent)
                    }
                }
            }.frame(width: 72, height: 90).clipped().clipShape(RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 7) {
                Text(candidate.albumIndex.map { "第 \($0) 项 · \(candidate.kind == .video ? "视频" : "图片")" } ??
                     (candidate.kind == .image ? "第 \(candidate.imageIndex ?? 1) 张" : "视频"))
                    .font(.subheadline.weight(.semibold))
                if preferLive && candidate.hasPairedVideo {
                    Label("已取得配套动态片段", systemImage: "livephoto").font(.caption2).foregroundStyle(accent)
                }
                if store.failedItems[key] != nil {
                    Label("本项未保存", systemImage: "exclamationmark.circle").font(.caption)
                } else if preferLive && (store.liveFallbackKeys.contains(key) || (candidate.hasPairedVideo && store.savedKeys.contains(key) && !store.liveSavedKeys.contains(key))) {
                    Label("已保留静态图，实况可重试", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                } else if store.liveSavedKeys.contains(key) {
                    Label("实况配对已写入相册", systemImage: "livephoto").font(.caption).foregroundStyle(accent)
                } else if store.savedKeys.contains(key) {
                    Label(candidate.kind == .image ? "已保存静态图片" : "已保存到相册", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(accent)
                } else {
                    Text("等待保存 / 可手动重试").font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    clipboard.suspendAutomaticCheck()
                    store.saveCandidateToAlbum(candidate, using: browser)
                } label: {
                    Label(store.failedItems[key] != nil || store.liveFallbackKeys.contains(key) ? "重试这一项" :
                          (candidate.kind == .image ? "保存这张到相册" : "保存到我的 iPhone 相册"), systemImage: "photo.badge.plus")
                }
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
                Text("原始下载文件在处理后清理。最近保存仅缓存缩略图、作品与项目编号、媒体类型、时长和保存时间。可在设置中关闭并清空。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("防重只依据本 App 最近 5000 项保存成功记录，不读取相册；不能判断你是否后来删除了照片。旧版本保存过的内容不在新记录中，首次使用可能再次保存。")
                    .font(.caption).foregroundStyle(.secondary)
                Button { browserAfterSettings = true; showSettings = false } label: { Label("手动网页处理（仅在需要时）", systemImage: "safari") }.disabled(store.busy)
                Button("清空网页会话") { clipboard.suspendAutomaticCheck(); store.clearSession(); browser.clearSession() }.disabled(store.busy)
                Text("保存期间可以切换 App；iOS 允许的后台时间内会继续下载并写入相册。系统要求暂停时保留进度，返回后自动继续。未完成任务仅在本机临时记录作品链接和项目编号，不保存登录 Cookie，完成或主动取消后删除；过期记录会在下次打开时清理。强制退出或系统限制可能中断后台执行。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("一次保存一个作品，图集中的图片与视频会一起处理。手动暂停后需要手动继续。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("实况需网页提供真实动态片段，兼容转换最多保留 3 秒动态；独立视频保持完整长度。分享扩展与主应用使用共享链接时，需要签名包含同一 App Group；未配置时可通过分享页的复制按钮返回保存。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("usage-and-privacy")
        } footer: {
            Text("DouCun 2.2.0 · Build 21").font(.caption2).foregroundStyle(.tertiary)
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

            if downloader.transferred > 0 {
                let received = ByteCountFormatter.string(fromByteCount: downloader.transferred, countStyle: .file)
                let total = ByteCountFormatter.string(fromByteCount: downloader.expectedBytes, countStyle: .file)
                Text(downloader.expectedBytes > 0 ? "\(received) / \(total)" : "已下载 \(received)")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}
