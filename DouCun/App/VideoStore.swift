import Foundation
import Combine
import AVFoundation
import Photos
import ImageIO
import UniformTypeIdentifiers
import UIKit
import Network

private final class PageRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        LookupMetrics.record(metrics)
    }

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
    case preparing = "处理媒体", writing = "存入 App", paused = "保存已暂停"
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

    static func animated(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 1
    }

    // JPEG cannot retain motion. Bound frame count and total decoded pixels before conversion.
    static func animatedGIF(_ source: CGImageSource) throws -> URL {
        let count = CGImageSourceGetCount(source)
        guard count <= 300 else { throw MediaOperationError(message: "动图帧数过多，未转为静态照片。") }
        let limit = min(1280, Int(sqrt(48_000_000.0 / Double(count))))
        let output = try TransferFiles.newURL(extension: "gif")
        var committed = false
        defer { if !committed { TransferFiles.remove(output) } }
        guard let writer = CGImageDestinationCreateWithURL(output as CFURL, UTType.gif.identifier as CFString, count, nil)
            else { throw DouCunError.invalidImage }
        let metadata = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let webp = metadata?[kCGImagePropertyWebPDictionary] as? [CFString: Any]
        let loops = (webp?[kCGImagePropertyWebPLoopCount] as? NSNumber)?.intValue ?? 0
        CGImageDestinationSetProperties(writer, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: loops]] as CFDictionary)
        for index in 0..<count {
            try Task.checkCancellation()
            try autoreleasepool {
                let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
                let frame = props?[kCGImagePropertyWebPDictionary] as? [CFString: Any]
                let delay = (frame?[kCGImagePropertyWebPUnclampedDelayTime] ?? frame?[kCGImagePropertyWebPDelayTime]) as? NSNumber
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: limit,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCache: false
                ] as CFDictionary) else { throw DouCunError.invalidImage }
                let timing = [kCGImagePropertyGIFDelayTime: max(0.02, delay?.doubleValue ?? 0.1)]
                CGImageDestinationAddImage(writer, image, [kCGImagePropertyGIFDictionary: timing] as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(writer), let check = CGImageSourceCreateWithURL(output as CFURL, nil),
              CGImageSourceGetCount(check) == count, CGImageSourceGetStatus(check) == .statusComplete else { throw DouCunError.invalidImage }
        committed = true
        return output
    }

    /// Photos-compatible temporary resource; the caller removes both files after the transaction.
    static func photosResource(_ file: TemporaryMedia) throws -> URL {
        guard file.kind == .image else { return file.url }
        try validate(file.url)
        guard ["webp", "avif"].contains(file.url.pathExtension.lowercased()) else { return file.url }
        if let source = CGImageSourceCreateWithURL(file.url as CFURL, nil), CGImageSourceGetCount(source) > 1 {
            return try animatedGIF(source)
        }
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
    @Published private(set) var title = "作品"
    @Published private(set) var candidates: [VideoCandidate] = []
    @Published private(set) var busy = false
    @Published private(set) var status = ""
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
    @Published private(set) var stage = SaveStage.ready {
        didSet { if oldValue != stage { SaveFeedback.shared.change(stage, item: batchProgress) } }
    }
    private var transferringKey: String?
    private var imageAhead: ImageAhead?
    private var processingTransferEvents = false
    let journal = FailureJournal()
    @Published private(set) var userPaused = false
    @Published private(set) var backgroundSchedulingNotice = ""
    let downloader = DownloadManager()
    private var itemFailureStage: SaveStage?
    private var trace = FailureLog.Trace()
    private var failedRoute: FailureLog.Redirect?
    private var operation: Task<Void, Never>?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var backgroundToken: UUID?
    private var pauseRequested = false
    private var applicationIsActive = UIApplication.shared.applicationState == .active
    private var pendingSave: PendingAlbumSave?
    @Published private(set) var downloads = DownloadQueue()
    @Published private(set) var queueWarning = ""
    private var queueLoaded = false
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
    private(set) var exportedItems = 0
    private var exportFailures = 0
    private(set) var albumWarning = ""
    private var preferLive: Bool { UserDefaults.standard.object(forKey: "preferLive") as? Bool ?? true }
    private static let legacyURL = URL.cachesDirectory.appendingPathComponent("DouCun-recent.plist")
    private static let historyURL = URL.applicationSupportDirectory.appendingPathComponent("DouCun/recent.plist")
    @Published private(set) var recent = RecentSaves()
    @Published private(set) var historyWarning = ""
    @Published private(set) var cacheBytes: Int64 = 0
    private var videoSeconds: Int?
    private var cacheGeneration = 0
    private var needsHistoryLoad = true

    private func persistHistory(_ index: RecentSaves) throws {
        try index.write(to: Self.historyURL)
        if FileManager.default.fileExists(atPath: Self.legacyURL.path) {
            try FileManager.default.removeItem(at: Self.legacyURL)
        }
        historyWarning = ""
    }

    @Published private(set) var removingDownloads = false
    func reviewDownloads(selection: [String]? = nil) async throws -> DownloadRemoval.Plan {
        guard !busy, !removingDownloads, !hasPendingSave, !needsHistoryLoad else {
            throw MediaOperationError(message: "请等下载和缓存读取完成后重试。")
        }
        removingDownloads = true
        do {
            let items = selection.flatMap { ShareSelection.ordered($0, in: recent.entries) }
            guard selection == nil || items != nil else {
                throw MediaOperationError(message: "所选内容已变化，请重新选择。")
            }
            var plan = try await AlbumWriter.shared.reviewRemoval(items: items)
            plan.selection = selection
            plan.snapshot = items?.flatMap { [$0.id, $0.assetID ?? ""] + ($0.cache?.names ?? []) } ?? []
            for entry in items ?? recent.entries where RecentMediaCache.local.resolve(entry.cache) != nil {
                if entry.isVideo { plan.appVideos += 1 } else { plan.appPhotos += 1 }
            }
            if selection != nil { finishRemoval() }
            plan.bytes = cacheBytes
            if plan.ids.isEmpty && recent.entries.isEmpty && cacheBytes == 0 {
                throw MediaOperationError(message: "没有可确认的下载内容。")
            }
            return plan
        } catch {
            removingDownloads = false
            throw error
        }
    }

    func finishRemoval() { removingDownloads = false }

    func removeDownloads(_ plan: DownloadRemoval.Plan) async -> String {
        if let selection = plan.selection {
            guard !busy, !removingDownloads, !hasPendingSave, !needsHistoryLoad,
                  let items = ShareSelection.ordered(selection, in: recent.entries),
                  items.flatMap({ [$0.id, $0.assetID ?? ""] + ($0.cache?.names ?? []) }) == plan.snapshot
            else { return "所选内容已变化，请重新核对。" }
            removingDownloads = true
        }
        guard removingDownloads, !busy else { return "当前无法删除，请稍后再试。" }
        defer { finishRemoval() }
        do {
            try await AlbumWriter.shared.removeReviewed(plan)
        } catch {
            journal.removalFailure(photos: plan.photos.count, videos: plan.videos.count, error: error, stage: "相册删除")
            return "相册删除已取消或未完成，App 缓存已保留。"
        }
        let summary = "手机相册已删除\(plan.albumSummary)。"
        do {
            if let selection = plan.selection {
                let selectedIDs = Set(selection)
                let targets = Set(recent.entries.filter { selectedIDs.contains($0.id) }.flatMap { $0.cache?.names ?? [] })
                var remaining = recent
                remaining.removeSelected(selectedIDs)
                try persistHistory(remaining)
                recent = remaining
                cacheGeneration += 1
                let names = Set(remaining.entries.flatMap { $0.cache?.names ?? [] })
                let bytes: Int64 = try await withCheckedThrowingContinuation { continuation in
                    RecentMediaCache.io.async {
                        continuation.resume(with: Result { try RecentMediaCache.local.sweep(keeping: names, removingOnly: targets) })
                    }
                }
                cacheBytes = bytes + remaining.entries.reduce(Int64(0)) { $0 + Int64($1.cover?.count ?? 0) }
                return summary + "已清除选中项的缓存和记录。"
            }
            try persistHistory(RecentSaves())
            recent = RecentSaves()
            cacheGeneration += 1
            thumbnails = [:]; candidates = []; stage = .ready
            notify("")
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                RecentMediaCache.io.async {
                    do {
                        _ = try RecentMediaCache.local.sweep(keeping: [])
                        continuation.resume()
                    } catch { continuation.resume(throwing: error) }
                }
            }
            cacheBytes = 0
            return summary + "已清除 App 缓存和最近保存记录。" +
                (plan.skipped > 0 ? "另有 \(plan.skipped) 项未删除。" : "")
        } catch {
            journal.removalFailure(photos: plan.appPhotos, videos: plan.appVideos, error: error, stage: "缓存清理")
            historyWarning = "App 缓存清理未完成，请重试。"
            return summary + historyWarning
        }
    }

    func refreshCache(clearHistory: Bool = false) {
        guard !busy, !removingDownloads else { return }
        if needsHistoryLoad && !clearHistory {
            let file = FileManager.default.fileExists(atPath: Self.historyURL.path) ? Self.historyURL : Self.legacyURL
            do {
                if FileManager.default.fileExists(atPath: file.path) {
                    recent = try PropertyListDecoder().decode(RecentSaves.self, from: Data(contentsOf: file))
                }
                needsHistoryLoad = false
                historyWarning = ""
            } catch {
                // A protected or damaged index must never turn a sweep into a full deletion.
                historyWarning = "暂时无法读取最近保存，已暂停缓存清理，请解锁后重试。"
                return
            }
        }
        var index = clearHistory ? RecentSaves() : recent
        let changed = index.expire(days: RecentMediaCache.days)
        if changed || clearHistory || FileManager.default.fileExists(atPath: Self.legacyURL.path) {
            do { try persistHistory(index); recent = index; needsHistoryLoad = false }
            catch { historyWarning = "最近保存记录未能更新，请检查空间后重试。"; return }
        }
        sweepCache()
    }

    private func sweepCache() {
        cacheGeneration += 1
        let token = cacheGeneration
        let names = Set(recent.entries.flatMap { $0.cache?.names ?? [] })
        let covers = recent.entries.reduce(Int64(0)) { $0 + Int64($1.cover?.count ?? 0) }
        RecentMediaCache.io.async {
            let bytes = try? RecentMediaCache.local.sweep(keeping: names)
            Task { @MainActor [weak self] in
                guard let self, token == self.cacheGeneration else { return }
                if let bytes { self.cacheBytes = bytes + covers }
                else { self.historyWarning = "缓存清理未完成，请稍后重试。" }
            }
        }
    }

    private func remember(_ candidate: VideoCandidate, key: String, live: Bool, copy: RecentMediaCache.Copy?, motionVideo: Bool) throws {
        guard let copy, let work = currentWorkID else { throw MediaOperationError(message: "未能建立缓存记录，请重新下载。") }
        var index = recent
        index.add(work: work, key: key, cover: nil,
                  video: motionVideo || candidate.kind == .video, duration: candidate.kind == .video ? videoSeconds : nil,
                  live: live, position: candidate.albumIndex ?? candidate.imageIndex, now: copy.saved, cache: copy)
        index.expire(days: RecentMediaCache.days)
        try persistHistory(index)
        recent = index
        sweepCache()
    }

    func cached(_ key: String) -> RecentSaves.Entry? {
        guard let entry = recent.entries.first(where: { $0.keys.contains(key) && $0.cache != nil }),
              RecentMediaCache.local.resolve(entry.cache) != nil,
              !entry.live || RecentMediaCache.local.resolve(entry.cache, motion: true) != nil else { return nil }
        return entry
    }

    private(set) var motionVideoCount = 0
    private var silentMotionCount = 0
    private(set) var animatedCount = 0
    private(set) var staticCount = 0
    var photoOutcome: String {
        var parts: [String] = []
        if livePhotoSavedCount > 0 { parts.append("实况 \(livePhotoSavedCount) 张") }
        if motionVideoCount > 0 { parts.append("动态片段转存视频 \(motionVideoCount) 个") }
        if animatedCount > 0 { parts.append("动图 \(animatedCount) 张") }
        if staticCount > 0 { parts.append("静态 \(staticCount) 张") }
        return parts.joined(separator: " · ")
    }
    private var skippedThisOperation = 0
    private var failedThisOperation = 0
    private var exhaustedTransfers = 0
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

    private enum PhotoSaveOutcome { case standard, animated, motionVideo, live, staticFallback, existingStatic }

    func isFullySaved(_ candidate: VideoCandidate) -> Bool {
        let key = itemKey(candidate)
        guard let entry = cached(key) else { return false }
        if preferLive && candidate.hasPairedVideo && currentWorkID?.hasPrefix("xhs-") == true {
            guard entry.live else { return false }
            if candidate.isOriginalNoteImage {
                // Older builds marked the download as original even when the saved still was a frame.
                return entry.cache?.originalImage == true && entry.cache?.framePoster != true
            }
            return entry.cache?.framePoster == true || entry.cache?.originalImage == true
        }
        if candidate.isOriginalNoteImage {
            return entry.cache?.originalImage == true || entry.cache?.framePoster == true
        }
        return !preferLive || !candidate.hasPairedVideo || entry.live || entry.isVideo || ledger.motionItemKeys.contains(key)
    }

    init() {
        ShareStorage.cleanAfterRelaunch()
        refreshCache()
        TransferFiles.cleanupAbandoned()
        loadLedger()
        loadPendingSave()
        loadQueue()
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

    @discardableResult private func persistPendingSave() -> Bool {
        do {
            let url = try pendingSaveURL()
            if let pendingSave {
                try JSONEncoder().encode(pendingSave).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } else if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            return true
        } catch {
            let message = "未完成项目的恢复记录暂时无法写入；本次会话内仍可继续，请勿强制退出。"
            if !diagnostics.contains(message) { diagnostics.append(message) }
            return false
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

    private func recordSuccessfulSave(_ key: String, livePhoto: Bool = false, motion: Bool = false) {
        // Must happen immediately after the cache write succeeds, even if cancellation arrived during its transaction.
        if livePhoto { ledger.recordLivePhoto(key) }
        else if motion { ledger.recordMotion(key) }
        else { ledger.record(key) }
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
        candidates = []; thumbnails = [:]; failedItems = [:]; diagnostics = []; liveFallbackKeys = []; title = "作品"
        forcedRetryKeys = []
        resolutionRetry = nil
        resavePrompt = nil; needsManualWeb = false; needsPhotosPermission = false; usedAutomaticWeb = false
        motionInspectionIncomplete = false; mediaAvailabilityWarning = nil
    }

    static func canonicalWorkURL(from url: URL) -> URL? {
        guard !ShareLink.isXHS(url), let id = AlbumSavePolicy.workID(from: url) else { return nil }
        // A slides work may contain separate clips; converting it to /note can discard its video entry path.
        if url.pathComponents.contains("slides") { return nil }
        let kind = url.pathComponents.contains("note") ? "note" : "video"
        let result = URL(string: "https://www.douyin.com/\(kind)/\(id)")
        return result == url ? nil : result
    }

    /// One user-intended operation: link -> parse -> verified temporary media -> recent cache.
    func saveLink(_ text: String, using browser: BrowserModel, automatic: Bool, recovery: PendingAlbumSave? = nil) {
        guard !busy, !removingDownloads else { return }
        let url: URL
        do { url = try ShareLink.extract(from: text) }
        catch { notify(error.localizedDescription, error: true); writeDebugReport(); return }
        inputWarning = nil
        if !automatic || input.isEmpty || input == inputPage?.absoluteString {
            input = url.absoluteString
        }
        resetSelection(for: url)
        resolutionRetry = recovery
        if automatic && !ledgerHealthy {
            notify("防重复记录暂不可用，已暂停自动保存。请用“下载视频”按钮手动处理。", error: true)
            writeDebugReport(); return
        }
        debugSaveRequests += 1
        if automatic { debugAutomaticRequests += 1 }
        recoveryBrowser = browser
        pendingSave = recovery ?? PendingAlbumSave(page: url, remainingKeys: nil, force: false)
        // Establish the active checkpoint before dropping a page from the waiting list.
        let durable = persistPendingSave()
        if downloads.waiting.contains(url) || downloads.failed.contains(url) {
            downloads.remove(url)
            if durable { persistQueue() }
        }
        beginOperation()
        operation = Task {
            defer { finishOperation() }
            do {
                try Task.checkCancellation()
                isResolving = true
                stage = .parsing
                notify("正在解析作品，成功后自动下载到 App…")
                try await resolveMedia(url, using: browser)
                try await completeMotionIfNeeded()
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
                if recovery == nil && !automatic && compilation(for: selected) == nil && selected.allSatisfy({ isFullySaved($0) }) {
                    resavePrompt = AlbumResavePrompt(workID: workID, candidates: selected,
                        message: "这条作品已在 App 内，重新下载会替换原缓存。")
                    notify("这条作品已保存过。确认后可再保存一份；自动流程不会重复写入。")
                    return
                }
                resolutionRetry = nil
                try await performSaveBatch(selected, force: recovery?.force ?? false)
            } catch is CancellationError { reportCancellation() }
            catch let error as URLError where error.code == .cancelled { reportCancellation() }
            catch {
                if !applicationIsActive && !scheduledBackgroundWork { pauseRequested = true; return }
                if journal.enabled { trace.failure("解析或保存终止 · " + FailureLog.Trace.code(error)) }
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


    // The shared store serializes saves. Scope Apple's default app context to a
    // single retry, restoring it on success, cancellation and every error path.
    private func withResolver<T>(_ provider: DNSRecovery.Provider?,
                                 operation: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard let provider else { return try await operation() }
        let context = NWParameters.PrivacyContext.default
        let addresses: [NWEndpoint] = provider == .ali
            ? [.hostPort(host: "223.5.5.5", port: 443), .hostPort(host: "223.6.6.6", port: 443)] : []
        let endpoint = URL(string: "https://" + provider.rawValue + "/dns-query")!
        context.requireEncryptedNameResolution(true, fallbackResolver: .https(endpoint, serverAddresses: addresses))
        defer { context.requireEncryptedNameResolution(false, fallbackResolver: nil) }
        diagnostics.append("系统 DNS 解析失败，本次尝试加密解析，备用服务 " + provider.rawValue)
        return try await operation()
    }

    private func pageBytes(_ request: URLRequest, configuration: URLSessionConfiguration) async throws
        -> (URLSession.AsyncBytes, URLResponse) {
        var recovery = DNSRecovery()
        while true {
            do {
                return try await withResolver(recovery.provider) {
                    let session = URLSession(configuration: configuration)
                    defer { session.finishTasksAndInvalidate() }
                    return try await session.bytes(for: request, delegate: PageRedirectGuard())
                }
            } catch {
                try Task.checkCancellation()
                guard recovery.advance(error, enabled: true) else {
                    if DNSRecovery.isLookupFailure(error) { diagnostics.append("DNS 解析失败") }
                    throw error
                }
            }
        }
    }

    private func completeMotionIfNeeded() async throws {
        guard preferLive, applicationIsActive, !scheduledBackgroundWork,
              let id = currentWorkID, let page = pageURL, AlbumSavePolicy.workID(from: page) == id,
              !ShareLink.isXHS(page), let note = URL(string: "https://www.douyin.com/note/\(id)"),
              candidates.contains(where: { $0.kind == .image && !$0.hasPairedVideo }) else { return }
        let before = candidates.filter(\.hasPairedVideo).count
        batchProgress = "正在检查原作品的实况片段…"
        defer { batchProgress = nil }
        // The public desktop page may stream motion data omitted from the mobile preview.
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 8
        config.httpShouldSetCookies = false
        config.urlCache = nil
        do {
            let (stream, response) = try await pageBytes(URLRequest(url: note), configuration: config)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, let final = response.url,
                  AlbumSavePolicy.workID(from: final) == id, response.expectedContentLength <= 6_000_000 else { return }
            let reader = Task.detached(priority: .utility) { () throws -> Data in
                var body = Data()
                for try await byte in stream {
                    guard body.count < 6_000_000 else { throw DouCunError.unsupportedPage }
                    body.append(byte)
                }
                return body
            }
            let data = try await withTaskCancellationHandler {
                try await reader.value
            } onCancel: { reader.cancel() }
            try Task.checkCancellation()
            let extra = await Task.detached(priority: .utility) {
                VideoParser.parse(html: String(decoding: data, as: UTF8.self), pageURL: final, ownedAlbumsOnly: true).candidates
            }.value
            try Task.checkCancellation()
            candidates = VideoParser.supplement(candidates, workID: id, page: final, extra: extra)
            let added = candidates.filter(\.hasPairedVideo).count - before
            if journal.enabled { trace.page("实况补查 · 候选 \(extra.count) · 新增配对 \(added)") }
            diagnostics.append("同作品补查取得 \(added) 个新实况片段。")
            if added > 0 { clearRecoveredMotionWarnings() }
        } catch {
            try Task.checkCancellation()
            if journal.enabled { trace.page("实况补查失败 · " + FailureLog.Trace.code(error)) }
            diagnostics.append("作品页补查未完成，保留已取得的资源。")
        }
    }

    private func clearRecoveredMotionWarnings() {
        let recovered = Set(candidates.filter(\.hasPairedVideo).compactMap(\.imageIndex))
        if let warning = mediaAvailabilityWarning {
            let remaining = warning.split(separator: " ").filter { part in
                !recovered.contains { part == "第\($0)项实况动态未取得，本次仅有静态图。" }
            }
            mediaAvailabilityWarning = remaining.isEmpty ? nil : remaining.joined(separator: " ")
        }
        if candidates.filter({ $0.kind == .image }).allSatisfy(\.hasPairedVideo) { motionInspectionIncomplete = false }
        needsManualWeb = motionInspectionIncomplete || mediaAvailabilityWarning != nil
    }

    private func resolveMedia(_ url: URL, using browser: BrowserModel) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25; config.timeoutIntervalForResource = 40; config.urlCache = nil
        for cookie in cookies { config.httpCookieStorage?.setCookie(cookie) }
        var next: URL? = ShareLink.isXHS(url) ? nil : url
        var lastMessage: String?
        var initialPhotos: (ParsedPage, URL)?
        var originalSlidesPage: URL?
        do {
            for attempt in 0..<2 {
                guard let current = next else { break }
                try Task.checkCancellation()
                var request = URLRequest(url: current, cachePolicy: .reloadIgnoringLocalCacheData)
                request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                request.setValue(ShareLink.mobileUserAgent, forHTTPHeaderField: "User-Agent")
                let (stream, response) = try await pageBytes(request, configuration: config)
                guard let http = response as? HTTPURLResponse else { throw DouCunError.noVideo }
                guard let finalURL = response.url, ShareLink.isAllowedPage(finalURL) else { throw DouCunError.unsafeURL }
                pageURL = finalURL
                if attempt == 0 && finalURL.pathComponents.contains("slides") { originalSlidesPage = finalURL }
                guard http.statusCode == 200 else { throw DouCunError.http(http.statusCode) }
                // Keep bounded response consumption and parsing off the UI actor.
                let worker = Task.detached(priority: .userInitiated) {
                    var data = Data()
                    for try await byte in stream {
                        if data.count >= 3 * 1024 * 1024 { throw DouCunError.unsupportedPage }
                        data.append(byte)
                    }
                    try Task.checkCancellation()
                    return VideoParser.parse(html: String(decoding: data, as: UTF8.self), pageURL: finalURL)
                }
                let parsed = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                if journal.enabled {
                    trace.page("直接解析 \(attempt+1) · HTTP 200 · \(parsed.candidates.count) 个候选 · \(parsed.candidates.filter(\.hasPairedVideo).count) 个配对")
                }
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
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if case DouCunError.unsafeURL = error { throw error }
            if journal.enabled { trace.page("直接请求失败 · " + FailureLog.Trace.code(error)) }
        }
        if let lastMessage { diagnostics.append("直接请求提示：" + lastMessage) }
        try Task.checkCancellation()
        usedAutomaticWeb = true
        notify("正在自动网页解析…不需要打开网页，完成后存入 App。")
        do {
            let browserPage = originalSlidesPage ?? pageURL ?? url
            pageURL = browserPage
            let work = AlbumSavePolicy.workID(from: browserPage)
            let pages = initialPhotos == nil || preferLive
                ? VideoDownloadPolicy.inspectionPages(browserPage) : [browserPage]
            var snapshot: BrowserSnapshot?
            for (index, target) in pages.enumerated() {
                try Task.checkCancellation()
                if index > 0 {
                    guard applicationIsActive, !scheduledBackgroundWork else { break }
                    batchProgress = "正在自动重新解析作品 \(index + 1)/\(pages.count)"
                    try await Task.sleep(nanoseconds: VideoDownloadPolicy.inspectionDelay)
                    guard applicationIsActive, !scheduledBackgroundWork else { break }
                }
                defer {
                    if journal.enabled { trace.page("网页轮次 \(index+1) · " + browser.probeSummary) }
                }
                do {
                    let result = try await browser.resolveAutomatically(target, revision: cookieRevision)
                    if let work, AlbumSavePolicy.workID(from: result.page) != work { throw DouCunError.unsafeURL }
                    if initialPhotos != nil && !result.candidates.contains(where: { $0.kind == .image }) {
                        throw DouCunError.noVideo
                    }
                    guard !result.candidates.isEmpty, AlbumSavePolicy.workID(from: result.page) != nil else {
                        throw DouCunError.noVideo
                    }
                    snapshot = result
                    break
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                    if case DouCunError.unsafeURL = error { throw error }
                    if error is PageUnavailable || index + 1 == pages.count { throw error }
                }
            }
            guard let result = snapshot else { throw DouCunError.noVideo }
            try Task.checkCancellation()
            cookies = result.cookies
            var resolved = result.candidates
            if let (initial, firstPage) = initialPhotos, let id = AlbumSavePolicy.workID(from: firstPage) {
                resolved = VideoParser.supplement(resolved, workID: id, page: result.page, extra: initial.candidates)
            }
            try applyMedia(resolved, page: result.page, title: result.title, diagnostic: result.diagnostic)
            if resolved.contains(where: \.hasPairedVideo) { clearRecoveredMotionWarnings() }
            if let diagnostic = result.diagnostic { diagnostics.append(diagnostic) }
        } catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch {
            guard !(error is PageUnavailable), let (fallback, fallbackPage) = initialPhotos else { throw error }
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
        } catch {
            needsManualWeb = true
            notify(diagnostic ?? error.localizedDescription, error: true)
            journal.record(stage: .parsing, permission: false, live: false, web: true,
                           images: discovered.filter { $0.kind == .image }.count,
                           videos: discovered.filter { $0.kind == .video }.count,
                           failed: 0, messages: [status], page: page, input: inputPage)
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
        guard !busy, !removingDownloads, !selected.isEmpty, let workID = currentWorkID else { return }
        if confirmIfAllSaved && !force && compilation(for: selected) == nil && selected.allSatisfy({ isFullySaved($0) }) {
            resavePrompt = AlbumResavePrompt(workID: workID, candidates: selected,
                message: "这些项目已在 App 内，重新下载会替换原缓存。")
            return
        }
        if !recovering { pendingSave = nil; resolutionRetry = nil }
        checkpoint(selected, force: force)
        beginOperation()
        operation = Task {
            defer { finishOperation() }
            do { try Task.checkCancellation(); try await performSaveBatch(selected, force: force) }
            catch is CancellationError { reportCancellation() }
            catch let error as URLError where error.code == .cancelled { reportCancellation() }
            catch {
                if !applicationIsActive && !scheduledBackgroundWork { pauseRequested = true }
                else { notify(error.localizedDescription, error: true) }
            }
        }
    }

    private func beginOperation() {
        SaveFeedback.shared.begin()
        downloader.report = { SaveFeedback.shared.rate($0, fraction: $1) }
        busy = true; isResolving = false; resavePrompt = nil; needsPhotosPermission = false
        pausedForSpace = false
        renewedAlbum = nil
        checkedAlbum = false
        pauseRequested = false; waitingToResume = false; userPaused = false; operationCancelled = false
        stage = .ready
        beginBackgroundExecution()
        itemFailureStage = nil; failedRoute = nil
        trace = FailureLog.Trace()
        if journal.enabled {
            trace.page("环境 · " + (applicationIsActive ? "前台" : "后台") + " · 实况 " + (preferLive ? "开" : "关") + " · 智能 DNS 开")
        }
        exportedItems = 0; exportFailures = 0; albumWarning = ""
        savedThisOperation = 0; skippedThisOperation = 0; failedThisOperation = 0; exhaustedTransfers = 0
        silentMotionCount = 0; livePhotoSavedCount = 0; staticFallbackCount = 0; animatedCount = 0; motionVideoCount = 0; staticCount = 0
        downloader.resetProgress(); batchProgress = nil
        notify("正在准备下载到 App…")
    }

    private func finishOperation() {
        endBackgroundExecution()
        #if DEBUG && targetEnvironment(simulator)
        debugBackgroundEvent?.cancel(); debugBackgroundEvent = nil
        #endif
        let failedStage = itemFailureStage ?? stage
        let interrupted = pauseRequested && pendingSave != nil && pendingSave?.isComplete != true
        if !interrupted, !operationCancelled, let page = inputPage ?? pendingSave?.page {
            downloads.record(page, failure: isError, resolved: currentWorkID == nil ? nil : pageURL)
            persistQueue()
        }
        waitingToResume = interrupted
        if interrupted {
            stage = .paused
            notify(pausedForSpace ? "空间不足，已保留进度。请清理存储空间后点“继续保存”。" : userPaused ? "已暂停，进度已保留；点“继续保存”后恢复。" : "后台保存已暂停，进度已保留；系统安排或回到 App 后继续。")
        } else {
            pendingSave = nil; persistPendingSave()
            userPaused = false
            stage = operationCancelled ? .ready : (isError ? .failed : .completed)
        }
        if stage == .failed {
            if journal.enabled {
                trace.page("结果 · 已存 \(savedThisOperation) · 跳过 \(skippedThisOperation) · 失败 \(failedThisOperation) · 静态回退 \(staticFallbackCount) · 达重试上限 \(exhaustedTransfers)")
            }
            journal.record(stage: failedStage, permission: needsPhotosPermission,
                           live: staticFallbackCount > 0 || motionInspectionIncomplete,
                           web: usedAutomaticWeb, images: imageCandidates.count, videos: videoCandidates.count,
                           failed: failedThisOperation, messages: [status] + diagnostics.suffix(16).reversed(),
                           page: pageURL, input: inputPage, redirect: failedRoute, trace: trace)
        }
        if stage == .completed && savedThisOperation > 0 && UIApplication.shared.applicationState == .active {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        SaveFeedback.shared.finish(stage, saved: savedThisOperation, failed: failedThisOperation,
                                   exported: exportedItems, exportFailures: exportFailures)
        transferringKey = nil
        processingTransferEvents = false
        if !interrupted { SystemTransfers.shared.discardCompleted() }
        if !interrupted || userPaused { BackgroundSaveScheduler.shared.clear() }
        busy = false; isResolving = false; batchProgress = nil; operation = nil
        refreshCache()
        writeDebugReport()
        if let browser = recoveryBrowser {
            Task { [weak self] in
                guard let self else { return }
                if interrupted {
                    if !self.userPaused { _ = self.resumePendingSave(using: browser) }
                }
                self.completeScheduledWorkIfIdle()
                self.runNextDownload(using: browser)
            }
        }
    }

    private func reportCancellation() {
        if pauseRequested {
            if pendingSave?.isComplete == true { notify("本次已存入 App \(savedThisOperation) 项，临时文件已清理。") }
            return
        }
        notify("已取消。本次已存入 App \(savedThisOperation) 项，跳过已保存 \(skippedThisOperation) 项；可用下载按钮继续未完成项目。")
    }

    private func exportCached(_ key: String) async {
        if let entry = cached(key) {
            var access = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            if access == .notDetermined {
                access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            }
            if access == .authorized || access == .limited {
                do {
                    let canVerify = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
                    let plan = try await AlbumWriter.shared.save([entry], fullAccess: canVerify, addOnly: true)
                    exportedItems += plan.missing.count
                    if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
                        await AlbumWriter.shared.organize(requestAccess: true)
                    }
                } catch {
                    exportFailures += 1
                    albumWarning = "部分内容未存入相册，请检查可用空间后在分享页手动保存。"
                    journal.recordFailure(.album, items: [entry], permission: false, error: error, automatic: true)
                }
            } else {
                exportFailures += 1
                albumWarning = "未获得添加照片权限，请在系统设置中允许后到分享页手动保存。"
                journal.recordFailure(.album, items: [entry], permission: true, automatic: true)
            }
        } else {
            exportFailures += 1
            albumWarning = "媒体缓存不可用，未存入相册，请检查缓存上限后重新下载。"
        }
    }

    private struct Compilation {
        let candidate: VideoCandidate
        let key: String
        let edition: String
        let clips: [VideoCandidate]
    }

    private func compilation(for selected: [VideoCandidate], force: Bool = false) -> Compilation? {
        guard selected.count > 1, preferLive, currentWorkID?.hasPrefix("xhs-") == true,
              UserDefaults.standard.object(forKey: "liveMovie") as? Bool ?? true,
              !motionInspectionIncomplete, mediaAvailabilityWarning == nil, let pageURL else { return nil }
        let clips = albumCandidates.filter { $0.hasPairedVideo }
        guard clips.count >= 2 else { return nil }
        let edition = "silent:" + clips.map { String($0.imageIndex ?? 0) }.joined(separator: ",")
        // The probe caps source albums at 50. Slot 51 is local and never downloaded.
        let candidate = VideoCandidate(url: pageURL, source: "实况合集", kind: .video, albumIndex: 51)
        let key = itemKey(candidate)
        guard !key.isEmpty, force || cached(key)?.cache?.compilationEdition != edition else { return nil }
        return Compilation(candidate: candidate, key: key, edition: edition, clips: clips)
    }

    private func saveCompilation(_ movie: Compilation) async throws {
        let urls = try movie.clips.map { clip -> URL in
            guard let entry = cached(itemKey(clip)), entry.live,
                  let url = RecentMediaCache.local.resolve(entry.cache, motion: true)
            else { throw MediaOperationError(message: "缺少实况片段") }
            return url
        }
        transferringKey = movie.key
        stage = .preparing
        batchProgress = "正在合成实况视频"
        SaveFeedback.shared.change(.preparing, item: batchProgress)
        let out = try TransferFiles.newURL(extension: "mp4")
        defer { TransferFiles.remove(out) }
        videoSeconds = try await LiveAlbumMovie.render(urls, to: out)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: out))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 360, height: 360)
        if let image = try? await generator.image(at: .zero).image { thumbnails[movie.key] = UIImage(cgImage: image) }
        var copy = try await writeResource(out)
        copy.compilationEdition = movie.edition
        try remember(movie.candidate, key: movie.key, live: false, copy: copy, motionVideo: false)
        recordSuccessfulSave(movie.key)
        savedThisOperation += 1
        if AlbumSavePolicy.shouldExportMedia(movie.key, enabled: UserDefaults.standard.object(forKey: "autoAlbumVideos") as? Bool ?? true) {
            await exportCached(movie.key)
        }
    }

    private var pausedForSpace = false
    private var renewedAlbum: BrowserSnapshot?
    private var checkedAlbum = false

    private func pauseForSpace() {
        pausedForSpace = true
        pauseRequested = true
        userPaused = true
    }

    private func awaitConnection(_ error: Error) async throws {
        guard let code = (error as? URLError)?.code,
              [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed].contains(code) else { return }
        let monitor = NWPathMonitor()
        monitor.start(queue: DispatchQueue.global(qos: .utility))
        defer { monitor.cancel() }
        for tick in 0..<120 {
            try await Task.sleep(nanoseconds: 500_000_000)
            if monitor.currentPath.status == .satisfied { return }
            if tick == 0 {
                batchProgress = "网络已断开，正在等待恢复…"
                SaveFeedback.shared.change(.downloading, item: batchProgress)
            }
        }
        pauseRequested = true
        userPaused = true
        throw CancellationError()
    }

    private func performSaveBatch(_ selected: [VideoCandidate], force: Bool) async throws {
        checkpoint(selected, force: force)
        if applicationIsActive {
            _ = await SaveFeedback.requestAlerts()
        }
        let ahead = ImageAhead()
        imageAhead = ahead
        defer { ahead.close(); imageAhead = nil }
        let canOverlap = selected.count > 1 && selected.allSatisfy { $0.kind == .image && !$0.hasPairedVideo }
            && !scheduledBackgroundWork && !processingTransferEvents
            && ((try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? 0) > 256 * 1024 * 1024
        for (index, candidate) in selected.enumerated() {
            try Task.checkCancellation()
            let key = itemKey(candidate)
            guard !key.isEmpty else { throw MediaOperationError(message: "无法建立作品保存标识，已停止，避免误保存或重复。") }
            if !force && isFullySaved(candidate) { skippedThisOperation += 1; markProcessed(key); continue }
            if let free = try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity, free < 8 * 1024 * 1024 {
                pauseForSpace()
                return
            }
            failedItems[key] = nil
            forcedRetryKeys.remove(key)
            batchProgress = selected.count > 1 ? "第 \(index + 1) / \(selected.count) 项"
                : (candidate.kind == .image ? "正在下载图片" : "正在下载视频")
            transferringKey = key
            stage = .downloading
            SaveFeedback.shared.change(.downloading, item: batchProgress)
            notify("正在保存\(candidate.kind == .image ? "图片" : "视频")到 App…可切换 App，系统允许时会在后台继续。")
            do {
                #if DEBUG && targetEnvironment(simulator)
                let args = ProcessInfo.processInfo.arguments
                if let i = args.firstIndex(of: "--test-fail-image"), args.indices.contains(i + 1),
                   candidate.kind == .image, candidate.imageIndex == Int(args[i + 1]) {
                    throw MediaOperationError(message: "模拟器验收注入的单项失败。")
                }
                #endif
                // Pair adjacent ordinary images only. Always finish the current slot first.
                if canOverlap, index.isMultiple(of: 2), index+1 < selected.count, applicationIsActive,
                   !ProcessInfo.processInfo.isLowPowerModeEnabled, ProcessInfo.processInfo.thermalState.rawValue < 2,
                   force || !isFullySaved(selected[index+1]) {
                    ahead.start(selected[index+1], at: index+1)
                }
                let (outcome, copy) = try await downloadAndSave(candidate, key: key, index: index, preserveExistingStatic: !force && cached(key) != nil)
                if outcome != .existingStatic {
                    var copy = copy
                    if candidate.isOriginalNoteImage {
                        if copy?.framePoster != true { copy?.originalImage = true }
                    }
                    try remember(candidate, key: key, live: outcome == .live, copy: copy, motionVideo: outcome == .motionVideo)
                }
                let exportMedia = outcome != .existingStatic && AlbumSavePolicy.shouldExportMedia(key,
                    enabled: UserDefaults.standard.object(forKey: "autoAlbumVideos") as? Bool ?? true)
                switch outcome {
                case .live:
                    recordSuccessfulSave(key, livePhoto: true); savedThisOperation += 1; livePhotoSavedCount += 1
                    liveFallbackKeys.remove(key)
                case .animated, .motionVideo:
                    recordSuccessfulSave(key, motion: true)
                    savedThisOperation += 1
                    if outcome == .animated { animatedCount += 1 } else { motionVideoCount += 1 }
                    liveFallbackKeys.remove(key)
                case .standard:
                    if candidate.kind == .image { staticCount += 1 }
                    recordSuccessfulSave(key); savedThisOperation += 1
                case .staticFallback:
                    if copy?.motion != nil { motionVideoCount += 1 }
                    staticCount += 1
                    recordSuccessfulSave(key); savedThisOperation += 1; staticFallbackCount += 1
                    liveFallbackKeys.insert(key)
                case .existingStatic:
                    skippedThisOperation += 1; staticFallbackCount += 1; liveFallbackKeys.insert(key)
                }
                markProcessed(key)
                if exportMedia { await exportCached(key) }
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
                if journal.enabled { trace.failure("第 \(index+1) 项终止 · " + stage.rawValue + " · " + FailureLog.Trace.code(error)) }
                itemFailureStage = stage
                failedThisOperation += 1; failedItems[key] = error.localizedDescription
                if force { forcedRetryKeys.insert(key) }
                diagnostics.append("第 \(candidate.imageIndex ?? index + 1) 项保存失败：\(error.localizedDescription)")
                markProcessed(key)
            }
        }
        if failedThisOperation == 0, staticFallbackCount == 0, let movie = compilation(for: selected, force: force) {
            do { try await saveCompilation(movie) }
            catch {
                try Task.checkCancellation()
                notify("已保留单张实况，合集生成失败。请检查可用空间后重新粘贴链接。", error: true)
                return
            }
        }
        if savedThisOperation == 0 && failedThisOperation == 0 && skippedThisOperation > 0 && staticFallbackCount == 0 && !motionInspectionIncomplete && mediaAvailabilityWarning == nil {
            notify("这些项目已保存过，本次已跳过。")
        } else {
            let attemptsNotice = exhaustedTransfers > 0 ? "；已有 \(exhaustedTransfers) 个文件尝试 \(VideoAttempts.limit) 次仍失败，已停止重试。" : ""
            notify("已存入 App \(savedThisOperation) 项" + attemptsNotice +
                   (exportedItems > 0 ? "，已存入相册 \(exportedItems) 项" : "") +
                   (exportFailures > 0 ? "；\(exportFailures) 项未存入相册，请检查权限和空间后在分享页手动保存。" : "") +
                   (livePhotoSavedCount > 0 ? "（含实况 \(livePhotoSavedCount) 项）" : "") +
                   (skippedThisOperation > 0 ? "，跳过已保存 \(skippedThisOperation) 项" : "") +
                   (silentMotionCount > 0 ? "；\(silentMotionCount) 项使用无声兼容模式" : "") +
                   (motionVideoCount > 0 ? "；已单独保留 \(motionVideoCount) 个动态视频" : "") +
                   (staticFallbackCount > 0 ? "；\(staticFallbackCount) 项实况未完成，已保留静态照片，可重试实况。" : "") +
                   (motionInspectionIncomplete ? "；网页动态检测未完成，本次仅按已取得的静态资源保存，可手动处理后重试。" : "") +
                   (mediaAvailabilityWarning.map { "；部分作品媒体未取得：" + $0 } ?? "") +
                   (failedThisOperation > 0 ? "；\(failedThisOperation) 项保存失败。" : " 临时文件已清理。"),
                   error: failedThisOperation > 0 || staticFallbackCount > 0 || motionInspectionIncomplete || mediaAvailabilityWarning != nil)
        }
    }

    private func downloadAndSave(_ candidate: VideoCandidate, key: String, index: Int, preserveExistingStatic: Bool = false) async throws -> (PhotoSaveOutcome, RecentMediaCache.Copy?) {
        let prefetched = imageAhead?.attempted(index) == true
        let staged = index.isMultiple(of: 2) ? nil : await imageAhead?.take(at: index)
        let file: TemporaryMedia
        if let staged {
            do {
                try await Task.detached(priority: .utility) { try ImageSupport.validate(staged) }.value
                try Task.checkCancellation()
                let size = try staged.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                file = TemporaryMedia(url: staged, kind: .image, bytes: Int64(size))
            } catch {
                TransferFiles.remove(staged)
                imageAhead?.close()
                try Task.checkCancellation()
                file = try await downloadValidated(candidate, prefetched: prefetched)
            }
        } else {
            file = try await downloadValidated(candidate, prefetched: prefetched)
        }
        defer { TransferFiles.remove(file.url) }
        if file.kind == .image {
            let thumbnail = await Task.detached(priority: .utility) { ImageSupport.thumbnail(file.url, maximumPixels: 360) }.value
            if let thumbnail { thumbnails[key] = UIImage(cgImage: thumbnail) }
        }
        videoSeconds = nil
        if file.kind == .video {
            stage = .preparing
            let preview = await Task.detached(priority: .utility) { () -> (CGImage?, Int?) in
                let asset = AVURLAsset(url: file.url)
                let seconds = try? await asset.load(.duration).seconds
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 360, height: 360)
                let frame = try? await generator.image(at: .zero).image
                return (frame, seconds.flatMap { $0.isFinite && $0 >= 0 && $0 < 1e8 ? Int($0.rounded()) : nil })
            }.value
            videoSeconds = preview.1
            if let frame = preview.0 { thumbnails[key] = UIImage(cgImage: frame) }
        }
        var attemptedMotion = false
        var motionStage = "动态片段下载失败"
        if preferLive, file.kind == .image {
            do {
                if let video = try await motionResource(for: file, candidate: candidate) {
                    attemptedMotion = true
                    defer { TransferFiles.remove(video.url) }
                    try Task.checkCancellation()
                    let noteLive = candidate.hasPairedVideo && currentWorkID?.hasPrefix("xhs-") == true
                    motionStage = "实况缓存失败"
                    for attempt in 1...3 {
                        try Task.checkCancellation()
                        stage = .preparing
                        batchProgress = "正在合成实况照片 \(attempt)/3"
                        let framePoster = noteLive && (!candidate.isOriginalNoteImage || attempt == 3)
                        let pair: LivePhotoResources
                        do {
                            pair = try await LivePhotoBuilder.prepare(photoURL: file.url, videoURL: video.url, attempt: attempt, framePoster: framePoster)
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            try Task.checkCancellation()
                            diagnostics.append(LivePhotoBuilder.failureStage(error) + "（第 \(attempt) 次）：" + error.localizedDescription)
                            continue
                        }
                        defer { TransferFiles.remove(pair.photoURL); TransferFiles.remove(pair.videoURL) }
                        if framePoster {
                            let preview = await Task.detached(priority: .utility) {
                                ImageSupport.thumbnail(pair.photoURL, maximumPixels: 360)
                            }.value
                            thumbnails[key] = preview.map { UIImage(cgImage: $0) }
                        }
                        var id = try await writeResource(pair.photoURL, motion: pair.videoURL)
                        if framePoster { id.framePoster = true }
                        diagnostics.append("实况配对校验通过（第 \(attempt) 次）。")
                        if attempt == 3 { silentMotionCount += 1 }
                        return (.live, id)
                    }
                    let originals = try await writeResource(file.url, motion: video.url)
                    return (.staticFallback, originals)
                }
            } catch is CancellationError { throw CancellationError() }
            catch let error as URLError where error.code == .cancelled { throw CancellationError() }
            catch {
                attemptedMotion = true
                if error is EmbeddedMotionError { motionStage = "内嵌动态片段检测失败" }
                diagnostics.append(motionStage + "：" + error.localizedDescription)
                try Task.checkCancellation()
                if preserveExistingStatic { return (.existingStatic, nil) }
            }
        }
        try Task.checkCancellation()
        stage = .preparing
        let resource = try await Task.detached(priority: .utility) { try ImageSupport.photosResource(file) }.value
        defer { if resource != file.url { TransferFiles.remove(resource) } }
        let identifier = try await writeResource(resource)
        if file.kind == .image, ["png", "gif"].contains(resource.pathExtension.lowercased()), ImageSupport.animated(resource) {
            return (.animated, identifier)
        }
        return (attemptedMotion ? .staticFallback : .standard, identifier)
    }

    private func writeResource(_ resource: URL, motion: URL? = nil) async throws -> RecentMediaCache.Copy {
        try Task.checkCancellation()
        guard !needsHistoryLoad else { throw MediaOperationError(message: "暂时无法读取最近保存，请解锁后重试。") }
        stage = .writing
        let cover = transferringKey.flatMap { thumbnails[$0]?.jpegData(compressionQuality: 0.72) }
        do {
            return try await withCheckedThrowingContinuation { continuation in
                RecentMediaCache.io.async {
                    continuation.resume(with: Result { try RecentMediaCache.local.store(resource, motion: motion, cover: cover) })
                }
            }
        } catch {
            if (error as NSError).domain == NSCocoaErrorDomain && (error as NSError).code == NSFileWriteOutOfSpaceError {
                pauseForSpace()
                throw CancellationError()
            }
            throw MediaOperationError(message: "无法存入 App，请检查剩余空间或调高「最近保存」的缓存上限后重试。")
        }
    }

    private struct EmbeddedMotionError: LocalizedError {
        let cause: Error
        var errorDescription: String? { cause.localizedDescription }
    }

    private func motionResource(for photo: TemporaryMedia, candidate: VideoCandidate) async throws -> TemporaryMedia? {
        var downloadError: Error?
        if let paired = candidate.pairedVideoURLs.first {
            do {
                return try await downloadValidated(VideoCandidate(
                    url: paired, source: "Live Photo 配对视频", kind: .video,
                    alternativeURLs: Array(candidate.pairedVideoURLs.dropFirst())
                ), parent: candidate)
            } catch is CancellationError { throw CancellationError() }
            catch let error as URLError where error.code == .cancelled { throw CancellationError() }
            catch { downloadError = error }
        }
        try Task.checkCancellation()
        let clip = try await Task.detached(priority: .utility) { () -> TemporaryMedia? in
            guard photo.url.pathExtension.lowercased() == "jpg" || photo.url.pathExtension.lowercased() == "jpeg",
                  let data = MediaValidation.motionClip(in: try Data(contentsOf: photo.url, options: .mappedIfSafe)) else { return nil }
            let url = try TransferFiles.newURL(extension: "mp4")
            try data.write(to: url, options: .atomic)
            return TemporaryMedia(url: url, kind: .video, bytes: Int64(data.count))
        }.value
        guard let clip else {
            if let downloadError { throw downloadError }
            return nil
        }
        do {
            try Task.checkCancellation()
            try await validateVideo(clip.url)
            diagnostics.append("已验证 JPEG 内嵌动态视频。")
            return clip
        } catch {
            TransferFiles.remove(clip.url)
            try Task.checkCancellation()
            throw EmbeddedMotionError(cause: error)
        }
    }

    #if DEBUG && targetEnvironment(simulator)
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

    #endif

    private func validateVideo(_ url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let protected = try await asset.load(.hasProtectedContent)
        let playable = try await asset.load(.isPlayable)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard !protected, playable, !tracks.isEmpty else { throw DouCunError.invalidDownload }
    }

    private func downloadValidated(_ candidate: VideoCandidate, prefetched: Bool = false, parent: VideoCandidate? = nil) async throws -> TemporaryMedia {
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
        let single = parent == nil && candidate.kind == .video && candidate.albumIndex == nil
        var plan = VideoAttempts(urls, kind: candidate.kind, prefetched: prefetched)
        let available = candidate.kind == .video ? VideoDownloadPolicy.current(urls) : urls
        if available.isEmpty {
            lastError = DouCunError.expiredVideo
            diagnostics.append("视频地址已过期")
        }
        var refreshReason: String?
        var redirected = Set<URL>()
        var rejectedRoute: FailureLog.Redirect?
        var refreshed = false
        var referer = pageURL
        var transferCookies = cookies
        var refreshCount = 0
        var dns = DNSRecovery()
        while !plan.exhausted {
            let priorRefreshCount = refreshCount
            if !single, refreshCount == 0, refreshReason != nil || !plan.hasCurrent,
               let id = currentWorkID, let page = pageURL, AlbumSavePolicy.workID(from: page) == id,
               applicationIsActive, !scheduledBackgroundWork, let browser = recoveryBrowser {
                refreshCount = 1
                let original = parent ?? candidate
                let key = itemKey(original)
                if !checkedAlbum {
                    checkedAlbum = true
                    batchProgress = "正在刷新图集未完成项…"
                    usedAutomaticWeb = true
                    let snapshot = try? await browser.resolveAutomatically(page, revision: cookieRevision)
                    try Task.checkCancellation()
                    if let snapshot, AlbumSavePolicy.workID(from: snapshot.page) == id { renewedAlbum = snapshot }
                }
                if let snapshot = renewedAlbum, !key.isEmpty,
                   let match = snapshot.candidates.first(where: {
                       ($0.imageIndex != nil || $0.albumIndex != nil) && $0.kind == original.kind &&
                       AlbumSavePolicy.itemKey(workID: id, candidate: $0) == key
                   }) {
                    let fresh = parent == nil ? match.urls : match.pairedVideoURLs
                    plan.refresh(fresh)
                    referer = snapshot.page
                    transferCookies = snapshot.cookies
                }
            }
            if single, refreshCount < 2,
               let rejection = refreshReason ?? (plan.hasCurrent ? nil : "视频地址已过期"),
               albumCandidates.count == 1, albumCandidates.first?.id == candidate.id,
               let id = currentWorkID, let page = pageURL, AlbumSavePolicy.workID(from: page) == id,
               applicationIsActive, !scheduledBackgroundWork, let browser = recoveryBrowser {
                refreshCount += 1
                refreshed = true
                usedAutomaticWeb = true
                diagnostics.append(rejection)
                batchProgress = "正在重新获取视频地址…"
                try Task.checkCancellation()
                do {
                    let mobile = ShareLink.isXHS(page) ? page : URL(string: "https://m.douyin.com/share/video/\(id)/")
                    let target = refreshCount == 1 ? Self.canonicalWorkURL(from: page) ?? page : mobile ?? page
                    let snapshot = try await browser.resolveAutomatically(target, revision: cookieRevision)
                    try Task.checkCancellation()
                    guard !snapshot.hasStructuredAlbum, !snapshot.hasStructuredImages else { throw DouCunError.noVideo }
                    let fresh = VideoDownloadPolicy.refreshedURLs(workID: id, page: snapshot.page,
                        candidates: snapshot.candidates, attempted: plan.tried, redirected: redirected)
                    if journal.enabled { trace.page("地址刷新 \(refreshCount) · 可用 \(fresh.count) · " + browser.probeSummary) }
                    if !fresh.isEmpty {
                        plan.refresh(fresh)
                        referer = snapshot.page
                        transferCookies = snapshot.cookies
                        batchProgress = "正在尝试同一作品的备用地址…"
                    }
                } catch is CancellationError { throw CancellationError() }
                catch let error as URLError where error.code == .cancelled { throw CancellationError() }
                catch {
                    if journal.enabled { trace.page("地址刷新 \(refreshCount) 失败 · " + FailureLog.Trace.code(error) + " · " + browser.probeSummary) }
                    diagnostics.append("备用地址获取失败：" + error.localizedDescription)
                }
            }
            refreshReason = nil
            guard let url = plan.next() else {
                if refreshCount > priorRefreshCount && refreshCount < 2 {
                    continue
                }
                break
            }
            let label = candidate.kind == .image ? "图片" : "视频"
            if single || plan.tried.count > 1 {
                let slot = parent?.imageIndex ?? candidate.imageIndex ?? candidate.albumIndex
                batchProgress = (slot.map { "第 \($0) 项 · " } ?? "") + (parent == nil ? plan.progressText : plan.progressText.replacingOccurrences(of: "视频", with: "动态片段"))
                SaveFeedback.shared.change(.downloading, item: batchProgress)
            }
            try Task.checkCancellation()
            var temporary: URL?
            let attemptStart = ProcessInfo.processInfo.systemUptime
            var usedForeground = false
            do {
                let file: URL
                if dns.provider == nil, !refreshed, plan.tried.count == 1, let job = pendingSave, let key = transferringKey, job.remainingKeys?.contains(key) == true,
                   TransferMeter.directCDN(url, kind: candidate.kind) {
                    defer { if !applicationIsActive { beginBackgroundExecution() } }
                    file = try await SystemTransfers.shared.download(url, key: transferKey(job, key),
                        kind: candidate.kind, referer: referer, meter: downloader)
                } else {
                    usedForeground = true
                    file = try await withResolver(dns.provider) {
                        try await downloader.download(url, kind: candidate.kind, referer: referer, cookies: transferCookies, freshRoute: refreshed)
                    }
                }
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
                if journal.enabled {
                    let ms = Int((ProcessInfo.processInfo.systemUptime - attemptStart) * 1000)
                    let slot = candidate.albumIndex ?? candidate.imageIndex ?? albumCandidates.first(where: { itemKey($0) == transferringKey })?.imageIndex ?? 1
                    var outcome = FailureLog.Trace.code(error)
                    if let refusal = error as? MediaRedirectError {
                        outcome = refusal.reason.rawValue
                        if let route = refusal.route {
                            outcome += " · 第 \(route.hop) 跳 \(route.source) → \(route.destination)"
                        }
                    }
                    let mode = usedForeground ? "应用" : "系统"
                    let bytes = usedForeground ? " · \(downloader.transferred)/\(downloader.expectedBytes) B" : ""
                    let route = FailureLog.Trace.route(url)
                    let kind = candidate.source == "Live Photo 配对视频" ? "动态片段" : label
                    trace.failure("第 \(slot) 项\(kind) · 尝试 \(plan.tried.count)/\(VideoAttempts.limit) · \(mode) · 候选 \(urls.count) · 刷新 \(refreshCount) · \(route) · \(outcome) · \(ms) ms\(bytes)")
                }
                if DNSRecovery.isLookupFailure(error) {
                    diagnostics.append("DNS 解析失败")
                    imageAhead?.close()
                }
                if case DouCunError.tooLarge = error { throw error }
                if case DouCunError.imageTooLarge = error { throw error }
                if (error as NSError).domain == NSCocoaErrorDomain && (error as NSError).code == NSFileWriteOutOfSpaceError {
                    pauseForSpace()
                    throw CancellationError()
                }
                try await awaitConnection(error)
                _ = dns.advance(error, enabled: true)
                if let refusal = error as? MediaRedirectError {
                    if refusal.reason == .untrustedDestination {
                        redirected.insert(url)
                        rejectedRoute = refusal.route
                    }
                    if refusal.reason.canRefreshVideo { refreshReason = refusal.detail }
                } else if case DouCunError.http(let code) = error, [403, 410].contains(code) {
                    refreshReason = "视频地址返回 HTTP \(code)"
                    if !usedForeground { redirected.insert(url) }
                } else if case DouCunError.expiredVideo = error {
                    refreshReason = "视频地址已过期"
                    plan.reject(url)
                } else if case DouCunError.unsafeURL = error, !usedForeground {
                    refreshReason = "重新确认原始地址"
                    redirected.insert(url)
                } else if usedForeground && downloader.upgradedRedirect {
                    refreshReason = "视频跳转升级为 HTTPS 后下载或校验失败"
                }
                guard !plan.exhausted else { break }
                if candidate.kind == .image { imageAhead?.close() }
                if plan.switchLine() {
                    diagnostics.append("原播放线路不可用，自动切换同一作品的播放线路。")
                    // After two rejected routes, allow a refreshed same-work URL to replace
                    // the last synthetic line. Keep that line if the page provides nothing new.
                    if plan.tried.count == 1 { refreshReason = nil }
                }
                if !plan.hasUnused {
                    let delay = TransferMeter.retryDelay(error, attempt: plan.tried.count - 1) ?? 1
                    try await Task.sleep(nanoseconds: delay * 1_000_000_000)
                }
            }
        }
        try Task.checkCancellation()
        if plan.exhausted {
            exhaustedTransfers += 1
            diagnostics.append("本项已自动尝试 \(VideoAttempts.limit) 次，停止下载。")
        }
        if refreshed || rejectedRoute != nil { needsManualWeb = true }
        if let rejectedRoute { failedRoute = rejectedRoute }
        throw lastError
    }

    #if DEBUG && targetEnvironment(simulator)
    private func requestPhotosPermission() async throws {
        let authorization = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard authorization == .authorized || authorization == .limited else {
            needsPhotosPermission = true
            throw MediaOperationError(message: "未获得添加照片权限，尚未保存。请在系统设置中允许 DouCun 添加照片，再点“保存到相册”重试。不会改存到本地文件。")
        }
        needsPhotosPermission = false
    }

    #endif

    private func transferKey(_ job: PendingAlbumSave, _ key: String) -> String {
        "\(Int64(job.createdAt.timeIntervalSince1970 * 1000))|\(key)"
    }

    func matchesPendingTransfer(_ label: String) -> Bool {
        guard let job = pendingSave, !userPaused else { return false }
        return job.remainingKeys?.contains { key in
            let suffix = "|" + transferKey(job, key)
            return label == "image" + suffix || label == "video" + suffix
        } ?? false
    }

    func receivedTransferEvents(using browser: BrowserModel) {
        guard hasWorkForBackground else { return }
        beginBackgroundExecution()
        if !busy && !applicationIsActive {
            processingTransferEvents = true
            _ = resumePendingSave(using: browser)
            if !busy { processingTransferEvents = false; endBackgroundExecution() }
        }
    }

    private func beginBackgroundExecution() {
        guard backgroundTaskID == .invalid, !scheduledBackgroundWork else { return }
        let token = UUID()
        backgroundToken = token
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "DouCun.Download") { [weak self] in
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
        if SystemTransfers.shared.running {
            persistPendingSave()
            endBackgroundExecution()
            BackgroundSaveScheduler.shared.scheduleIfNeeded(store: self)
            return
        }
        pauseRequested = true
        persistPendingSave()
        operation?.cancel(); imageAhead?.close(); downloader.cancel()
        // Expiration handlers must release the assertion promptly, even when Photos is still committing.
        endBackgroundExecution()
        BackgroundSaveScheduler.shared.scheduleIfNeeded(store: self)
        writeDebugReport()
    }

    func enteredBackground() {
        applicationIsActive = false
        imageAhead?.close()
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
        if !queueLoaded { loadQueue() }
        importShares()
        if busy { beginBackgroundExecution(); SaveFeedback.shared.publish(); return true }
        if userPaused { return true }
        if resumePendingSave(using: browser) { return true }
        runNextDownload(using: browser)
        return busy
    }

    @discardableResult
    func resumePendingSave(using browser: BrowserModel, userInitiated: Bool = false) -> Bool {
        guard !busy, var job = pendingSave else { return busy }
        if userInitiated {
            userPaused = false
            job.setUserPaused(false); pendingSave = job; persistPendingSave()
        }
        guard !userPaused else { return true }
        guard applicationIsActive || scheduledBackgroundWork || processingTransferEvents else { return true }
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
        SystemTransfers.shared.cancel()
        BackgroundSaveScheduler.shared.clear()
        pauseRequested = false; waitingToResume = false
        userPaused = false; operationCancelled = true
        resolutionRetry = nil
        pendingSave = nil; persistPendingSave()
        operation?.cancel(); imageAhead?.close(); downloader.cancel()
        if !busy {
            notify("已放弃未完成的保存，已下载的项目会保留。")
            completeScheduledWorkIfIdle()
            if let recoveryBrowser { runNextDownload(using: recoveryBrowser) }
        }
        writeDebugReport()
    }

    func pauseCurrentSave() {
        guard busy else { return }
        userPaused = true; pauseRequested = true
        pendingSave?.setUserPaused(true)
        persistPendingSave(); operation?.cancel(); imageAhead?.close(); downloader.cancel(); SystemTransfers.shared.cancel()
    }

    private var sharedContainer: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "DouCunAppGroupIdentifier") as? String else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    private func queueURL() throws -> URL {
        try pendingSaveURL().deletingLastPathComponent().appendingPathComponent("download-pages.json")
    }

    private func loadQueue() {
        do {
            downloads = try DownloadQueue.load(from: queueURL(), active: [pendingSave?.page].compactMap { $0 }, history: journal.log)
            queueLoaded = true
            queueWarning = ""
        } catch { queueWarning = "下载队列暂时无法读取，请解锁后重试。" }
    }

    @discardableResult private func persistQueue() -> Bool {
        guard queueLoaded else { return false }
        do {
            try downloads.write(to: queueURL())
            queueWarning = ""
            return true
        } catch {
            queueWarning = "队列暂时只保留在本次会话中，请检查剩余空间。"
            return false
        }
    }

    private var activePages: [URL] {
        guard busy || hasPendingSave || resavePrompt != nil else { return [] }
        return [pendingSave?.page, inputPage, pageURL].compactMap { $0 }
    }

    func receiveSingleLink(_ text: String, using browser: BrowserModel) {
        guard let page = try? ShareLink.extract(from: text) else {
            inputWarning = "请粘贴一条有效的抖音或小红书作品链接。"
            return
        }
        if !queueLoaded { loadQueue() }
        guard queueLoaded else { return }
        if downloads.offer(page, active: activePages) { persistQueue() }
        runNextDownload(using: browser)
    }

    func runNextDownload(using browser: BrowserModel) {
        guard applicationIsActive, UIApplication.shared.applicationState == .active,
              !busy, !removingDownloads, !hasPendingSave, !userPaused, resavePrompt == nil, !scheduledBackgroundWork,
              let page = downloads.waiting.first else { return }
        saveLink(page.absoluteString, using: browser, automatic: true)
    }

    func removeDownload(_ url: URL) {
        downloads.remove(url)
        persistQueue()
    }

    func clearWaitingDownloads() {
        downloads.clearWaiting()
        persistQueue()
    }

    func retryDownloads(using browser: BrowserModel) {
        downloads.retryFailures()
        persistQueue()
        runNextDownload(using: browser)
    }

    private func importShares() {
        guard queueLoaded, let container = sharedContainer else { return }
        do {
            for (file, item) in try ShareInbox.pending(in: container) {
                guard let page = item.pages.first else { continue }
                downloads.offer(page, active: activePages)
                guard persistQueue() else { return }
                try ShareInbox.acknowledge(file, in: container)
            }
        } catch { inputWarning = "无法读取或清理分享链接，请返回后重试。" }
    }

    var hasWorkForBackground: Bool { !userPaused && hasPendingSave }

    func noteBackgroundSchedulingUnavailable() {
        backgroundSchedulingNotice = "系统暂未安排后台处理；返回 App 后仍可继续保存。"
    }

    func runScheduledBackground(using browser: BrowserModel, completion: @escaping (Bool) -> Void) {
        guard !scheduledBackgroundWork, hasWorkForBackground, !busy else {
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
