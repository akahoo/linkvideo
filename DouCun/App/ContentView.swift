import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var store = AppServices.shared.store
    @StateObject private var browser = AppServices.shared.browser
    @StateObject private var clipboard = ClipboardController()
    @AppStorage("autoSaveCopiedLinks") private var automaticSaving = true
    @AppStorage("completionAlerts") private var completionAlerts = true
    @AppStorage("liveProgress") private var liveProgress = true
    @AppStorage("systemDownloads") private var systemDownloads = true
    @State private var deniedAlerts = false
    @State private var showBrowser = false
    @State private var privacyExpanded = true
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
    @State private var videoPreview: RecentSaves.Entry?
    @State private var sharingSession: RecentSaves.SharingSession?
    // Reversible presentation flags. Keep both workflows and their data intact.
    @AppStorage("showHomeTechnicalDetails") private var showTechnicalDetails = false
    @AppStorage("showHomeWorkDetails") private var showWorkDetails = false
    @State private var confirmClear = false
    @State private var inputChanged = false
    @FocusState private var editing: Bool

    private var preferredScheme: ColorScheme? { appearance == 1 ? .light : appearance == 2 ? .dark : nil }
    private var accent: Color { palette.accent(preferredScheme ?? scheme) }
    private var success: Bool {
        store.inputWarning == nil && !inputChanged && !store.busy && !store.isError && store.stage == .completed && store.savedThisOperation > 0
    }
    private var automaticContextAllowed: Bool { !showSettings && !browserAfterSettings && videoPreview == nil && sharingSession == nil && !showBrowser && !store.userPaused && store.resavePrompt == nil }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                DouCunMasthead {
                    Button { clipboard.suspendAutomaticCheck(); showSettings = true } label: {
                        Image(systemName: "gearshape").font(.title3)
                            .foregroundStyle(Color.primary.opacity(0.72)).frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }.accessibilityLabel("设置")
                }
                List {
                    inputSection
                    if store.busy || store.waitingToResume || !store.backgroundSchedulingNotice.isEmpty || (store.inputWarning == nil && !inputChanged && (store.isError || store.stage != .ready || (showTechnicalDetails && !store.diagnostics.isEmpty))) {
                        statusSection
                    }
                    if !store.historyWarning.isEmpty {
                        Text(store.historyWarning).font(.footnote).foregroundStyle(.secondary)
                    }
                    if historyEnabled { recentSection }
                    if showWorkDetails && !store.albumCandidates.isEmpty && store.inputWarning == nil && !store.busy && !inputChanged { resultSection }
                    Text(verbatim: "版权所有@lokmir")
                        .font(.caption2).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollContentBackground(.hidden)
            }
            .background(ThemeWash())
            .overlayPreferenceValue(CoverPreviewKey.self) { CoverPreview(data: $0) }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showSettings, onDismiss: {
                if browserAfterSettings {
                    browserAfterSettings = false
                    openBrowser()
                    if !showBrowser { resumePendingClipboard() }
                } else { resumePendingClipboard() }
            }) { settings }
            .sheet(item: $videoPreview, onDismiss: resumePendingClipboard) { RecentVideoPreview(entry: $0) }
            .sheet(item: $sharingSession, onDismiss: resumePendingClipboard) { session in
                RecentSharing(session: session)
                    .tint(accent).preferredColorScheme(preferredScheme)
            }
            .onChange(of: store.input) { _ in inputChanged = !store.busy; store.inputWarning = nil }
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
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "link").foregroundStyle(editing ? accent : Color.secondary)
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
                    .frame(minHeight: 52)
                    .background(scheme == .dark ? Color(uiColor: .secondarySystemGroupedBackground) : .white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(editing ? accent : .clear, lineWidth: 1.5).allowsHitTesting(false)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: editing)
                if let warning = store.inputWarning {
                    Label(warning, systemImage: "exclamationmark.circle").font(.footnote)
                }
                FeatureGrid(single: !historyEnabled) {
                    Button {
                        editing = false
                        clipboard.manualSave(store: store, browser: browser)
                    } label: {
                        FeatureCard(symbol: "square.and.arrow.down", title: "保存到相册",
                                    detail: "保存视频、图集和实况照片")
                    }
                    .disabled(store.busy || clipboard.checking || store.waitingToResume)
                    .accessibilityIdentifier("save-to-photos")
                    if historyEnabled {
                        Button { editing = false; openSharing() } label: {
                            FeatureCard(symbol: "paperplane", title: "分享",
                                        detail: store.recent.entries.isEmpty ? "保存作品后即可分享" : "选择原文件或发送到微信")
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
                    .font(.subheadline.weight(.medium)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 44).background(palette.button, in: Capsule())
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.stage)
                }
                if store.busy { SaveStageProgress(stage: store.stage) }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } footer: {
            if store.inputWarning == nil && !store.busy && !store.isError && !clipboard.checking && !success && automaticSaving && store.input.isEmpty {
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
                                                detail: topic == .appearance ? palette.rawValue + " · 显示与触感" : topic.summary)
                                }
                            }
                        }
                        VStack(spacing: 5) {
                            Text("DouCun 3.2.3 · Build 40")
                            Text(verbatim: "版权所有@lokmir")
                        }.font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    .padding(20).frame(maxWidth: 680)
                }
            }
            .background(ThemeWash())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: SettingsTopic.self) { topic in
                settingsDetail(topic)
            }
        }.tint(accent).preferredColorScheme(preferredScheme)
    }

    private func settingsDetail(_ topic: SettingsTopic) -> some View {
        Form {
            switch topic {
            case .saving:
                Section {
                    Toggle(isOn: $automaticSaving) { SettingLabel("回到 App 时自动保存", "arrow.down.to.line") }
                    Toggle(isOn: $askAgain) { SettingLabel("重复保存提醒", "bell") }
                } footer: {
                    Text("关闭重复提醒后，已保存的项目将直接跳过。")
                }.disabled(store.busy)
                Section {
                    Toggle(isOn: $systemDownloads) { SettingLabel("后台下载", "arrow.down.circle") }
                    if #available(iOS 16.1, *) {
                        Toggle(isOn: $liveProgress) { SettingLabel("锁屏与灵动岛进度", "timer") }
                    }
                    Toggle(isOn: $completionAlerts) { SettingLabel("保存完成通知", "bell.badge") }
                        .onChange(of: completionAlerts) { enabled in
                            if enabled { Task { deniedAlerts = !(await SaveFeedback.requestAlerts()) } }
                        }
                    if deniedAlerts && completionAlerts {
                        Button("在系统设置中允许通知") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    }
                } header: { Text("下载与提醒") } footer: {
                    Text("支持的媒体直链可在锁屏后继续传输。系统决定后台运行时间和实时活动更新频率。保存到相册后发送通知。")
                }.disabled(store.busy)
            case .live:
                Section {
                    Toggle(isOn: $preferLive) { SettingLabel("优先保存实况照片", "livephoto") }
                } footer: {
                    Text("优先保存为实况照片。配对失败时尝试将动态片段存为视频。只有静态图时会显示静态数量。")
                }.disabled(store.busy)
            case .appearance:
                Section {
                    AppearanceMenus(appearance: $appearance, palette: $palette)
                    Toggle(isOn: $haptics) { SettingLabel("保存与选择触感反馈", "waveform") }
                }
            case .history:
                Section {
                    Toggle(isOn: $historyEnabled) { SettingLabel("显示最近保存", "photo.on.rectangle") }
                        .onChange(of: historyEnabled) { enabled in if !enabled { store.clearHistory() } }
                    Button(role: .destructive) { confirmClear = true } label: { Label("清空最近记录与封面", systemImage: "trash") }
                        .disabled(store.recent.entries.isEmpty && store.historyWarning.isEmpty)
                        .confirmationDialog("清空最近保存？", isPresented: $confirmClear, titleVisibility: .visible) {
                            Button("清空记录", role: .destructive) { store.clearHistory() }
                        } message: { Text("相册内容和防重复记录会保留。") }
                    if !store.historyWarning.isEmpty { Text(store.historyWarning).foregroundStyle(.secondary) }
                } header: { Text("本机缓存") } footer: {
                    Text("仅在本机缓存最近 20 个作品的缩略图与保存信息。关闭后清空缓存，不影响相册和防重复记录。")
                }.disabled(store.busy)
            case .diagnostics:
                DiagnosticsSection(journal: store.journal)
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

    private func openSharing(_ cover: RecentSaves.Entry? = nil) {
        clipboard.suspendAutomaticCheck()
        sharingSession = store.recent.sharingSession(for: cover)
    }

    private var recentSection: some View {
        Section {
            if store.recent.entries.isEmpty {
                Label("保存后，作品封面会出现在这里", systemImage: "photo.on.rectangle.angled")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 12)
            } else {
                RecentRow(entries: store.recent.homeCovers, selected: nil, play: { item in
                    clipboard.suspendAutomaticCheck()
                    videoPreview = item
                }) { openSharing($0) }
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        } header: {
            Text("最近保存").font(.headline).foregroundStyle(Color.primary)
                .textCase(nil).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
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
                    SaveConfirmation(count: store.savedThisOperation)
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
        if store.staticFallbackCount > 0 { return "静态图片已保留，部分实况照片可重试" }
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
                    Label("已保存到相册", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(accent)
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
            DisclosureGroup(isExpanded: $privacyExpanded) {
                Text("只在 App 前台检查剪贴板中的链接；非抖音内容不展示、不保存。iOS 可能要求粘贴授权，首次保存需允许添加照片。不会绕过系统授权或网页验证码。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("原始下载文件在处理后清理。最近保存仅缓存缩略图、相册标识、作品与项目编号、媒体类型、时长和保存时间。仅在长按预览视频或分享时申请读取相应原件。可在设置中关闭并清空。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("防重只依据本 App 最近 5000 项保存成功记录，不读取相册；不能判断你是否后来删除了照片。旧版本保存过的内容不在新记录中，首次使用可能再次保存。")
                    .font(.caption).foregroundStyle(.secondary)
                Button { browserAfterSettings = true; showSettings = false } label: { Label("手动网页处理（仅在需要时）", systemImage: "safari") }.disabled(store.busy)
                Button("清空网页会话") { clipboard.suspendAutomaticCheck(); store.clearSession(); browser.clearSession() }.disabled(store.busy)
                Text("保存期间可以切换 App；iOS 允许的后台时间内会继续下载并写入相册。系统要求暂停时保留进度，返回后自动继续。未完成任务仅在本机临时记录作品链接和项目编号，不保存登录 Cookie，系统后台下载会暂存媒体请求，完成或主动取消后清理任务；过期记录会在下次打开时清理。强制退出或系统限制可能中断后台执行。")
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
