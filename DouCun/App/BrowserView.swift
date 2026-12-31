import SwiftUI

struct PageUnavailable: LocalizedError {
    let errorDescription: String?
}
@preconcurrency import WebKit

struct BrowserSnapshot {
    let candidates: [VideoCandidate]
    let page: URL
    let title: String?
    let cookies: [HTTPCookie]
    let diagnostic: String?
    let hasStructuredImages: Bool
    let hasStructuredAlbum: Bool
    let workResponsePending: Bool
    let hasCapturedWorkResponse: Bool
}

@MainActor
final class BrowserModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    private(set) var webView: WKWebView
    @Published private(set) var message = "图集请打开并滑动图片，视频请先播放，再点“检测图片/视频”。"
    @Published private(set) var detecting = false
    @Published private(set) var displayedHost = "作品网页"
    @Published private(set) var isAutomaticallyResolving = false
    private var loadedURL: URL?
    private var sessionRevision = -1
    private var navigationGeneration = 0
    private var gate = ResolutionTicketGate()
    private var automaticCompletion: CheckedContinuation<BrowserSnapshot, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var manualTask: Task<Void, Never>?
    private var manualID: UUID?
    private var expectedWorkID: String?
    private var lastAutomaticDiagnostic: String?
    private(set) var probeSummary = "尚未收到网页数据"
    private var automaticTimeout: UInt64 {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--test-auto-timeout") { return 1_000_000 }
        #endif
        return 45_000_000_000
    }

    override init() {
        webView = Self.makeWebView()
        super.init()
        configureDelegates()
    }

    private init(session: WKWebsiteDataStore, revision: Int) {
        webView = Self.makeWebView(dataStore: session)
        super.init()
        sessionRevision = revision
        configureDelegates()
    }

    /// A foreground clipboard job can replace the resolver view without closing
    /// the visible manual page. Keep the same nonpersistent website session.
    func manualWindow(revision: Int) -> BrowserModel {
        prepareSession(revision: revision)
        return BrowserModel(session: webView.configuration.websiteDataStore, revision: revision)
    }

    private static func makeWebView(dataStore: WKWebsiteDataStore? = nil) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore ?? .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        if let resource = Bundle.main.url(forResource: "MediaCapture", withExtension: "js"),
           let script = try? String(contentsOf: resource, encoding: .utf8) {
            configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        // A real mobile viewport for page scripts; automatic resolution does not present this view.
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 780), configuration: configuration)
        view.customUserAgent = ShareLink.mobileUserAgent
        view.allowsBackForwardNavigationGestures = true
        return view
    }

    private func configureDelegates() { webView.navigationDelegate = self; webView.uiDelegate = self }

    /// Release the page and its timers. Keep only the ephemeral cookie store when appropriate.
    private func resetWebView(keepingCookies: Bool) {
        let dataStore = keepingCookies ? webView.configuration.websiteDataStore : nil
        navigationGeneration += 1
        webView.stopLoading(); webView.navigationDelegate = nil; webView.uiDelegate = nil
        webView = Self.makeWebView(dataStore: dataStore); configureDelegates()
        loadedURL = nil
    }

    func clearSession() {
        cancelAutomaticResolution()
        stopManualDetection()
        resetWebView(keepingCookies: false)
        sessionRevision = -1; displayedHost = "作品网页"
        message = "已创建新的空白网页会话。"
    }

    private func prepareSession(revision: Int) {
        if sessionRevision != revision {
            resetWebView(keepingCookies: false)
            sessionRevision = revision
        }
    }

    func open(_ url: URL, revision: Int) {
        guard ShareLink.isAllowedPage(url) else { return }
        cancelAutomaticResolution()
        stopManualDetection()
        prepareSession(revision: revision)
        if loadedURL == nil || (loadedURL != url && webView.url != url) { load(url) }
    }

    private func load(_ url: URL) {
        loadedURL = url
        webView.customUserAgent = ShareLink.isXHS(url) ? nil : ShareLink.mobileUserAgent
        var request = URLRequest(url: url)
        if isAutomaticallyResolving { request.cachePolicy = .reloadIgnoringLocalCacheData }
        webView.load(request)
    }

    func openWorkPage() {
        if let current = webView.url, (current.pathComponents.contains("slides") || ShareLink.isXHS(current)), ShareLink.isAllowedPage(current) {
            webView.reload()
            return
        }
        guard let current = webView.url ?? loadedURL, let canonical = VideoStore.canonicalWorkURL(from: current) else {
            message = "请先等待分享链接跳转到具体作品。"; return
        }
        load(canonical)
    }

    /// Runs only while the owning app is active. No browser sheet, no automatic login or challenge solving.
    func resolveAutomatically(_ url: URL, revision: Int) async throws -> BrowserSnapshot {
        guard ShareLink.isAllowedPage(url) else { throw DouCunError.unsafeURL }
        cancelAutomaticResolution()
        stopManualDetection()
        // Every automatic request gets a fresh view identity, even after a manual navigation.
        // Preserve only the matching ephemeral session, never an old page's pending callbacks.
        resetWebView(keepingCookies: sessionRevision == revision)
        sessionRevision = revision
        let token = gate.begin()
        expectedWorkID = Self.workID(url)
        lastAutomaticDiagnostic = nil
        probeSummary = "尚未收到网页数据"
        return try await withTaskCancellationHandler {
            do { try Task.checkCancellation() }
            catch { _ = gate.finish(token); throw error }
            return try await withCheckedThrowingContinuation { continuation in
                automaticCompletion = continuation
                isAutomaticallyResolving = true
                message = "正在自动加载公开作品页…"
                timeoutTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do { try await Task.sleep(nanoseconds: self.automaticTimeout) }
                    catch { return }
                    guard self.gate.isCurrent(token) else { return }
                    self.finishAutomatic(.failure(self.manualRequiredError(timeout: true)), token: token)
                }
                load(url)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelAutomaticResolution(token: token) }
        }
    }

    func cancelAutomaticResolution() {
        if let token = gate.active { cancelAutomaticResolution(token: token) }
    }

    private func cancelAutomaticResolution(token: UUID) {
        guard gate.isCurrent(token) else { return }
        finishAutomatic(.failure(CancellationError()), token: token)
    }

    private func finishAutomatic(_ result: Result<BrowserSnapshot, Error>, token: UUID) {
        guard gate.finish(token) else { return }
        timeoutTask?.cancel(); timeoutTask = nil
        probeTask?.cancel(); probeTask = nil
        let continuation = automaticCompletion; automaticCompletion = nil
        isAutomaticallyResolving = false
        expectedWorkID = nil
        // Stop hidden page code, media and network activity after success, failure or cancellation.
        resetWebView(keepingCookies: true)
        continuation?.resume(with: result)
    }

    private func manualRequiredError(timeout: Bool) -> Error {
        let prefix = timeout ? "自动网页解析已超时。" : "自动网页解析暂未取得媒体。"
        let detail = lastAutomaticDiagnostic.map { "\n" + $0 } ?? ""
        return MediaOperationError(message: prefix + detail + "\n如页面要求登录、验证码或点击播放，请点“打开网页手动处理”；不会自动绕过验证。")
    }

    private static func workID(_ url: URL) -> String? {
        if ShareLink.isXHS(url) { return AlbumSavePolicy.workID(from: url) }
        if let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "modal_id" })?.value,
           query.count >= 10, query.allSatisfy(\.isNumber) { return query }
        let parts = url.pathComponents
        guard parts.contains(where: { ["video", "note", "slides"].contains($0) }),
              let id = parts.last, id.count >= 10, id.allSatisfy(\.isNumber) else { return nil }
        return id
    }

    private func snapshot() async throws -> BrowserSnapshot {
        let current = webView
        let generation = navigationGeneration
        guard let page = current.url, ShareLink.isAllowedPage(page) else { throw DouCunError.unsafeURL }
        guard let scriptURL = Bundle.main.url(forResource: "VideoProbe", withExtension: "js") else {
            throw MediaOperationError(message: "缺少网页检测脚本，请更新 App。")
        }
        let script = try String(contentsOf: scriptURL, encoding: .utf8)
        let value = try await current.evaluateJavaScript(script)
        try Task.checkCancellation()
        guard current === webView, generation == navigationGeneration, current.url == page else { throw CancellationError() }
        guard let result = value as? [String: Any] else { throw DouCunError.noVideo }
        let candidates = (result["candidates"] as? [[String: Any]] ?? []).prefix(60).compactMap { entry -> VideoCandidate? in
            let kind = MediaKind(rawValue: entry["kind"] as? String ?? "video") ?? .video
            guard let raw = entry["url"] as? String, let url = VideoParser.allowedURL(raw, kind: kind) else { return nil }
            let alternatives = (entry["alternativeURLs"] as? [String] ?? []).prefix(10).compactMap { VideoParser.allowedURL($0, kind: kind) }
            let index = entry["imageIndex"] as? Int
            let albumIndex = entry["albumIndex"] as? Int
            let motion = (entry["pairedVideoURLs"] as? [String] ?? []).prefix(8).compactMap { VideoParser.mediaURL($0) }
            return VideoCandidate(url: url, source: entry["source"] as? String ?? "网页媒体", kind: kind,
                                  imageIndex: kind == .image && (index ?? 0) > 0 ? index : nil,
                                  alternativeURLs: alternatives, pairedVideoURLs: motion,
                                  albumIndex: (albumIndex ?? 0) > 0 ? albumIndex : nil)
        }
        let cookies = await current.configuration.websiteDataStore.httpCookieStore.lvCookiesSnapshot()
        try Task.checkCancellation()
        guard current === webView, generation == navigationGeneration, current.url == page else { throw CancellationError() }
        var diagnostic = result["diagnostic"] as? String
        if candidates.isEmpty, result["hasBlob"] as? Bool == true, diagnostic == nil { diagnostic = "视频播放器使用 blob，未提供独立媒体文件。" }
        return BrowserSnapshot(candidates: candidates, page: page, title: result["title"] as? String,
                               cookies: cookies, diagnostic: diagnostic,
                                hasStructuredImages: result["hasStructuredImages"] as? Bool ?? false,
                                hasStructuredAlbum: result["hasStructuredAlbum"] as? Bool ?? (result["hasStructuredImages"] as? Bool ?? false),
                                workResponsePending: result["workResponsePending"] as? Bool ?? false,
                                hasCapturedWorkResponse: result["hasCapturedWorkResponse"] as? Bool ?? false)
    }

    private func scheduleAutomaticChecks(token: UUID) {
        probeTask?.cancel()
        let generation = navigationGeneration
        probeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Finite checks allow JS hydration, bounded independently by the 45-second deadline.
            var previousImageSignature: [[String]]?
            let delays: [UInt64] = [350_000_000, 1_000_000_000, 2_000_000_000, 3_000_000_000, 4_000_000_000, 5_000_000_000]
            for (checkIndex, delay) in delays.enumerated() {
                do { try await Task.sleep(nanoseconds: delay) }
                catch { return }
                guard self.gate.isCurrent(token), generation == self.navigationGeneration else { return }
                do {
                    let result = try await self.snapshot()
                    guard self.gate.isCurrent(token), generation == self.navigationGeneration else { return }
                    let capture = result.workResponsePending ? "等待中" : result.hasCapturedWorkResponse ? "已返回" : "未捕获"
                    let paired = result.candidates.filter(\.hasPairedVideo).count
                    self.probeSummary = "第 \(checkIndex+1) 次检测 · 接口\(capture) · 结构化图集 \(result.hasStructuredAlbum ? "是" : "否") · 候选 \(result.candidates.count) · 配对 \(paired)"
                    if let expected = self.expectedWorkID, Self.workID(result.page) != expected {
                        self.probeSummary += " · 作品编号不匹配"
                        self.lastAutomaticDiagnostic = "网页已跳转，未确认仍是原来的作品。"
                        continue
                    }
                    let items = result.candidates.filter { $0.kind == .image || $0.albumIndex != nil }
                    let isAlbumPage = result.page.pathComponents.contains(where: { ["note", "slides"].contains($0) })
                    if isAlbumPage || !items.isEmpty {
                        if result.workResponsePending || (!result.hasCapturedWorkResponse && !items.contains(where: \.hasPairedVideo) && checkIndex < 2) {
                            previousImageSignature = nil
                            self.lastAutomaticDiagnostic = "作品媒体接口仍在补全，等待每张图片可能的动态片段。"
                            continue
                        }
                        guard result.hasStructuredAlbum else {
                            previousImageSignature = nil
                            self.lastAutomaticDiagnostic = "当前只有图片预览，正在等待作品数据和可能的实况片段；可手动打开网页继续检查。"
                            continue
                        }
                        let signature = items.map(\.inspectionIdentity)
                        guard previousImageSignature == signature else {
                            previousImageSignature = signature
                            continue
                        }
                    }
                    if !result.candidates.isEmpty {
                        self.finishAutomatic(.success(result), token: token)
                        return
                    }
                    if let diagnostic = result.diagnostic, !diagnostic.isEmpty {
                        self.lastAutomaticDiagnostic = diagnostic
                        if checkIndex >= 3, diagnostic.contains("页面当前显示"),
                           ["已删除","作品不存在","暂无权限观看","安全验证","验证码"].contains(where: diagnostic.contains) {
                            let message = diagnostic.contains("验证") ? "请回原平台完成验证后重试。" : "作品已删除或不可访问。"
                            self.finishAutomatic(.failure(PageUnavailable(errorDescription: message)), token: token)
                            return
                        }
                    }
                } catch is CancellationError { return }
                catch {
                    guard self.gate.isCurrent(token) else { return }
                    self.probeSummary = "第 \(checkIndex+1) 次检测异常 · " + FailureLog.Trace.code(error)
                    self.lastAutomaticDiagnostic = "网页检测：\(error.localizedDescription)"
                }
            }
            guard self.gate.isCurrent(token), generation == self.navigationGeneration else { return }
            self.finishAutomatic(.failure(self.manualRequiredError(timeout: false)), token: token)
        }
    }

    func detect(into store: VideoStore) {
        guard !detecting, !isAutomaticallyResolving else { return }
        let id = UUID(); manualID = id; detecting = true
        manualTask = Task { @MainActor [weak self, weak store] in
            guard let self, let store else { return }
            defer { if self.manualID == id { self.manualID = nil; self.detecting = false; self.manualTask = nil } }
            do {
                let result = try await self.snapshot()
                guard self.manualID == id else { return }
                store.receiveBrowser(result.candidates, page: result.page, title: result.title,
                                     cookies: result.cookies, diagnostic: result.diagnostic)
                self.message = store.status
            } catch is CancellationError { }
            catch { if self.manualID == id { self.message = "检测失败：\(error.localizedDescription)" } }
        }
    }

    func stopManualDetection() {
        manualID = nil; manualTask?.cancel(); manualTask = nil; detecting = false
    }

    func closeManualPage() {
        stopManualDetection()
        guard !isAutomaticallyResolving else { return }
        resetWebView(keepingCookies: true)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard webView === self.webView else { decisionHandler(.cancel); return }
        guard let url = navigationAction.request.url, ShareLink.isAllowedPage(url) else {
            if navigationAction.targetFrame?.isMainFrame != false {
                if let loadedURL, ShareLink.isXHS(loadedURL),
                   let host = navigationAction.request.url?.host?.lowercased(),
                   host == "xiaohongshu.com" || host.hasSuffix(".xiaohongshu.com") {
                    message = "小红书未开放此页面或需要验证，请在小红书确认笔记可访问后重新分享。"
                    decisionHandler(.cancel)
                    if let token = gate.active { finishAutomatic(.failure(MediaOperationError(message: message)), token: token) }
                    return
                }
                message = "已阻止外部 App 跳转。需要本人操作时，可在这里打开公开作品页。"
            }
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        navigationGeneration += 1
        probeTask?.cancel(); probeTask = nil
        message = "正在加载作品网页…"; displayedHost = webView.url?.host ?? "作品网页"
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        displayedHost = webView.url?.host ?? "作品网页"
        if let token = gate.active {
            message = "正在自动检测作品媒体…"
            scheduleAutomaticChecks(token: token)
        } else {
            message = "图集请打开并滑动图片；视频请先播放，再点检测。分享页报错可尝试“作品页”。"
        }
    }

    private func handleNavigationError(_ error: Error, webView: WKWebView) {
        guard webView === self.webView, (error as NSError).code != NSURLErrorCancelled else { return }
        message = "网页加载失败：\(error.localizedDescription)"
        if let token = gate.active {
            probeSummary = "页面加载失败 · " + FailureLog.Trace.code(error)
            lastAutomaticDiagnostic = message
            finishAutomatic(.failure(manualRequiredError(timeout: false)), token: token)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { handleNavigationError(error, webView: webView) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { handleNavigationError(error, webView: webView) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        handleNavigationError(MediaOperationError(message: "网页进程已中断，请重试。"), webView: webView)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard webView === self.webView else { return nil }
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url, ShareLink.isAllowedPage(url) { load(url) }
        return nil
    }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        // Parsing requires no camera or microphone permission.
        decisionHandler(.deny)
    }
}

private extension WKHTTPCookieStore {
    func lvCookiesSnapshot() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in getAllCookies { continuation.resume(returning: $0) } }
    }
}

private struct EmbeddedBrowser: UIViewRepresentable {
    let model: BrowserModel
    func makeUIView(context: Context) -> WKWebView { model.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct BrowserView: View {
    @ObservedObject var model: BrowserModel
    @ObservedObject var store: VideoStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(model.displayedHost).font(.caption).foregroundStyle(.secondary).padding(6)
                Text(model.message).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                    .padding().background(Color(uiColor: .secondarySystemBackground))
                EmbeddedBrowser(model: model)
                Button { model.detect(into: store) } label: {
                    Label(model.detecting ? "正在检测…" : "检测图片 / 视频", systemImage: "viewfinder")
                        .frame(maxWidth: .infinity).padding(8)
                }.buttonStyle(.borderedProminent).disabled(model.detecting || store.busy).padding()
            }.navigationTitle("手动网页处理").navigationBarTitleDisplayMode(.inline)
                .onDisappear { model.closeManualPage() }
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        HStack { Button("刷新") { model.webView.reload() }; Button("作品页") { model.openWorkPage() } }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) { Button("完成") { dismiss() } }
                }
        }
    }
}
