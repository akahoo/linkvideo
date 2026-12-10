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

    private static func originalResource(_ url: URL, kind: MediaKind) -> URL? {
        if let direct = VideoParser.allowedURL(url.absoluteString, kind: kind) { return direct }
        guard kind == .video, url.absoluteString.utf8.count <= 16_384,
              ShareLink.isPublicHTTPS(url), let host = url.host?.lowercased(),
              deliveryDomains.contains(where: { host.hasSuffix("." + $0) }),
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

    private static func resourceQuery(_ components: URLComponents) -> [String] {
        // The observed GSLB chain adds/updates only these delivery-routing fields.
        // Compare the other original query fields verbatim, independently of order;
        // the request still uses the complete server-provided URL without rewriting it.
        let routing: Set<String> = ["bdcdn_rkey", "real_host", "jump_ttl"]
        return (components.percentEncodedQuery ?? "").split(separator: "&", omittingEmptySubsequences: false)
            .map(String.init).filter { !routing.contains(String($0.prefix(while: { $0 != "=" }))) }.sorted()
    }

    public static func allows(_ destination: URL, from source: URL, kind: MediaKind, hop: Int = 1) -> Bool {
        guard (1...maximumRedirects).contains(hop),
              let original = originalResource(source, kind: kind),
              let next = originalResource(destination, kind: kind) else { return false }
        if VideoParser.allowedURL(destination.absoluteString, kind: kind) != nil { return true }
        guard let a = URLComponents(url: original, resolvingAgainstBaseURL: false),
              let b = URLComponents(url: next, resolvingAgainstBaseURL: false) else { return false }
        // A delivery alias must carry the same trusted asset and original query fields.
        return a.host?.lowercased() == b.host?.lowercased() &&
            a.percentEncodedPath == b.percentEncodedPath && resourceQuery(a) == resourceQuery(b)
    }
}
