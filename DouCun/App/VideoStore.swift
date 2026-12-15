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

enum SaveStage: String {
    case ready = "准备保存", parsing = "解析作品", downloading = "下载媒体"
    case preparing = "处理媒体", writing = "存入相册", paused = "保存已暂停"
    case completed = "保存完成", failed = "需要处理"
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
    @Published var inputWarning: String?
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
    @Published private(set) var waitingToResume = false
    @Published private(set) var stage = SaveStage.ready
    let journal = FailureJournal()
    @Published private(set) var userPaused = false
    @Published private(set) var backgroundSchedulingNotice = ""
    let downloader = DownloadManager()
    private var itemFailureStage: SaveStage?
    private var operation: Task<Void, Never>?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var backgroundToken: UUID?
    private var pauseRequested = false
    private var applicationIsActive = UIApplication.shared.applicationState == .active
    private var pendingSave: PendingAlbumSave?
    private weak var recoveryBrowser: BrowserModel?
    #if DEBUG && targetEnvironment(simulator)
    private var debugBackgroundEvent: Task<Void, Never>?
    private var debugWaitedForBackground = false
    #endif
    var hasPendingSave: Bool { pendingSave != nil }
    private var cookies: [HTTPCookie] = []
    private var inputPage: URL?
    private var currentWorkID: String?
    private var ledger = AlbumSaveLedger()
    private var ledgerHealthy = true
    private(set) var savedThisOperation = 0
    private var preferLive: Bool { UserDefaults.standard.object(forKey: "preferLive") as? Bool ?? true }
    private var askAgain: Bool { UserDefaults.standard.object(forKey: "askAgain") as? Bool ?? true }
    private var historyEnabled: Bool { UserDefaults.standard.object(forKey: "historyEnabled") as? Bool ?? true }
    private static let historyURL = URL.cachesDirectory.appendingPathComponent("DouCun-recent.plist")
    @Published private(set) var recent = RecentSaves()
    @Published private(set) var historyWarning = ""
    private var videoSeconds: Int?

    func clearHistory() {
        recent = RecentSaves()
        persistHistory()
    }

    private func persistHistory() {
        do {
            try recent.write(to: Self.historyURL)
            historyWarning = ""
        } catch {
            historyWarning = recent.entries.isEmpty ? "未能清理本地记录，请重试。" : "最近记录未能写入缓存。"
        }
    }

    private func remember(_ candidate: VideoCandidate, key: String, live: Bool) {
        guard historyEnabled, let work = currentWorkID else { return }
        recent.add(work: work, key: key, cover: thumbnails[key]?.jpegData(compressionQuality: 0.72),
                   video: candidate.kind == .video, duration: candidate.kind == .video ? videoSeconds : nil, live: live)
        persistHistory()
    }

    private var skippedThisOperation = 0
    private var failedThisOperation = 0
    private var forcedRetryKeys = Set<String>()
    private var resolutionRetry: PendingAlbumSave?
    private var operationCancelled = false
    private var scheduledBackgroundWork = false
    private var scheduledCompletion: ((Bool) -> Void)?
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
    private var debugDownloadedVideoURL = ""
    var imageCandidates: [VideoCandidate] { albumCandidates.filter { $0.kind == .image } }
    var videoCandidates: [VideoCandidate] { albumCandidates.filter { $0.kind == .video } }
    var albumCandidates: [VideoCandidate] { AlbumSavePolicy.preferredCandidates(candidates) }
    var allCurrentItemsSaved: Bool { failedItems.isEmpty && mediaAvailabilityWarning == nil && !motionInspectionIncomplete && !albumCandidates.isEmpty && albumCandidates.allSatisfy { isFullySaved($0) } }
    var canRetryCurrentSave: Bool {
        !busy && !waitingToResume && !needsPhotosPermission &&
        (isError || !failedItems.isEmpty) && (pageURL != nil || inputPage != nil)
    }
    var supportReport: String {
        SaveDiagnostics.report(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知",
            system: UIDevice.current.systemVersion, workID: currentWorkID,
            images: imageCandidates.count, videos: videoCandidates.count,
            saved: albumCandidates.filter { isFullySaved($0) }.count, failed: failedItems.count,
            messages: [status] + Array(diagnostics.suffix(15)))
    }

    private enum PhotoSaveOutcome { case standard, live, staticFallback, existingStatic }

    func isFullySaved(_ candidate: VideoCandidate) -> Bool {
        let key = itemKey(candidate)
        return ledger.contains(key) && (!preferLive || !candidate.hasPairedVideo || ledger.containsLivePhoto(key))
    }

    init() {
        if historyEnabled { recent = RecentSaves.load(from: Self.historyURL) }
        else { clearHistory() }
        TransferFiles.cleanupAbandoned()
        loadLedger()
        loadPendingSave()
        // Retire old multi-work lists. Keep the independent checkpoint for the current work.
        if let old = try? pendingSaveURL().deletingLastPathComponent().appendingPathComponent("SaveQueue.json") {
            try? FileManager.default.removeItem(at: old)
        }
    }

    private func pendingSaveURL() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var folder = support.appendingPathComponent("DouCun", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return folder.appendingPathComponent("pending-save.json")
    }

    private func loadPendingSave() {
        guard let url = try? pendingSaveURL(), FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 64 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
            let job = try PendingAlbumSave.decode(Data(contentsOf: url))
            guard !job.isComplete else { try? FileManager.default.removeItem(at: url); return }
            pendingSave = job; waitingToResume = true; input = job.page.absoluteString
            userPaused = job.pausedByUser == true || job.queueID != nil
            notify(userPaused ? "上次保存已手动暂停，点“继续保存”后恢复。" : "有未完成的保存，返回 App 后会自动继续。")
        } catch { try? FileManager.default.removeItem(at: url) }
    }

    private func persistPendingSave() {
        do {
            let url = try pendingSaveURL()
            if let pendingSave {
                try JSONEncoder().encode(pendingSave).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } else if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            let message = "未完成项目的恢复记录暂时无法写入；本次会话内仍可继续，请勿强制退出。"
            if !diagnostics.contains(message) { diagnostics.append(message) }
        }
    }

    private func checkpoint(_ selected: [VideoCandidate], force: Bool) {
        guard let pageURL else { return }
        pendingSave = PendingAlbumSave(page: pageURL, remainingKeys: selected.map(itemKey), force: force,
                                      createdAt: pendingSave?.createdAt ?? Date())
        persistPendingSave()
    }

    private func markProcessed(_ key: String) {
        pendingSave?.markProcessed(key)
        persistPendingSave()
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

    @Published var choosingAlbum = false
    @Published private(set) var makingMovie = false
    @Published private(set) var movieFailure = false
    @Published private(set) var movieSaved = false
    private var albumTrack: ImageAudioTrack?
    private var automaticAlbum = false
    var hasMusic: Bool { albumTrack != nil }
    var canMakeMovie: Bool { AlbumMoviePolicy.complete(albumCandidates) && mediaAvailabilityWarning == nil }
    var previousMovie: Bool {
        guard let id = currentWorkID else { return false }
        return UserDefaults.standard.stringArray(forKey: "movieWorkIDs")?.contains(id) == true
    }

    private func offerAlbum(automatic: Bool) -> Bool {
        guard canMakeMovie else { return false }
        automaticAlbum = automatic
        choosingAlbum = true
        notify("已识别 \(imageCandidates.count) 张图片，请选择保存方式。")
        return true
    }

    func chooseImages() {
        guard !busy, canMakeMovie else { return }
        choosingAlbum = false
        movieFailure = false
        movieSaved = false
        startSaving(albumCandidates, force: false, confirmIfAllSaved: !automaticAlbum)
    }

    func chooseMovie(local: URL? = nil) {
        guard !busy, canMakeMovie, let work = currentWorkID, local != nil || hasMusic else { return }
        let items = albumCandidates
        let track = local == nil ? albumTrack : nil
        choosingAlbum = false
        movieFailure = false
        movieSaved = false
        makingMovie = true
        resolutionRetry = nil
        pendingSave = nil
        persistPendingSave()
        beginOperation()
        operation = Task {
            defer { makingMovie = false; finishOperation() }
            do {
                try await requestPhotosPermission()
                try await saveMovie(items, work: work, track: track, local: local)
            } catch {
                if operationCancelled || Task.isCancelled {
                    notify(pauseRequested ? "后台时间不足，合成已中断，请重新选择保存方式。" : "已取消合成，没有另存图片。")
                    movieFailure = pauseRequested
                    operationCancelled = true
                } else {
                    movieFailure = true
                    failedThisOperation = 1
                    diagnostics.append("配乐视频：" + error.localizedDescription)
                    notify("配乐视频未保存，可改用本地音频或保存图片。", error: true)
                }
            }
        }
    }

    private func saveMovie(_ items: [VideoCandidate], work: String, track: ImageAudioTrack?, local: URL?) async throws {
        var photos = [URL]()
        var downloaded: URL?
        defer {
            photos.forEach { TransferFiles.remove($0) }
            if let downloaded { TransferFiles.remove(downloaded) }
        }
        let access = local?.startAccessingSecurityScopedResource() ?? false
        defer { if access { local?.stopAccessingSecurityScopedResource() } }
        stage = .downloading
        batchProgress = "准备配乐"
        if let track {
            var last: Error = DouCunError.invalidAudio
            for url in track.urls {
                try Task.checkCancellation()
                do {
                    downloaded = try await downloader.downloadAudio(url, referer: pageURL, cookies: cookies)
                    break
                } catch { last = error }
            }
            guard downloaded != nil else { throw last }
        }
        guard let audio = local ?? downloaded else { throw DouCunError.invalidAudio }
        let bytes = try audio.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard bytes > 0, bytes <= MediaValidation.maximumAudioBytes else { throw DouCunError.audioTooLarge }
        let asset = AVURLAsset(url: audio)
        let protected = try await asset.load(.hasProtectedContent)
        guard !protected, try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw DouCunError.invalidAudio }
        var total: Int64 = 0
        for (index, candidate) in items.enumerated() {
            try Task.checkCancellation()
            batchProgress = "下载图片 \(index + 1) / \(items.count)"
            let file = try await downloadValidated(candidate)
            photos.append(file.url)
            total += file.bytes
            guard total <= MediaValidation.maximumBytes else { throw MediaOperationError(message: "图集超过 500 MB，请改为保存图片。") }
        }
        stage = .preparing
        batchProgress = "合成配乐视频，请保持 App 打开"
        let output = try await AlbumMovie.prepare(photos: photos, audioURL: audio, track: track)
        defer { TransferFiles.remove(output) }
        try Task.checkCancellation()
        stage = .writing
        batchProgress = "正在写入相册"
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: output, options: nil)
        }
        savedThisOperation = 1
        movieSaved = true
        let ids = UserDefaults.standard.stringArray(forKey: "movieWorkIDs") ?? []
        UserDefaults.standard.set([work] + ids.filter { $0 != work }.prefix(499), forKey: "movieWorkIDs")
        if historyEnabled {
            let seconds = try? await AVURLAsset(url: output).load(.duration).seconds
            let cover = photos.first.flatMap { ImageSupport.thumbnail($0) }.flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.72) }
            recent.add(work: work + "-movie", key: "movie", cover: cover, video: true,
                       duration: seconds.flatMap { $0.isFinite ? Int($0.rounded()) : nil }, live: false)
            persistHistory()
        }
        notify("配乐视频已保存到相册，未另存图片。")
    }

    private func resetSelection(for url: URL) {
        choosingAlbum = false; albumTrack = nil; movieFailure = false; movieSaved = false
        inputPage = url; pageURL = url; currentWorkID = nil
        candidates = []; thumbnails = [:]; failedItems = [:]; diagnostics = []; liveFallbackKeys = []; title = "抖音作品"
        forcedRetryKeys = []
        resolutionRetry = nil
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
    func saveLink(_ text: String, using browser: BrowserModel, automatic: Bool, recovery: PendingAlbumSave? = nil) {
        guard !busy else { return }
        let url: URL
        do { url = try ShareLink.extract(from: text) }
        catch { notify(error.localizedDescription, error: true); writeDebugReport(); return }
        inputWarning = nil
        input = url.absoluteString
        resetSelection(for: url)
        resolutionRetry = recovery
        if automatic && !ledgerHealthy {
            notify("防重复记录暂不可用，已暂停自动保存。请用“保存到相册”按钮手动处理。", error: true)
            writeDebugReport(); return
        }
        debugSaveRequests += 1
        if automatic { debugAutomaticRequests += 1 }
        recoveryBrowser = browser
        pendingSave = recovery ?? PendingAlbumSave(page: url, remainingKeys: nil, force: false)
        persistPendingSave()
        beginOperation()
        operation = Task {
            defer { finishOperation() }
            do {
                try await requestPhotosPermission()
                try Task.checkCancellation()
                isResolving = true
                stage = .parsing
                notify("正在解析作品，成功后自动保存到相册…")
                try await resolveMedia(url, using: browser)
                try Task.checkCancellation()
                isResolving = false
                guard let workID = currentWorkID else {
                    throw MediaOperationError(message: "未确认具体作品编号，已停止自动保存。请使用作品分享链接，避免误保存推荐内容。")
                }
                var selected = albumCandidates
                if let recovery, let pageURL {
                    selected = try recovery.selectCandidates(from: candidates, resolvedPage: pageURL)
                }
                guard !selected.isEmpty else { throw DouCunError.noVideo }
                if recovery?.remainingKeys == nil, recovery?.force != true, offerAlbum(automatic: automatic) { return }
                if askAgain && recovery == nil && !automatic && selected.allSatisfy({ isFullySaved($0) }) {
                    resavePrompt = AlbumResavePrompt(workID: workID, candidates: selected,
                        message: "本 App 记录这条作品已保存过。如已从相册删除，或确实需要另一份，可以再次保存。")
                    notify("这条作品已保存过。确认后可再保存一份；自动流程不会重复写入。")
                    return
                }
                resolutionRetry = nil
                try await performSaveBatch(selected, force: recovery?.force ?? false)
            } catch is CancellationError { reportCancellation() }
            catch let error as URLError where error.code == .cancelled { reportCancellation() }
            catch {
                if !applicationIsActive && !scheduledBackgroundWork { pauseRequested = true; return }
                if isResolving || error is PendingAlbumSave.SelectionError { needsManualWeb = true }
                if error is PendingAlbumSave.SelectionError, let recovery {
                    // Don't offer another work's preview after a rejected refresh.
                    candidates = []; thumbnails = [:]
                    pageURL = recovery.page; currentWorkID = AlbumSavePolicy.workID(from: recovery.page)
                    mediaAvailabilityWarning = nil; motionInspectionIncomplete = false
                }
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
            if let (fallback, original) = initialPhotos, AlbumSavePolicy.workID(from: original) == currentWorkID,
               albumTrack == nil, canMakeMovie {
                albumTrack = fallback.candidates.compactMap(\.albumAudio).first
            }
            if let diagnostic = result.diagnostic { diagnostics.append(diagnostic) }
        } catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch {
            guard let (fallback, fallbackPage) = initialPhotos else { throw error }
            try Task.checkCancellation()
            try applyMedia(fallback.candidates, page: fallbackPage, title: fallback.title, diagnostic: fallback.diagnostic)
            motionInspectionIncomplete = preferLive
            needsManualWeb = true
            diagnostics.append("网页动态检测未完成：\(error.localizedDescription)。本次只使用已取得的静态照片；不表示原作品没有实况。可手动网页处理后再次保存。")
        }
    }

    private func applyMedia(_ discovered: [VideoCandidate], page: URL, title: String?, diagnostic: String? = nil) throws {
        guard ShareLink.isAllowedPage(page), let workID = AlbumSavePolicy.workID(from: page) else {
            throw MediaOperationError(message: "页面未指向可确认的具体作品，请手动检查分享链接。")
        }
        albumTrack = discovered.compactMap(\.albumAudio).first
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
            resetSelection(for: page); input = page.absoluteString
            self.cookies = cookies
            try applyMedia(discovered, page: page, title: title, diagnostic: diagnostic)
            if let diagnostic { diagnostics.append(diagnostic) }
            if offerAlbum(automatic: false) { return }
            startSaving(albumCandidates, force: false, confirmIfAllSaved: false)
        } catch {
            needsManualWeb = true
            notify(diagnostic ?? error.localizedDescription, error: true)
            journal.record(stage: .parsing, permission: false, live: false, web: true,
                           images: discovered.filter { $0.kind == .image }.count,
                           videos: discovered.filter { $0.kind == .video }.count,
                           failed: 0, messages: [status])
            writeDebugReport()
        }
    }

    func saveCurrentToAlbum(using browser: BrowserModel) {
        if !failedItems.isEmpty || !liveFallbackKeys.isEmpty {
            retryCurrentSave(using: browser)
        } else { startSaving(albumCandidates, force: false, confirmIfAllSaved: true) }
    }

    func saveCandidateToAlbum(_ candidate: VideoCandidate, using browser: BrowserModel) {
        let key = itemKey(candidate)
        if failedItems[key] != nil || liveFallbackKeys.contains(key) {
            retryCurrentSave(using: browser, selection: [candidate])
        } else { startSaving([candidate], force: false, confirmIfAllSaved: true) }
    }

    /// A user-requested retry refreshes expiring URLs and preserves the original item scope.
    func retryCurrentSave(using browser: BrowserModel, selection: [VideoCandidate]? = nil) {
        guard !busy, !waitingToResume, let page = pageURL ?? inputPage else { return }
        if selection == nil, let retry = resolutionRetry {
            saveLink(retry.page.absoluteString, using: browser, automatic: false, recovery: retry)
            return
        }
        let offered = selection ?? albumCandidates
        let forcedFailures = offered.filter { forcedRetryKeys.contains(itemKey($0)) }
        let force = !forcedFailures.isEmpty
        let selected = force ? forcedFailures : (selection ?? offered.filter { !isFullySaved($0) })
        // A partial parser result must be refreshed as a whole; the ledger still skips successes.
        let refreshWholeWork = !force && selection == nil && (mediaAvailabilityWarning != nil || motionInspectionIncomplete)
        let keys = selected.map(itemKey)
        guard let retry = PendingAlbumSave(page: page,
            remainingKeys: refreshWholeWork || keys.isEmpty ? nil : keys, force: force) else {
            notify("无法确认要重试的作品，请重新粘贴原作品链接。", error: true)
            return
        }
        saveLink(page.absoluteString, using: browser, automatic: false, recovery: retry)
    }

    func confirmResave(_ prompt: AlbumResavePrompt) {
        guard !busy, resavePrompt?.id == prompt.id, currentWorkID == prompt.workID else { resavePrompt = nil; return }
        resavePrompt = nil
        startSaving(prompt.candidates, force: true, confirmIfAllSaved: false)
    }

    private func startSaving(_ selected: [VideoCandidate], force: Bool, confirmIfAllSaved: Bool, recovering: Bool = false) {
        guard !busy, !selected.isEmpty, let workID = currentWorkID else { return }
        if askAgain && confirmIfAllSaved && !force && selected.allSatisfy({ isFullySaved($0) }) {
            resavePrompt = AlbumResavePrompt(workID: workID, candidates: selected,
                message: "这些项目已保存过。再次保存会在相册中新建副本；若你已经删除相册中的原副本，可确认重新保存。")
            return
        }
        if !recovering { pendingSave = nil; resolutionRetry = nil }
        movieSaved = false; movieFailure = false
        checkpoint(selected, force: force)
        beginOperation()
        operation = Task {
            defer { finishOperation() }
            do { try await requestPhotosPermission(); try Task.checkCancellation(); try await performSaveBatch(selected, force: force) }
            catch is CancellationError { reportCancellation() }
            catch let error as URLError where error.code == .cancelled { reportCancellation() }
            catch {
                if !applicationIsActive && !scheduledBackgroundWork { pauseRequested = true }
                else { notify(error.localizedDescription, error: true) }
            }
        }
    }

    private func beginOperation() {
        busy = true; isResolving = false; resavePrompt = nil; needsPhotosPermission = false
        pauseRequested = false; waitingToResume = false; userPaused = false; operationCancelled = false
        stage = .ready
        beginBackgroundExecution()
        itemFailureStage = nil
        savedThisOperation = 0; skippedThisOperation = 0; failedThisOperation = 0
        livePhotoSavedCount = 0; staticFallbackCount = 0
        downloader.resetProgress(); batchProgress = nil
        notify("正在准备保存到 iPhone 相册…")
    }

    private func finishOperation() {
        endBackgroundExecution()
        #if DEBUG && targetEnvironment(simulator)
        debugBackgroundEvent?.cancel(); debugBackgroundEvent = nil
        #endif
        let failedStage = itemFailureStage ?? stage
        let interrupted = pauseRequested && pendingSave != nil && pendingSave?.isComplete != true
        waitingToResume = interrupted
        if interrupted {
            stage = .paused
            notify(userPaused ? "已暂停，进度已保留；点“继续保存”后恢复。" : "后台保存已暂停，进度已保留；系统安排或回到 App 后继续。")
        } else {
            pendingSave = nil; persistPendingSave()
            userPaused = false
            stage = operationCancelled ? .ready : (isError ? .failed : .completed)
        }
        if choosingAlbum { stage = .ready }
        if stage == .failed {
            journal.record(stage: failedStage, permission: needsPhotosPermission,
                           live: staticFallbackCount > 0 || motionInspectionIncomplete,
                           web: usedAutomaticWeb, images: imageCandidates.count, videos: videoCandidates.count,
                           failed: failedThisOperation, messages: [status] + diagnostics.suffix(16).reversed())
        }
        if stage == .completed && savedThisOperation > 0 && UIApplication.shared.applicationState == .active &&
            (UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true) {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        busy = false; isResolving = false; batchProgress = nil; operation = nil
        writeDebugReport()
        if let browser = recoveryBrowser {
            Task { [weak self] in
                guard let self else { return }
                if interrupted {
                    if !self.userPaused { _ = self.resumePendingSave(using: browser) }
                }
                self.completeScheduledWorkIfIdle()
            }
        }
    }

    private func reportCancellation() {
        if pauseRequested {
            if pendingSave?.isComplete == true { notify("本次已保存到相册 \(savedThisOperation) 项，临时文件已清理。") }
            return
        }
        notify("已取消。本次已保存相册 \(savedThisOperation) 项，跳过已保存 \(skippedThisOperation) 项；可用相册按钮继续未完成项目。")
    }

    private func performSaveBatch(_ selected: [VideoCandidate], force: Bool) async throws {
        checkpoint(selected, force: force)
        for (index, candidate) in selected.enumerated() {
            try Task.checkCancellation()
            let key = itemKey(candidate)
            guard !key.isEmpty else { throw MediaOperationError(message: "无法建立作品保存标识，已停止，避免误保存或重复。") }
            if !force && isFullySaved(candidate) { skippedThisOperation += 1; markProcessed(key); continue }
            failedItems[key] = nil
            forcedRetryKeys.remove(key)
            batchProgress = "第 \(index + 1) / \(selected.count) 项"
            stage = .downloading
            notify("正在保存\(candidate.kind == .image ? "图片" : "视频")到 iPhone 相册…可切换 App，系统允许时会在后台继续。")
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
                if outcome != .existingStatic { remember(candidate, key: key, live: outcome == .live) }
                markProcessed(key)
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
                if !applicationIsActive && !scheduledBackgroundWork { throw error }
                itemFailureStage = stage
                failedThisOperation += 1; failedItems[key] = error.localizedDescription
                if force { forcedRetryKeys.insert(key) }
                diagnostics.append("第 \(candidate.imageIndex ?? index + 1) 项保存失败：\(error.localizedDescription)")
                markProcessed(key)
            }
        }
        if savedThisOperation == 0 && failedThisOperation == 0 && skippedThisOperation > 0 && staticFallbackCount == 0 && !motionInspectionIncomplete && mediaAvailabilityWarning == nil {
            notify("这些项目已保存过，本次已跳过。")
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
        videoSeconds = nil
        if file.kind == .video && historyEnabled {
            stage = .preparing
            let preview = await Task.detached(priority: .utility) { () -> (CGImage?, Int?) in
                let asset = AVURLAsset(url: file.url)
                let seconds = try? await asset.load(.duration).seconds
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 288, height: 288)
                let frame = try? await generator.image(at: .zero).image
                return (frame, seconds.flatMap { $0.isFinite && $0 >= 0 && $0 < 1e8 ? Int($0.rounded()) : nil })
            }.value
            videoSeconds = preview.1
            if let frame = preview.0 { thumbnails[key] = UIImage(cgImage: frame) }
        }
        if preferLive, file.kind == .image, let paired = candidate.pairedVideoURLs.first {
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
        stage = .preparing
        let resource = try await Task.detached(priority: .utility) { try ImageSupport.photosResource(file) }.value
        defer { if resource != file.url { TransferFiles.remove(resource) } }
        try Task.checkCancellation()
        stage = .writing
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: file.kind == .image ? .photo : .video, fileURL: resource, options: nil)
        }
        return preferLive && candidate.hasPairedVideo ? .staticFallback : .standard
    }

    @discardableResult
    private func saveLivePhotoPair(photo: TemporaryMedia, video: TemporaryMedia) async throws -> String? {
        stage = .preparing
        let resources = try await LivePhotoBuilder.prepare(photoURL: photo.url, videoURL: video.url)
        defer { TransferFiles.remove(resources.photoURL); TransferFiles.remove(resources.videoURL) }
        try Task.checkCancellation()
        var createdIdentifier: String?
        stage = .writing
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
        stage = .downloading
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--test-live-scenario") {
            return try await testLocalFixture(candidate)
        }
        #endif
        var lastError: Error = DouCunError.invalidDownload
        let urls = candidate.kind == .video ? VideoDownloadPolicy.downloadURLs(candidate.urls) : candidate.urls
        guard !urls.isEmpty else {
            throw MediaOperationError(message: "目前只取得带水印的视频接口，暂未取得可用的普通播放版本。请打开作品页后重新检测。")
        }
        for url in urls.prefix(8) {
            try Task.checkCancellation()
            var temporary: URL?
            do {
                let file = try await downloader.download(url, kind: candidate.kind, referer: pageURL, cookies: cookies)
                temporary = file
                if candidate.kind == .image {
                    try await Task.detached(priority: .utility) { try ImageSupport.validate(file) }.value
                } else {
                    try await validateVideo(file)
                    #if DEBUG && targetEnvironment(simulator)
                    debugDownloadedVideoURL = url.absoluteString
                    #endif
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

    private func beginBackgroundExecution() {
        guard backgroundTaskID == .invalid, !scheduledBackgroundWork else { return }
        let token = UUID()
        backgroundToken = token
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "DouCun.SaveToPhotos") { [weak self] in
            Task { @MainActor in
                guard let self, self.backgroundToken == token else { return }
                self.pauseForBackground()
            }
        }
        if backgroundTaskID == .invalid { backgroundToken = nil }
    }

    private func endBackgroundExecution() {
        let identifier = backgroundTaskID
        backgroundTaskID = .invalid; backgroundToken = nil
        if identifier != .invalid { UIApplication.shared.endBackgroundTask(identifier) }
    }

    private func pauseForBackground() {
        guard busy else { endBackgroundExecution(); return }
        pauseRequested = true
        persistPendingSave()
        operation?.cancel(); downloader.cancel()
        // Expiration handlers must release the assertion promptly, even when Photos is still committing.
        endBackgroundExecution()
        BackgroundSaveScheduler.shared.scheduleIfNeeded(store: self)
        writeDebugReport()
    }

    func enteredBackground() {
        applicationIsActive = false
        BackgroundSaveScheduler.shared.scheduleIfNeeded(store: self)
        writeDebugReport()
        guard busy else { return }
        // No cancellation merely because the scene left the foreground.
        if backgroundTaskID == .invalid && !scheduledBackgroundWork { pauseForBackground() }
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        for flag in ["--test-background-expire-after", "--test-background-cancel-after"] {
            if let i = args.firstIndex(of: flag), args.indices.contains(i + 1),
               let seconds = Double(args[i + 1]), seconds > 0, seconds <= 60 {
                let token = backgroundToken
                debugBackgroundEvent?.cancel()
                debugBackgroundEvent = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
                    catch { return }
                    guard let self, !self.applicationIsActive, self.backgroundToken == token else { return }
                    if flag == "--test-background-cancel-after" { self.cancel() }
                    else { self.pauseForBackground() }
                }
            }
        }
        #endif
        writeDebugReport()
    }

    @discardableResult
    func enteredForeground(using browser: BrowserModel) -> Bool {
        journal.foreground()
        applicationIsActive = true; recoveryBrowser = browser
        #if DEBUG && targetEnvironment(simulator)
        debugBackgroundEvent?.cancel(); debugBackgroundEvent = nil
        #endif
        writeDebugReport()
        if busy || choosingAlbum { return true }
        if userPaused { return true }
        if resumePendingSave(using: browser) { return true }
        return importSingleShare(using: browser)
    }

    @discardableResult
    func resumePendingSave(using browser: BrowserModel, userInitiated: Bool = false) -> Bool {
        guard !busy, var job = pendingSave else { return busy }
        if userInitiated {
            userPaused = false
            job.setUserPaused(false); pendingSave = job; persistPendingSave()
        }
        guard !userPaused else { return true }
        guard applicationIsActive || scheduledBackgroundWork else { return true }
        guard ledgerHealthy else {
            notify("防重复记录暂不可用，未自动恢复。请手动保存或放弃未完成任务。", error: true)
            return true
        }
        if job.isComplete {
            pendingSave = nil; waitingToResume = false; persistPendingSave()
            return false
        }
        #if DEBUG && targetEnvironment(simulator)
        // Recreate only explicitly requested local fixtures after terminating a QA process.
        if candidates.isEmpty, ProcessInfo.processInfo.arguments.contains("--test-live-scenario"),
           let workID = AlbumSavePolicy.workID(from: job.page), workID.hasPrefix("99990000000000000"),
           let keys = job.remainingKeys {
            let recovered = keys.map { key -> VideoCandidate in
                let parts = key.split(separator: ":")
                let kind = MediaKind(rawValue: String(parts[2]))!
                return VideoCandidate(url: URL(string: kind == .image ? "https://p3.douyinpic.com/__doucun_qa__/still.jpg" : "https://v3.douyinvod.com/__doucun_qa__/motion.mov")!,
                    source: "QA recovery", kind: kind, imageIndex: kind == .image ? Int(parts[3]) : nil,
                    albumIndex: parts[0] == "v2" ? Int(parts[3]) : nil)
            }
            try? applyMedia(recovered, page: job.page, title: "QA 本地恢复")
        }
        #endif
        if !scheduledBackgroundWork, currentWorkID == AlbumSavePolicy.workID(from: job.page), let keys = job.remainingKeys, !candidates.isEmpty {
            let wanted = Set(keys)
            let selected = albumCandidates.filter { wanted.contains(itemKey($0)) }
            if Set(selected.map(itemKey)) == wanted {
                startSaving(selected, force: job.force, confirmIfAllSaved: false, recovering: true)
                return true
            }
        }
        // Re-resolve the original trusted work after process restart; don't persist signed media URLs or cookies.
        saveLink(job.page.absoluteString, using: browser, automatic: false, recovery: job)
        return true
    }

    func cancel() {
        pauseRequested = false; waitingToResume = false
        userPaused = false; operationCancelled = true
        resolutionRetry = nil
        pendingSave = nil; persistPendingSave()
        operation?.cancel(); downloader.cancel()
        if !busy {
            notify("已放弃未完成的保存，已存入相册的项目会保留。")
            completeScheduledWorkIfIdle()
        }
        writeDebugReport()
    }

    func pauseCurrentSave() {
        guard busy else { return }
        userPaused = true; pauseRequested = true
        pendingSave?.setUserPaused(true)
        persistPendingSave(); operation?.cancel(); downloader.cancel()
    }

    private var sharedContainer: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "DouCunAppGroupIdentifier") as? String else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    func receiveSingleLink(_ text: String, using browser: BrowserModel) {
        guard !busy, !choosingAlbum, !hasPendingSave, resavePrompt == nil else {
            inputWarning = "请先完成或取消当前保存，再打开新链接。"
            return
        }
        saveLink(text, using: browser, automatic: true)
    }

    private func importSingleShare(using browser: BrowserModel) -> Bool {
        guard resavePrompt == nil, let container = sharedContainer else { return false }
        do {
            let items = try ShareInbox.pending(in: container)
            guard let (file, item) = items.last, let page = item.pages.first else { return false }
            // Never run an old backlog. The newest explicit share wins.
            for (old, _) in items.dropLast() { try ShareInbox.acknowledge(old, in: container) }
            receiveSingleLink(page.absoluteString, using: browser)
            if busy { try ShareInbox.acknowledge(file, in: container) }
            return true
        } catch {
            inputWarning = "无法读取或清理分享链接，请返回后重试。"
            return true
        }
    }

    var hasWorkForBackground: Bool { !userPaused && hasPendingSave }

    func noteBackgroundSchedulingUnavailable() {
        backgroundSchedulingNotice = "系统暂未安排后台处理；返回 App 后仍可继续保存。"
    }

    func runScheduledBackground(using browser: BrowserModel, completion: @escaping (Bool) -> Void) {
        guard !userPaused,
              [.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .addOnly)) else {
            completion(false); return
        }
        scheduledBackgroundWork = true; scheduledCompletion = completion; recoveryBrowser = browser
        endBackgroundExecution()
        if !busy {
            _ = resumePendingSave(using: browser)
            completeScheduledWorkIfIdle()
        }
    }

    func expireScheduledBackground() {
        let completion = scheduledCompletion
        scheduledCompletion = nil; scheduledBackgroundWork = false
        if busy { pauseForBackground() }
        completion?(false)
    }

    private func completeScheduledWorkIfIdle() {
        guard scheduledBackgroundWork, !busy else { return }
        // A blocked/paused task needs a person to continue, not an immediate retry loop.
        let completion = scheduledCompletion
        scheduledCompletion = nil; scheduledBackgroundWork = false
        completion?(!isError && !waitingToResume)
        if hasWorkForBackground { BackgroundSaveScheduler.shared.scheduleIfNeeded(store: self) }
    }

    func clearSession() {
        guard !busy else { return }
        userPaused = false
        albumTrack = nil; movieSaved = false; movieFailure = false; choosingAlbum = false
        resolutionRetry = nil; forcedRetryKeys = []
        pendingSave = nil; waitingToResume = false; persistPendingSave()
        cookies = []; candidates = []; thumbnails = [:]; failedItems = [:]; diagnostics = []
        currentWorkID = nil; resavePrompt = nil; cookieRevision += 1
        needsManualWeb = false; usedAutomaticWeb = false
        notify("已清空网页会话，系统相册与防重复保存记录不受影响。")
    }

    #if DEBUG && targetEnvironment(simulator)
    private func testLocalFixture(_ candidate: VideoCandidate) async throws -> TemporaryMedia {
        let args = ProcessInfo.processInfo.arguments
        let scenario = args.firstIndex(of: "--test-live-scenario").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? ""
        if args.contains("--test-await-background"), !debugWaitedForBackground {
            debugWaitedForBackground = true
            writeDebugReport()
            while applicationIsActive {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        if let i = args.firstIndex(of: "--test-transfer-delay"), args.indices.contains(i + 1),
           let seconds = Double(args[i + 1]), seconds > 0, seconds <= 60 {
            writeDebugReport()
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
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
                          "cancel": "9999000000000000005", "background-image": "9999000000000000011",
                          "background-video": "9999000000000000012", "background-batch": "9999000000000000013"]
        guard let id = identities[scenario], let page = URL(string: "https://www.douyin.com/note/\(id)") else { return }
        resetSelection(for: page); currentWorkID = id; title = "QA 本地资源 · \(scenario)"
        let image = URL(string: "https://p3.douyinpic.com/__doucun_qa__/still.jpg")!
        let motion = URL(string: "https://v3.douyinvod.com/__doucun_qa__/motion.mov")!
        let candidate = ["video", "background-video"].contains(scenario) ? VideoCandidate(url: motion, source: "QA", kind: .video) :
            VideoCandidate(url: image, source: "QA", kind: .image, imageIndex: 1,
                           pairedVideoURLs: scenario == "static" || scenario.hasPrefix("background-") ? [] : [motion])
        candidates = scenario == "background-batch" ? (1...3).map {
            VideoCandidate(url: image, source: "QA", kind: .image, imageIndex: $0)
        } : [candidate]
        debugSaveRequests += 1
        let force = ProcessInfo.processInfo.arguments.contains("--test-force-resave")
        startSaving(candidates, force: force, confirmIfAllSaved: !force && scenario == "static")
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
            "downloadedVideoURL": debugDownloadedVideoURL,
            "redirectHosts": downloader.debugRedirectHosts,
            "candidateSources": candidates.map { ["source": $0.source, "kind": $0.kind.rawValue, "urls": $0.urls.map(\.absoluteString)] as [String: Any] },
            "applicationState": UIApplication.shared.applicationState.rawValue,
            "backgroundTaskActive": backgroundTaskID != .invalid, "waitingToResume": waitingToResume,
            "pendingSaveExists": pendingSave != nil, "pendingSaveKeys": pendingSave?.remainingKeys ?? [],
            "pendingSaveForce": pendingSave?.force ?? false,
            "photoAssetCount": PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized ? PHAsset.fetchAssets(with: nil).count : -1,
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
