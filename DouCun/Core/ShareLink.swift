import Foundation

public enum DouCunError: LocalizedError {
    case invalidLink, unsupportedPage, noVideo, pageUnavailable, unsafeURL
    case unsupportedMedia, invalidDownload, http(Int), tooLarge
    case invalidImage, imageTooLarge
    case tooManyLinks, inputTooLong

    public var errorDescription: String? {
        switch self {
        case .invalidLink: return "没有找到有效的抖音分享链接，请粘贴完整链接或分享文案。"
        case .unsupportedPage: return "支持抖音公开分享页中的视频、单图与图集；暂不支持直播、私密或付费内容。"
        case .noVideo: return "没有找到可保存的视频或作品图片。可能是页面尚未加载、作品数据未公开，或当前格式不支持；可在内置网页中打开作品后再检测。"
        case .pageUnavailable: return "分享页显示了错误，未提供可保存的媒体。请查看页面实际提示；这不能单独证明是访问限制。"
        case .unsafeURL: return "为保护本机，只允许安全的 HTTPS 公网地址。"
        case .unsupportedMedia: return "需要可直接下载的视频或图片文件；暂不支持 blob、HLS 分片或受保护媒体。"
        case .invalidDownload: return "返回的内容不是有效的 MP4/MOV 视频，已停止保存。"
        case .http(let code): return "服务器返回 HTTP \(code)，请重新解析，或在网页里确认作品能够打开。"
        case .tooLarge: return "视频超过本工具的 500 MB 限制。"
        case .invalidImage: return "返回的内容不是受支持的有效图片，已停止保存。"
        case .imageTooLarge: return "单张图片超过本工具的 30 MB 限制。"
        case .tooManyLinks: return "一次最多添加 50 条不同的作品链接，请分批添加。"
        case .inputTooLong: return "分享内容太长，请只保留需要保存的作品链接。"
        }
    }
}

public enum ShareLink {
    public static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    public static func isDouyinHost(_ host: String) -> Bool {
        let host = host.lowercased()
        return ["douyin.com", "iesdouyin.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    public static func isAllowedPage(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.user == nil && url.password == nil &&
        (url.port == nil || url.port == 443) && isDouyinHost(url.host ?? "")
    }

    public static func extract(from text: String) throws -> URL {
        let pattern = #"https?://[^\s<>\"'，。；！、（）【】]+"#
        let expression = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in expression.matches(in: text, range: range) {
            guard let r = Range(match.range, in: text) else { continue }
            let raw = String(text[r]).trimmingCharacters(in: CharacterSet(charactersIn: ").,;!?]}"))
            guard var components = URLComponents(string: raw) else { continue }
            components.scheme = "https"
            guard let url = components.url, isAllowedPage(url) else { continue }
            return url
        }
        throw DouCunError.invalidLink
    }

    /// Explicit batch input only. Automatic clipboard inspection still consumes one link.
    public static func extractAll(from text: String) throws -> [URL] {
        guard text.utf8.count <= 65_536 else { throw DouCunError.inputTooLong }
        let regex = try NSRegularExpression(pattern: #"https?://[^\s<>\"'，。；！、（）【】]+"#, options: .caseInsensitive)
        var pages = [URL](), seen = Set<String>()
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), let page = try? extract(from: String(text[range])),
                  page.absoluteString.utf8.count <= 16_384,
                  seen.insert(page.absoluteString).inserted else { continue }
            pages.append(page)
            if pages.count > 50 { throw DouCunError.tooManyLinks }
        }
        guard !pages.isEmpty else { throw DouCunError.invalidLink }
        return pages
    }

    public static func isPublicHTTPS(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased(),
              !host.hasSuffix("."), host.contains("."), !host.contains(":"),
              !host.allSatisfy({ $0.isNumber || $0 == "." }) else { return false }
        return !["localhost", "local", "internal", "lan", "home", "test", "invalid"].contains {
            host == $0 || host.hasSuffix("." + $0)
        }
    }
}

/// A value-type gate for one active resolution lifecycle.
/// Serialize mutation (for example on MainActor); this does not cancel work itself.
public struct ResolutionTicketGate: Sendable {
    public private(set) var active: UUID?

    public init() {
        active = nil
    }

    @discardableResult
    public mutating func begin() -> UUID {
        let token = UUID()
        active = token
        return token
    }

    public func isCurrent(_ token: UUID) -> Bool {
        active == token
    }

    @discardableResult
    public mutating func finish(_ token: UUID) -> Bool {
        guard isCurrent(token) else { return false }
        active = nil
        return true
    }
}
