import Foundation
import Combine

private enum TransferKind: String {
    case image, video, audio
    var limit: Int64 {
        switch self {
        case .image: return MediaValidation.maximumImageBytes
        case .video: return MediaValidation.maximumBytes
        case .audio: return MediaValidation.maximumAudioBytes
        }
    }
    func accepts(_ url: URL) -> Bool {
        self == .audio ? ImageAudioTrack.allowedURL(url.absoluteString) != nil :
            VideoParser.allowedURL(url.absoluteString, kind: self == .image ? .image : .video) != nil
    }
    var overflowError: DouCunError {
        switch self {
        case .image: return .imageTooLarge
        case .video: return .tooLarge
        case .audio: return .audioTooLarge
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

/// Scoped transfer with ephemeral cookies, redirect checks and file signatures.
/// VideoStore holds a finite UIKit assertion to continue it after a foreground save is backgrounded.
@MainActor
final class DownloadManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published private(set) var progress: Double?
    @Published private(set) var expectedBytes: Int64 = 0
    @Published private(set) var transferred: Int64 = 0
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var activeTransferID: UUID?
    private var redirectCount = 0
    private let makeConfiguration: () -> URLSessionConfiguration
    #if DEBUG && targetEnvironment(simulator)
    private(set) var debugRedirectHosts: [String] = []
    #endif

    init(makeConfiguration: @escaping () -> URLSessionConfiguration = { .ephemeral }) {
        self.makeConfiguration = makeConfiguration
        super.init()
    }

    func resetProgress() {
        guard continuation == nil else { return }
        progress = nil
        expectedBytes = 0
        transferred = 0
    }

    func download(_ url: URL, kind: MediaKind = .video, referer: URL?, cookies: [HTTPCookie]) async throws -> URL {
        try await download(url, transferKind: kind == .image ? .image : .video, referer: referer, cookies: cookies)
    }

    func downloadAudio(_ url: URL, referer: URL?, cookies: [HTTPCookie]) async throws -> URL {
        try await download(url, transferKind: .audio, referer: referer, cookies: cookies)
    }

    private func download(_ url: URL, transferKind kind: TransferKind, referer: URL?, cookies: [HTTPCookie]) async throws -> URL {
        guard kind.accepts(url) else { throw DouCunError.unsafeURL }
        guard continuation == nil else { throw URLError(.cannotLoadFromNetwork) }
        resetProgress()
        let transferID = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { pending in
                continuation = pending
                activeTransferID = transferID
                redirectCount = 0
                #if DEBUG && targetEnvironment(simulator)
                debugRedirectHosts = []
                #endif
                let config = makeConfiguration()
                config.timeoutIntervalForRequest = 35
                config.timeoutIntervalForResource = kind == .image ? 90 : 600
                config.urlCache = nil
                for cookie in cookies { config.httpCookieStorage?.setCookie(cookie) }
                let active = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                session = active
                var request = URLRequest(url: url)
                request.setValue(ShareLink.mobileUserAgent, forHTTPHeaderField: "User-Agent")
                if let referer, ShareLink.isAllowedPage(referer) {
                    request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
                }
                task = active.downloadTask(with: request)
                task?.taskDescription = kind.rawValue
                task?.resume()
            }
        } onCancel: {
            Task { @MainActor in self.cancel(transferID: transferID) }
        }
    }

    func cancel() {
        if let transferID = activeTransferID { cancel(transferID: transferID) }
    }

    private func cancel(transferID: UUID) {
        guard activeTransferID == transferID else { return }
        task?.cancel()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<URL, Error>, from callbackSession: URLSession) {
        guard session === callbackSession else {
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
        session?.invalidateAndCancel()
        session = nil
        pending.resume(with: result)
    }

    nonisolated private func kind(of task: URLSessionTask) -> TransferKind {
        TransferKind(rawValue: task.taskDescription ?? "") ?? .video
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                               willPerformHTTPRedirection response: HTTPURLResponse,
                               newRequest request: URLRequest,
                               completionHandler: @escaping (URLRequest?) -> Void) {
        let mediaKind = kind(of: task)
        Task { @MainActor in
            guard self.session === session else {
                completionHandler(nil)
                return
            }
            self.redirectCount += 1
            let reason: MediaRedirectPolicy.RejectionReason?
            if let source = response.url, let url = request.url {
                if mediaKind == .audio {
                    reason = self.redirectCount > MediaRedirectPolicy.maximumRedirects ? .redirectLimit :
                        (mediaKind.accepts(source) && mediaKind.accepts(url) ? nil : .untrustedDestination)
                } else {
                    reason = MediaRedirectPolicy.rejectionReason(url, from: source, kind: mediaKind == .image ? .image : .video, hop: self.redirectCount)
                }
            } else {
                reason = response.url == nil ? .unsafeSource : .unsafeDestination
            }
            if let reason {
                completionHandler(nil)
                let sourceHost = response.url?.host ?? "未知来源"
                let destinationHost = request.url?.host ?? "未知目标"
                let detail = "下载第 \(self.redirectCount) 次跳转被拒绝：\(sourceHost) → \(destinationHost)（\(reason.message)，\(reason.rawValue)）。请重新解析后重试。"
                self.finish(.failure(MediaOperationError(message: detail)), from: session)
                return
            }
            var safe = request
            #if DEBUG && targetEnvironment(simulator)
            self.debugRedirectHosts.append(request.url?.host ?? "")
            #endif
            safe.setValue(nil, forHTTPHeaderField: "Cookie")
            safe.setValue(nil, forHTTPHeaderField: "Authorization")
            completionHandler(safe)
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                               didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                               totalBytesExpectedToWrite: Int64) {
        let type = kind(of: downloadTask)
        let limit = type.limit
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit {
            downloadTask.cancel()
            Task { @MainActor in
                self.finish(.failure(type.overflowError), from: session)
            }
            return
        }
        Task { @MainActor in
            guard self.session === session else { return }
            self.expectedBytes = totalBytesExpectedToWrite
            self.transferred = totalBytesWritten
            self.progress = totalBytesExpectedToWrite > 0 ? min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) : nil
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                               didFinishDownloadingTo location: URL) {
        do {
            let image = kind(of: downloadTask) == .image
            let audio = kind(of: downloadTask) == .audio
            guard let response = downloadTask.response as? HTTPURLResponse else { throw DouCunError.invalidDownload }
            if image {
                guard response.statusCode == 200 else { throw DouCunError.http(response.statusCode) }
                if response.expectedContentLength > MediaValidation.maximumImageBytes { throw DouCunError.imageTooLarge }
                let mime = response.mimeType?.lowercased() ?? ""
                if mime.contains("html") || mime.contains("json") || mime.contains("xml") { throw DouCunError.invalidImage }
            } else if audio {
                guard response.statusCode == 200 else { throw DouCunError.http(response.statusCode) }
                if response.expectedContentLength > MediaValidation.maximumAudioBytes { throw DouCunError.audioTooLarge }
                let mime = response.mimeType?.lowercased() ?? ""
                if ["html", "json", "xml", "mpegurl"].contains(where: { mime.contains($0) }) { throw DouCunError.invalidAudio }
            } else {
                try MediaValidation.validateResponse(status: response.statusCode, mimeType: response.mimeType,
                                                     expectedBytes: response.expectedContentLength)
            }
            let size = Int64(try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            guard size > 0 else { throw image ? DouCunError.invalidImage : DouCunError.invalidDownload }
            let limit = kind(of: downloadTask).limit
            guard size <= limit else { throw kind(of: downloadTask).overflowError }
            let handle = try FileHandle(forReadingFrom: location)
            defer { try? handle.close() }
            let header = try handle.read(upToCount: 256) ?? Data()
            let fileExtension: String
            if image {
                guard let detected = MediaValidation.imageFileExtension(header) else { throw DouCunError.invalidImage }
                fileExtension = detected
            } else if audio {
                guard let detected = MediaValidation.audioFileExtension(header) else { throw DouCunError.invalidAudio }
                fileExtension = detected
            } else {
                guard MediaValidation.hasVideoContainerHeader(header) else { throw DouCunError.invalidDownload }
                let brand = String(data: header.dropFirst(8).prefix(4), encoding: .ascii)
                fileExtension = brand == "qt  " ? "mov" : "mp4"
            }
            let target = try TransferFiles.newURL(extension: fileExtension)
            try FileManager.default.copyItem(at: location, to: target)
            Task { @MainActor in self.finish(.success(target), from: session) }
        } catch {
            Task { @MainActor in self.finish(.failure(error), from: session) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { Task { @MainActor in self.finish(.failure(error), from: session) } }
    }
}
