import Foundation
import Combine
import AVFoundation
import Photos
import ImageIO
import UniformTypeIdentifiers
import UIKit

private final class PageRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(ShareLink.isAllowedPage) == true ? request : nil)
    }
}

struct MediaOperationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct TemporaryMedia: Sendable {
    let url: URL
    let kind: MediaKind
    let bytes: Int64
}

struct AlbumResavePrompt: Identifiable {
    let id = UUID()
    let workID: String
    let candidates: [VideoCandidate]
    let message: String
}

enum ImageSupport {
    static func validate(_ url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0, CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0,
              width.doubleValue * height.doubleValue <= 60_000_000,
              thumbnail(url, maximumPixels: 64) != nil else { throw DouCunError.invalidImage }
    }

    static func thumbnail(_ url: URL, maximumPixels: Int = 240) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixels,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    /// Photos-compatible temporary resource; the caller removes both files after the transaction.
    static func photosResource(_ file: TemporaryMedia) throws -> URL {
        guard file.kind == .image else { return file.url }
        try validate(file.url)
        guard ["webp", "avif"].contains(file.url.pathExtension.lowercased()) else { return file.url }
        guard let image = thumbnail(file.url, maximumPixels: 4096) else { throw DouCunError.invalidImage }
        let destination = try TransferFiles.newURL(extension: "jpg")
        guard let writer = CGImageDestinationCreateWithURL(destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            TransferFiles.remove(destination); throw DouCunError.invalidImage
        }
        let properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.96, kCGImagePropertyOrientation: 1]
        CGImageDestinationAddImage(writer, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { TransferFiles.remove(destination); throw DouCunError.invalidImage }
        return destination
    }
}

@MainActor
final class VideoStore: ObservableObject {
    @Published var input = ""
    @Published private(set) var pageURL: URL?
    @Published private(set) var title = "抖音作品"
    @Published private(set) var candidates: [VideoCandidate] = []
    @Published private(set) var busy = false
    @Published private(set) var status = "在抖音复制链接后回到这里，自动保存到 iPhone 相册。"
    @Published private(set) var isError = false
    @Published private(set) var cookieRevision = 0
    @Published private(set) var diagnostics: [String] = []
    @Published private(set) var batchProgress: String?
    @Published private(set) var isResolving = false
    @Published private(set) var needsManualWeb = false
    @Published private(set) var needsPhotosPermission = false
    @Published private(set) var usedAutomaticWeb = false
    @Published private(set) var livePhotoSavedCount = 0
    @Published private(set) var staticFallbackCount = 0
    @Published private(set) var motionInspectionIncomplete = false
    @Published private(set) var mediaAvailabilityWarning: String?
    @Published private(set) var liveSavedKeys = Set<String>()
    @Published private(set) var liveFallbackKeys = Set<String>()
    @Published private(set) var savedKeys = Set<String>()
    @Published private(set) var failedItems: [String: String] = [:]
    @Published private(set) var thumbnails: [String: UIImage] = [:]
    @Published var resavePrompt: AlbumResavePrompt?
    let downloader = DownloadManager()
    private var operation: Task<Void, Never>?
    private var cookies: [HTTPCookie] = []
    private var inputPage: URL?
    private var currentWorkID: String?
    private var ledger = AlbumSaveLedger()
    private var ledgerHealthy = true
    private var savedThisOperation = 0
    private var skippedThisOperation = 0
    private var failedThisOperation = 0
    private var debugManualBrowserCount = 0
    private var debugClipboardReads = 0
    private var debugClipboardOutcome = "notChecked"
    private var debugSaveRequests = 0
    private var debugAutomaticRequests = 0
    private var debugLivePhotoTestResult = "not-run"
    private var debugLivePhotoAssetID: String?
    private var debugVerifiedLiveSubtype = false
    private var debugLivePhotoResourceTypes: [Int] = []
    private var debugReadPhotosAuthorization = -1
    var imageCandidates: [VideoCandidate] { albumCandidates.filter { $0.kind == .image } }
    var videoCandidates: [VideoCandidate] { albumCandidates.filter { $0.kind == .video } }
    var albumCandidates: [VideoCandidate] { AlbumSavePolicy.preferredCandidates(candidates) }
    var allCurrentItemsSaved: Bool { mediaAvailabilityWarning == nil && !motionInspectionIncomplete && !albumCandidates.isEmpty && albumCandidates.allSatisfy { isFullySaved($0) } }

    private enum PhotoSaveOutcome { case standard, live, staticFallback, existingStatic }

    func isFullySaved(_ candidate: VideoCandidate) -> Bool {
        let key = itemKey(candidate)
        return ledger.contains(key) && (!candidate.hasPairedVideo || ledger.containsLivePhoto(key))
    }

    init() {
        TransferFiles.cleanupAbandoned()
        loadLedger()
    }

    func notify(_ message: String, error: Bool = false) { status = message; isError = error }

    private func ledgerURL() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        // Keep the on-disk name so upgrades reuse existing successful-save records.
        let folder = support.appendingPathComponent("LinkVideo", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("album-save-ledger.json")
    }

    private func loadLedger() {
        do {
            let url = try ledgerURL()
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 1024 * 1024 else { throw MediaOperationError(message: "防重复记录过大。") }
            let data = try Data(contentsOf: url)
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let raw = object["savedItemKeys"] as? [String], raw.count <= AlbumSaveLedger.maximumRecords else {
                throw MediaOperationError(message: "防重复记录格式不正确。")
            }
            let decoded = try JSONDecoder().decode(AlbumSaveLedger.self, from: data)
            guard decoded.count == raw.count else { throw MediaOperationError(message: "防重复记录包含无效或重复项。") }
            ledger = decoded; savedKeys = Set(decoded.savedItemKeys)
            liveSavedKeys = Set(decoded.livePhotoItemKeys)
        } catch {
            ledgerHealthy = false
            notify("防重复记录暂不可用，已暂停自动保存。可用按钮手动保存，但可能产生重复副本。", error: true)
        }
    }

    private func recordSuccessfulSave(_ key: String, livePhoto: Bool = false) {
        // Must happen immediately after Photos succeeds, even if cancellation arrived during its transaction.
        if livePhoto { ledger.recordLivePhoto(key) } else { ledger.record(key) }
        savedKeys = Set(ledger.savedItemKeys); liveSavedKeys = Set(ledger.livePhotoItemKeys)
        do {
            try JSONEncoder().encode(ledger).write(to: ledgerURL(), options: .atomic)
            ledgerHealthy = true
        } catch {
            ledgerHealthy = false
            diagnostics.append("照片已保存，但防重复记录写入失败；自动保存已暂停，请使用手动按钮。")
        }
    }

    func itemKey(_ candidate: VideoCandidate) -> String {
        guard let workID = currentWorkID else { return "" }
        let ordinal = (albumCandidates.firstIndex(where: { $0.id == candidate.id }) ?? 0) + 1
        return AlbumSavePolicy.itemKey(workID: workID, candidate: candidate, fallbackIndex: ordinal)
    }

    @discardableResult
    func preparePage() -> Bool {
        do {
            let url = try ShareLink.extract(from: input)
            if inputPage != url { resetSelection(for: url) }
            return true
        } catch { notify(error.localizedDescription, error: true); return false }
    }

    private func resetSelection(for url: URL) {
        inputPage = url; pageURL = url; currentWorkID = nil
        candidates = []; thumbnails = [:]; failedItems = [:]; diagnostics = []; liveFallbackKeys = []; title = "抖音作品"
        resavePrompt = nil; needsManualWeb = false; needsPhotosPermission = false; usedAutomaticWeb = false
        motionInspectionIncomplete = false; mediaAvailabilityWarning = nil
    }

    static func canonicalWorkURL(from url: URL) -> URL? {
        guard let id = AlbumSavePolicy.workID(from: url) else { return nil }
        // A slides work may contain separate clips; converting it to /note can discard its video entry path.
        if url.pathComponents.contains("slides") { return nil }
        let kind = url.pathComponents.contains("note") ? "note" : "video"
        let result = URL(string: "https://www.douyin.com/\(kind)/\(id)")
        return result == url ? nil : result
    }

    /// One user-intended operation: link -> parse -> verified temporary media -> Photos.
    func saveLink(_ text: String, using browser: BrowserModel, automatic: Bool) {
        guard !busy else { return }
        let url: URL
        do { url = try ShareLink.extract(from: text) }
        catch { notify(error.localizedDescription, error: true); writeDebugReport(); return }
        input = url.absoluteString
        resetSelection(for: url)
        if automatic && !ledgerHealthy {
            notify("防重复记录暂不可用，已暂停自动保存。请用“保存到相册”按钮手动处理。", error: true)
            writeDebugReport(); return
        }
        debugSaveRequests += 1
        if automatic { debugAutomaticRequests += 1 }
        beginOperation()
        operation = Task {
            defer { finishOperation() }
            do {
                try await requestPhotosPermission()
                try Task.checkCancellation()
                isResolving = true
                notify("正在解析作品，成功后自动保存到相册…")
                try await resolveMedia(url, using: browser)
                try Task.checkCancellation()
                isResolving = false
                guard let workID = currentWorkID else {
                    throw MediaOperationError(message: "未确认具体作品编号，已停止自动保存。请使用作品分享链接，避免误保存推荐内容。")
                }
                let selected = albumCandidates
                guard !selected.isEmpty else { throw DouCunError.noVideo }
                if !automatic && selected.allSatisfy({ isFullySaved($0) }) {
                    resavePrompt = AlbumResavePrompt(workID: workID, candidates: selected,
                        message: "本 App 记录这条作品已保存过。如已从相册删除，或确实需要另一份，可以再次保存。")
                    notify("这条作品已保存过。确认后可再保存一份；自动流程不会重复写入。")
                    return
                }
                try await performSaveBatch(selected, force: false)
            } catch is CancellationError { reportCancellation() }
            catch let error as URLError where error.code == .cancelled { reportCancellation() }
            catch {
                if isResolving { needsManualWeb = true }
                notify(error.localizedDescription, error: true)
            }
        }
    }

    private func resolveMedia(_ url: URL, using browser: BrowserModel) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25; config.timeoutIntervalForResource = 40; config.urlCache = nil
        for cookie in cookies { config.httpCookieStorage?.setCookie(cookie) }
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var next: URL? = url
        var lastMessage: String?
        var initialPhotos: (ParsedPage, URL)?
        var originalSlidesPage: URL?
        for attempt in 0..<2 {
            guard let current = next else { break }
            try Task.checkCancellation()
            var request = URLRequest(url: current)
            request.setValue(ShareLink.mobileUserAgent, forHTTPHeaderField: "User-Agent")
            let (stream, response) = try await session.bytes(for: request, delegate: PageRedirectGuard())
            guard let http = response as? HTTPURLResponse else { throw DouCunError.noVideo }
            guard let finalURL = response.url, ShareLink.isAllowedPage(finalURL) else { throw DouCunError.unsafeURL }
            pageURL = finalURL
            if attempt == 0 && finalURL.pathComponents.contains("slides") { originalSlidesPage = finalURL }
            guard http.statusCode == 200 else { throw DouCunError.http(http.statusCode) }
            var data = Data()
            for try await byte in stream {
                if data.count >= 3 * 1024 * 1024 { throw DouCunError.unsupportedPage }
                data.append(byte)
            }
            try Task.checkCancellation()
            let parsed = VideoParser.parse(html: String(decoding: data, as: UTF8.self), pageURL: finalURL)
            diagnostics.append("HTTP 200 · \(finalURL.host ?? "")\(finalURL.path) · 媒体地址 \(parsed.candidates.count) 个" + (parsed.diagnostic.map { "\n" + $0 } ?? ""))
            if !parsed.candidates.isEmpty {
                let photos = parsed.candidates.filter { $0.kind == .image }
                if !photos.isEmpty && photos.contains(where: { !$0.hasPairedVideo }) {
                    // Static SSR can precede per-photo motion data loaded by the same public page.
                    initialPhotos = (parsed, finalURL)
                    break
                }
                try applyMedia(parsed.candidates, page: finalURL, title: parsed.title, diagnostic: parsed.diagnostic)
                return
            }
            if let diagnostic = parsed.diagnostic { lastMessage = diagnostic }
            next = attempt == 0 ? Self.canonicalWorkURL(from: finalURL) : nil
        }
        if let lastMessage { diagnostics.append("直接请求提示：" + lastMessage) }
        try Task.checkCancellation()
        usedAutomaticWeb = true
        notify("正在自动网页解析…不需要打开网页，完成后直接存相册。")
        do {
            let browserPage = originalSlidesPage ?? pageURL ?? url
            pageURL = browserPage
            let result = try await browser.resolveAutomatically(browserPage, revision: cookieRevision)
            try Task.checkCancellation()
            cookies = result.cookies
            try applyMedia(result.candidates, page: result.page, title: result.title, diagnostic: result.diagnostic)
            if let diagnostic = result.diagnostic { diagnostics.append(diagnostic) }
        } catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch {
            guard let (fallback, fallbackPage) = initialPhotos else { throw error }
            try Task.checkCancellation()
            try applyMedia(fallback.candidates, page: fallbackPage, title: fallback.title, diagnostic: fallback.diagnostic)
            motionInspectionIncomplete = true
            needsManualWeb = true
            diagnostics.append("网页动态检测未完成：\(error.localizedDescription)。本次只使用已取得的静态照片；不表示原作品没有实况。可手动网页处理后再次保存。")
        }
    }

    private func applyMedia(_ discovered: [VideoCandidate], page: URL, title: String?, diagnostic: String? = nil) throws {
        guard ShareLink.isAllowedPage(page), let workID = AlbumSavePolicy.workID(from: page) else {
            throw MediaOperationError(message: "页面未指向可确认的具体作品，请手动检查分享链接。")
        }
        pageURL = page; currentWorkID = workID
        if let title, !title.isEmpty { self.title = String(title.prefix(120)) }
        var seen = Set<String>()
        candidates = discovered.filter { seen.insert($0.id).inserted }
        guard !albumCandidates.isEmpty else { throw DouCunError.noVideo }
        mediaAvailabilityWarning = diagnostic.flatMap { $0.isEmpty ? nil : $0 }
        needsManualWeb = mediaAvailabilityWarning != nil
    }

    func receiveBrowser(_ discovered: [VideoCandidate], page: URL?, title: String?, cookies: [HTTPCookie], diagnostic: String? = nil) {
        guard !busy else { return }
        do {
            guard let page else { throw DouCunError.noVideo }
            self.cookies = cookies
            try applyMedia(discovered, page: page, title: title, diagnostic: diagnostic)
            if let diagnostic { diagnostics.append(diagnostic) }
            startSaving(albumCandidates, force: false, confirmIfAllSaved: false)
        } catch { needsManualWeb = true; notify(diagnostic ?? error.localizedDescription, error: true); writeDebugReport() }
    }

    func saveCurrentToAlbum() { startSaving(albumCandidates, force: false, confirmIfAllSaved: true) }
    func saveCandidateToAlbum(_ candidate: VideoCandidate) { startSaving([candidate], force: false, confirmIfAllSaved: true) }

    func confirmResave(_ prompt: AlbumResavePrompt) {
        guard !busy, resavePrompt?.id == prompt.id, currentWorkID == prompt.workID else { resavePrompt = nil; return }
        resavePrompt = nil
        startSaving(prompt.candidates, force: true, confirmIfAllSaved: false)
    }

    private func startSaving(_ selected: [VideoCandidate], force: Bool, confirmIfAllSaved: Bool) {
        guard !busy, !selected.isEmpty, let workID = currentWorkID else { return }
        if confirmIfAllSaved && !force && selected.allSatisfy({ isFullySaved($0) }) {
            resavePrompt = AlbumResavePrompt(workID: workID, candidates: selected,
                message: "这些项目已保存过。再次保存会在相册中新建副本；若你已经删除相册中的原副本，可确认重新保存。")
            return
        }
        beginOperation()
        operation = Task {
            defer { finishOperation() }
            do { try await requestPhotosPermission(); try Task.checkCancellation(); try await performSaveBatch(selected, force: force) }
            catch is CancellationError { reportCancellation() }
            catch let error as URLError where error.code == .cancelled { reportCancellation() }
            catch { notify(error.localizedDescription, error: true) }
        }
    }

    private func beginOperation() {
        busy = true; isResolving = false; resavePrompt = nil; needsPhotosPermission = false
        savedThisOperation = 0; skippedThisOperation = 0; failedThisOperation = 0
        livePhotoSavedCount = 0; staticFallbackCount = 0
        downloader.resetProgress(); batchProgress = nil
        notify("正在准备保存到 iPhone 相册…")
    }

    private func finishOperation() {
        busy = false; isResolving = false; batchProgress = nil; operation = nil
        writeDebugReport()
    }

    private func reportCancellation() {
        notify("已取消。本次已保存相册 \(savedThisOperation) 项，跳过已保存 \(skippedThisOperation) 项；可用相册按钮继续未完成项目。")
    }

    private func performSaveBatch(_ selected: [VideoCandidate], force: Bool) async throws {
        for (index, candidate) in selected.enumerated() {
            try Task.checkCancellation()
            let key = itemKey(candidate)
            guard !key.isEmpty else { throw MediaOperationError(message: "无法建立作品保存标识，已停止，避免误保存或重复。") }
            if !force && isFullySaved(candidate) { skippedThisOperation += 1; continue }
            failedItems[key] = nil
            batchProgress = "第 \(index + 1) / \(selected.count) 项"
            notify("正在保存\(candidate.kind == .image ? "图片" : "视频")到 iPhone 相册…请保持 App 在前台。")
            do {
                #if DEBUG && targetEnvironment(simulator)
                let args = ProcessInfo.processInfo.arguments
                if let i = args.firstIndex(of: "--test-fail-image"), args.indices.contains(i + 1),
                   candidate.kind == .image, candidate.imageIndex == Int(args[i + 1]) {
                    throw MediaOperationError(message: "模拟器验收注入的单项失败。")
                }
                #endif
                let outcome = try await downloadAndSave(candidate, key: key, preserveExistingStatic: !force && ledger.contains(key))
                // Never check cancellation between confirmed Photos success and recording it.
                switch outcome {
                case .live:
                    recordSuccessfulSave(key, livePhoto: true); savedThisOperation += 1; livePhotoSavedCount += 1
                    liveFallbackKeys.remove(key)
                case .standard:
                    recordSuccessfulSave(key); savedThisOperation += 1
                case .staticFallback:
                    recordSuccessfulSave(key); savedThisOperation += 1; staticFallbackCount += 1
                    liveFallbackKeys.insert(key)
                case .existingStatic:
                    skippedThisOperation += 1; staticFallbackCount += 1; liveFallbackKeys.insert(key)
                }
                #if DEBUG && targetEnvironment(simulator)
                let cancelArgs = ProcessInfo.processInfo.arguments
                if let i = cancelArgs.firstIndex(of: "--test-cancel-after"), cancelArgs.indices.contains(i + 1),
                   savedThisOperation == Int(cancelArgs[i + 1]) {
                    cancel()
                }
                #endif
                try Task.checkCancellation()
            } catch is CancellationError { throw CancellationError() }
            catch let error as URLError where error.code == .cancelled { throw CancellationError() }
            catch {
                failedThisOperation += 1; failedItems[key] = error.localizedDescription
                diagnostics.append("第 \(candidate.imageIndex ?? index + 1) 项保存失败：\(error.localizedDescription)")
            }
        }
        if savedThisOperation == 0 && failedThisOperation == 0 && skippedThisOperation > 0 && staticFallbackCount == 0 && !motionInspectionIncomplete && mediaAvailabilityWarning == nil {
            notify("这些项目已保存过，本次没有重复保存。需要另一份时，可点“保存到我的 iPhone 相册”并确认。")
        } else {
            notify("已保存到相册 \(savedThisOperation) 项" + (livePhotoSavedCount > 0 ? "（含实况 \(livePhotoSavedCount) 项）" : "") +
                   (skippedThisOperation > 0 ? "，跳过已保存 \(skippedThisOperation) 项" : "") +
                   (staticFallbackCount > 0 ? "；\(staticFallbackCount) 项实况未完成，已保留静态照片，可重试实况。" : "") +
                   (motionInspectionIncomplete ? "；网页动态检测未完成，本次仅按已取得的静态资源保存，可手动处理后重试。" : "") +
                   (mediaAvailabilityWarning.map { "；部分作品媒体未取得：" + $0 } ?? "") +
                   (failedThisOperation > 0 ? "；\(failedThisOperation) 项保存失败，可用下方按钮重试。" : " 临时文件已清理。"),
                   error: failedThisOperation > 0 || staticFallbackCount > 0 || motionInspectionIncomplete || mediaAvailabilityWarning != nil)
        }
    }

    private func downloadAndSave(_ candidate: VideoCandidate, key: String, preserveExistingStatic: Bool = false) async throws -> PhotoSaveOutcome {
        let file = try await downloadValidated(candidate)
        defer { TransferFiles.remove(file.url) }
        if file.kind == .image {
            let thumbnail = await Task.detached(priority: .utility) { ImageSupport.thumbnail(file.url) }.value
            if let thumbnail { thumbnails[key] = UIImage(cgImage: thumbnail) }
        }
        if file.kind == .image, let paired = candidate.pairedVideoURLs.first {
            do {
                let video = try await downloadValidated(VideoCandidate(
                    url: paired, source: "Live Photo 配对视频", kind: .video,
                    alternativeURLs: Array(candidate.pairedVideoURLs.dropFirst())
                ))
                defer { TransferFiles.remove(video.url) }
                try await saveLivePhotoPair(photo: file, video: video)
                diagnostics.append("Live Photo 配对写入完成：匹配标识照片 + 含时间元数据的 MOV。")
                return .live
            } catch is CancellationError { throw CancellationError() }
            catch let error as URLError where error.code == .cancelled { throw CancellationError() }
            catch {
                diagnostics.append("Live Photo 配对未完成：\(error.localizedDescription)")
                try Task.checkCancellation()
                if preserveExistingStatic {
                    diagnostics.append("此项此前已有静态保存记录，本次不重复保存静态图；实况仍可重试。")
                    return .existingStatic
                }
            }
        }
        try Task.checkCancellation()
        let resource = try await Task.detached(priority: .utility) { try ImageSupport.photosResource(file) }.value
        defer { if resource != file.url { TransferFiles.remove(resource) } }
        try Task.checkCancellation()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: file.kind == .image ? .photo : .video, fileURL: resource, options: nil)
        }
        return candidate.hasPairedVideo ? .staticFallback : .standard
    }

    @discardableResult
    private func saveLivePhotoPair(photo: TemporaryMedia, video: TemporaryMedia) async throws -> String? {
        let resources = try await LivePhotoBuilder.prepare(photoURL: photo.url, videoURL: video.url)
        defer { TransferFiles.remove(resources.photoURL); TransferFiles.remove(resources.videoURL) }
        try Task.checkCancellation()
        var createdIdentifier: String?
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let photoOptions = PHAssetResourceCreationOptions()
            photoOptions.originalFilename = "LivePhoto-\(resources.assetIdentifier).jpg"
            let videoOptions = PHAssetResourceCreationOptions()
            videoOptions.originalFilename = "LivePhoto-\(resources.assetIdentifier).mov"
            request.addResource(with: .photo, fileURL: resources.photoURL, options: photoOptions)
            request.addResource(with: .pairedVideo, fileURL: resources.videoURL, options: videoOptions)
            createdIdentifier = request.placeholderForCreatedAsset?.localIdentifier
        }
        // Do not throw after a successful commit; that could trigger a duplicate static fallback.
        return createdIdentifier
    }

    private func validateVideo(_ url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let protected = try await asset.load(.hasProtectedContent)
        let playable = try await asset.load(.isPlayable)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard !protected, playable, !tracks.isEmpty else { throw DouCunError.invalidDownload }
    }

    private func downloadValidated(_ candidate: VideoCandidate) async throws -> TemporaryMedia {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--test-live-scenario") {
            return try await testLocalFixture(candidate)
        }
        #endif
        var lastError: Error = DouCunError.invalidDownload
        for url in candidate.urls.prefix(8) {
            try Task.checkCancellation()
            var temporary: URL?
            do {
                let file = try await downloader.download(url, kind: candidate.kind, referer: pageURL, cookies: cookies)
                temporary = file
                if candidate.kind == .image {
                    try await Task.detached(priority: .utility) { try ImageSupport.validate(file) }.value
                } else {
                    try await validateVideo(file)
                }
                try Task.checkCancellation()
                let bytes = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
                return TemporaryMedia(url: file, kind: candidate.kind, bytes: bytes)
            } catch {
                if let temporary { TransferFiles.remove(temporary) }
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                lastError = error
            }
        }
        throw lastError
    }

    private func requestPhotosPermission() async throws {
        let authorization = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard authorization == .authorized || authorization == .limited else {
            needsPhotosPermission = true
            throw MediaOperationError(message: "未获得添加照片权限，尚未保存。请在系统设置中允许 DouCun 添加照片，再点“保存到相册”重试。不会改存到本地文件。")
        }
        needsPhotosPermission = false
    }

    func cancel() { operation?.cancel(); downloader.cancel() }
    func stopForBackground() { if busy { cancel() } }

    func clearSession() {
        guard !busy else { return }
        cookies = []; candidates = []; thumbnails = [:]; failedItems = [:]; diagnostics = []
        currentWorkID = nil; resavePrompt = nil; cookieRevision += 1
        needsManualWeb = false; usedAutomaticWeb = false
        notify("已清空网页会话，系统相册与防重复保存记录不受影响。")
    }

    #if DEBUG && targetEnvironment(simulator)
    private func testLocalFixture(_ candidate: VideoCandidate) async throws -> TemporaryMedia {
        let args = ProcessInfo.processInfo.arguments
        let scenario = args.firstIndex(of: "--test-live-scenario").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? ""
        if candidate.kind == .video && ["fallback", "fallback-repeat"].contains(scenario) {
            throw MediaOperationError(message: "模拟器专用：注入配套视频失败，验收静态回退。")
        }
        let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        let source = documents.appendingPathComponent(candidate.kind == .image ? "livephoto-test.jpg" : "livephoto-test.mov")
        let temporary = try TransferFiles.newURL(extension: candidate.kind == .image ? "jpg" : "mov")
        do {
            try FileManager.default.copyItem(at: source, to: temporary)
            if candidate.kind == .image { try ImageSupport.validate(temporary) }
            else { try await validateVideo(temporary) }
            try Task.checkCancellation()
            return TemporaryMedia(url: temporary, kind: candidate.kind,
                bytes: Int64(try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0))
        } catch { TransferFiles.remove(temporary); throw error }
    }

    /// Test fixtures never replace network resources in a Release build.
    func testAlbumScenario(_ scenario: String) {
        guard !busy else { return }
        let identities = ["static": "9999000000000000001", "video": "9999000000000000002",
                          "live": "9999000000000000003", "fallback": "9999000000000000004",
                          "fallback-repeat": "9999000000000000004", "upgrade": "9999000000000000004",
                          "cancel": "9999000000000000005"]
        guard let id = identities[scenario], let page = URL(string: "https://www.douyin.com/note/\(id)") else { return }
        resetSelection(for: page); currentWorkID = id; title = "QA 本地资源 · \(scenario)"
        let image = URL(string: "https://p3.douyinpic.com/__doucun_qa__/still.jpg")!
        let motion = URL(string: "https://v3.douyinvod.com/__doucun_qa__/motion.mov")!
        let candidate = scenario == "video" ? VideoCandidate(url: motion, source: "QA", kind: .video) :
            VideoCandidate(url: image, source: "QA", kind: .image, imageIndex: 1,
                           pairedVideoURLs: scenario == "static" ? [] : [motion])
        candidates = [candidate]
        debugSaveRequests += 1
        startSaving(candidates, force: false, confirmIfAllSaved: scenario == "static")
        if scenario == "cancel" { cancel() }
        if !busy { writeDebugReport() }
    }

    /// Simulator-only acceptance path for an already prepared photo/video pair.
    func testSaveLivePhotoPair(photoURL: URL, videoURL: URL) {
        guard !busy else { return }
        beginOperation()
        operation = Task {
            defer { finishOperation() }
            do {
                try await requestPhotosPermission()
                // Only the separate QA Info.plist declares read access; the shipped app remains add-only.
                if Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") != nil {
                    let authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                    debugReadPhotosAuthorization = authorization.rawValue
                }
                let photoBytes = Int64(try photoURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
                let videoBytes = Int64(try videoURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
                try await Task.detached(priority: .utility) { try ImageSupport.validate(photoURL) }.value
                try await validateVideo(videoURL)
                let identifier = try await saveLivePhotoPair(photo: TemporaryMedia(url: photoURL, kind: .image, bytes: photoBytes),
                                            video: TemporaryMedia(url: videoURL, kind: .video, bytes: videoBytes))
                livePhotoSavedCount = 1
                debugLivePhotoAssetID = identifier
                if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized,
                   let identifier, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject {
                    debugVerifiedLiveSubtype = asset.mediaSubtypes.contains(.photoLive)
                    debugLivePhotoResourceTypes = PHAssetResource.assetResources(for: asset).map { $0.type.rawValue }
                    let types = PHAssetResource.assetResources(for: asset).map(\.type)
                    guard debugVerifiedLiveSubtype, types.contains(.photo), types.contains(.pairedVideo) else {
                        throw MediaOperationError(message: "相册事务成功，但测试资产没有 photoLive 与配对资源。")
                    }
                    debugLivePhotoTestResult = "saved-and-photoLive-verified"
                    notify("测试 Live Photo 已保存，相册确认 photoLive 与 pairedVideo。")
                } else {
                    debugLivePhotoTestResult = "saved-but-read-verification-unavailable"
                    notify("测试资产已写入；当前未能读取新建测试资产，尚未验证子类型。", error: true)
                }
            } catch {
                debugLivePhotoTestResult = error.localizedDescription
                notify("测试 Live Photo 失败：\(error.localizedDescription)", error: true)
            }
        }
    }
    #endif

    func noteManualBrowserPresentation() {
        #if DEBUG && targetEnvironment(simulator)
        debugManualBrowserCount += 1; writeDebugReport()
        #endif
    }

    func noteClipboardInspection(outcome: String, didRead: Bool) {
        #if DEBUG && targetEnvironment(simulator)
        debugClipboardOutcome = outcome
        if didRead { debugClipboardReads += 1 }
        writeDebugReport()
        #endif
    }

    private func writeDebugReport() {
        #if DEBUG && targetEnvironment(simulator)
        guard ProcessInfo.processInfo.arguments.contains("--test-report") else { return }
        let report: [String: Any] = [
            "status": status, "error": isError, "busy": busy, "input": input,
            "isResolving": isResolving, "usedAutomaticWeb": usedAutomaticWeb,
            "motionInspectionIncomplete": motionInspectionIncomplete,
            "mediaAvailabilityWarning": mediaAvailabilityWarning ?? "",
            "albumItems": albumCandidates.map { ["kind": $0.kind.rawValue, "index": $0.albumIndex ?? $0.imageIndex ?? 1, "key": itemKey($0)] as [String: Any] },
            "needsManualWeb": needsManualWeb, "needsPhotosPermission": needsPhotosPermission,
            "manualBrowserPresentations": debugManualBrowserCount,
            "imageCandidates": imageCandidates.count, "videoCandidates": videoCandidates.count,
            "savedThisOperation": savedThisOperation, "skippedThisOperation": skippedThisOperation,
            "failedThisOperation": failedThisOperation, "ledgerCount": ledger.count,
            "temporaryMediaCount": TransferFiles.fileCount, "diagnostics": diagnostics,
            "clipboardOutcome": debugClipboardOutcome, "clipboardTextReads": debugClipboardReads,
            "saveRequests": debugSaveRequests, "automaticRequests": debugAutomaticRequests,
            "livePhotoSavedCount": livePhotoSavedCount, "livePhotoTestResult": debugLivePhotoTestResult,
            "staticFallbackCount": staticFallbackCount, "liveSavedItemCount": ledger.livePhotoItemKeys.count,
            "livePhotoAssetID": debugLivePhotoAssetID ?? "", "verifiedPhotoLiveSubtype": debugVerifiedLiveSubtype,
            "livePhotoResourceTypes": debugLivePhotoResourceTypes, "testReadPhotosAuthorization": debugReadPhotosAuthorization,
            "resaveConfirmationPending": resavePrompt != nil
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
           let folder = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true) {
            try? data.write(to: folder.appendingPathComponent("validation-state.json"), options: .atomic)
        }
        #endif
    }
}
