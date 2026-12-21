import Foundation
import Combine

/// Persist only timing and transport, never the domain or the resolved address.
enum LookupMetrics {
    static func record(_ metrics: URLSessionTaskMetrics) {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "collectFailures") as? Bool ?? true else { return }
        for item in metrics.transactionMetrics.reversed() {
            guard let start = item.domainLookupStartDate, let end = item.domainLookupEndDate, end >= start else { continue }
            let transport: String
            switch item.domainResolutionProtocol {
            case .https: transport = "HTTPS"
            case .tls: transport = "TLS"
            case .tcp: transport = "TCP"
            case .udp: transport = "UDP"
            default: transport = "系统"
            }
            let ms = Int((end.timeIntervalSince(start) * 1000).rounded())
            defaults.set("\(transport) · \(ms) ms", forKey: "lastDNSMetric")
            return
        }
    }
}

/// Own temporary transfer files only; never touches Documents/Images or Documents/Videos.
enum TransferFiles {
    static var directory: URL { FileManager.default.temporaryDirectory.appendingPathComponent("DouCunTransfers", isDirectory: true).standardizedFileURL }

    static func newURL(extension fileExtension: String) throws -> URL {
        let root = directory
        if FileManager.default.fileExists(atPath: root.path),
           (try root.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true { throw DouCunError.unsafeURL }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent(UUID().uuidString).appendingPathExtension(fileExtension)
    }

    @discardableResult static func remove(_ url: URL) -> Bool {
        let target = url.standardizedFileURL
        guard target.deletingLastPathComponent() == directory else { return false }
        guard FileManager.default.fileExists(atPath: target.path) else { return true }
        do { try FileManager.default.removeItem(at: target); return true } catch { return false }
    }

    static func cleanupAbandoned() {
        cleanupAbandoned(in: directory)
        // Also reclaim transfers abandoned before the project was renamed.
        let legacy = FileManager.default.temporaryDirectory.appendingPathComponent("LinkVideoTransfers", isDirectory: true).standardizedFileURL
        cleanupAbandoned(in: legacy)
    }

    private static func cleanupAbandoned(in root: URL) {
        guard let values = try? root.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
              values.isDirectory == true, values.isSymbolicLink != true,
              let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return }
        for file in files {
            guard UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
                  let properties = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  properties.isRegularFile == true, properties.isSymbolicLink != true else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    static var fileCount: Int { (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).count) ?? 0 }
}

struct MediaRedirectError: LocalizedError {
    let reason: MediaRedirectPolicy.RejectionReason
    let detail: String
    let route: FailureLog.Redirect?
    var errorDescription: String? { detail }
}

/// Scoped transfer with ephemeral cookies, redirect checks and file signatures.
/// VideoStore holds a finite UIKit assertion to continue it after a foreground save is backgrounded.
@MainActor
final class DownloadManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published private(set) var speed = ""
    private var meter = TransferMeter(now: ProcessInfo.processInfo.systemUptime)
    var report: ((String, Double?) -> Void)?

    func record(bytes: Int64, expected: Int64) {
        expectedBytes = expected
        transferred = bytes
        progress = expected > 0 ? min(1, Double(bytes) / Double(expected)) : nil
        if let value = meter.sample(bytes: bytes, now: ProcessInfo.processInfo.systemUptime) {
            speed = value
            report?(value, progress)
        }
    }

    @Published private(set) var progress: Double?
    @Published private(set) var expectedBytes: Int64 = 0
    @Published private(set) var transferred: Int64 = 0
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var activeTransferID: UUID?
    private var redirectCount = 0
    private var freshRoute = false
    private(set) var upgradedRedirect = false
    private let publicImagesOnly: Bool
    private let makeConfiguration: () -> URLSessionConfiguration
    #if DEBUG && targetEnvironment(simulator)
    private(set) var debugRedirectHosts: [String] = []
    #endif

    init(publicImagesOnly: Bool = false, makeConfiguration: @escaping () -> URLSessionConfiguration = { .ephemeral }) {
        self.publicImagesOnly = publicImagesOnly
        self.makeConfiguration = makeConfiguration
        super.init()
    }

    func resetProgress() {
        guard continuation == nil else { return }
        speed = ""
        meter = TransferMeter(now: ProcessInfo.processInfo.systemUptime)
        progress = nil
        expectedBytes = 0
        transferred = 0
    }

    func download(_ url: URL, kind: MediaKind = .video, referer: URL?, cookies: [HTTPCookie], freshRoute: Bool = false) async throws -> URL {
        guard VideoParser.allowedURL(url.absoluteString, kind: kind) != nil else { throw DouCunError.unsafeURL }
        if publicImagesOnly {
            guard kind == .image, TransferMeter.directCDN(url, kind: .image), cookies.isEmpty,
                  referer == nil, !freshRoute else { throw DouCunError.unsafeURL }
        }
        guard continuation == nil else { throw URLError(.cannotLoadFromNetwork) }
        resetProgress()
        let transferID = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { pending in
                continuation = pending
                activeTransferID = transferID
                redirectCount = 0
                self.freshRoute = freshRoute
                upgradedRedirect = false
                #if DEBUG && targetEnvironment(simulator)
                debugRedirectHosts = []
                #endif
                let active: URLSession
                if publicImagesOnly, let existing = session {
                    active = existing
                } else {
                    let config = makeConfiguration()
                    config.timeoutIntervalForRequest = publicImagesOnly ? 10 : 35
                    config.timeoutIntervalForResource = publicImagesOnly ? 20 : (kind == .image ? 90 : 600)
                    config.urlCache = nil
                    if publicImagesOnly {
                        config.httpShouldSetCookies = false
                        config.httpCookieStorage = nil
                        config.urlCredentialStorage = nil
                        config.allowsConstrainedNetworkAccess = false
                    }
                    for cookie in cookies { config.httpCookieStorage?.setCookie(cookie) }
                    active = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                    session = active
                }
                var request = URLRequest(url: url)
                if freshRoute || kind == .video {
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                }
                request.setValue(ShareLink.mobileUserAgent, forHTTPHeaderField: "User-Agent")
                if let referer, ShareLink.isAllowedPage(referer), let host = referer.host {
                    request.setValue("https://" + host + "/", forHTTPHeaderField: "Referer")
                }
                task = active.downloadTask(with: request)
                task?.taskDescription = kind.rawValue
                task?.resume()
            }
        } onCancel: {
            Task { @MainActor in self.cancel(transferID: transferID) }
        }
    }

    func close() {
        cancel()
        session?.invalidateAndCancel()
        session = nil
    }

    func cancel() {
        if let transferID = activeTransferID { cancel(transferID: transferID) }
    }

    private func cancel(transferID: UUID) {
        guard activeTransferID == transferID else { return }
        task?.cancel()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<URL, Error>, from callbackSession: URLSession, task callback: URLSessionTask) {
        guard session === callbackSession, task === callback else {
            if case .success(let url) = result { TransferFiles.remove(url) }
            return
        }
        finish(result)
    }

    private func finish(_ result: Result<URL, Error>) {
        guard let pending = continuation else {
            if case .success(let url) = result { TransferFiles.remove(url) }
            return
        }
        continuation = nil
        activeTransferID = nil
        task = nil
        if !publicImagesOnly {
            session?.invalidateAndCancel()
            session = nil
        }
        pending.resume(with: result)
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                didFinishCollecting metrics: URLSessionTaskMetrics) {
        LookupMetrics.record(metrics)
    }

    nonisolated private func kind(of task: URLSessionTask) -> MediaKind {
        MediaKind(rawValue: task.taskDescription ?? "") ?? .video
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                               willPerformHTTPRedirection response: HTTPURLResponse,
                               newRequest request: URLRequest,
                               completionHandler: @escaping (URLRequest?) -> Void) {
        let mediaKind = kind(of: task)
        Task { @MainActor in
            guard self.session === session, self.task === task else {
                completionHandler(nil)
                return
            }
            self.redirectCount += 1
            var safe = request
            if !self.upgradedRedirect, let source = response.url, let destination = request.url,
               let upgraded = MediaRedirectPolicy.secureVideoRedirect(destination, from: source, kind: mediaKind, hop: self.redirectCount) {
                safe.url = upgraded
                self.upgradedRedirect = true
            }
            let reason: MediaRedirectPolicy.RejectionReason?
            if let source = response.url, let url = safe.url {
                reason = MediaRedirectPolicy.rejectionReason(url, from: source, kind: mediaKind, hop: self.redirectCount)
            } else {
                reason = response.url == nil ? .unsafeSource : .unsafeDestination
            }
            if let reason {
                completionHandler(nil)
                let sourceHost = response.url?.host ?? "未知来源"
                let destinationHost = request.url?.host ?? "未知目标"
                let suffix = reason == .unsafeDestination ? ":" + MediaRedirectPolicy.UnsafeCategory.classify(request.url).rawValue : ""
                let detail = "下载第 \(self.redirectCount) 次跳转被拒绝：\(sourceHost) → \(destinationHost)（\(reason.message)，\(reason.rawValue)\(suffix)）。请重新解析后重试。"
                let route = FailureLog.Redirect(from: response.url, to: request.url, hop: self.redirectCount, refreshed: self.freshRoute)
                self.finish(.failure(MediaRedirectError(reason: reason, detail: detail, route: route)), from: session, task: task)
                return
            }
            #if DEBUG && targetEnvironment(simulator)
            self.debugRedirectHosts.append(request.url?.host ?? "")
            #endif
            if mediaKind == .video, let target = safe.url, VideoDownloadPolicy.current([target]).isEmpty {
                completionHandler(nil)
                self.finish(.failure(DouCunError.expiredVideo), from: session, task: task)
                return
            }
            safe.setValue(nil, forHTTPHeaderField: "Cookie")
            safe.setValue(nil, forHTTPHeaderField: "Authorization")
            completionHandler(safe)
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                               didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                               totalBytesExpectedToWrite: Int64) {
        let image = kind(of: downloadTask) == .image
        let limit = image ? MediaValidation.maximumImageBytes : MediaValidation.maximumBytes
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit {
            downloadTask.cancel()
            Task { @MainActor in
                self.finish(.failure(image ? DouCunError.imageTooLarge : DouCunError.tooLarge), from: session, task: downloadTask)
            }
            return
        }
        Task { @MainActor in
            guard self.session === session, self.task === downloadTask else { return }
            self.record(bytes: totalBytesWritten, expected: totalBytesExpectedToWrite)
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                               didFinishDownloadingTo location: URL) {
        do {
            let target = try Self.validatedCopy(downloadTask, location: location, image: kind(of: downloadTask) == .image)
            Task { @MainActor in self.finish(.success(target), from: session, task: downloadTask) }
        } catch {
            Task { @MainActor in self.finish(.failure(error), from: session, task: downloadTask) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { Task { @MainActor in self.finish(.failure(error), from: session, task: task) } }
    }

    nonisolated static func validatedCopy(_ downloadTask: URLSessionDownloadTask, location: URL, image: Bool) throws -> URL {
        guard let response = downloadTask.response as? HTTPURLResponse else { throw DouCunError.invalidDownload }
        if image {
            guard response.statusCode == 200 else { throw DouCunError.http(response.statusCode) }
            if response.expectedContentLength > MediaValidation.maximumImageBytes { throw DouCunError.imageTooLarge }
            let mime = response.mimeType?.lowercased() ?? ""
            if mime.contains("html") || mime.contains("json") || mime.contains("xml") { throw DouCunError.invalidImage }
        } else {
            try MediaValidation.validateResponse(status: response.statusCode, mimeType: response.mimeType,
                                                 expectedBytes: response.expectedContentLength)
        }
        let size = Int64(try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard size > 0 else { throw image ? DouCunError.invalidImage : DouCunError.invalidDownload }
        let limit = image ? MediaValidation.maximumImageBytes : MediaValidation.maximumBytes
        guard size <= limit else { throw image ? DouCunError.imageTooLarge : DouCunError.tooLarge }
        let handle = try FileHandle(forReadingFrom: location)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 256) ?? Data()
        let fileExtension: String
        if image {
            guard let detected = MediaValidation.imageFileExtension(header) else { throw DouCunError.invalidImage }
            fileExtension = detected
        } else {
            guard MediaValidation.hasVideoContainerHeader(header) else { throw DouCunError.invalidDownload }
            let brand = String(data: header.dropFirst(8).prefix(4), encoding: .ascii)
            fileExtension = brand == "qt  " ? "mov" : "mp4"
        }
        let target = try TransferFiles.newURL(extension: fileExtension)
        // A completed URLSession file is immutable and removed after this callback.
        do { try FileManager.default.linkItem(at: location, to: target) }
        catch { try FileManager.default.copyItem(at: location, to: target) }
        return target
    }
}

// Exactly one unpublished image, owned by this batch. No checkpoint, cookie or UI writes.
@MainActor
final class ImageAhead {
    private let network: DownloadManager
    private var pending: Task<URL?, Never>?
    private var slot: Int?
    private var closed = false

    init(makeConfiguration: @escaping () -> URLSessionConfiguration = { .ephemeral }) {
        network = DownloadManager(publicImagesOnly: true, makeConfiguration: makeConfiguration)
    }

    func start(_ candidate: VideoCandidate, at index: Int) {
        guard !closed, pending == nil, candidate.kind == .image, !candidate.hasPairedVideo,
              TransferMeter.directCDN(candidate.url, kind: .image) else { return }
        slot = index
        pending = Task { [network] in
            try? await network.download(candidate.url, kind: .image, referer: nil, cookies: [])
        }
    }

    func attempted(_ index: Int) -> Bool { slot == index }

    func take(at index: Int) async -> URL? {
        guard let job = pending else { return nil }
        let expected = slot
        pending = nil
        slot = nil
        let result = await withTaskCancellationHandler {
            await job.value
        } onCancel: { job.cancel() }
        guard let result else { close(); return nil }
        guard expected == index, !Task.isCancelled, !closed else {
            TransferFiles.remove(result)
            return nil
        }
        return result
    }

    func close() {
        closed = true
        network.close()
        if let job = pending {
            pending = nil
            job.cancel()
            Task { if let unused = await job.value { TransferFiles.remove(unused) } }
        }
    }
}
