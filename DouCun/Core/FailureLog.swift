import Foundation

/// Aggregate only predefined fields. Raw errors, page text, IDs and URLs never enter the journal.
struct FailureLog: Codable, Equatable {
    struct Signature: Codable, Equatable {
        let build: String
        let system: String
        let stage: String
        let reason: String
        let web: Bool
        let images: Int
        let videos: Int
        let failed: Int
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

    mutating func record(_ issue: Signature, now: Date = Date()) {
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
            return "\(formatter.string(from: group.last)) · \(s.build) · iOS \(s.system)\n\(s.stage) / \(s.reason) × \(group.count) · 网页回退 \(s.web ? "是" : "否") · 图 \(s.images) / 视频 \(s.videos) / 失败项 \(s.failed)"
        }).joined(separator: "\n\n")
    }
}
