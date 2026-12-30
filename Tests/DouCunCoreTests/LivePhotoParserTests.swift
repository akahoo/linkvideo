import Foundation
import XCTest
@testable import DouCunCore

final class LivePhotoParserTests: XCTestCase {
    func testLiveOriginalRequiresMatchingUnstyledKeys() {
        let base = "https://sns-img-qc.xhscdn.com/notes/0123456789abcdef"
        let mirror = base.replacingOccurrences(of: "-qc", with: "-qn")
        func valid(_ url: String, _ backup: String? = nil) -> Bool {
            VideoCandidate(url: URL(string: url)!, source: "test", kind: .image,
                alternativeURLs: backup.map { [URL(string: $0)!] } ?? []).isOriginalNoteImage
        }
        XCTAssertTrue(valid(base, mirror))
        XCTAssertFalse(valid(base + "!h5_1080jpg"))
        XCTAssertFalse(valid(base, mirror + "0"))
        XCTAssertFalse(valid(base.replacingOccurrences(of: "sns-img", with: "sns-webpic")))
    }

    private let target = "7706822829946416271"
    private let photo = "https://p3-sign.douyinpic.com/target~watermark.jpg?token=a%2Fb&x=1"
    private let photo2 = "https://p9-sign.douyinpic.com/second.webp?token=c%2Fd"
    private let motion = "https://v3.douyinvod.com/paired.mov?watermark=1&token=a%2Fb"
    private let mirror = "https://v5-se.zjyd.zcidclink.com/clip.mp4?token=c%2Fd&watermark=1"
    private var pageURL: URL { URL(string: "https://www.iesdouyin.com/share/slides/\(target)/")! }

    private func html(_ object: Any) throws -> String {
        let bytes = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return "<script>window._ROUTER_DATA = \(String(decoding: bytes, as: UTF8.self));</script>"
    }
    private func parsed(images: [[String: Any]], additional: [String: Any] = [:]) throws -> ParsedPage {
        var work = additional
        work["aweme_id"] = target
        work["images"] = images
        return VideoParser.parse(html: try html(["item_list": [work]]), pageURL: pageURL)
    }

    func testStreamedNoteRecognizesOnlyMatchingPhotosAndAssemblesChunks() throws {
        let detail: [String: Any] = ["awemeId": target, "images": [
            ["urlList": [["src": photo]], "video": ["playAddr": [["src": motion]]]],
            ["urlList": [photo2]]
        ]]
        let wrong: [String: Any] = ["awemeId": "9999999999999999999", "images": [["urlList": [photo2], "video": ["playAddr": [mirror]]]]]
        let data = try JSONSerialization.data(withJSONObject: ["nested": [wrong, detail]])
        let row = "c:" + String(decoding: data, as: UTF8.self) + "\n"
        let scripts = try [String(row.prefix(33)), String(row.dropFirst(33))].map { chunk in
            let packet = try JSONSerialization.data(withJSONObject: [1, chunk])
            return "<script>self.__pace_f.push(\(String(decoding: packet, as: UTF8.self)))</script>"
        }.joined()
        let result = VideoParser.parse(html: scripts, pageURL: pageURL)
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), [photo, photo2])
        XCTAssertEqual(result.candidates.map { $0.pairedVideoURLs.map(\.absoluteString) }, [[motion], []])
        XCTAssertTrue(VideoParser.parse(html: scripts, pageURL: nil).candidates.isEmpty)
    }

    func testNestedImageListAndBitRateOnlyClip() throws {
        let item: [String: Any] = ["aweme_id": target, "image_post_info": ["image_list": [
            ["url_list": [photo], "video": ["bit_rate": [["play_addr": ["url_list": [motion]]]]]]
        ]]]
        let result = VideoParser.parse(html: try html(item), pageURL: pageURL)
        XCTAssertEqual(result.candidates.first?.pairedVideoURLs.map(\.absoluteString), [motion])
    }

    func testTwelvePhotoInspectionAcceptsRotatingSignaturesButNotChangedPairing() throws {
        func frame(_ token: String, clip: Bool = true) -> [VideoCandidate] {
            (1...12).map { slot in
                let url = URL(string: "https://p3.douyinpic.com/photo-\(slot).jpg?sig=\(token)")!
                let movie = URL(string: "https://v3.douyinvod.com/paired-\(slot).mov?sig=\(token)")!
                return VideoCandidate(url: url, source: "fixture", kind: .image, imageIndex: slot,
                                      pairedVideoURLs: clip ? [movie] : [])
            }
        }
        let a = frame("a"), b = frame("b")
        XCTAssertEqual(a.map(\.inspectionIdentity), b.map(\.inspectionIdentity))
        XCTAssertNotEqual(a.map(\.inspectionIdentity), frame("b", clip: false).map(\.inspectionIdentity))
        XCTAssertNotEqual(a[0].inspectionIdentity, b[1].inspectionIdentity)
        XCTAssertEqual(b[0].pairedVideoURLs.first?.query, "sig=b")
    }

    func testMotionSupplementRequiresSameWorkSlotAndPhoto() throws {
        let stills = try parsed(images: [["url_list": [photo]], ["url_list": [photo2]]]).candidates
        let richer = try parsed(images: [["url_list": [photo], "video": ["play_addr": [motion]]],
                                        ["url_list": [photo], "video": ["play_addr": [mirror]]]]).candidates
        let merged = VideoParser.supplement(stills, workID: target, page: pageURL, extra: richer)
        XCTAssertEqual(merged.map(\.hasPairedVideo), [true, false])
        XCTAssertEqual(merged.map(\.id), stills.map(\.id))
        XCTAssertEqual(VideoParser.supplement(stills, workID: "9999999999999999999", page: pageURL, extra: richer), stills)
        XCTAssertEqual(VideoParser.supplement(stills, workID: target, page: pageURL, extra: [richer[1]]), stills)
        let unowned = try html(["item_list": [["images": [["url_list": [photo], "video": ["play_addr": [motion]]]]]]])
        XCTAssertTrue(VideoParser.parse(html: unowned, pageURL: pageURL, ownedAlbumsOnly: true).candidates.isEmpty)
    }

    func testNestedPlaybackAndDownloadMirrorsPreserveOrderAndWatermarks() throws {
        let result = try parsed(images: [["url_list": [photo], "video": [
            "play_addr": ["url_list": [motion, mirror, motion]],
            "download_addr": ["url_list": [mirror]]
        ]]])
        let image = try XCTUnwrap(result.candidates.first)
        XCTAssertEqual(image.kind, .image)
        XCTAssertEqual(image.url.absoluteString, photo)
        XCTAssertEqual(image.pairedVideoURLs.map(\.absoluteString), [motion, mirror])
        XCTAssertTrue(image.hasPairedVideo)
        XCTAssertEqual(result.candidates.count, 1)
    }

    func testLiveAndMotionWrappersWithSnakeAndCamelCase() throws {
        for key in ["live_photo", "livePhoto", "motion_photo", "motionPhoto", "paired_video", "pairedVideo", "livePhotoVideo"] {
            let result = try parsed(images: [["url_list": [photo], key: [
                "video": ["playAddr": ["urlList": [motion]], "downloadAddr": ["urlList": [mirror]]]
            ]]])
            XCTAssertEqual(result.candidates.first?.pairedVideoURLs.map(\.absoluteString), [motion, mirror], key)
        }
    }

    func testGlobalSlideshowVideoMusicAndRecommendedWorkAreNeverPaired() throws {
        let result = try parsed(images: [["url_list": [photo], "recommendations": ["video": ["play_addr": ["url_list": [motion]]]]]], additional: [
            "video": ["play_addr": ["url_list": [motion]]],
            "music": ["play_url": ["url_list": [motion]]],
            "recommendations": [["aweme_id": "7706822829946416272", "images": [["url_list": [photo2], "video": ["play_addr": ["url_list": [mirror]]]]]]]
        ])
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertFalse(try XCTUnwrap(result.candidates.first).hasPairedVideo)
    }

    func testStaticImageOrLiveMarkerAloneDoesNotInventMotion() throws {
        let result = try parsed(images: [["url_list": [photo], "is_live_photo": true, "clip_type": 2]])
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.pairedVideoURLs, [])
        XCTAssertFalse(result.candidates.first?.hasPairedVideo ?? true)
    }

    func testRejectsAudioImagesUnsupportedStreamsAndUntrustedMotion() throws {
        let invalid = [
            "https://v3.douyinvod.com/music.mp3", "https://v3.douyinvod.com/x?mime_type=audio_mp3",
            "https://v3.douyinvod.com/cover.jpg", "https://v3.douyinvod.com/x?mime_type=image_webp",
            "https://v3.douyinvod.com/stream.m3u8", "https://v3.douyinvod.com/stream.mpd",
            "https://evil.example/clip.mov", "https://zcidclink.com.evil.example/clip.mov",
            "https://127.0.0.1/clip.mov", "http://v3.douyinvod.com/clip.mov",
            "https://u:p@v3.douyinvod.com/clip.mov", "https://v3.douyinvod.com:8080/clip.mov"
        ]
        let result = try parsed(images: [["url_list": [photo], "video": ["play_addr": ["url_list": invalid]]]])
        XCTAssertTrue(try XCTUnwrap(result.candidates.first).pairedVideoURLs.isEmpty)
    }

    func testEachPhotoRetainsOnlyItsOwnMotionAndRepeatedSlots() throws {
        let result = try parsed(images: [
            ["url_list": [photo], "video": ["play_addr": ["url_list": [motion]]]],
            ["url_list": [photo], "paired_video": ["download_addr": ["url_list": [mirror]]]],
            ["url_list": [photo2]]
        ])
        XCTAssertEqual(result.candidates.map(\.imageIndex), [1, 2, 3])
        XCTAssertEqual(result.candidates.map { $0.pairedVideoURLs.map(\.absoluteString) }, [[motion], [mirror], []])
        XCTAssertNotEqual(result.candidates[0].id, result.candidates[1].id)
    }

    func testRepeatedWorkImageRepresentationsMergePairedMirrors() throws {
        let first: [String: Any] = ["aweme_id": target, "images": [["url_list": [photo], "video": ["play_addr": ["url_list": [motion]]]]]]
        let second: [String: Any] = ["aweme_id": target, "images": [["url_list": [photo2], "live_photo": ["video": ["download_addr": ["url_list": [mirror, motion]]]]]]]
        let result = VideoParser.parse(html: try html(["item_list": [first, second]]), pageURL: pageURL)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates[0].pairedVideoURLs.map(\.absoluteString), [motion, mirror])
        XCTAssertEqual(result.candidates[0].urls.map(\.absoluteString), [photo, photo2])
    }

    func testPairedCandidateInitializerValidatesDeduplicatesAndCaps() throws {
        let primary = try XCTUnwrap(URL(string: photo))
        let valid = (0..<20).map { URL(string: "https://v3.douyinvod.com/\($0).mov")! }
        let inputs = [URL(string: "https://evil.example/a.mov")!, valid[0], valid[0]] + valid
        let candidate = VideoCandidate(url: primary, source: "test", kind: .image, imageIndex: 1, pairedVideoURLs: inputs)
        XCTAssertEqual(candidate.pairedVideoURLs, Array(valid.prefix(8)))
        XCTAssertTrue(candidate.hasPairedVideo)
        let video = VideoCandidate(url: valid[0], source: "test", pairedVideoURLs: valid)
        XCTAssertTrue(video.pairedVideoURLs.isEmpty)
        XCTAssertFalse(video.hasPairedVideo)
    }

    func testPairedExtractionIsBoundedAndIgnoresDeepUnrelatedObjects() throws {
        let mirrors = (0..<40).map { "https://v3.douyinvod.com/\($0).mp4" }
        let result = try parsed(images: [["url_list": [photo], "video": ["play_addr": ["url_list": mirrors]]]])
        XCTAssertEqual(result.candidates.first?.pairedVideoURLs.count, 8)
        var deeplyNested: [String: Any] = ["play_addr": ["url_list": [motion]]]
        for _ in 0..<15 { deeplyNested = ["video": deeplyNested] }
        let deep = try parsed(images: [["url_list": [photo], "video": deeplyNested]])
        XCTAssertTrue(try XCTUnwrap(deep.candidates.first).pairedVideoURLs.isEmpty)
    }

    func testSlidesResponseDoesNotExposePairedClips() throws {
        let capture = try JSONSerialization.jsonObject(with: ParserFixtures.data(ParserFixtures.slides)) as? [String: Any]
        let entries = try XCTUnwrap(capture?["entries"] as? [[String: Any]])
        let response = try XCTUnwrap(entries.first(where: { ($0["url"] as? String ?? "").contains("/web/api/v2/aweme/slidesinfo") })?["text"] as? String)
        let data = try XCTUnwrap(response.data(using: .utf8))
        let object = try JSONSerialization.jsonObject(with: data)
        let source = ParserFixtures.supplied(ParserFixtures.slides) ? pageURL : try XCTUnwrap(URL(string: "https://www.iesdouyin.com/share/slides/\(ParserFixtures.id)/"))
        let result = VideoParser.parse(html: try html(object), pageURL: source)
        let images = result.candidates.filter { $0.kind == .image }
        XCTAssertEqual(result.candidates.count, 19)
        XCTAssertEqual(images.map(\.imageIndex), (1...19).map(Optional.some))
        XCTAssertTrue(images.allSatisfy { !$0.hasPairedVideo })
        // This capture only establishes what the web source exposed, not the native app's source assets.
    }
}
