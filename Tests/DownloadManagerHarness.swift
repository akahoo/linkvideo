import Foundation
import Combine

// A standalone macOS acceptance harness; it compiles the application's downloader.
// Protocol responses are local test data. No request is sent to these hosts.
struct MediaOperationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct HarnessFailure: Error { let message: String }
private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw HarnessFailure(message: message) }
}

private final class CDNProtocol: URLProtocol {
    enum Mode { case valid, edge, expired, denied, observedDelivery, unknown, downgrade, upgrade, loop }
    static let start = URL(string: "https://v3.douyinvod.com/hash/video/clip/?signature=old%2Fsig")!
    static let first = URL(string: "https://route.vegslb.com/v3.douyinvod.com/new/video/clip/?signature=fresh%2Fsig&real_host=djMuZG91eWludm9kLmNvbQ%3D%3D")!
    static let second = URL(string: "https://route.bdcgslb.com/v3.douyinvod.com/new/video/clip/?signature=fresh/sig&real_host=djMuZG91eWludm9kLmNvbQ%3D%3D&edge_cache=hit")!
    static let observed = URL(string: "https://down-updatekh18.hbtl.cn/fixture/clip.mp4?signature=fresh%2Fsig")!
    static let edgeURL = URL(string: "https://v123456789012345678901234.free-lbv3.idouyinvod.com/video/asset?sig=fresh%2Fvalue")!
    static var visited = [URLRequest]()
    static var payload = Data()
    static var mode = Mode.valid

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let current = request.url!
        Self.visited.append(request)
        let next: URL?
        switch Self.mode {
        case .edge: next = current == Self.start ? Self.edgeURL : nil
        case .expired: next = URL(string: "https://v3.douyinvod.com/video/a?x-expires=1700000000")!
        case .denied:
            client!.urlProtocol(self, didReceive: HTTPURLResponse(url: current, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client!.urlProtocol(self, didLoad: Data("denied".utf8))
            client!.urlProtocolDidFinishLoading(self)
            return
        case .unknown: next = URL(string: "https://unknown.example/clip.mp4?signature=private-value")!
        case .upgrade: next = current == Self.start ? URL(string: "http://v3.douyinvod.com/clip.mp4?signature=a%2Fb") : nil
        case .downgrade: next = URL(string: "http://v3.douyinvod.com:8080/clip.mp4?signature=private-value")!
        case .loop: next = current
        case .valid: next = current == Self.start ? Self.first : (current == Self.first ? Self.second : nil)
        case .observedDelivery: next = current == Self.start ? Self.observed : nil
        }
        if let next {
            let response = HTTPURLResponse(url: current, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": next.absoluteString])!
            var redirected = URLRequest(url: next)
            redirected.setValue(request.value(forHTTPHeaderField: "User-Agent"), forHTTPHeaderField: "User-Agent")
            redirected.setValue("private-value", forHTTPHeaderField: "Authorization")
            redirected.setValue("private-value", forHTTPHeaderField: "Cookie")
            client!.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            client!.urlProtocolDidFinishLoading(self)
        } else {
            let response = HTTPURLResponse(url: current, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "video/mp4", "Content-Length": String(Self.payload.count)])!
            client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client!.urlProtocol(self, didLoad: Self.payload)
            client!.urlProtocolDidFinishLoading(self)
        }
    }
}

@main
private struct DownloadManagerHarness {
    @MainActor static func main() async {
        do {
            let args = CommandLine.arguments
            let fixture = args.count == 3 && args[1] == "--video" ? URL(fileURLWithPath: args[2]) : nil
            CDNProtocol.payload = try fixture.map { try Data(contentsOf: $0) } ??
                Data([0, 0, 0, 24] + Array("ftypisom".utf8) + [0, 0, 0, 0] + Array("isommp42".utf8) + Array(repeating: 0, count: 256))
            try require(MediaValidation.hasVideoContainerHeader(CDNProtocol.payload), "Fixture must have a supported video header")
            let manager = DownloadManager(makeConfiguration: {
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [CDNProtocol.self]
                return config
            })
            let timeout = Task { try await Task.sleep(nanoseconds: 20_000_000_000); manager.cancel() }
            defer { timeout.cancel() }
            var cases = [String]()

            @MainActor func verifySuccess() async throws {
                CDNProtocol.mode = .valid; CDNProtocol.visited = []
                let file = try await manager.download(CDNProtocol.start, referer: nil, cookies: [])
                defer { TransferFiles.remove(file) }
                let bytes = try Data(contentsOf: file)
                try require(bytes == CDNProtocol.payload, "Downloaded bytes changed")
                try require(CDNProtocol.visited.compactMap(\.url) == [CDNProtocol.start, CDNProtocol.first, CDNProtocol.second], "Redirect URL bytes were rewritten or a hop was missing")
                for request in CDNProtocol.visited.dropFirst() {
                    try require(request.value(forHTTPHeaderField: "Authorization") == nil && request.value(forHTTPHeaderField: "Cookie") == nil, "Credentials forwarded to delivery host")
                }
            }
            try await verifySuccess()
            cases += ["resigned-and-relocated-URL-preserved", "downloaded-bytes-preserved", "redirect-credentials-stripped"]

            CDNProtocol.mode = .denied; CDNProtocol.visited = []
            let page = URL(string: "https://www.douyin.com/video/1234567890123?token=private")!
            do {
                let unexpected = try await manager.download(CDNProtocol.start, referer: page, cookies: [])
                TransferFiles.remove(unexpected)
                throw HarnessFailure(message: "403 accepted")
            } catch DouCunError.http(403) {}
            try require(CDNProtocol.visited.first?.value(forHTTPHeaderField: "Referer") == "https://www.douyin.com/", "Referer leaked link")
            CDNProtocol.mode = .expired; CDNProtocol.visited = []
            do {
                let unexpected = try await manager.download(CDNProtocol.start, referer: page, cookies: [])
                TransferFiles.remove(unexpected)
                throw HarnessFailure(message: "expired target accepted")
            } catch DouCunError.expiredVideo {}
            try require(CDNProtocol.visited.count == 1, "Expired destination contacted")
            CDNProtocol.mode = .edge; CDNProtocol.visited = []
            let edgeFile = try await manager.download(CDNProtocol.start, referer: page, cookies: [], freshRoute: true)
            defer { TransferFiles.remove(edgeFile) }
            try require(CDNProtocol.visited.map { $0.url?.absoluteString } == [CDNProtocol.start.absoluteString, CDNProtocol.edgeURL.absoluteString], "Changed edge signature")
            try require(CDNProtocol.visited.last?.value(forHTTPHeaderField: "Cookie") == nil && CDNProtocol.visited.last?.value(forHTTPHeaderField: "Authorization") == nil, "Credentials forwarded")
            cases += ["403-not-saved", "referer-origin-only", "expired-hop-stopped", "signed-edge-without-credentials"]
            CDNProtocol.mode = .observedDelivery; CDNProtocol.visited = []
            let observedFile = try await manager.download(CDNProtocol.start, referer: nil, cookies: [])
            defer { TransferFiles.remove(observedFile) }
            let observedBytes = try Data(contentsOf: observedFile)
            try require(observedBytes == CDNProtocol.payload, "Observed delivery changed payload")
            try require(CDNProtocol.visited.compactMap(\.url) == [CDNProtocol.start, CDNProtocol.observed], "Observed delivery URL changed")
            try require(CDNProtocol.visited.last?.value(forHTTPHeaderField: "Cookie") == nil && CDNProtocol.visited.last?.value(forHTTPHeaderField: "Authorization") == nil, "Credentials forwarded to observed delivery host")
            cases += ["screenshot-exact-host-delivery", "screenshot-host-credentials-stripped"]
            CDNProtocol.visited = []
            do {
                let file = try await manager.download(CDNProtocol.observed, referer: nil, cookies: [])
                TransferFiles.remove(file)
                throw HarnessFailure(message: "Redirect-only host accepted as initial source")
            } catch {
                guard case DouCunError.unsafeURL = error else { throw error }
                try require(CDNProtocol.visited.isEmpty, "Initial relay request was sent")
            }
            cases.append("screenshot-host-not-an-initial-source")

            CDNProtocol.mode = .upgrade; CDNProtocol.visited = []
            let secureFile = try await manager.download(CDNProtocol.start, referer: nil, cookies: [])
            defer { TransferFiles.remove(secureFile) }
            try require(CDNProtocol.visited.compactMap { $0.url?.absoluteString } == [CDNProtocol.start.absoluteString, "https://v3.douyinvod.com/clip.mp4?signature=a%2Fb"], "Unexpected insecure request or changed signature")
            try require(CDNProtocol.visited.last?.value(forHTTPHeaderField: "Cookie") == nil && CDNProtocol.visited.last?.value(forHTTPHeaderField: "Authorization") == nil, "Upgrade leaked credentials")
            cases += ["upgrade-https-only", "upgrade-strips-credentials"]

            for (mode, reason, host) in [(CDNProtocol.Mode.unknown, "untrustedDestination", "unknown.example"),
                                        (.downgrade, "unsafeDestination", "v3.douyinvod.com"),
                                        (.loop, "redirectLimit", "v3.douyinvod.com")] {
                CDNProtocol.mode = mode; CDNProtocol.visited = []
                do {
                    let unexpected = try await manager.download(CDNProtocol.start, referer: nil, cookies: [])
                    TransferFiles.remove(unexpected)
                    throw HarnessFailure(message: "Expected rejection: \(reason)")
                } catch {
                    try require((error as? MediaRedirectError)?.reason.rawValue == reason, "Missing structured redirect reason")
                    let message = error.localizedDescription
                    try require(message.contains(reason) && message.contains(host) && !message.contains("private-value"), "Missing or unsafe rejection diagnostic: \(message)")
                }
                cases.append("blocked-" + reason)
            }
            try await verifySuccess()
            cases.append("new-download-succeeds-after-rejection")
            CDNProtocol.mode = .unknown
            CDNProtocol.visited = []
            let work = URL(string: "https://www.douyin.com/video/1234567890123456789")!
            do {
                let file = try await manager.download(CDNProtocol.start, referer: work, cookies: [])
                TransferFiles.remove(file)
                throw HarnessFailure(message: "Unexpected delivery accepted")
            } catch let error as MediaRedirectError {
                try require(error.route?.destination == "unknown.example", "Rejected domain missing")
                try require(CDNProtocol.visited.count == 1, "Contacted rejected destination")
            }
            let urls = VideoDownloadPolicy.refreshedURLs(workID: "1234567890123456789", page: work,
                candidates: [VideoCandidate(url: CDNProtocol.start, source: "confirmed")],
                attempted: [CDNProtocol.start], redirected: [CDNProtocol.start])
            try require(urls == [CDNProtocol.start], "Confirmed redirecting source was discarded")
            CDNProtocol.mode = .valid
            let renewed = try await manager.download(urls[0], referer: work, cookies: [], freshRoute: true)
            defer { TransferFiles.remove(renewed) }
            let bytes = try Data(contentsOf: renewed)
            try require(bytes == CDNProtocol.payload && CDNProtocol.visited[1].value(forHTTPHeaderField: "Cache-Control") == "no-cache",
                        "Could not recover using fresh signed delivery")
            cases += ["refuse-untrusted-and-report-domain", "same-source-fresh-delivery"]
            var configurations = 0
            let ahead = ImageAhead {
                configurations += 1
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [CDNProtocol.self]
                return config
            }
            defer { ahead.close() }
            let image = VideoCandidate(url: URL(string: "https://p3.douyinpic.com/album/photo.jpg")!,
                source: "test", kind: .image, imageIndex: 1)
            CDNProtocol.mode = .valid
            CDNProtocol.payload = Data([255,216,255,224] + Array(repeating: 0, count: 256))
            let before = TransferFiles.fileCount
            for i in [1,3] {
                ahead.start(image, at: i)
                guard let file = await ahead.take(at: i) else { throw HarnessFailure(message: "No staged image") }
                let saved = try Data(contentsOf: file)
                try require(saved == CDNProtocol.payload, "Image bytes changed")
                TransferFiles.remove(file)
            }
            try require(configurations == 1, "Image session not reused")
            ahead.start(image, at: 5)
            let wrong = await ahead.take(at: 7)
            try require(wrong == nil && TransferFiles.fileCount == before, "Wrong slot or leaked temporary")
            ahead.close()
            ahead.start(image, at: 9)
            let closed = await ahead.take(at: 9)
            try require(closed == nil, "Closed batch restarted")
            cases += ["public-image-session-reuse","ordered-image-consumption","staged-file-cleanup","no-restart-after-close"]
            let result: [String: Any] = ["actualAppDownloadManagerUsed": true,
                "mockedNetwork": true, "freshNetworkRun": false, "networkToPhotosRun": false,
                "casesPassed": cases.count, "cases": cases, "downloadedBytes": CDNProtocol.payload.count]
            let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            print(String(decoding: data, as: UTF8.self))
        } catch {
            fputs("FAIL: \(error)\n", stderr)
            exit(1)
        }
    }
}
