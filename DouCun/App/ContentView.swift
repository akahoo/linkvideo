import SwiftUI
import UIKit
import CoreText
import WebKit

private struct DouCunGuide: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        if let file = Bundle.main.url(forResource: "Guide", withExtension: "html") {
            view.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        view.overrideUserInterfaceStyle = context.environment.colorScheme == .dark ? .dark : .light
    }
}

struct ContentView: View {
    @ScaledMetric(relativeTo: .headline) private var homeLabelSize: CGFloat = 46.0 / 3.0
    @ScaledMetric(relativeTo: .body) private var pasteBaseSize: CGFloat = 17
    // 「最」的左侧留白在 46 px 字号下为 2 px。只移动标题内容，保留整行点击区域。
    @Environment(\.displayScale) private var displayScale
    private var recentInkInset: CGFloat { homeLabelSize * 2 / 46 }

    private var recentTitle: some View {
        let title = "作品库"
        let font = UIFont.systemFont(ofSize: homeLabelSize, weight: .semibold)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: title, attributes: [.font: font]))
        // Core Text 以基线为原点，字形中心向上为正。
        let center = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).midY
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .font(Font(font))
                .foregroundStyle(Color.primary)
            RecentChevron(height: homeLabelSize * 0.48)
                .offset(y: 1 + 1 / displayScale)
                .alignmentGuide(.firstTextBaseline) { $0.height / 2 + center }
        }
    }

    @StateObject private var store = AppServices.shared.store
    @StateObject private var browser = AppServices.shared.browser
    @StateObject private var clipboard = ClipboardController()
    @State private var showBrowser = false
    @State private var manualBrowser: BrowserModel?
    @State private var privacyExpanded = true
    @State private var copiedDiagnostics = false
    @State private var debugStarted = false
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("appearance") private var appearance = 0
    @AppStorage("palette") private var palette = Palette.defaultTheme
    @AppStorage("autoAlbumVideos") private var autoAlbumMedia = true
    @AppStorage("preferLive") private var preferLive = true
    @AppStorage("historyEnabled") private var historyEnabled = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSettings = false
    @State private var browserAfterSettings = false
    @State private var videoPreview: RecentSaves.Entry?
    @State private var openRecentAfterPreview = false
    @State private var sharingSession: RecentSaves.SharingSession?
    // Reversible presentation flags. Keep both workflows and their data intact.
    @AppStorage("showHomeTechnicalDetails") private var showTechnicalDetails = false
    @AppStorage("showHomeWorkDetails") private var showWorkDetails = false
    @AppStorage("cacheDays") private var cacheDays = 15
    @AppStorage("cacheGB") private var cacheGB = 1
    @State private var cacheChange: CacheChange?
    private enum CacheChange: Identifiable {
        case days(Int), limit(Int), clearHistory
        var id: String { title }
        var title: String {
            switch self {
            case .days(let value): return "清理已保存满 \(value) 天的缓存？"
            case .limit(let value): return "降低上限至 \(value) GB 并清理最早的缓存？"
            case .clearHistory: return "清除记录与缓存？"
            }
        }
        var message: String {
            switch self {
            case .clearHistory: return "将删除作品库的记录、预览图和缓存文件。未导出的内容需重新下载。系统相册和下载队列不受影响。"
            case .days, .limit: return "未导出的作品可能只有这一份，清除后需重新下载。系统相册内容不受影响。"
            }
        }
    }
    @State private var inputChanged = false
    @FocusState private var editing: Bool
    @State private var clipboardPreview: String?

    private var preferredScheme: ColorScheme? { appearance == 1 ? .light : appearance == 2 ? .dark : nil }
    private var accent: Color { palette.accent(preferredScheme ?? scheme) }
    private var success: Bool {
        store.inputWarning == nil && !inputChanged && !store.busy && !store.isError && store.stage == .completed && store.savedThisOperation > 0
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                DouCunMasthead {
                    Button { showSettings = true } label: {
                        HomeGlyph(kind: .settings)
                            .stroke(Color.primary,
                                    style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            .frame(width: 24, height: 24)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }.accessibilityLabel("设置")
                }
                List {
                    inputSection
                    if !store.downloads.waiting.isEmpty || !store.downloads.failed.isEmpty || !store.queueWarning.isEmpty {
                        downloadQueueSection
                    }
                    if store.busy || store.waitingToResume || !store.backgroundSchedulingNotice.isEmpty || (store.inputWarning == nil && !inputChanged && (store.isError || store.stage != .ready || (showTechnicalDetails && !store.diagnostics.isEmpty))) {
                        statusSection
                    }
                    if !store.historyWarning.isEmpty {
                        Text(store.historyWarning).font(.footnote).foregroundStyle(.secondary)
                    }
                    if historyEnabled { recentSection }
                    if showWorkDetails && !store.albumCandidates.isEmpty && store.inputWarning == nil && !store.busy && !inputChanged { resultSection }
                    deleteDownloadsSection
                    Text(verbatim: "版权所有@lokmir")
                        .font(.caption2).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollContentBackground(.hidden)
            }
            .disabled(store.removingDownloads)
            .alert("删除所有下载内容？", isPresented: $confirmingDeletion, presenting: deletionPlan) { plan in
                Button("取消", role: .cancel) { store.finishRemoval(); deletionPlan = nil; resumeDownloads() }
                Button("确认删除", role: .destructive) {
                    Task { @MainActor in
                        deletionNotice = await store.removeDownloads(plan)
                        deletionPlan = nil
                        showDeletionNotice = true
                    }
                }
            } message: { plan in Text(plan.message) }
            .alert("删除下载内容", isPresented: $showDeletionNotice) {
                Button("好") { resumeDownloads() }
            } message: { Text(deletionNotice) }
            .background(ThemeWash())
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showSettings, onDismiss: {
                if browserAfterSettings {
                    browserAfterSettings = false
                    openBrowser()
                    if !showBrowser { resumeDownloads() }
                } else { resumeDownloads() }
            }) { settings }
            .fullScreenCover(item: $videoPreview, onDismiss: {
                if openRecentAfterPreview {
                    openRecentAfterPreview = false
                    openSharing()
                } else { resumeDownloads() }
            }) { item in
                RecentVideoPreview(entry: item, entries: store.recent.entries) {
                    openRecentAfterPreview = true
                }
            }
            .sheet(item: $sharingSession, onDismiss: resumeDownloads) { session in
                RecentSharing(session: session, store: store)
                    .tint(accent).preferredColorScheme(preferredScheme)
            }
            .onChange(of: store.input) { _ in inputChanged = !store.busy; store.inputWarning = nil }
            .sheet(isPresented: $showBrowser, onDismiss: {
                manualBrowser = nil
                resumeDownloads()
            }) {
                if let manualBrowser { BrowserView(model: manualBrowser, store: store) }
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active { becameActive() }
                else if phase == .background { clipboardPreview = nil; editing = false; clipboard.suspendAutomaticCheck(); store.enteredBackground() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                // UIKit may finish activation after the scene callback, including
                // behind a presented settings, preview or sharing sheet.
                inspectForegroundClipboard()
            }
            .onChange(of: store.busy) { busy in if busy { inputChanged = false; editing = false } else { resumeDownloads() } }
            .onChange(of: store.status) { _ in copiedDiagnostics = false; if store.isError { inputChanged = false } }
            .onChange(of: store.diagnostics) { _ in copiedDiagnostics = false }
            .onChange(of: store.resavePrompt?.id) { _ in
                #if DEBUG && targetEnvironment(simulator)
                if let prompt = store.resavePrompt, ProcessInfo.processInfo.arguments.contains("--test-confirm-resave") {
                    store.confirmResave(prompt)
                    return
                }
                #endif
                if store.resavePrompt == nil { resumeDownloads() }
            }
            .alert("重新下载到 App？", isPresented: Binding(get: { store.resavePrompt != nil }, set: { if !$0 { store.resavePrompt = nil } }), presenting: store.resavePrompt) { prompt in
                Button("取消", role: .cancel) { store.resavePrompt = nil }
                Button("重新下载") { store.confirmResave(prompt) }
            } message: { prompt in Text(prompt.message) }
            .task {
                LiveAlbumMovie.clearLegacySelection()
                if scenePhase == .active { becameActive() }
            }
            .onOpenURL { url in
                guard url.scheme == "doucun", url.host == "save",
                      let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value else { return }
                clipboard.suspendAutomaticCheck()
                store.receiveSingleLink(text, using: browser)
            }
        }.tint(accent).preferredColorScheme(preferredScheme)
    }

    private func acceptPaste(_ text: String) {
        clipboardPreview = nil
        clipboard.paste(text, into: store, browser: browser)
        if store.busy { editing = false }
    }

    private var keyboardSuggestion: some View {
        HStack {
            if let text = clipboardPreview {
                Button { acceptPaste(text) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "doc.on.clipboard").foregroundStyle(accent)
                        Text(text.replacingOccurrences(of: "\n", with: " "))
                            .font(.callout).lineLimit(1).truncationMode(.tail).foregroundStyle(.primary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityHint("填入剪贴板内容，识别到抖音或小红书链接时下载")
            }
            Spacer(minLength: 4)
            Button("完成") { editing = false }
        }
    }

    private var inputSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "link").foregroundStyle(editing ? accent : Color.secondary)
                    TextField("粘贴链接或分享文案", text: $store.input, axis: .vertical)
                        .lineLimit(1...3).font(.callout).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().accessibilityLabel("抖音或小红书分享链接")
                        .focused($editing)
                        .onChange(of: editing) { focused in
                            clipboardPreview = focused ? clipboard.keyboardPreview() : nil
                        }
                        .toolbar {
                            ToolbarItemGroup(placement: .keyboard) {
                                keyboardSuggestion
                            }
                        }
                    if store.input.isEmpty {
                        PasteButton(payloadType: String.self) { strings in
                            acceptPaste(strings.joined(separator: " "))
                        }
                        .labelStyle(.titleOnly).buttonBorderShape(.capsule).controlSize(.small)
                        .tint(palette.accent(.light))
                        // 原生粘贴控件使用系统正文字号，等比缩放以保留系统粘贴授权。
                        .scaleEffect(homeLabelSize / pasteBaseSize, anchor: .trailing)
                    } else {
                        Button { store.input = ""; editing = true } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                        }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清空链接")
                    }
                }.disabled(store.busy || clipboard.checking || store.waitingToResume)
                    .padding(.leading, 18).padding(.trailing, 8).padding(.vertical, 4)
                    .frame(minHeight: 52)
                    .background(scheme == .dark ? Color(uiColor: .secondarySystemGroupedBackground) : .white, in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(editing ? accent : .clear, lineWidth: 1.5).allowsHitTesting(false)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: editing)
                if let warning = store.inputWarning {
                    Label(warning, systemImage: "exclamationmark.circle").font(.footnote)
                }
                FeatureGrid {
                    Button {
                        editing = false
                        clipboard.manualSave(store: store, browser: browser)
                    } label: {
                        HomeActionCard(download: true, palette: palette)
                    }
                    .disabled(store.busy || clipboard.checking || store.waitingToResume)
                    .accessibilityIdentifier("save-to-photos")
                    Group {
                        Button { editing = false; openSharing(selecting: true) } label: {
                            HomeActionCard(download: false, palette: palette)
                        }
                        .disabled(store.recent.entries.isEmpty)
                        .accessibilityHint("打开全部保存项目，自由选择")
                    }
                }
                if store.busy || clipboard.checking {
                    Group {
                        if store.busy && store.stage == .downloading {
                            DownloadAction(downloader: store.downloader)
                        } else {
                            HStack {
                                ProgressView().tint(.white)
                                Text(clipboard.checking ? "检查剪贴板" : store.stage.rawValue)
                            }
                        }
                    }
                    .font(.subheadline.weight(.medium)).foregroundStyle(palette.foreground)
                    .frame(maxWidth: .infinity, minHeight: 44).background(palette.button, in: Capsule())
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.stage)
                }
                if store.busy { SaveStageProgress(stage: store.stage) }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } footer: {
            if store.inputWarning == nil && !store.busy && !store.isError && !clipboard.checking && !success && store.input.isEmpty && !clipboard.hint.isEmpty {
                Text(clipboard.hint).font(.caption)
            }
        }
    }

    private var settings: some View {
        NavigationStack {
            VStack(spacing: 0) {
                DouCunMasthead {
                    Button("完成") { showSettings = false }.frame(minHeight: 44).padding(.trailing, 6)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("设置").font(.headline).padding(.leading, 8).accessibilityAddTraits(.isHeader)
                        FeatureGrid {
                            ForEach(SettingsTopic.allCases) { topic in
                                NavigationLink(value: topic) {
                                    FeatureCard(symbol: topic.symbol, title: topic.rawValue,
                                                detail: topic == .appearance ? palette.displayName + " · 主题色" : topic.summary)
                                }
                            }
                        }
                        VStack(spacing: 5) {
#if DOUCUN_COMPAT
                            Text("DouCun 4.3.2 · Build 104.1 · 兼容版")
#else
                            Text("DouCun 4.3.2 · Build 104")
#endif
                            Text(verbatim: "版权所有@lokmir")
                        }.font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    .padding(20).frame(maxWidth: 680)
                }
            }
            .background(ThemeWash())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: SettingsTopic.self) { topic in
                if topic == .guide {
                    DouCunGuide()
                        .navigationTitle(topic.rawValue).navigationBarTitleDisplayMode(.inline)
                        .toolbar(.visible, for: .navigationBar)
                        .toolbar { Button("完成") { showSettings = false } }
                } else {
                    settingsDetail(topic)
                }
            }
        }.tint(accent).preferredColorScheme(preferredScheme)
    }

    private func settingsDetail(_ topic: SettingsTopic) -> some View {
        Form {
            switch topic {
            case .saving:
                Section {
                    Toggle(isOn: $autoAlbumMedia) { SettingLabel("图片和视频自动存入手机相册", "photo.on.rectangle") }
                } footer: {
                    Text("开启后，下载或重新下载时会逐项将图片和视频存入相册。关闭后仅存入 App。已有缓存可在分享页手动保存。")
                }.disabled(store.busy)
                Section {
                    Toggle(isOn: $preferLive) { SettingLabel("优先保存实况照片", "livephoto") }
                } footer: {
                    Text("优先保存为实况照片。最多尝试 3 次，最后一次可能无声。配对失败时分开保留已取得的原图和动态视频。只有静态图时会显示静态数量。")
                }.disabled(store.busy)
                LiveMovieSettings().disabled(store.busy)
            case .appearance:
                Section {
                    AppearanceMenus(appearance: $appearance, palette: $palette)
                }
            case .history:
                cacheSettings
            case .diagnostics:
                DiagnosticsSection(journal: store.journal)
            case .guide: EmptyView()
            case .privacy:
                privacySection
                Section {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        HStack {
                            SettingLabel("设置软件权限", "gearshape")
                            Spacer()
                            Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("open-app-permissions")
                    .accessibilityHint("打开系统设置中的 DouCun 页面")
                } footer: {
                    Text("请将照片改成:完全访问,从其他App粘贴改为:允许")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .scrollContentBackground(.hidden).background(ThemeWash())
        .navigationTitle(topic.rawValue).navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar { Button("完成") { showSettings = false } }
        .tint(accent)
    }

    private func openSharing(selecting: Bool = false) {
        sharingSession = store.recent.sharingSession(selecting: selecting)
    }

    @State private var clearWaiting = false

    private var downloadQueueSection: some View {
        Section {
            if !store.queueWarning.isEmpty { Text(store.queueWarning).font(.footnote) }
            DisclosureGroup {
                ForEach(store.downloads.waiting, id: \.self) { queueItem($0, failed: false) }
                ForEach(store.downloads.failed, id: \.self) { queueItem($0, failed: true) }
                if !store.downloads.failed.isEmpty {
                    Button("重试失败项") { store.retryDownloads(using: browser) }
                }
                if !store.downloads.waiting.isEmpty {
                    Button("清空等待项", role: .destructive) { clearWaiting = true }
                        .confirmationDialog("清空所有等待项？当前下载和缓存不受影响。", isPresented: $clearWaiting, titleVisibility: .visible) {
                            Button("清空等待项", role: .destructive) { store.clearWaitingDownloads() }
                        }
                }
            } label: {
                HStack {
                    Label("下载队列", systemImage: "list.number")
                    Spacer()
                    Text("等待 \(store.downloads.waiting.count) 条")
                }.font(.subheadline)
            }
        }
    }

    private func queueItem(_ url: URL, failed: Bool) -> some View {
        HStack {
            Text(failed ? "失败" : "等待").foregroundStyle(.secondary)
            Text(AlbumSavePolicy.workID(from: url) ?? url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("移除", role: .destructive) { store.removeDownload(url) }.buttonStyle(.borderless)
        }.font(.footnote)
    }

    private var cacheSettings: some View {
        Section {
            Toggle(isOn: $historyEnabled) { SettingLabel("首页显示作品库", "photo.on.rectangle") }
            Picker("缓存保留时间", selection: Binding(get: { cacheDays }, set: { value in
                if value < cacheDays { cacheChange = .days(value) }
                else { cacheDays = value; store.refreshCache() }
            })) {
                ForEach([30, 15, 7], id: \.self) { Text("\($0) 天").tag($0) }
            }
            Picker("缓存上限", selection: Binding(get: { cacheGB }, set: { value in
                if value < cacheGB { cacheChange = .limit(value) }
                else { cacheGB = value; store.refreshCache() }
            })) {
                ForEach([1, 5, 10], id: \.self) { Text("\($0) GB").tag($0) }
            }
            LabeledContent("缓存占用", value: String(format: "%.2f MB", Double(store.cacheBytes) / 1_000_000))
            Button("清除记录与缓存", role: .destructive) { cacheChange = .clearHistory }
            if !store.historyWarning.isEmpty { Text(store.historyWarning).foregroundStyle(.secondary) }
        } header: { Text("本机缓存") } footer: {
            Text("首页最多显示 12 组，全部记录不限制作品数量。关闭显示只隐藏首页预览。App 缓存到期或超出上限时从最早的文件开始清理。要长期保留，请在分享页选中作品，点保存图标。分享临时文件单独清理。")
        }
        .disabled(store.busy)
        .onAppear { store.refreshCache() }
        .alert(item: $cacheChange) { change in
            Alert(title: Text(change.title), message: Text(change.message),
                  primaryButton: .destructive(Text("确认清除")) {
                guard !store.busy else { return }
                switch change {
                case .days(let days): cacheDays = days; store.refreshCache()
                case .limit(let size): cacheGB = size; store.refreshCache()
                case .clearHistory: store.refreshCache(clearHistory: true)
                }
            }, secondaryButton: .cancel(Text("取消")))
        }
    }

    @State private var deletionPlan: DownloadRemoval.Plan?
    @State private var deletionNotice = ""
    @State private var confirmingDeletion = false
    @State private var showDeletionNotice = false

    private var deleteDownloadsSection: some View {
        Section {
            Button(role: .destructive) {
                editing = false
                Task { @MainActor in
                    do {
                        deletionPlan = try await store.reviewDownloads()
                        confirmingDeletion = true
                    } catch {
                        deletionNotice = error.localizedDescription
                        showDeletionNotice = true
                    }
                }
            } label: {
                HStack {
                    if store.removingDownloads { ProgressView() }
                    RemovalTitle()
                }
                .font(.system(size: homeLabelSize, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(store.busy || store.hasPendingSave || clipboard.checking)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } footer: {
            Text("同时删除 App 缓存和手机相册中的下载内容")
                .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        }
    }

    private var recentSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Button { editing = false; openSharing() } label: {
                    recentTitle
                    .offset(x: 8 / displayScale + 1 - recentInkInset)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).textCase(nil).accessibilityLabel("作品库")
                .accessibilityHint("浏览作品库，点选择可多选")
                if store.recent.entries.isEmpty {
                    Label("保存后，作品封面会出现在这里", systemImage: "photo.on.rectangle.angled")
                        .allowsHitTesting(false)
                        .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 12)
                } else {
                    RecentRow(entries: store.recent.homeCovers, selected: nil) { item in
                        videoPreview = item
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 12)
            // Keep the library target behind the tiles so a preview tap cannot also open the list.
            .background {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .onTapGesture { editing = false; openSharing() }
                    .accessibilityHidden(true)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private var statusSection: some View {
        Section {
            if store.isError && !store.busy {
                VStack(alignment: .leading, spacing: 6) {
                    Label { Text(errorSummary) } icon: { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange) }
                        .font(.subheadline.weight(.medium))
                    if !store.photoOutcome.isEmpty { Text(store.photoOutcome).font(.footnote).foregroundStyle(.secondary) }
                }
            } else if success {
                VStack(alignment: .leading, spacing: 6) {
                    SaveConfirmation(message: AlbumSavePolicy.saveMessage(
                        saved: store.savedThisOperation, exported: store.exportedItems))
                    if !store.albumWarning.isEmpty {
                        Label(store.albumWarning, systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    if !store.photoOutcome.isEmpty {
                        Text(store.photoOutcome).font(.footnote).foregroundStyle(.secondary)
                    }
                    if preferLive && store.staticCount > 0 && store.livePhotoSavedCount == 0 && store.animatedCount == 0 && store.motionVideoCount == 0 {
                        Text("本次未取得可配对的动态片段，已保存静态照片。").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if !store.busy {
                Text(store.status).font(.subheadline).foregroundStyle(.secondary)
            }
            if store.busy {
                if let progress = store.batchProgress { Text(progress).font(.subheadline.weight(.medium)) }
                if store.stage == .downloading { TransferProgress(downloader: store.downloader) }
                Button("暂停保存") { store.pauseCurrentSave() }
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
            if store.canRetryCurrentSave {
                Button {
                    clipboard.suspendAutomaticCheck()
                    store.retryCurrentSave(using: browser)
                } label: { Label("重新尝试", systemImage: "arrow.clockwise") }
                .accessibilityIdentifier("retry-current-save")
            }
            if store.needsManualWeb && !store.busy {
                Button { openBrowser() } label: { Label("打开网页手动处理", systemImage: "safari") }.buttonStyle(.bordered)
            }
            if showTechnicalDetails && !store.busy && (store.isError || !store.diagnostics.isEmpty) {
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
        if store.failedItems.count == 1, store.savedThisOperation == 0,
           store.failedItems.values.first?.contains("unsafeDestination") == true {
            return "下载跳转未通过安全检查，请重新解析作品后重试"
        }
        if !store.failedItems.isEmpty { return "已保存 \(store.savedThisOperation) 项，\(store.failedItems.count) 项下载或保存失败" }
        if store.staticFallbackCount > 0 { return store.motionVideoCount > 0 ? "已分别保留图片和动态视频，可重试实况" : "静态图片已保留，部分实况照片可重试" }
        if store.mediaAvailabilityWarning?.contains("实况动态未取得") == true {
            return "部分图片未取得实况片段，可重试。"
        }
        if store.motionInspectionIncomplete || store.mediaAvailabilityWarning != nil { return "部分媒体未获取完整，请重试" }
        if store.needsManualWeb { return "暂时无法解析，可打开网页手动处理" }
        if store.status.contains("HTTP") || store.status.contains("://") || store.status.count > 90 { return showTechnicalDetails ? "暂时无法保存，请查看技术详情" : "暂时无法保存，请稍后重试" }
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
                    CenteredSaveLabel(title: !store.failedItems.isEmpty || !store.liveFallbackKeys.isEmpty ? "重试未完成项目" : "下载到 App", systemImage: "photo.on.rectangle")
                        .padding(.vertical, 6)
                }.buttonStyle(.borderedProminent).frame(maxWidth: .infinity).disabled(store.busy)
                Text(store.allCurrentItemsSaved ? "已保存的项目会自动跳过。手动下载时可确认重新下载。" : "保存未完成时，可点上方按钮重试；只补完未完成的项目。")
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
            Text("下载内容保留在 App，也可在分享页手动存入相册。")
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
                } else if preferLive && (store.liveFallbackKeys.contains(key) || (candidate.hasPairedVideo && store.cached(key) != nil && store.cached(key)?.live != true)) {
                    Label("已保留静态图，实况可重试", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                } else if store.cached(key)?.live == true {
                    Label("实况配对已缓存", systemImage: "livephoto").font(.caption).foregroundStyle(accent)
                } else if store.cached(key) != nil {
                    Label("已下载到 App", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(accent)
                } else {
                    Text("等待保存 / 可手动重试").font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    clipboard.suspendAutomaticCheck()
                    store.saveCandidateToAlbum(candidate, using: browser)
                } label: {
                    Label(store.failedItems[key] != nil || store.liveFallbackKeys.contains(key) ? "重试这一项" :
                          (candidate.kind == .image ? "下载这张到 App" : "下载到 App"), systemImage: "photo.badge.plus")
                }
                    .font(.caption).buttonStyle(.bordered).disabled(store.busy)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 4)
    }

    private var privacySection: some View {
        Section {
            DisclosureGroup(isExpanded: $privacyExpanded) {
                Text("返回前台时按设置自动检查抖音或小红书链接。点输入框会预览剪贴板文字，点选后填入，单条抖音或小红书作品链接会开始下载。iOS 可能要求粘贴授权，首次保存需允许添加照片。不会绕过系统授权或网页验证码。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("下载的完整媒体、封面与记录保存在本机。图片和视频自动存入手机相册时申请添加权限。手动保存到本地相册时申请读写权限，核实已导出的项目，只补存缺少的文件。旧记录没有缓存，预览或分享时可能需要读取相册原件。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("已缓存的项目会自动跳过，过期或清除后可以重新下载。")
                    .font(.caption).foregroundStyle(.secondary)
                Button { browserAfterSettings = true; showSettings = false } label: { Label("手动网页处理（仅在需要时）", systemImage: "safari") }.disabled(store.busy)
                Button("清空网页会话") { clipboard.suspendAutomaticCheck(); store.clearSession(); browser.clearSession() }.disabled(store.busy)
                Text("保存期间可以切换 App；iOS 允许的后台时间内会继续下载到 App。系统要求暂停时保留进度，返回后自动继续。等待和失败的作品链接仅保存在本机，可以从首页下载队列移除。当前未完成任务仅在本机临时记录作品链接和项目编号，不保存登录 Cookie，系统后台下载会暂存媒体请求，完成或主动取消后清理任务；过期记录会在下次打开时清理。强制退出或系统限制可能中断后台执行。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("一次保存一个作品，图集中的图片与视频会一起处理。手动暂停后需要手动继续。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("实况需网页提供真实动态片段，兼容转换最多保留 3 秒动态；独立视频保持完整长度。分享扩展与主应用使用共享链接时，需要签名包含同一 App Group；未配置时可通过分享页的复制按钮返回保存。")
                    .font(.caption).foregroundStyle(.secondary)
            } label: { SettingLabel("使用与隐私", "hand.raised") }
            .accessibilityIdentifier("usage-and-privacy")
        }
    }

    private func becameActive() {
        Task { await AlbumWriter.shared.organize() }
        store.refreshCache()
        let continuing = store.enteredForeground(using: browser)
        if !continuing && runDebugStartIfRequested() { return }
        inspectForegroundClipboard()
    }

    private func inspectForegroundClipboard() {
        guard !debugHasManualStart else { return }
        resumeDownloads()
        clipboard.considerAutomaticSave(store: store, browser: browser)
    }

    private func resumeDownloads() {
        guard scenePhase == .active, !debugHasManualStart else { return }
        store.runNextDownload(using: browser)
    }

    private func openBrowser() {
        guard !store.busy else { return }
        if store.preparePage(), let url = store.pageURL {
            let manual = browser.manualWindow(revision: store.cookieRevision)
            manual.open(url, revision: store.cookieRevision)
            manualBrowser = manual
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

private struct LiveMovieSettings: View {
    @AppStorage("liveMovie") private var enabled = true
    var body: some View {
        Section {
            Toggle("额外保存实况合集视频", isOn: $enabled)
        } footer: {
            Text("开启优先保存实况后，两张及以上小红书实况会按顺序额外生成一个静音视频。")
        }
    }
}
