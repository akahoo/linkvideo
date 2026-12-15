import Foundation
import CoreFoundation

/// Audio explicitly associated with the current work. Never inferred from covers or recommendations.
public struct ImageAudioTrack: Equatable, Sendable {
    public let urls: [URL]
    public let startSeconds: Double
    public let durationSeconds: Double?
    public let source: String

    public init?(urls: [URL], startSeconds: Double = 0, durationSeconds: Double? = nil, source: String = "music") {
        var seen = Set<String>()
        let safe = urls.compactMap { Self.allowedURL($0.absoluteString) }.filter { seen.insert($0.absoluteString).inserted }
        guard !safe.isEmpty, startSeconds.isFinite, startSeconds >= 0, startSeconds <= 3600,
              durationSeconds.map({ $0.isFinite && $0 > 0 && $0 <= 600 }) ?? true else { return nil }
        self.urls = Array(safe.prefix(8)); self.startSeconds = startSeconds; self.durationSeconds = durationSeconds
        self.source = source == "original" ? "original" : "music"
    }

    public static func allowedURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= 16_384, raw == raw.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: raw), ShareLink.isPublicHTTPS(url), let host = url.host?.lowercased() else { return nil }
        let domains = ["douyinstatic.com", "douyinvod.com", "douyin.com", "iesdouyin.com", "bytecdn.com", "ibytedtos.com", "snssdk.com", "amemv.com", "pstatp.com", "toutiaovod.com", "volccdn.com", "bytedance.com"]
        guard domains.contains(where: { host == $0 || host.hasSuffix("." + $0) }),
              !["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "svg", "ico", "m3u8", "mpd", "m4s", "ts", "html", "htm", "json", "js", "css"].contains(url.pathExtension.lowercased()) else { return nil }
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            if ["mime", "mimetype", "contenttype", "format"].contains(normalize(item.name)),
               let value = item.value?.lowercased(), value.hasPrefix("image") || value.contains("mpegurl") || value.contains("dash+xml") { return nil }
        }
        return url
    }

    public static func range(assetDuration: Double, startSeconds: Double = 0, durationSeconds: Double? = nil) throws -> (start: Double, duration: Double) {
        guard assetDuration.isFinite, assetDuration > startSeconds else { throw CocoaError(.fileReadCorruptFile) }
        let available = assetDuration - startSeconds
        let duration = durationSeconds ?? available
        guard duration > 0, duration <= 600, duration <= available + 0.05 else { throw CocoaError(.fileReadCorruptFile) }
        return (startSeconds, min(duration, available))
    }

    private static func normalize(_ key: String) -> String { key.lowercased().replacingOccurrences(of: "_", with: "") }
    private static func field(_ object: [String: Any], _ name: String) -> Any? {
        object.first { normalize($0.key) == name }?.value
    }

    public static func fromDictionary(_ value: [String: Any]) -> ImageAudioTrack? {
        let raw = field(value, "urls") as? [String] ?? []
        func seconds(_ input: Any?) -> Double? {
            guard let number = input as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return number.doubleValue
        }
        let startValue = field(value, "startseconds"), durationValue = field(value, "durationseconds")
        guard startValue == nil || seconds(startValue) != nil, durationValue == nil || seconds(durationValue) != nil else { return nil }
        let start = seconds(startValue) ?? 0
        let duration = seconds(durationValue)
        return Self(urls: raw.compactMap(allowedURL), startSeconds: start, durationSeconds: duration,
                    source: field(value, "source") as? String ?? "music")
    }

    public static func fromWork(_ work: [String: Any]) -> ImageAudioTrack? {
        if let minimized = field(work, "audiotrack") as? [String: Any], let track = fromDictionary(minimized) { return track }
        for name in ["originalaudio", "originalsound", "audio", "music"] {
            guard let root = field(work, name) as? [String: Any] else { continue }
            var urls: [URL] = []; var budget = 128
            func addresses(_ value: Any?, depth: Int = 0) {
                guard depth < 6, budget > 0, urls.count < 8 else { return }
                budget -= 1
                if let raw = value as? String, let url = allowedURL(raw) { urls.append(url) }
                else if let array = value as? [Any] { for item in array.prefix(16) { addresses(item, depth: depth + 1) } }
                else if let object = value as? [String: Any] {
                    for key in ["urllist", "url", "src"] { addresses(field(object, key), depth: depth + 1) }
                }
            }
            for key in ["playurl", "playaddr", "audioaddr", "audiourl"] { addresses(field(root, key)) }
            if let track = Self(urls: urls, source: name == "music" ? "music" : "original") { return track }
        }
        return nil
    }
}

public enum AlbumMoviePolicy {
    public static func complete(_ items: [VideoCandidate]) -> Bool {
        guard (2...50).contains(items.count), items.allSatisfy({ $0.kind == .image }),
              items.compactMap({ $0.albumCount }).max() == items.count else { return false }
        return items.enumerated().allSatisfy { $0.element.imageIndex == $0.offset + 1 }
    }

    public static func seconds(count: Int, audio: Double) throws -> Double {
        guard (2...50).contains(count), audio.isFinite, (0.5...600).contains(audio) else { throw DouCunError.invalidAudio }
        return max(Double(count), audio)
    }
}
