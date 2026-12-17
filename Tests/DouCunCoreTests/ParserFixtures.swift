import Foundation

/// Reduced shapes from local responses. Only layout, slot types and mirror counts
/// are retained. All values are synthetic and no network requests are made.
enum ParserFixtures {
    static let id = "1000000000000000001"
    static let title = "回归样本图集"
    static let gallery = "DOUCUN_WEBKIT_GALLERY_JSON"
    static let video = "DOUCUN_WEBKIT_VIDEO_JSON"
    static let slides = "DOUCUN_LIVEPHOTO_NETWORK_JSON"
    static let mixed = "DOUCUN_SANTABARBARA_NETWORK_JSON"

    static func supplied(_ key: String) -> Bool {
        ProcessInfo.processInfo.environment[key] != nil
    }

    // An explicitly requested file must be read successfully. Never hide a broken
    // private replay by silently substituting generated input.
    static func data(_ key: String) throws -> Data {
        if let path = ProcessInfo.processInfo.environment[key] {
            return try Data(contentsOf: URL(fileURLWithPath: path))
        }
        switch key {
        case slides, mixed:
            let slots = key == mixed ? [4,2,4,2,2,2,2,2,2,2,2,2] : Array(repeating: 2, count: 19)
            let images = slots.enumerated().map { image($0.offset + 1, type: $0.element) }
            let response = try json(["aweme_details": [["aweme_id": id, "images": images]], "status_code": 0])
            return try json(["entries": [["url": "/web/api/v2/aweme/slidesinfo",
                                          "text": String(decoding: response, as: UTF8.self)]]])
        case gallery, video:
            let route = key == gallery ? "note" : "video"
            let images = key == gallery ? (1...18).map { image($0, type: nil) } : []
            let work: [String: Any] = ["aweme_id": id, "desc": title, "images": images, "video": movie(0)]
            let page: [String: Any] = ["videoInfoRes": ["item_list": [work]]]
            let state = try json(["loaderData": ["\(route)_(id)/page": page]])
            let html = "<html><body><script>window._ROUTER_DATA = \(String(decoding: state, as: UTF8.self));</script></body></html>"
            return try json(["url": "https://m.douyin.com/share/\(route)/\(id)", "html": html])
        case "DOUCUN_SAMPLE_HTML":
            return Data("<html><body><main><p>抱歉出错了</p><p>请尝试刷新页面</p></main></body></html>".utf8)
        case "DOUCUN_GALLERY_HTML", "DOUCUN_VIDEO_HTML":
            let kind = key == "DOUCUN_GALLERY_HTML" ? "note" : "video"
            let html = "<html><body><script>window._ROUTER_DATA = {\"route\":\"\(kind)\",\"message\":\"访问限制\"};</script><div>抱歉出错了</div><div>请尝试刷新页面</div></body></html>"
            return Data(html.utf8)
        default: throw CocoaError(.fileNoSuchFile)
        }
    }

    private static func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    private static func movie(_ slot: Int) -> [String: Any] {
        ["duration": 6000, "play_addr": ["url_list": ["https://v3.douyinvod.com/fixture/\(slot).mp4"]],
         "cover": ["url_list": ["https://p3.douyinpic.com/fixture/cover-\(slot).jpg"]]]
    }

    private static func image(_ slot: Int, type: Int?) -> [String: Any] {
        func mirrors(_ name: String) -> [String] {
            (1...4).map { "https://p\($0).douyinpic.com/fixture/\(name)-\(slot).jpg" }
        }
        var item: [String: Any] = ["url_list": mirrors("display"), "download_url_list": mirrors("original")]
        if let type { item["clip_type"] = type }
        if type == 4 { item["video"] = movie(slot) }
        return item
    }
}
