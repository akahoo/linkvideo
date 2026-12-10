import Foundation
import XCTest
@testable import DouCunCore

final class DouCunCoreTests: XCTestCase {
    private let media = "https://v3.douyinvod.com/video/abc.mp4?token=a&b=c"

    func testOriginalShareText() throws {
        let text = "5.64 复制打开抖音，看看【我是漂亮派大星的颜色的作品】至善至美处女座 https://v.douyin.com/fMOcj0mzMRw/ a@n.dn :1pm Slc:/ 01/22"
        XCTAssertEqual(try ShareLink.extract(from: text).absoluteString, "https://v.douyin.com/fMOcj0mzMRw/")
    }
    func testChineseAndEnglishPunctuation() throws {
        for input in ["链接：https://v.douyin.com/abc/。", "(https://v.douyin.com/abc/)."] {
            XCTAssertEqual(try ShareLink.extract(from: input).absoluteString, "https://v.douyin.com/abc/")
        }
    }
    func testHTTPUpgradesShareLink() throws {
        XCTAssertEqual(try ShareLink.extract(from: "http://v.douyin.com/abc/").scheme, "https")
    }
    func testFindsSupportedLinkAmongOtherLinks() throws {
        XCTAssertEqual(try ShareLink.extract(from: "https://other.com/test https://www.douyin.com/video/123").host, "www.douyin.com")
    }
    func testRejectsImpersonationHostsAndCredentials() {
        for input in ["https://douyin.com.evil.com/v", "https://notdouyin.com/v", "https://douyin.com@evil.com/v", "https://u:p@v.douyin.com/v", "https://v.douyin.com:999/v", "无链接", "javascript:alert(1)"] {
            XCTAssertThrowsError(try ShareLink.extract(from: input), input)
        }
    }
    func testPageNavigationOnlyUsesTrustedHTTPS() {
        XCTAssertFalse(ShareLink.isAllowedPage(URL(string: "http://v.douyin.com/abc")!))
        XCTAssertFalse(ShareLink.isAllowedPage(URL(string: "https://evil.com")!))
        XCTAssertTrue(ShareLink.isAllowedPage(URL(string: "https://www.iesdouyin.com/share/video/123")!))
    }
    func testRejectsLocalAndIPAddresses() {
        for raw in ["https://127.0.0.1/v.mp4", "https://192.168.1.1/v", "https://[::1]/v", "https://localhost/v", "https://host.local/v", "https://router.internal/v", "file:///video.mp4"] {
            XCTAssertFalse(ShareLink.isPublicHTTPS(URL(string: raw)!), raw)
        }
    }
    func testMediaDomainAndProtocolValidation() {
        XCTAssertNotNil(VideoParser.mediaURL(media))
        for raw in ["https://evil.com/movie.mp4", "https://douyinvod.com.evil.com/v.mp4", "blob:https://douyin.com/id", "http://v3.douyinvod.com/v.mp4", "https://v3.douyinvod.com/live.m3u8", "https://v3.douyinvod.com/x.mpd", "https://v3.douyinvod.com/x.ts"] {
            XCTAssertNil(VideoParser.mediaURL(raw), raw)
        }
    }
    func testMediaDecodesHTMLAmpersands() {
        XCTAssertEqual(VideoParser.mediaURL(media.replacingOccurrences(of: "&", with: "&amp;"))?.absoluteString, media)
    }
    func testRouterDataExtractsVideoAndNotMusicCover() {
        let html = #"<script>window._ROUTER_DATA = {"loaderData":{"video_(id)/page":{"videoInfoRes":{"item_list":[{"desc":"测试标题","video":{"play_addr":{"url_list":["https://v3.douyinvod.com/video.mp4"]},"cover":{"url_list":["https://v3.douyinvod.com/cover.jpg"]}},"music":{"play_url":{"url_list":["https://v3.douyinvod.com/audio.mp4"]}}}]}}}};</script>"#
        let result = VideoParser.parse(html: html)
        XCTAssertEqual(result.title, "测试标题")
        XCTAssertEqual(result.candidates.map(\.url.path), ["/video.mp4"])
    }
    func testBalancedJSONHandlesBracesInStrings() {
        let html = #"<script>window.__INITIAL_STATE__ = {"item":{"desc":"title } ] \" quoted","video":{"playAddr":"https://v3.douyinvod.com/v.mp4"}}}; console.log("unused");</script>"#
        XCTAssertEqual(VideoParser.parse(html: html).candidates.count, 1)
    }
    func testRenderDataPercentEncoded() throws {
        let json = #"{"video":{"play_addr":{"url_list":["https://v3.douyinvod.com/v.mp4"]}}}"#
        let encoded = try XCTUnwrap(json.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        XCTAssertEqual(VideoParser.parse(html: "<script id='RENDER_DATA'>\(encoded)</script>").candidates.count, 1)
    }
    func testJSONScriptAndAddressVariants() {
        let html = #"<script type="application/json">{"video":{"playAddrH264":{"urlList":["https://v3.douyinvod.com/h264.mp4"]},"download_addr":{"url_list":["https://v3.douyinvod.com/download.mp4"]}}}</script>"#
        XCTAssertEqual(VideoParser.parse(html: html).candidates.count, 2)
    }
    func testPlaybackPrecedesDownloadRegardlessOfJSONKeyOrder() throws {
        let html = #"<script>{"video":{"download_addr":{"url_list":["https://v3.douyinvod.com/download.mp4?token=a%2Fb"]},"play_addr":{"url_list":["https://v3.douyinvod.com/play.mp4?token=c%2Fd"]}}}</script>"#
        let candidates = VideoParser.parse(html: html).candidates
        let selected = try XCTUnwrap(AlbumSavePolicy.preferredCandidates(candidates).first)
        XCTAssertEqual(selected.url.absoluteString, "https://v3.douyinvod.com/play.mp4?token=c%2Fd")
        XCTAssertTrue(selected.urls.contains { $0.absoluteString == "https://v3.douyinvod.com/download.mp4?token=a%2Fb" })
    }
    func testDeduplicatesMedia() {
        let html = "<video src='\(media)'><source src='\(media)'></video>"
        XCTAssertEqual(VideoParser.parse(html: html).candidates.count, 1)
    }
    func testReadsVideoMetadata() {
        let html = "<meta content='\(media)' property='og:video:secure_url'>"
        XCTAssertEqual(VideoParser.parse(html: html).candidates.count, 1)
    }
    func testDoesNotCollectUnrelatedURLs() {
        let html = "<a href='\(media)'>link</a><img src='\(media)'><script>const u='\(media)'</script>"
        XCTAssertTrue(VideoParser.parse(html: html).candidates.isEmpty)
    }
    func testErrorPageIsNotSuccess() {
        let parsed = VideoParser.parse(html: "<html><h1>抱歉出错了</h1><p>请尝试在抖音中打开</p></html>")
        XCTAssertTrue(parsed.unavailable)
        XCTAssertTrue(parsed.candidates.isEmpty)
    }
    func testFiltersRecommendedWorksByPageID() {
        let html = #"<script>{"items":[{"aweme_id":"7702803125757920498","video":{"playAddr":"https://v3.douyinvod.com/target.mp4"}},{"aweme_id":"7702803125757920499","video":{"playAddr":"https://v3.douyinvod.com/other.mp4"}}]}</script>"#
        let parsed = VideoParser.parse(html: html, pageURL: URL(string: "https://www.douyin.com/video/7702803125757920498"))
        XCTAssertEqual(parsed.candidates.map(\.url.path), ["/target.mp4"])
    }
    func testQuickTimeContainerHeader() {
        let header = Data([0, 0, 0, 24] + Array("ftypqt  ".utf8) + [0, 0, 0, 0])
        XCTAssertTrue(MediaValidation.hasVideoContainerHeader(header))
    }
    func testMalformedJSONIsNotSuccess() {
        XCTAssertTrue(VideoParser.parse(html: #"<script>window._ROUTER_DATA={"video":</script>"#).candidates.isEmpty)
    }
    func testMP4Header() {
        let valid = Data([0, 0, 0, 24] + Array("ftypisom".utf8) + [0, 0, 0, 0] + Array("isommp42".utf8))
        XCTAssertTrue(MediaValidation.hasVideoContainerHeader(valid))
    }
    func testRejectsHTMLImageAndEmptyFiles() {
        let image = Data([0, 0, 0, 24] + Array("ftypavif".utf8) + [0, 0, 0, 0])
        for invalid in [Data(), Data("<html>Forbidden</html>".utf8), image, Data("#EXTM3U\n".utf8)] {
            XCTAssertFalse(MediaValidation.hasVideoContainerHeader(invalid))
        }
    }
    func testResponseValidation() {
        XCTAssertNoThrow(try MediaValidation.validateResponse(status: 200, mimeType: "video/mp4", expectedBytes: 1024))
        XCTAssertNoThrow(try MediaValidation.validateResponse(status: 200, mimeType: "application/octet-stream", expectedBytes: -1))
        for status in [302, 403, 404, 206] {
            XCTAssertThrowsError(try MediaValidation.validateResponse(status: status, mimeType: "video/mp4", expectedBytes: 12))
        }
        for mime in ["text/html", "application/json", "application/vnd.apple.mpegurl", "application/dash+xml"] {
            XCTAssertThrowsError(try MediaValidation.validateResponse(status: 200, mimeType: mime, expectedBytes: 12))
        }
        XCTAssertThrowsError(try MediaValidation.validateResponse(status: 200, mimeType: "video/mp4", expectedBytes: MediaValidation.maximumBytes + 1))
    }
    func testSuppliedPageFixtureWhenRequested() throws {
        guard let path = ProcessInfo.processInfo.environment["DOUCUN_SAMPLE_HTML"] else { throw XCTSkip("Live capture is optional and not bundled for privacy.") }
        let html = try String(contentsOfFile: path, encoding: .utf8)
        let parsed = VideoParser.parse(html: html)
        XCTAssertTrue(parsed.unavailable)
        XCTAssertTrue(parsed.candidates.isEmpty)
    }
}
