import Foundation

/// Store work links and bounded redirect metadata, never credentials or media request URLs.
struct FailureLog: Codable, Equatable {
    struct Redirect: Codable, Equatable, Sendable {
        let source: String
        let destination: String
        let hop: Int
        let refreshed: Bool

        init?(from: URL?, to: URL?, hop: Int, refreshed: Bool) {
            func domain(_ url: URL?) -> String? {
                guard let url, ShareLink.isPublicHTTPS(url), let host = url.host?.lowercased(),
                      host.utf8.count <= 253, host.range(of: #"^[a-z0-9.-]+\.[a-z]{2,63}$"#, options: .regularExpression) != nil else { return nil }
                return host
            }
            guard (1...MediaRedirectPolicy.maximumRedirects).contains(hop),
                  let source = domain(from), let destination = domain(to) else { return nil }
            self.source = source
            self.destination = destination
            self.hop = hop
            self.refreshed = refreshed
        }
    }

    struct Signature: Codable, Equatable {
        let build: String
        let system: String
        let stage: String
        let reason: String
        let web: Bool
        let images: Int
        let videos: Int
        let failed: Int
        var link: String?
        var shortLink: String?
        var redirect: Redirect?
    }
    struct Group: Codable, Equatable {
        let issue: Signature
        var count: Int
        var last: Date
    }
    private(set) var groups: [Group] = []
    static let lifetime: TimeInterval = 30 * 86400

    static func classify(_ messages: [String], permission: Bool, live: Bool) -> String {
        if permission { return "相册权限" }
        let text = messages.map { String($0.prefix(2048)) }.joined(separator: "\n")
        for message in messages {
            for tag in ["网页动态检测未完成", "动态片段下载失败", "内嵌动态片段检测失败", "实况转码失败", "实况配对校验失败", "实况缓存失败"] {
                if message.hasPrefix(tag) { return tag }
            }
        }
        for category in MediaRedirectPolicy.UnsafeCategory.allCases {
            let tag = "unsafeDestination:" + category.rawValue
            if text.contains(tag) { return "跳转拒绝 " + tag }
        }
        for reason in ["redirectLimit", "unsafeSource", "unsafeDestination", "untrustedSource", "untrustedDestination"] {
            if text.contains(reason) { return "跳转拒绝 " + reason }
        }
        if let range = text.range(of: #"HTTP [45][0-9]{2}\b"#, options: .regularExpression) {
            return String(text[range])
        }
        if messages.contains("视频地址已过期") { return "视频地址已过期" }
        if messages.contains("DNS 解析失败") { return "DNS 解析失败" }
        if live { return "实况配对或检测" }
        for word in ["超时", "网络", "验证码", "水印", "MP4/MOV", "图片格式", "大小限制", "500 MB", "30 MB", "未公开", "媒体地址 0 个"] {
            if text.contains(word) { return word }
        }
        return "其他"
    }

    mutating func prune(now: Date = Date()) {
        groups.removeAll { now.timeIntervalSince($0.last) > Self.lifetime }
        groups = Array(groups.prefix(50))
    }

    func confirmedPage(for short: URL) -> URL? {
        guard let link = Self.publicLink(short), short.host?.lowercased() == "v.douyin.com" else { return nil }
        let pages = Set(groups.compactMap { $0.issue.shortLink == link ? $0.issue.link : nil })
        guard pages.count == 1, let value = pages.first, let url = URL(string: value),
              AlbumSavePolicy.workID(from: url) != nil else { return nil }
        return url
    }

    static func publicLink(_ url: URL?) -> String? {
        guard let url, ShareLink.isAllowedPage(url),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = parts.percentEncodedPath
        if url.host?.lowercased() == "v.douyin.com",
           path.range(of: #"^/[a-zA-Z0-9_-]{1,128}/?$"#, options: .regularExpression) != nil {
            return "https://v.douyin.com" + path
        }
        guard let id = AlbumSavePolicy.workID(from: url), id.count >= 10 else { return nil }
        let segments = url.pathComponents.filter { $0 != "/" }
        let route = segments.dropLast().last?.lowercased() ?? ""
        var kind = "video"
        if ["video","note","slides"].contains(route) {
            guard segments.last == id else { return nil }
            kind = route
        }
        return "https://www.douyin.com/\(kind)/\(id)"
    }

    mutating func record(_ signature: Signature, page: URL? = nil, input: URL? = nil, now: Date = Date()) {
        var issue = signature
        let original = Self.publicLink(input)
        issue.link = Self.publicLink(page) ?? original
        issue.shortLink = original != issue.link && original?.hasPrefix("https://v.douyin.com/") == true ? original : nil
        prune(now: now)
        let count = groups.first(where: { $0.issue == issue })?.count ?? 0
        groups.removeAll { $0.issue == issue }
        groups.insert(Group(issue: issue, count: min(999999, count + 1), last: now), at: 0)
        prune(now: now)
    }

    var report: String {
        let formatter = ISO8601DateFormatter()
        return (["DouCun 故障汇总 · 最近 30 天内出现的类别"] + groups.map { group in
            let s = group.issue
            var entry = "\(formatter.string(from: group.last)) · \(s.build) · iOS \(s.system)\n\(s.stage) / \(s.reason) × \(group.count) · 网页回退 \(s.web ? "是" : "否") · 图 \(s.images) / 视频 \(s.videos) / 失败项 \(s.failed)"
            if let link = s.link { entry += "\n作品链接 " + link }
            if let shortLink = s.shortLink { entry += "\n分享短链 " + shortLink }
            if let route = s.redirect {
                entry += "\n\(route.refreshed ? "刷新后" : "首次请求")第 \(route.hop) 次跳转 \(route.source) → \(route.destination)"
            }
            return entry
        }).joined(separator: "\n\n")
    }
}

/// One outstanding folder write. A new error supersedes any delayed retry.
struct FailureExport {
    enum Next: Equatable { case idle, now, after(UInt64), foreground }
    private(set) var pending = false
    private(set) var writing = false
    private var attempts = 0

    mutating func request() {
        pending = true
        attempts = 0
    }
    mutating func begin() -> Bool {
        guard pending, !writing else { return false }
        pending = false
        writing = true
        return true
    }
    mutating func finish(success: Bool) -> Next {
        writing = false
        if pending { return .now }
        if success { return .idle }
        pending = true
        let delays: [UInt64] = [3, 15, 60]
        guard attempts < delays.count else { return .foreground }
        defer { attempts += 1 }
        return .after(delays[attempts])
    }
}
