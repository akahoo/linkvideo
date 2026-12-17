import Foundation

// A single delegate owns the system session across background wakes.
// Only direct public CDN requests go here. No page cookies or authentication headers.
@MainActor
final class SystemTransfers: NSObject, URLSessionDownloadDelegate {
    static let shared = SystemTransfers()
    nonisolated static let identifier = "com.personal.LinkVideo.media.v1"
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 900
        config.timeoutIntervalForRequest = 45
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()
    private var active: URLSessionDownloadTask?
    private var pending: CheckedContinuation<URL, Error>?
    private var completed: [String: URL] = [:]
    private var wake: (() -> Void)?
    private weak var meter: DownloadManager?
    var running: Bool { pending != nil }

    func reconnect(completion: @escaping () -> Void) {
        wake?()
        wake = completion
        _ = session
    }

    func download(_ url: URL, key: String, kind: MediaKind, referer: URL?, meter: DownloadManager) async throws -> URL {
        guard !running, TransferMeter.directCDN(url, kind: kind) else { throw DouCunError.unsafeURL }
        let label = kind.rawValue + "|" + key
        let tasks = await session.allTasks
        try Task.checkCancellation()
        if let cached = completed.removeValue(forKey: label) { return cached }
        self.meter = meter
        meter.resetProgress()
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            if let restored = tasks.first(where: { $0.taskDescription == label && $0.state == .running }) as? URLSessionDownloadTask {
                active = restored
            } else {
                var request = URLRequest(url: url)
                request.setValue(ShareLink.mobileUserAgent, forHTTPHeaderField: "User-Agent")
                if kind == .video {
                    request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                    if let referer, ShareLink.isAllowedPage(referer), let host = referer.host {
                        request.setValue("https://" + host + "/", forHTTPHeaderField: "Referer")
                    }
                }
                request.httpShouldHandleCookies = false
                let task = session.downloadTask(with: request)
                task.taskDescription = label
                active = task
                task.resume()
            }
        }
    }

    func cancel() {
        active?.cancel()
        if let active { finish(active, .failure(CancellationError())) }
        discardCompleted()
    }

    func discardCompleted() {
        for url in completed.values { TransferFiles.remove(url) }
        completed.removeAll()
    }

    private func finish(_ task: URLSessionTask, _ result: Result<URL, Error>) {
        guard active?.taskIdentifier == task.taskIdentifier, let continuation = pending else {
            if case .success(let file) = result {
                if let label = task.taskDescription, AppServices.shared.store.matchesPendingTransfer(label) {
                    if let old = completed.updateValue(file, forKey: label) { TransferFiles.remove(old) }
                } else { TransferFiles.remove(file) }
            }
            return
        }
        pending = nil
        active = nil
        meter = nil
        continuation.resume(with: result)
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten bytes: Int64,
                                totalBytesExpectedToWrite expected: Int64) {
        let image = task.taskDescription?.hasPrefix("image|") == true
        let limit = image ? MediaValidation.maximumImageBytes : MediaValidation.maximumBytes
        if bytes > limit || expected > limit {
            DispatchQueue.main.async {
                self.finish(task, .failure(image ? DouCunError.imageTooLarge : DouCunError.tooLarge))
                task.cancel()
            }
            return
        }
        DispatchQueue.main.async {
            guard self.active?.taskIdentifier == task.taskIdentifier else { return }
            self.meter?.record(bytes: bytes, expected: expected)
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        let result = Result<URL, Error> {
            let kind: MediaKind = task.taskDescription?.hasPrefix("image|") == true ? .image : .video
            guard let source = task.originalRequest?.url, let final = task.response?.url,
                  TransferMeter.directCDN(source, kind: kind),
                  MediaRedirectPolicy.allows(final, from: source, kind: kind) else { throw DouCunError.unsafeURL }
            return try DownloadManager.validatedCopy(task, location: location, image: kind == .image)
        }
        DispatchQueue.main.async { self.finish(task, result) }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { DispatchQueue.main.async { self.finish(task, .failure(error)) } }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            guard let done = self.wake else { return }
            self.wake = nil
            let services = AppServices.shared
            services.store.receivedTransferEvents(using: services.browser)
            done()
        }
    }
}
