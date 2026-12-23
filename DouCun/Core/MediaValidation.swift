import Foundation

public enum MediaValidation {
    public static let maximumBytes: Int64 = 500 * 1024 * 1024
    public static let maximumImageBytes: Int64 = 30 * 1024 * 1024

    /// Container identification only. The caller must also decode/validate the complete image.
    public static func imageFileExtension(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(4096))
        if bytes.starts(with: [0xff, 0xd8, 0xff]) { return "jpg" }
        if bytes.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) { return "png" }
        if bytes.count >= 6, ["GIF87a", "GIF89a"].contains(String(bytes: bytes.prefix(6), encoding: .ascii) ?? "") { return "gif" }
        if bytes.count >= 16,
           String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
           String(bytes: bytes[8..<12], encoding: .ascii) == "WEBP",
           ["VP8 ", "VP8L", "VP8X"].contains(String(bytes: bytes[12..<16], encoding: .ascii) ?? "") {
            let size = UInt32(bytes[4]) | UInt32(bytes[5]) << 8 | UInt32(bytes[6]) << 16 | UInt32(bytes[7]) << 24
            return size >= 12 ? "webp" : nil
        }
        guard bytes.count >= 16, String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp" else { return nil }
        let size = Int(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        guard size >= 16, size <= 4096, size % 4 == 0 else { return nil }
        let major = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
        let heic: Set<String> = ["heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs"]
        var compatible = Set<String>()
        for offset in stride(from: 16, to: min(size, bytes.count) - 3, by: 4) {
            compatible.insert(String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii) ?? "")
        }
        guard !["avif", "avis"].contains(major), compatible.isDisjoint(with: ["avif", "avis"]) else { return nil }
        if heic.contains(major) || (["mif1", "msf1"].contains(major) && !compatible.isDisjoint(with: heic)) { return "heic" }
        return nil
    }

    // JPEG Motion Photo with a final, contiguous MP4. The caller must validate
    // both the image and the extracted video track before adding it to Photos.
    static func motionClip(in data: Data) -> Data? {
        guard data.count <= maximumImageBytes, data.starts(with: [0xff, 0xd8, 0xff]) else { return nil }
        let xmp = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
        var pos = data.startIndex + 2
        while pos <= data.endIndex - 4 && pos - data.startIndex < 1024 * 1024 {
            guard data[pos] == 0xff else { return nil }
            let marker = data[pos + 1]
            if marker == 0xda || marker == 0xd9 { break }
            let length = Int(data[pos + 2]) * 256 + Int(data[pos + 3])
            let end = pos + 2 + length
            guard length >= 2, end <= data.endIndex else { return nil }
            defer { pos = end }
            guard marker == 0xe1, data[(pos+4)..<end].starts(with: xmp),
                  let xml = String(data: data[(pos+4+xmp.count)..<end], encoding: .utf8) else { continue }
            func attribute(_ name: String, in text: String) -> String? {
                let pattern = #"\s"# + name + #"\s*=\s*["']([^"']+)["']"#
                guard let match = try? NSRegularExpression(pattern: pattern)
                    .firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                      let range = Range(match.range(at: 1), in: text) else { return nil }
                return String(text[range])
            }
            let bytes: String?
            if attribute("(?:GCamera|Camera):MotionPhoto", in: xml) == "1" {
                let tags = xml.split(separator: "<")
                guard tags.count <= 512 else { return nil }
                let items = tags.map { String($0.prefix { $0 != ">" }) }
                guard let item = items.last(where: { attribute("(?:GContainerItem|Item):Semantic", in: $0) == "MotionPhoto" }),
                      attribute("(?:GContainerItem|Item):Mime", in: item) == "video/mp4" else { return nil }
                bytes = attribute("(?:GContainerItem|Item):Length", in: item)
            } else if attribute("(?:GCamera|Camera):MicroVideo", in: xml) == "1" {
                bytes = attribute("(?:GCamera|Camera):MicroVideoOffset", in: xml)
            } else { continue }
            guard let size = Int(bytes ?? ""), size >= 16, size <= data.endIndex - end - 2 else { return nil }
            let start = data.endIndex - size
            guard data[start-2] == 0xff, data[start-1] == 0xd9,
                  hasVideoContainerHeader(data.suffix(size)) else { return nil }
            return Data(data.suffix(size))
        }
        return nil
    }

    public static func hasVideoContainerHeader(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(64))
        guard bytes.count >= 16, String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp" else { return false }
        let brand = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
        let valid: Set<String> = ["isom", "iso2", "iso3", "iso4", "iso5", "iso6", "mp41", "mp42", "avc1", "M4V ", "qt  ", "MSNV", "dash"]
        return valid.contains(brand)
    }

    public static func validateResponse(status: Int, mimeType: String?, expectedBytes: Int64) throws {
        guard status == 200 else { throw DouCunError.http(status) }
        if expectedBytes > maximumBytes { throw DouCunError.tooLarge }
        if let mimeType = mimeType?.lowercased(),
           mimeType.contains("html") || mimeType.contains("json") || mimeType.contains("mpegurl") || mimeType.contains("dash+xml") {
            throw DouCunError.invalidDownload
        }
    }
}

/// Some CDN responses wrap the original host/path in an HTTPS GSLB delivery URL.
/// These hosts are redirect-only: they cannot establish a media source themselves.
public enum MediaRedirectPolicy {
    public static let maximumRedirects = 8
    private static let deliveryDomains = ["vegslb.com", "bdcgslb.com"]
    // Exact host observed in the user's authenticated douyinvod HTTPS redirect.
    // Redirect-only: neither this host's siblings nor hbtl.cn are initial sources.
    private static let observedVideoDeliveryHosts: Set<String> = ["down-updatekh18.hbtl.cn"]

    public enum RejectionReason: String, Sendable {
        case redirectLimit, unsafeSource, unsafeDestination, untrustedSource, untrustedDestination

        public var canRefreshVideo: Bool {
            self == .unsafeDestination || self == .untrustedDestination
        }

        public var message: String {
            switch self {
            case .redirectLimit: return "超过下载跳转次数限制"
            case .unsafeSource: return "来源不是有效的公网 HTTPS 地址"
            case .unsafeDestination: return "目标不是有效的公网 HTTPS 地址"
            case .untrustedSource: return "来源不属于受支持的媒体分发地址"
            case .untrustedDestination: return "目标域名或分发地址不受支持"
            }
        }
    }

    // Only an HTTPS redirect from the video CDN may introduce a delivery node.
    private static func isVideoEdge(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), host.hasSuffix(".idouyinvod.com") else { return false }
        return host.range(of: #"^v[a-z0-9]{20,62}\.free-lbv[0-9]{1,2}\.idouyinvod\.com$"#,
                          options: .regularExpression) != nil
    }

    static func secureVideoRedirect(_ destination: URL, from source: URL, kind: MediaKind, hop: Int) -> URL? {
        guard kind == .video, !isVideoEdge(destination), destination.scheme?.lowercased() == "http",
              destination.user == nil, destination.password == nil,
              var parts = URLComponents(url: destination.absoluteURL, resolvingAgainstBaseURL: false),
              parts.port == nil || parts.port == 80 else { return nil }
        parts.scheme = "https"
        parts.port = nil
        guard let upgraded = parts.url, upgraded != source,
              allows(upgraded, from: source, kind: kind, hop: hop) else { return nil }
        return upgraded
    }

    enum UnsafeCategory: String, CaseIterable {
        case missing, credentials, port, http, scheme, host
        static func classify(_ url: URL?) -> Self {
            guard let url else { return .missing }
            if url.user != nil || url.password != nil { return .credentials }
            let scheme = url.scheme?.lowercased()
            if let port = url.port, port != (scheme == "http" ? 80 : 443) { return .port }
            if scheme == "http" { return .http }
            return scheme == "https" ? .host : .scheme
        }
    }

    private static func originalResource(_ url: URL, kind: MediaKind) -> URL? {
        if let direct = VideoParser.allowedURL(url.absoluteString, kind: kind) { return direct }
        guard kind == .video, url.absoluteString.utf8.count <= 16_384,
              ShareLink.isPublicHTTPS(url), let host = url.host?.lowercased() else { return nil }
        if isVideoEdge(url) {
            guard url.path.count > 1, url.fragment == nil, !VideoDownloadPolicy.isWatermarkedEndpoint(url) else { return nil }
            return url
        }
        if observedVideoDeliveryHosts.contains(host) { return url }
        guard deliveryDomains.contains(where: { host.hasSuffix("." + $0) }),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = parts.percentEncodedPath
        guard path.hasPrefix("/"), let slash = path.dropFirst().firstIndex(of: "/") else { return nil }
        let originalHost = String(path[path.index(after: path.startIndex)..<slash])
        guard originalHost.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || $0 == 45 || $0 == 46 }) else { return nil }
        let routedHosts = (parts.queryItems ?? []).filter { $0.name == "real_host" }
        guard routedHosts.count <= 1, routedHosts.allSatisfy({ item in
            guard let value = item.value else { return false }
            if value.lowercased() == originalHost.lowercased() { return true }
            // The observed delivery chain uses base64, optionally URL-escaped, for real_host.
            guard let decoded = Data(base64Encoded: value),
                  let decodedHost = String(data: decoded, encoding: .utf8) else { return false }
            return decodedHost.lowercased() == originalHost.lowercased()
        }) else { return nil }
        parts.host = originalHost
        parts.percentEncodedPath = String(path[slash...])
        return parts.url.flatMap { VideoParser.allowedURL($0.absoluteString, kind: kind) }
    }

    public static func rejectionReason(_ destination: URL, from source: URL, kind: MediaKind,
                                       hop: Int = 1) -> RejectionReason? {
        guard (1...maximumRedirects).contains(hop) else { return .redirectLimit }
        guard ShareLink.isPublicHTTPS(source) else { return .unsafeSource }
        guard ShareLink.isPublicHTTPS(destination) else { return .unsafeDestination }
        guard originalResource(source, kind: kind) != nil else { return .untrustedSource }
        guard originalResource(destination, kind: kind) != nil else { return .untrustedDestination }
        if isVideoEdge(destination), source.host?.lowercased().hasSuffix(".douyinvod.com") != true {
            return .untrustedDestination
        }
        // An authenticated CDN response may relocate/re-sign its next URL. Validate
        // each endpoint's trust boundary, just as for direct CDN-to-CDN redirects;
        // do not infer asset identity by comparing opaque signed paths or queries.
        // The downloader sends the entire server-provided URL without rewriting it.
        return nil
    }

    public static func allows(_ destination: URL, from source: URL, kind: MediaKind, hop: Int = 1) -> Bool {
        rejectionReason(destination, from: source, kind: kind, hop: hop) == nil
    }
}

struct TransferMeter {
    private var lastTime: TimeInterval
    private var lastBytes: Int64 = 0
    init(now: TimeInterval) { lastTime = now }

    mutating func sample(bytes: Int64, now: TimeInterval) -> String? {
        let elapsed = now - lastTime
        guard bytes >= lastBytes, elapsed >= 0.4 else { return nil }
        let rate = Double(bytes - lastBytes) / elapsed
        lastBytes = bytes
        lastTime = now
        guard rate.isFinite else { return nil }
        return rate >= 1_000_000 ? String(format: "%.1f MB/s", rate / 1_000_000)
            : String(format: "%.0f KB/s", rate / 1_000)
    }

    // Select only from this candidate's existing mirrors. Never replay a rejected redirect.
    static func requeue(_ url: URL, after error: Error, pending: inout [URL]) {
        if let code = (error as? URLError)?.code,
           [.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut].contains(code),
           let i = pending.firstIndex(where: { $0.host != url.host }) {
            let alternative = pending.remove(at: i)
            pending.insert(url, at: 0)
            pending.insert(alternative, at: 0)
        } else {
            pending.insert(url, at: 0)
        }
    }

    static func retryDelay(_ error: Error, attempt: Int) -> UInt64? {
        guard (0..<(VideoAttempts.limit - 1)).contains(attempt) else { return nil }
        let network = (error as? URLError).map {
            [URLError.Code.timedOut, .networkConnectionLost, .notConnectedToInternet,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains($0.code)
        } ?? false
        let server: Bool
        if case DouCunError.http(let code) = error { server = [408, 500, 502, 503, 504].contains(code) }
        else { server = false }
        return network || server ? (attempt == 0 ? 1 : 3) : nil
    }

    static func directCDN(_ url: URL, kind: MediaKind) -> Bool {
        guard let host = url.host?.lowercased(), VideoParser.allowedURL(url.absoluteString, kind: kind) != nil else { return false }
        let domains = kind == .video ? ["douyinvod.com", "toutiaovod.com", "bytecdn.com", "ibytedtos.com"]
                                     : ["douyinpic.com", "byteimg.com", "bytecdn.com", "ibytedtos.com"]
        return domains.contains { host.hasSuffix("." + $0) }
    }
}

enum SaveAlertPolicy {
    static func message(saved: Int, failed: Int, exported: Int = 0, exportFailures: Int = 0,
                        finished: Bool, enabled: Bool) -> String? {
        guard finished, enabled, saved > 0 else { return nil }
        var message = "已存入 App \(saved) 项"
        if exported > 0 { message += "，已存入本地相册 \(exported) 项" }
        if exportFailures > 0 { message += "，\(exportFailures) 项未存入相册" }
        if failed > 0 { message += "，\(failed) 项失败" }
        return message + "。"
    }
}

/// One instance per resource. Selecting a resolver does not add a download attempt.
struct DNSRecovery {
    enum Provider: String, CaseIterable {
        case ali = "dns.alidns.com"
        case tencent = "doh.pub"
    }
    private var used = 0
    private(set) var provider: Provider?

    static func isLookupFailure(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return code == .cannotFindHost || code == .dnsLookupFailed
    }

    mutating func advance(_ error: Error, enabled: Bool) -> Bool {
        provider = nil
        guard enabled, Self.isLookupFailure(error), used < Provider.allCases.count else { return false }
        provider = Provider.allCases[used]
        used += 1
        return true
    }
}
