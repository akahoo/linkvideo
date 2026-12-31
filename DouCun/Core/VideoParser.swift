import Foundation

public enum MediaKind: String, Codable, Sendable { case video, image }

public struct VideoCandidate: Identifiable, Equatable, Sendable {
    public let url: URL
    public let source: String
    public let kind: MediaKind
    /// One-based album position; nil for video candidates.
    public let imageIndex: Int?
    public let alternativeURLs: [URL]
    /// Optional motion clip paired with an image for an Apple Live Photo.
    public let pairedVideoURLs: [URL]
    /// A standalone clip's original one-based slot in a mixed album; nil for legacy video mirrors.
    public let albumIndex: Int?
    // Only clean, matching full-size CDN keys. A styled H5 fallback may carry a logo.
    var isOriginalNoteImage: Bool {
        kind == .image && urls.allSatisfy {
            $0.path == url.path && $0.absoluteString.range(
                of: #"^https://sns-img-q[cn]\.xhscdn\.com/(?:[a-zA-Z0-9_-]{1,64}/){0,3}[a-zA-Z0-9_-]{16,128}$"#,
                options: .regularExpression) != nil
        }
    }
    public var hasPairedVideo: Bool { kind == .image && !pairedVideoURLs.isEmpty }
    public var id: String {
        if kind == .image { return "image:\(imageIndex ?? 0):\(url.absoluteString)" }
        if let albumIndex { return "video:\(albumIndex):\(url.absoluteString)" }
        return url.absoluteString
    }
    public var urls: [URL] {
        var seen = Set<String>()
        return ([url] + alternativeURLs).filter { seen.insert($0.absoluteString).inserted }
    }
    // Stability checks compare resource identities, never expiring query signatures.
    // The actual transfer always receives the latest, unmodified signed URL.
    var inspectionIdentity: [String] {
        func identity(_ value: URL) -> String {
            guard var parts = URLComponents(url: value, resolvingAgainstBaseURL: false) else { return value.absoluteString }
            if parts.path.contains("/aweme/v1/play") { return value.absoluteString }
            parts.percentEncodedQuery = nil
            return parts.string ?? value.absoluteString
        }
        return [kind.rawValue, String(albumIndex ?? imageIndex ?? 0), identity(url)] + pairedVideoURLs.map(identity)
    }

    public init(url: URL, source: String, kind: MediaKind = .video, imageIndex: Int? = nil,
                alternativeURLs: [URL] = [], pairedVideoURLs: [URL] = [], albumIndex: Int? = nil) {
        self.url = url; self.source = source; self.kind = kind
        self.imageIndex = imageIndex; self.alternativeURLs = alternativeURLs
        self.albumIndex = albumIndex.flatMap { $0 > 0 ? $0 : nil }
        var pairedSeen = Set<String>()
        self.pairedVideoURLs = kind == .image ? Array(pairedVideoURLs.compactMap {
            VideoParser.mediaURL($0.absoluteString)
        }.filter { pairedSeen.insert($0.absoluteString).inserted }.prefix(8)) : []
    }
}

public struct ParsedPage {
    public let title: String
    public let candidates: [VideoCandidate]
    public let unavailable: Bool
    public let diagnostic: String?
    public init(title: String, candidates: [VideoCandidate], unavailable: Bool, diagnostic: String? = nil) {
        self.title = title; self.candidates = candidates; self.unavailable = unavailable; self.diagnostic = diagnostic
    }
}

public enum VideoParser {
    private static let addressKeys: Set<String> = ["playaddr", "playaddrh264", "playaddrbytevc1", "downloadaddr", "playurl", "downloadurl"]
    private static let ignoredKeys: Set<String> = ["commonlabels", "staticlabel", "music", "audio", "originalaudio", "originalsound", "audiotrack", "author", "cover", "origincover", "dynamiccover", "avatar", "avatarthumb", "avatarlarger", "avatarmedium", "thumbnail", "thumbnails", "poster", "tracking", "analytics", "config", "abparams", "commoncontext", "query"]
    private static let workKeys: Set<String> = ["awemedetail", "aweme", "item", "itemlist", "awemelist", "iteminfo", "itemstruct", "note"]
    // These roots are interpreted only inside one image slot, never at work scope.
    private static let pairedVideoKeys = ["video", "livephoto", "motionphoto", "pairedvideo", "livephotovideo", "livephotovideos", "motionvideo", "dynamicvideo", "clipvideo", "videourl", "videourllist", "motionurl"]
    private static let pairedAddressKeys = ["playaddr", "bitrate", "bitratelist", "playaddrh264", "playaddrbytevc1", "downloadaddr", "playurl", "downloadurl", "urllist", "downloadurllist", "url", "src", "mainurl"]
    private static let videoDomains = ["douyin.com", "iesdouyin.com", "douyinvod.com", "bytecdn.com", "ibytedtos.com", "ixigua.com", "snssdk.com", "amemv.com", "pstatp.com", "toutiaovod.com", "volccdn.com", "bytedance.com", "zcidclink.com", "365yg.com"]
    private static let imageDomains = ["douyinpic.com", "byteimg.com", "ibytedtos.com", "bytecdn.com", "pstatp.com", "douyin.com", "iesdouyin.com", "snssdk.com", "amemv.com", "bytedance.com"]
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "svg", "ico"]
    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "webm", "mkv", "avi", "m3u8", "mpd", "m4s", "ts"]
    private static let nonMediaExtensions: Set<String> = ["html", "htm", "json", "js", "css", "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus"]

    private static func normalized(_ value: String) -> String { value.lowercased().replacingOccurrences(of: "_", with: "") }
    private static func field(_ name: String, in dict: [String: Any]) -> Any? {
        dict[name] ?? dict.first(where: { normalized($0.key) == name })?.value
    }
    private static func skip(_ key: String) -> Bool {
        let key = normalized(key)
        return ignoredKeys.contains(key) || key.hasPrefix("recommend") || key.hasPrefix("related") || key.hasPrefix("suggest")
    }
    public static func mediaURL(_ raw: String) -> URL? { allowedURL(raw, kind: .video) }
    public static func imageURL(_ raw: String) -> URL? { allowedURL(raw, kind: .image) }
    public static func allowedURL(_ raw: String, kind: MediaKind) -> URL? {
        // Decode syntax, never rewrite hosts, signatures, quality or watermark parameters.
        guard raw.utf8.count <= 16_384 else { return nil }
        let decoded = decodeEntities(raw).replacingOccurrences(of: "\\/", with: "/")
        guard let url = URL(string: decoded), ShareLink.isPublicHTTPS(url), let host = url.host?.lowercased() else { return nil }
        let domains = kind == .video ? videoDomains : imageDomains
        guard host.hasSuffix(".xhscdn.com") || domains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
        if kind == .image && url.path.lowercased().contains("/aweme-client-static-resource/") { return nil }
        let ext = url.pathExtension.lowercased()
        guard !nonMediaExtensions.contains(ext) else { return nil }
        if kind == .video {
            guard !imageExtensions.contains(ext), !["m3u8", "mpd", "m4s", "ts"].contains(ext) else { return nil }
        } else { guard !videoExtensions.contains(ext) else { return nil } }
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            guard ["mimetype", "mime", "contenttype", "format", "imagefmt"].contains(normalized(item.name)), let value = item.value?.lowercased() else { continue }
            if value.hasPrefix("audio") || value.contains("mpegurl") || value.contains("dash+xml") { return nil }
            if kind == .video && (value.hasPrefix("image") || imageExtensions.contains(value)) { return nil }
            if kind == .image && (value.hasPrefix("video") || videoExtensions.contains(value)) { return nil }
        }
        return url
    }

    public static func parse(html: String, pageURL: URL? = nil, ownedAlbumsOnly: Bool = false) -> ParsedPage {
        let expectedID = targetID(pageURL)
        var selectedWorkID: String?
        var sawWorkID = false, matchedTarget = false
        var found: [VideoCandidate] = [], videoSeen = Set<String>()
        var imagePositions: [String: Int] = [:]
        var missingVideoPositions = Set<Int>()
        var missingLivePositions = Set<Int>()
        var title = "抖音作品"
        func addVideo(_ raw: String, source: String) {
            guard let url = mediaURL(raw), videoSeen.insert(url.absoluteString).inserted else { return }
            found.append(VideoCandidate(url: url, source: source))
        }
        func addressStrings(_ value: Any, depth: Int = 0) -> [String] {
            guard depth < 20 else { return [] }
            if let raw = value as? String { return [raw] }
            if let array = value as? [Any] { return array.flatMap { addressStrings($0, depth: depth + 1) } }
            guard let dict = value as? [String: Any] else { return [] }
            return ["urllist", "downloadurllist", "url", "src", "mainurl"].flatMap { name -> [String] in
                guard let item = field(name, in: dict) else { return [] }
                return addressStrings(item, depth: depth + 1)
            }
        }
        func collectVideo(_ value: Any, depth: Int = 0) {
            guard depth < 25 else { return }
            if let array = value as? [Any] { array.forEach { collectVideo($0, depth: depth + 1) }; return }
            guard let dict = value as? [String: Any] else { return }
            let order = ["playaddr", "playaddrh264", "playaddrbytevc1", "playurl", "downloadaddr", "downloadurl"]
            let keys = dict.keys.sorted {
                let a = order.firstIndex(of: normalized($0)) ?? order.count
                let b = order.firstIndex(of: normalized($1)) ?? order.count
                return a == b ? $0 < $1 : a < b
            }
            for key in keys where !skip(key) && normalized(key) != "images" {
                guard let item = dict[key] else { continue }
                if addressKeys.contains(normalized(key)) {
                    let source = normalized(key).contains("download") ? "页面下载地址" : "页面播放地址"
                    addressStrings(item).forEach { addVideo($0, source: source) }
                } else { collectVideo(item, depth: depth + 1) }
            }
        }
        func pairedURLs(in image: [String: Any]) -> [URL] {
            var result: [URL] = [], seen = Set<String>(), remaining = 256
            func collect(_ value: Any, depth: Int = 0) {
                guard depth <= 10, remaining > 0, result.count < 8 else { return }
                remaining -= 1
                if let raw = value as? String {
                    if let url = mediaURL(raw), seen.insert(url.absoluteString).inserted { result.append(url) }
                } else if let values = value as? [Any] {
                    for item in values.prefix(32) { collect(item, depth: depth + 1) }
                } else if let object = value as? [String: Any] {
                    // Do not descend into cover, music, recommendations or unrelated metadata.
                    for key in pairedAddressKeys + pairedVideoKeys {
                        if let child = field(key, in: object) { collect(child, depth: depth + 1) }
                    }
                }
            }
            for key in pairedVideoKeys {
                if let child = field(key, in: image) { collect(child) }
            }
            return result
        }
        func collectImages(_ images: [Any], workID: String?) {
            for (index, image) in images.prefix(50).enumerated() {
                guard let dict = image as? [String: Any] else { continue }
                let position = index + 1
                let rawClip = field("cliptype", in: dict)
                let clipType = (rawClip as? NSNumber)?.intValue ?? (rawClip as? String).flatMap(Int.init)
                let motion = pairedURLs(in: dict)
                // Observed public route enum: 1 VideoClip, 2 ImageClip, 3 LivePhotoClip, 4 DefaultClip.
                // A default slot that has a real video is retained in full, never trimmed as assumed Live.
                if clipType == 1 || clipType == 4 {
                    guard let primary = motion.first else {
                        if !found.contains(where: { $0.kind == .video && $0.albumIndex == position }) { missingVideoPositions.insert(position) }
                        continue
                    }
                    missingVideoPositions.remove(position)
                    let identity = "\(workID ?? expectedID ?? primary.absoluteString):\(position)"
                    let source = clipType == 1 ? "作品视频 \(position)" : "默认轮播项 \(position) · 按完整视频保留"
                    if let offset = imagePositions[identity] {
                        let previous = found[offset]
                        var seen = Set<String>()
                        let urls = ((previous.kind == .video ? previous.urls : []) + motion).filter { seen.insert($0.absoluteString).inserted }
                        found[offset] = VideoCandidate(url: urls[0], source: source, kind: .video,
                                                       alternativeURLs: Array(urls.dropFirst()), albumIndex: position)
                    } else {
                        imagePositions[identity] = found.count
                        found.append(VideoCandidate(url: primary, source: source, kind: .video,
                                                    alternativeURLs: Array(motion.dropFirst()), albumIndex: position))
                    }
                    continue
                }
                var raw: [String] = []
                for key in ["displayimage", "originimage"] {
                    if let value = field(key, in: dict) { raw += addressStrings(value) }
                }
                raw += addressStrings(dict)
                var seen = Set<String>()
                let urls = raw.compactMap(imageURL).filter { seen.insert($0.absoluteString).inserted }
                guard let primary = urls.first else { continue }
                let paired = clipType == nil || clipType == 3 ? motion : []
                if clipType == 3 && paired.isEmpty { missingLivePositions.insert(position) }
                let identity = "\(workID ?? expectedID ?? primary.absoluteString):\(position)"
                if let offset = imagePositions[identity] {
                    let previous = found[offset]
                    // A second static/poster representation cannot overwrite an explicit video slot.
                    guard previous.kind == .image else { continue }
                    var mergedSeen = Set<String>()
                    let unique = (previous.urls + urls).filter { mergedSeen.insert($0.absoluteString).inserted }
                    var mergedPairedSeen = Set<String>()
                    let allPaired = (previous.pairedVideoURLs + paired).filter { mergedPairedSeen.insert($0.absoluteString).inserted }
                    found[offset] = VideoCandidate(url: previous.url, source: previous.source, kind: .image,
                                                   imageIndex: previous.imageIndex, alternativeURLs: Array(unique.dropFirst()),
                                                   pairedVideoURLs: allPaired)
                } else {
                    imagePositions[identity] = found.count
                    found.append(VideoCandidate(url: primary, source: "作品图片 \(position)", kind: .image,
                                                imageIndex: position, alternativeURLs: Array(urls.dropFirst()),
                                                pairedVideoURLs: paired))
                }
            }
        }
        func walk(_ value: Any, workScope: Bool = false, depth: Int = 0) {
            guard depth < 40 else { return }
            if let array = value as? [Any] { array.forEach { walk($0, workScope: workScope, depth: depth + 1) }; return }
            guard let dict = value as? [String: Any] else { return }
            let workID = field("awemeid", in: dict).map { String(describing: $0) }
            if let workID {
                sawWorkID = true
                if let expectedID, workID != expectedID { return }
                if let selectedWorkID, workID != selectedWorkID { return }
                selectedWorkID = workID
                if workID == expectedID { matchedTarget = true }
            }
            let video = field("video", in: dict)
            let imagePost = field("imagepostinfo", in: dict) as? [String: Any]
            let isWork = workID != nil || workScope || video != nil || imagePost != nil
            let before = found.count
            if isWork && (!ownedAlbumsOnly || (workID != nil && workID == expectedID)) {
                let roots = [dict, imagePost].compactMap { $0 }
                let albums = roots.flatMap { root in
                    ["images", "imagelist"].compactMap { field($0, in: root) as? [Any] }
                }.filter { !$0.isEmpty }
                if let album = albums.first {
                    collectImages(album, workID: workID)
                    if workID == expectedID, workID != nil {
                        for alternate in albums.dropFirst() where alternate.count == album.count {
                            collectImages(alternate, workID: workID)
                        }
                    }
                }
                else if !ownedAlbumsOnly, let video { collectVideo(video) }
                else if !ownedAlbumsOnly && workID != nil { collectVideo(dict) }
            }
            if found.count > before, let desc = (field("desc", in: dict) ?? field("title", in: dict)) as? String, !desc.isEmpty { title = String(desc.prefix(120)) }
            for key in dict.keys.sorted() where !skip(key) {
                let name = normalized(key)
                guard !["video", "images", "imagelist", "imagepostinfo"].contains(name), let item = dict[key] else { continue }
                walk(item, workScope: workKeys.contains(name), depth: depth + 1)
            }
        }
        for script in captures(#"<script\b[^>]*>([\s\S]*?)</script\s*>"#, in: html) {
            let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
            var jsonStrings: [String] = []
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") { jsonStrings.append(trimmed) }
            if trimmed.lowercased().hasPrefix("%7b") || trimmed.lowercased().hasPrefix("%5b"), let decoded = trimmed.removingPercentEncoding { jsonStrings.append(decoded) }
            for marker in ["_ROUTER_DATA", "__INITIAL_STATE__", "_SSR_DATA", "__NEXT_DATA__", "RENDER_DATA"] {
                let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: marker) + #"\s*=\s*([\s\S]*)"#
                for assignment in captures(pattern, in: script) {
                    if let json = balancedJSON(in: assignment) { jsonStrings.append(json) }
                }
            }
            for raw in jsonStrings {
                if let data = raw.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) { walk(object) }
            }
        }
        if let expectedID, html.contains("__pace_f.push") {
            for work in streamedWorks(html, id: expectedID) { walk(work) }
        }
        // img/og:image are commonly covers or avatars; they never establish an album.
        if !ownedAlbumsOnly && found.isEmpty && missingVideoPositions.isEmpty && !(expectedID != nil && sawWorkID && !matchedTarget) {
            let markup = removingNonContent(html)
            var mediaTags = captures(#"(<video\b[^>]*>)"#, in: markup)
            for videoBlock in captures(#"<video\b[^>]*>([\s\S]*?)</video\s*>"#, in: markup) {
                mediaTags += captures(#"(<source\b[^>]*>)"#, in: videoBlock)
            }
            for tag in mediaTags {
                for raw in captures(#"\bsrc\s*=\s*["']([^"']+)["']"#, in: tag) { addVideo(raw, source: "页面视频元素") }
            }
            for tag in captures(#"(<meta\b[^>]*>)"#, in: markup) where tag.range(of: #"(?:og:video(?::url|:secure_url)?|twitter:player:stream)["']"#, options: .regularExpression) != nil {
                for raw in captures(#"\bcontent\s*=\s*["']([^"']+)["']"#, in: tag) { addVideo(raw, source: "页面视频元数据") }
            }
        }
        let missing = missingVideoPositions.filter { position in !found.contains(where: { $0.kind == .video && $0.albumIndex == position }) }.sorted()
        let missingLive = missingLivePositions.filter { position in !found.contains(where: { $0.kind == .image && $0.imageIndex == position && $0.hasPairedVideo }) }.sorted()
        let messages = missing.map { "第\($0)项视频未取得，未把封面当成视频保存。" } +
            missingLive.map { "第\($0)项实况动态未取得，本次仅有静态图。" }
        let partial = messages.isEmpty ? nil : messages.joined(separator: " ")
        let diagnostic = partial ?? (found.isEmpty ? visibleDiagnostic(html) : nil)
        return ParsedPage(title: title, candidates: found, unavailable: found.isEmpty && diagnostic != nil, diagnostic: diagnostic)
    }

    /// Enrich only matching slots. A second page cannot replace or reorder the album.
    static func supplement(_ original: [VideoCandidate], workID: String, page: URL,
                           extra: [VideoCandidate]) -> [VideoCandidate] {
        guard AlbumSavePolicy.workID(from: page) == workID else { return original }
        func keys(_ item: VideoCandidate) -> Set<String> {
            Set(item.urls.compactMap { url -> String? in
                let stem = String(url.path.split(separator: "~", maxSplits: 1).first ?? "")
                return stem.count >= 12 ? stem : url.absoluteString
            })
        }
        return original.map { item in
            guard item.kind == .image, let slot = item.imageIndex, slot > 0 else { return item }
            let matches = extra.filter { $0.imageIndex == slot && $0.hasPairedVideo && !keys($0).isDisjoint(with: keys(item)) }
            guard matches.count == 1, let other = matches.first else { return item }
            return VideoCandidate(url: item.url, source: item.source, kind: .image, imageIndex: slot,
                                  alternativeURLs: item.alternativeURLs, pairedVideoURLs: item.pairedVideoURLs + other.pairedVideoURLs,
                                  albumIndex: item.albumIndex)
        }
    }

    // Decode JSON packets only. Do not evaluate page scripts or accept unowned images.
    private static func streamedWorks(_ html: String, id: String) -> [[String: Any]] {
        var stream = ""
        for script in captures(#"<script\b[^>]*>([\s\S]*?)</script\s*>"#, in: html) where script.contains("__pace_f.push") {
            for call in script.components(separatedBy: "self.__pace_f.push(").dropFirst() {
                guard let json = balancedJSON(in: call),
                      let packet = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any],
                      packet.count == 2, packet[0] as? Int == 1, let chunk = packet[1] as? String else { continue }
                stream += chunk
                if stream.utf8.count > 6_000_000 { return [] }
            }
        }
        var matches = [[String: Any]](), budget = 20000
        func search(_ value: Any, depth: Int) {
            guard budget > 0, depth < 40, matches.count < 4 else { return }
            budget -= 1
            if let array = value as? [Any] {
                for item in array.prefix(500) { search(item, depth: depth + 1) }
            } else if let object = value as? [String: Any] {
                if let owner = field("awemeid", in: object) {
                    if String(describing: owner) == id, let photos = field("images", in: object) as? [Any], !photos.isEmpty {
                        matches.append(["aweme_id": id, "images": photos])
                    }
                    return
                }
                for (key, item) in object where !skip(key) { search(item, depth: depth + 1) }
            }
        }
        for row in stream.split(separator: "\n") where row.contains(id) {
            guard let colon = row.firstIndex(of: ":"), row[..<colon].allSatisfy(\.isHexDigit),
                  let value = try? JSONSerialization.jsonObject(with: Data(row[row.index(after: colon)...].utf8)) else { continue }
            search(value, depth: 0)
        }
        return matches
    }

    private static func targetID(_ url: URL?) -> String? {
        guard let url else { return nil }
        func valid(_ value: String?) -> String? {
            guard let value, !value.isEmpty, value.allSatisfy(\.isNumber) else { return nil }
            return value
        }
        if let modal = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "modal_id" })?.value,
           let id = valid(modal) { return id }
        let parts = url.pathComponents.filter { $0 != "/" }
        for (index, part) in parts.enumerated() where ["video", "note", "slides"].contains(part.lowercased()) && index + 1 < parts.count {
            if let id = valid(parts[index + 1]) { return id }
        }
        return nil
    }
    private static func removingNonContent(_ html: String) -> String {
        var result = replacing(#"<!--[\s\S]*?-->"#, in: html, with: "")
        result = replacing(#"<(script|style|template|noscript)\b[^>]*>[\s\S]*?</\1\s*>"#, in: result, with: "")
        return replacing(#"<(?:script|style|template|noscript)\b[^>]*>[\s\S]*$"#, in: result, with: "")
    }
    private static func visibleDiagnostic(_ html: String) -> String? {
        let markup = replacing(#"<head\b[^>]*>[\s\S]*?</head\s*>"#, in: removingNonContent(html), with: "")
        guard let tags = try? NSRegularExpression(pattern: #"<[^>]*>"#, options: .caseInsensitive) else { return nil }
        var cursor = markup.startIndex, stack: [(String, Bool)] = [], text = ""
        let blocks: Set<String> = ["div", "p", "h1", "h2", "h3", "h4", "li", "section", "article", "br", "hr"]
        let voids: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]
        for match in tags.matches(in: markup, range: NSRange(markup.startIndex..., in: markup)) {
            guard let r = Range(match.range, in: markup) else { continue }
            if !stack.contains(where: { $0.1 }) { text += markup[cursor..<r.lowerBound] }
            let tag = String(markup[r])
            let name = captures(#"^</?\s*([a-zA-Z0-9]+)"#, in: tag).first?.lowercased() ?? ""
            if blocks.contains(name), !stack.contains(where: { $0.1 }) { text += "\n" }
            if tag.hasPrefix("</") {
                if let index = stack.lastIndex(where: { $0.0 == name }) { stack.removeSubrange(index...) }
            } else if !name.isEmpty && !voids.contains(name) && !tag.hasSuffix("/>") {
                let hidden = tag.range(of: #"(?:\shidden(?:\s|=|>)|aria-hidden\s*=\s*["']?true|display\s*:\s*none|visibility\s*:\s*hidden)"#, options: [.regularExpression, .caseInsensitive]) != nil
                stack.append((name, hidden))
            }
            cursor = r.upperBound
        }
        if !stack.contains(where: { $0.1 }) { text += markup[cursor...] }
        let lines = decodeEntities(text).components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let errors = ["抱歉出错了", "视频已删除", "作品已删除", "作品不存在", "暂时无法观看", "该作品已删除", "该作品暂时无法查看", "作品已失效", "内容暂时无法查看", "暂无权限查看", "请登录后查看", "访问过于频繁", "请完成验证"]
        for (index, line) in lines.enumerated() {
            let compact = line.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            guard compact.count <= 160, errors.contains(where: { compact.hasPrefix($0) }) else { continue }
            var message = line
            if index + 1 < lines.count, lines[index + 1].hasPrefix("请尝试") || lines[index + 1].hasPrefix("请在抖音") { message += "；" + lines[index + 1] }
            return String(message.prefix(220))
        }
        return nil
    }
    private static func decodeEntities(_ text: String) -> String {
        var result = text
        if let regex = try? NSRegularExpression(pattern: #"&#(x[0-9a-fA-F]+|[0-9]+);"#) {
            for match in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                guard let whole = Range(match.range, in: result), let digitsRange = Range(match.range(at: 1), in: result) else { continue }
                let digits = String(result[digitsRange])
                let value = digits.hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                if let value, let scalar = UnicodeScalar(value) { result.replaceSubrange(whole, with: String(scalar)) }
            }
        }
        for (entity, value) in [("&nbsp;", " "), ("&quot;", "\""), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] { result = result.replacingOccurrences(of: entity, with: value) }
        return result
    }
    private static func replacing(_ pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
    }
    private static func captures(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            guard let range = Range($0.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
    }
    private static func balancedJSON(in text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.first == "{" || text.first == "[" else { return nil }
        let start = text.startIndex
        var depth = 0, inString = false, escaped = false
        for index in text[start...].indices {
            let char = text[index]
            if inString {
                if escaped { escaped = false }
                else if char == "\\" { escaped = true }
                else if char == "\"" { inString = false }
            } else if char == "\"" { inString = true }
            else if char == "{" || char == "[" { depth += 1 }
            else if char == "}" || char == "]" {
                depth -= 1
                if depth == 0 { return String(text[start...index]) }
            }
        }
        return nil
    }
}

/// Select an actual playback resource before saving. Never edit signed CDN URLs.
/// The public share player may expose only the official `playwm` variant; its
/// same-ID `play` endpoint is tried after any playback URLs supplied by the page.
public enum VideoDownloadPolicy {
    // Read absolute Unix expiry hints only. Unknown/relative fields and the
    // original signed bytes are left alone. Prefer a longer-lived mirror.
    static func current(_ urls: [URL], now: TimeInterval = Date().timeIntervalSince1970) -> [URL] {
        var normal = [URL](), short = [URL]()
        for url in urls {
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter {
                ["x-expires", "expires"].contains($0.name.lowercased())
            } ?? []
            guard fields.count == 1, let value = fields.first?.value,
                  [10, 13].contains(value.utf8.count), value.first != "0",
                  value.utf8.allSatisfy({ (48...57).contains($0) }), let stamp = Int64(value) else {
                normal.append(url)
                continue
            }
            let remaining = Double(stamp / (value.count == 13 ? 1000 : 1)) - now
            if remaining > 60 { normal.append(url) }
            else if remaining > 0 { short.append(url) }
        }
        return normal + short
    }

    /// A fresh web lookup must resolve to exactly the requested standalone work.
    static func refreshedURLs(workID: String, page: URL, candidates: [VideoCandidate], attempted: [URL],
                              redirected: Set<URL> = []) -> [URL] {
        guard AlbumSavePolicy.workID(from: page) == workID else { return [] }
        let items = AlbumSavePolicy.preferredCandidates(candidates)
        guard items.count == 1, let only = items.first, only.kind == .video, only.albumIndex == nil else { return [] }
        let seen = Set(attempted.map(\.absoluteString))
        let confirmed = current(downloadURLs(only.urls))
        var next = Array(confirmed.filter { !seen.contains($0.absoluteString) }.prefix(8))
        // The playback API can return a new signed route for the same URL.
        // Only reuse an entry independently confirmed by this work's fresh page.
        if next.count < 8, let entry = confirmed.first(where: {
            guard seen.contains($0.absoluteString), let parts = playbackComponents($0) else { return false }
            return ["/aweme/v1/play", "/aweme/v1/play/"].contains(parts.percentEncodedPath)
        }) { next.append(entry) }
        // A trusted CDN URL can itself be a redirector. Retry just one such
        // origin after re-confirmation. Never queue the rejected destination.
        if next.isEmpty, let origin = confirmed.first(where: {
            seen.contains($0.absoluteString) && redirected.contains($0) && TransferMeter.directCDN($0, kind: .video)
        }) { next.append(origin) }
        return next
    }

    public static func isWatermarkedEndpoint(_ url: URL) -> Bool {
        ["/aweme/v1/playwm", "/aweme/v1/playwm/"].contains(url.path.lowercased())
    }

    private static func playbackComponents(_ url: URL) -> URLComponents? {
        guard VideoParser.mediaURL(url.absoluteString) != nil,
              url.host?.lowercased() == "aweme.snssdk.com",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let ids = (parts.queryItems ?? []).filter { $0.name == "video_id" }
        guard ids.count == 1, let id = ids[0].value, !id.isEmpty, id.utf8.count <= 128,
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        return parts
    }

    static let inspectionLimit = 6
    static let inspectionDelay: UInt64 = 1_500_000_000

    static func inspectionPages(_ original: URL) -> [URL] {
        let repeated = Array(repeating: original, count: inspectionLimit)
        if ShareLink.isXHS(original) { return repeated }
        guard let id = AlbumSavePolicy.workID(from: original),
              let kind = original.pathComponents.first(where: { ["note", "video"].contains($0) }),
              let desktop = URL(string: "https://www.douyin.com/\(kind)/\(id)"),
              let mobile = URL(string: "https://m.douyin.com/share/\(kind)/\(id)/"),
              AlbumSavePolicy.workID(from: desktop) == id, AlbumSavePolicy.workID(from: mobile) == id
        else { return repeated }
        let routes = original == desktop ? [original, mobile, desktop] : [original, desktop, mobile]
        return (0..<inspectionLimit).map { routes[$0 % routes.count] }
    }

    /// Only change the explicit line selector on a plain public playback entry.
    /// Signed URLs, CDN destinations and unknown query parameters are immutable.
    static func alternateLine(_ url: URL, number: Int) -> URL? {
        guard (1...2).contains(number), var parts = playbackComponents(url),
              ["/aweme/v1/play", "/aweme/v1/play/"].contains(parts.percentEncodedPath),
              parts.fragment == nil, let query = parts.percentEncodedQuery else { return nil }
        var fields = query.components(separatedBy: "&")
        var seen = Set<String>()
        for field in fields {
            let pair = field.components(separatedBy: "=")
            guard pair.count == 2, ["line", "ratio", "video_id", "logo_name"].contains(pair[0]),
                  seen.insert(pair[0]).inserted,
                  pair[1].range(of: #"^[a-zA-Z0-9_-]{1,128}$"#, options: .regularExpression) != nil else { return nil }
        }
        guard let index = fields.firstIndex(of: "line=0") else { return nil }
        fields[index] = "line=\(number)"
        parts.percentEncodedQuery = fields.joined(separator: "&")
        return parts.url
    }

    public static func playbackEquivalent(of url: URL) -> URL? {
        guard isWatermarkedEndpoint(url), var parts = playbackComponents(url) else { return nil }
        // Keep the host, video ID, all query bytes, signatures and quality exactly.
        parts.percentEncodedPath = parts.percentEncodedPath.hasSuffix("/") ? "/aweme/v1/play/" : "/aweme/v1/play"
        return parts.url.flatMap { VideoParser.mediaURL($0.absoluteString) }
    }

    public static func downloadURLs(_ urls: [URL]) -> [URL] {
        var provided: [URL] = [], equivalents: [URL] = [], seen = Set<String>()
        for url in urls where VideoParser.mediaURL(url.absoluteString) != nil {
            if isWatermarkedEndpoint(url) {
                if let playback = playbackEquivalent(of: url) { equivalents.append(playback) }
            } else { provided.append(url) }
        }
        // A failed playback attempt must not silently save the known watermarked variant.
        return (provided + equivalents).filter { seen.insert($0.absoluteString).inserted }
    }
}

/// One budget per media file, including prefetch, system and refreshed requests.
struct VideoAttempts {
    private var urls: [URL]
    private let kind: MediaKind
    private var preferred: URL?
    private(set) var tried: [URL] = []
    static let limit = 6
    var exhausted: Bool { tried.count >= Self.limit }
    var progressText: String {
        let media = kind == .image ? "图片" : "视频"
        return "正在下载\(media)" + (tried.count > 1 ? "（第 \(tried.count - 1) 次重试）" : "")
    }
    var hasUnused: Bool { urls.contains { !tried.contains($0) } }
    var hasCurrent: Bool { !current(urls).isEmpty }

    init(_ urls: [URL], kind: MediaKind = .video, prefetched: Bool = false) {
        self.kind = kind
        self.urls = kind == .video ? VideoDownloadPolicy.current(VideoDownloadPolicy.downloadURLs(urls)) : urls
        if prefetched, let first = self.urls.first { tried.append(first) }
    }

    private func current(_ candidates: [URL]) -> [URL] {
        kind == .video ? VideoDownloadPolicy.current(candidates) : candidates
    }

    mutating func reject(_ url: URL) {
        urls.removeAll { $0 == url }
    }

    mutating func refresh(_ fresh: [URL]) {
        if kind == .image {
            let added = fresh.filter { !tried.contains($0) && !urls.contains($0) }
            urls = added + urls
            if let first = added.first { preferred = first }
            return
        }
        // A failed page refresh must not consume the remaining transfer budget.
        let replaced = tried.last.map { !urls.contains($0) } ?? false
        urls = current(VideoDownloadPolicy.downloadURLs(fresh + urls))
        if replaced || preferred != nil {
            if let newURL = current(VideoDownloadPolicy.downloadURLs(fresh)).first(where: { !tried.contains($0) }) {
                preferred = newURL
            } else if replaced { preferred = urls.first { !tried.contains($0) } }
        }
    }

    mutating func switchLine() -> Bool {
        guard kind == .video, !exhausted else { return false }
        // Do not exhaust all attempts on line selectors of the same endpoint.
        let usedHosts = Set(tried.compactMap { $0.host?.lowercased() })
        if let mirror = current(urls).first(where: { !usedHosts.contains($0.host?.lowercased() ?? "") }) {
            preferred = mirror
            return true
        }
        for origin in tried {
            for line in 1...2 {
                guard let alternate = VideoDownloadPolicy.alternateLine(origin, number: line),
                      !tried.contains(alternate) else { continue }
                preferred = alternate
                if !urls.contains(alternate) { urls.append(alternate) }
                return true
            }
        }
        return false
    }

    mutating func next() -> URL? {
        guard !exhausted else { return nil }
        urls = current(urls)
        guard !urls.isEmpty else { return nil }
        let hosts = Set(tried.compactMap { $0.host?.lowercased() })
        let i = urls.firstIndex { $0 == preferred }
            ?? urls.firstIndex { !hosts.contains($0.host?.lowercased() ?? "") }
            ?? urls.firstIndex { !tried.contains($0) } ?? 0
        preferred = nil
        let url = urls.remove(at: i)
        urls.append(url)
        tried.append(url)
        return url
    }
}
