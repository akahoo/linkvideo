import Foundation
import XCTest
@testable import LinkVideoCore

final class PhotoParserTests: XCTestCase {
    private let photo1 = "https://p3-sign.douyinpic.com/tos-cn-i-0813/a~tplv-dy-aweme-images:q75.webp?watermark=1&x-signature=abc"
    private let mirror1 = "https://p9-sign.douyinpic.com/tos-cn-i-0813/a~tplv-dy-aweme-images:q75.webp?watermark=1&x-signature=def"
    private let photo2 = "https://p3-sign.byteimg.com/album/b.jpeg"
    private let video = "https://v3.douyinvod.com/play.mp4"
    private let workID = "7705651021154486885"

    private func page(_ object: Any, marker: String = "_ROUTER_DATA") throws -> String {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
        return "<html><body><script>window.\(marker) = \(json);</script></body></html>"
    }
    private func item(images: [Any]) -> [String: Any] { ["aweme_id": workID, "desc": "我的图集", "images": images] }
    private var noteURL: URL { URL(string: "https://www.iesdouyin.com/share/note/\(workID)/")! }

    func testGalleryPreservesOrderAndMirrorFallbacks() throws {
        let html = try page(["loaderData": ["note_(id)/page": ["videoInfoRes": ["item_list": [item(images: [
            ["url_list": [photo1, photo1, mirror1]], ["url_list": [photo2]]
        ])]]]]])
        let parsed = VideoParser.parse(html: html, pageURL: noteURL)
        XCTAssertEqual(parsed.title, "我的图集")
        XCTAssertEqual(parsed.candidates.map(\.kind), [.image, .image])
        XCTAssertEqual(parsed.candidates.map(\.imageIndex), [1, 2])
        XCTAssertEqual(parsed.candidates.map(\.url.absoluteString), [photo1, photo2])
        XCTAssertEqual(parsed.candidates.first?.urls.map(\.absoluteString), [photo1, mirror1])
        XCTAssertEqual(parsed.candidates.first?.alternativeURLs.map(\.absoluteString), [mirror1])
        XCTAssertFalse(parsed.unavailable)
        XCTAssertNil(parsed.diagnostic)
    }
    func testSinglePhotoIsOneImageNotVideo() throws {
        let parsed = VideoParser.parse(html: try page(["aweme_detail": item(images: [["url_list": [photo1]]])]), pageURL: noteURL)
        XCTAssertEqual(parsed.candidates.count, 1)
        XCTAssertEqual(parsed.candidates[0].kind, .image)
        XCTAssertEqual(parsed.candidates[0].imageIndex, 1)
    }
    func testCamelCaseImagePostInfoAndAddressPriority() throws {
        let object: [String: Any] = ["awemeDetail": ["awemeId": workID, "title": "相册", "imagePostInfo": ["images": [
            ["displayImage": ["urlList": [photo1, mirror1]], "originImage": ["urlList": [photo2]], "urlList": [mirror1]],
            ["origin_image": ["url_list": [photo2]]]
        ]]]]
        let parsed = VideoParser.parse(html: try page(object, marker: "__INITIAL_STATE__"), pageURL: noteURL)
        XCTAssertEqual(parsed.candidates.count, 2)
        XCTAssertEqual(parsed.candidates[0].urls.map(\.absoluteString), [photo1, mirror1, photo2])
        XCTAssertEqual(parsed.candidates[1].url.absoluteString, photo2)
    }
    func testUnsafeDisplayFallsBackToAllowedOrigin() throws {
        let parsed = VideoParser.parse(html: try page(item(images: [["display_image": ["url_list": ["https://evil.com/a.jpg"]], "origin_image": ["url_list": [photo1]]]])))
        XCTAssertEqual(parsed.candidates.first?.url.absoluteString, photo1)
    }
    func testRepeatedPhotoRetainsDistinctAlbumPositions() throws {
        let parsed = VideoParser.parse(html: try page(item(images: [["url_list": [photo1]], ["url_list": [photo1]]])))
        XCTAssertEqual(parsed.candidates.count, 2)
        XCTAssertNotEqual(parsed.candidates[0].id, parsed.candidates[1].id)
        XCTAssertEqual(parsed.candidates.map(\.imageIndex), [1, 2])
    }
    func testDuplicateHydrationDataMergesPhotoMirrors() throws {
        let first = try page(item(images: [["url_list": [photo1]]]))
        let second = try page(item(images: [["url_list": [photo1, mirror1]]]), marker: "__INITIAL_STATE__")
        let parsed = VideoParser.parse(html: first + second, pageURL: noteURL)
        XCTAssertEqual(parsed.candidates.count, 1)
        XCTAssertEqual(parsed.candidates[0].urls.map(\.absoluteString), [photo1, mirror1])
    }
    func testInvalidAlbumEntryDoesNotRenumberRemainingPhoto() throws {
        let parsed = VideoParser.parse(html: try page(item(images: [["url_list": ["https://evil.com/a.jpg"]], ["url_list": [photo2]]])))
        XCTAssertEqual(parsed.candidates.map(\.imageIndex), [2])
    }
    func testPreferActualImagesOverDuplicateImagePostInfoAndLiveVideo() throws {
        var work = item(images: [["url_list": [photo1], "video": ["play_addr": ["url_list": [video]]]]])
        work["image_post_info"] = ["images": [["url_list": [photo2]]]]
        work["video"] = ["play_addr": ["url_list": [video]]]
        let parsed = VideoParser.parse(html: try page(work))
        XCTAssertEqual(parsed.candidates.map(\.kind), [.image])
        XCTAssertEqual(parsed.candidates.map(\.url.absoluteString), [photo1])
    }
    func testDoesNotScrapeCoversAvatarsMusicOrRecommendations() throws {
        var work = item(images: [["url_list": [photo1]]])
        work["cover"] = ["images": [["url_list": [photo2]]]]
        work["author"] = ["images": [["url_list": [photo2]]]]
        work["music"] = ["play_url": ["url_list": [video]]]
        work["recommend_list"] = [["aweme_id": workID, "images": [["url_list": [photo2]]]]]
        let html = try page(work) + "<img src='\(photo2)'><meta property='og:image' content='\(photo2)'><video src='\(video)'></video>"
        XCTAssertEqual(VideoParser.parse(html: html).candidates.map(\.url.absoluteString), [photo1])
    }
    func testGenericImageArraysAndImageMetadataAreNotAlbums() throws {
        let html = try page(["images": [["url_list": [photo1]]], "analytics": ["video": ["playAddr": video]]])
            + "<img src='\(photo1)'><meta property='og:image' content='\(photo1)'>"
        XCTAssertTrue(VideoParser.parse(html: html).candidates.isEmpty)
    }
    func testTargetIDFilteringForAllKnownRoutesAndModal() throws {
        let html = try page(["item_list": [
            ["aweme_id": "7705651021154486880", "images": [["url_list": [photo2]]]], item(images: [["url_list": [photo1]]])
        ]])
        for path in ["video/\(workID)", "note/\(workID)", "share/slides/\(workID)", "?modal_id=\(workID)"] {
            let parsed = VideoParser.parse(html: html, pageURL: URL(string: "https://www.douyin.com/\(path)"))
            XCTAssertEqual(parsed.candidates.map(\.url.absoluteString), [photo1], path)
        }
    }
    func testModalIDOverridesPathForOpenedWork() throws {
        let html = try page(["items": [["aweme_id": "1", "video": ["playAddr": video]], item(images: [["url_list": [photo1]]])]])
        let url = URL(string: "https://www.douyin.com/video/1?modal_id=\(workID)")
        XCTAssertEqual(VideoParser.parse(html: html, pageURL: url).candidates.map(\.kind), [.image])
    }
    func testMismatchedJSONDoesNotFallBackToUnrelatedVideoElement() throws {
        let html = try page(["aweme_id": "123", "video": ["playAddr": video]]) + "<video src='\(video)'>"
        XCTAssertTrue(VideoParser.parse(html: html, pageURL: noteURL).candidates.isEmpty)
    }
    func testPercentEncodedRenderDataGallery() throws {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: ["awemeDetail": item(images: [["urlList": [photo1]]])]), as: UTF8.self)
        let encoded = try XCTUnwrap(json.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let parsed = VideoParser.parse(html: "<script id='RENDER_DATA' type='application/json'>\(encoded)</script>", pageURL: noteURL)
        XCTAssertEqual(parsed.candidates.map(\.kind), [.image])
    }
    func testTypedURLSafetyAndBoundedDomains() {
        XCTAssertNotNil(VideoParser.imageURL(photo1))
        XCTAssertNil(VideoParser.mediaURL(photo1))
        XCTAssertNil(VideoParser.imageURL(video))
        for raw in ["https://p3.byteimg.com/a.mp4", "https://p3.byteimg.com/a?mime_type=video_mp4", "https://douyinpic.com.evil.com/a.jpg", "https://127.0.0.1/a.jpg", "https://host.local/a.jpg", "http://p3.douyinpic.com/a.jpg", "https://u:p@p3.douyinpic.com/a.jpg", "https://p3.douyinpic.com:8080/a.jpg", "blob:https://www.douyin.com/a", "https://p3.byteimg.com/a.html"] {
            XCTAssertNil(VideoParser.imageURL(raw), raw)
        }
        XCTAssertNil(VideoParser.mediaURL("https://p3.bytecdn.com/a.webp"))
        XCTAssertNil(VideoParser.mediaURL("https://p3.bytecdn.com/a?mime_type=image_webp"))
    }
    func testVideoPlaybackRedirectCDNAndSpoofRejection() {
        // Real playwm redirect target observed for video 7705516042008826276.
        let redirect = "https://v5-se.zjyd.zcidclink.com/hash/video/tos/cn/tos-cn-ve-15c000-ce/id/?a=1&b=2"
        XCTAssertNotNil(VideoParser.mediaURL(redirect))
        XCTAssertNil(VideoParser.mediaURL("https://v5-se.zjyd.zcidclink.com.evil.example/hash/video/tos/cn/id/"))
        XCTAssertNil(VideoParser.mediaURL("https://evil.example/hash/video/tos/cn/id/"))
    }
    func testCandidateURLDeduplicationAndLegacyInitializer() throws {
        let primary = try XCTUnwrap(URL(string: photo1)), mirror = try XCTUnwrap(URL(string: mirror1))
        let candidate = VideoCandidate(url: primary, source: "图片", kind: .image, imageIndex: 1, alternativeURLs: [primary, mirror, mirror])
        XCTAssertEqual(candidate.urls, [primary, mirror])
        let legacy = VideoCandidate(url: URL(string: video)!, source: "视频")
        XCTAssertEqual(legacy.kind, .video)
        XCTAssertNil(legacy.imageIndex)
        XCTAssertEqual(legacy.id, video)
        XCTAssertNil(ParsedPage(title: "", candidates: [], unavailable: false).diagnostic)
    }
    func testVisibleDiagnosticRetainsActualMessage() {
        let result = VideoParser.parse(html: "<body><div><span>抱歉</span><span>出错了</span></div><p>请尝试在抖音内观看</p><button>打开抖音</button></body>")
        XCTAssertTrue(result.unavailable)
        XCTAssertEqual(result.diagnostic, "抱歉出错了；请尝试在抖音内观看")
        XCTAssertFalse(result.diagnostic?.contains("访问限制") ?? true)
    }
    func testScriptsStylesTemplatesCommentsAttributesAreNotVisibleErrors() {
        let html = #"<head><title>抱歉出错了</title></head><style>.x::after{content:'作品不存在'}</style><script>const x='抱歉出错了'; const s='<p>视频已删除</p>';</script><template><div>作品不存在</div></template><noscript>视频已删除</noscript><!--抱歉出错了--><div title='抱歉出错了'>正在加载</div>"#
        let result = VideoParser.parse(html: html)
        XCTAssertFalse(result.unavailable)
        XCTAssertNil(result.diagnostic)
    }
    func testExplicitlyHiddenMessagesAreNotVisibleErrors() {
        for attributes in ["hidden", "hidden='hidden'", "style='display: none'", "style='visibility:hidden'", "aria-hidden='true'"] {
            let result = VideoParser.parse(html: "<body><div \(attributes)><span>抱歉出错了</span></div><p>正在加载作品</p></body>")
            XCTAssertFalse(result.unavailable, attributes)
            XCTAssertNil(result.diagnostic, attributes)
        }
    }
    func testMediaWithCaptionErrorPhraseIsNotUnavailable() throws {
        let html = try page(item(images: [["url_list": [photo1]]])) + "<p>作品不存在</p>"
        let result = VideoParser.parse(html: html)
        XCTAssertFalse(result.unavailable)
        XCTAssertNil(result.diagnostic)
    }
    func testNumericEntitiesInVisibleError() {
        let result = VideoParser.parse(html: "<p>&#x62b1;&#27465;出错了</p>")
        XCTAssertEqual(result.diagnostic, "抱歉出错了")
    }
    func testOpeningAppPromptAloneIsNotAnAccessError() {
        let result = VideoParser.parse(html: "<p>打开抖音查看完整作品</p>")
        XCTAssertFalse(result.unavailable)
        XCTAssertNil(result.diagnostic)
    }
    func testDownloadURLListRemainsAnOrderedFallback() throws {
        let parsed = VideoParser.parse(html: try page(item(images: [["url_list": [photo1, mirror1], "download_url_list": [mirror1, photo2]]])))
        XCTAssertEqual(parsed.candidates.first?.urls.map(\.absoluteString), [photo1, mirror1, photo2])
    }
    func testAudioSourceNeverBecomesVideoCandidate() {
        let html = "<audio><source src='\(video)'></audio>"
        XCTAssertTrue(VideoParser.parse(html: html).candidates.isEmpty)
    }
    func testActualWebKitGalleryWhenProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["LINKVIDEO_WEBKIT_GALLERY_JSON"] else { throw XCTSkip("Private WebKit fixture is optional.") }
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any])
        let html = try XCTUnwrap(object["html"] as? String)
        let url = try XCTUnwrap(URL(string: try XCTUnwrap(object["url"] as? String)))
        let parsed = VideoParser.parse(html: html, pageURL: url)
        XCTAssertEqual(parsed.candidates.count, 18)
        XCTAssertTrue(parsed.candidates.allSatisfy { $0.kind == .image })
        XCTAssertEqual(parsed.candidates.compactMap(\.imageIndex), Array(1...18))
        XCTAssertFalse(parsed.unavailable)
        XCTAssertNil(parsed.diagnostic)
        XCTAssertTrue(parsed.title.contains("韩潮来袭"))
        print("Actual WebKit gallery: \(parsed.candidates.count) photos; mirror counts \(parsed.candidates.map { $0.urls.count }); hosts \(Set(parsed.candidates.compactMap { $0.url.host }).sorted())")
    }
    func testActualWebKitVideoWhenProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["LINKVIDEO_WEBKIT_VIDEO_JSON"] else { throw XCTSkip("Private WebKit fixture is optional.") }
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any])
        let html = try XCTUnwrap(object["html"] as? String)
        let url = try XCTUnwrap(URL(string: try XCTUnwrap(object["url"] as? String)))
        let parsed = VideoParser.parse(html: html, pageURL: url)
        XCTAssertFalse(parsed.candidates.isEmpty)
        XCTAssertTrue(parsed.candidates.allSatisfy { $0.kind == .video })
        XCTAssertFalse(parsed.unavailable)
        XCTAssertNil(parsed.diagnostic)
        print("Actual WebKit video: \(parsed.candidates.count) video candidates; hosts \(Set(parsed.candidates.compactMap { $0.url.host }).sorted())")
    }
    func testCapturedCurrentLinksWhenProvided() throws {
        for name in ["LINKVIDEO_GALLERY_HTML", "LINKVIDEO_VIDEO_HTML"] {
            guard let path = ProcessInfo.processInfo.environment[name] else { throw XCTSkip("Private live fixtures are optional, never bundled.") }
            let html = try String(contentsOfFile: path, encoding: .utf8)
            let result = VideoParser.parse(html: html)
            XCTAssertTrue(result.candidates.isEmpty, name)
            XCTAssertTrue(result.unavailable, name)
            XCTAssertTrue(result.diagnostic?.contains("抱歉出错了") ?? false, name)
            XCTAssertFalse(result.diagnostic?.contains("访问限制") ?? true, name)
        }
    }
}

final class ImageValidationTests: XCTestCase {
    private func ftyp(_ major: String, compatible: [String] = []) -> Data {
        let size = 16 + compatible.count * 4
        var data = Data([UInt8(size >> 24), UInt8((size >> 16) & 255), UInt8((size >> 8) & 255), UInt8(size & 255)])
        data.append(contentsOf: "ftyp\(major)".utf8)
        data.append(contentsOf: [UInt8](repeating: 0, count: 4))
        for brand in compatible { data.append(contentsOf: brand.utf8) }
        return data
    }
    func testSupportedImageMagicHeaders() {
        XCTAssertEqual(MediaValidation.imageFileExtension(Data([0xff, 0xd8, 0xff, 0xe0])), "jpg")
        XCTAssertEqual(MediaValidation.imageFileExtension(Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])), "png")
        XCTAssertEqual(MediaValidation.imageFileExtension(Data("GIF87a".utf8)), "gif")
        XCTAssertEqual(MediaValidation.imageFileExtension(Data("GIF89a".utf8)), "gif")
        for chunk in ["VP8 ", "VP8L", "VP8X"] {
            let data = Data(Array("RIFF".utf8) + [20, 0, 0, 0] + Array("WEBP\(chunk)".utf8))
            XCTAssertEqual(MediaValidation.imageFileExtension(data), "webp")
        }
        XCTAssertEqual(MediaValidation.imageFileExtension(ftyp("heic", compatible: ["mif1"])), "heic")
        XCTAssertEqual(MediaValidation.imageFileExtension(ftyp("mif1", compatible: ["heix"])), "heic")
    }
    func testRejectsHTMLAudioVideoAndAmbiguousImageBrands() {
        for data in [Data(), Data("<html><img src='photo.jpg'></html>".utf8), Data("GIF00a".utf8), Data("RIFF1234WAVEdata".utf8), Data("RIFF1234WEBPxxxx".utf8), ftyp("mp42"), ftyp("M4A "), ftyp("avif"), ftyp("mif1"), ftyp("mif1", compatible: ["avif"]), ftyp("isom", compatible: ["heic"])] {
            XCTAssertNil(MediaValidation.imageFileExtension(data))
        }
        XCTAssertFalse(MediaValidation.hasVideoContainerHeader(ftyp("heic")))
        XCTAssertTrue(MediaValidation.hasVideoContainerHeader(ftyp("mp42")))
    }
    func testImageLimitAndLocalizedErrors() {
        XCTAssertEqual(MediaValidation.maximumImageBytes, 30 * 1024 * 1024)
        XCTAssertTrue(LinkVideoError.invalidImage.localizedDescription.contains("图片"))
        XCTAssertTrue(LinkVideoError.imageTooLarge.localizedDescription.contains("30 MB"))
        XCTAssertTrue(LinkVideoError.noVideo.localizedDescription.contains("图片"))
        XCTAssertFalse(LinkVideoError.unsupportedPage.localizedDescription.contains("不支持直播、图集"))
    }
}
