import Foundation
import XCTest
@testable import DouCunCore

final class MixedMediaParserTests: XCTestCase {
    private let target = "7716015052012271695"
    private let still = "https://p3.douyinpic.com/still.jpg?signature=unchanged%2Fwatermark"
    private let motion = "https://v5-se-ex-mc-default.365yg.com/video/tos/example.mp4?signature=unchanged%2Fwatermark"
    private var page: URL { URL(string: "https://www.iesdouyin.com/share/slides/\(target)/")! }

    private func parse(_ images: [[String: Any]], extra: [String: Any] = [:]) throws -> ParsedPage {
        var work: [String: Any] = ["aweme_id": target, "desc": "Santa Barbara fixture", "images": images]
        extra.forEach { work[$0.key] = $0.value }
        let data = try JSONSerialization.data(withJSONObject: ["aweme_details": [work]], options: [.sortedKeys])
        return VideoParser.parse(html: "<script>window._ROUTER_DATA=\(String(decoding: data, as: UTF8.self));</script>", pageURL: page)
    }
    private func video(_ type: Int, withPoster: Bool = true) -> [String: Any] {
        var value: [String: Any] = ["clip_type": type, "video": ["duration": 6000, "play_addr": ["url_list": [motion]]]]
        if withPoster { value["url_list"] = [still] }
        return value
    }
    private func photo(_ type: Int = 2) -> [String: Any] { ["clip_type": type, "url_list": [still]] }

    func testSantaBarbaraShapeKeepsTwelveSlotsWithTwoFullVideos() throws {
        var items = Array(repeating: photo(), count: 12)
        items[0] = video(4); items[2] = video(4)
        let result = try parse(items)
        XCTAssertEqual(result.candidates.count, 12)
        let videos = result.candidates.filter { $0.kind == .video }
        XCTAssertEqual(videos.map(\.albumIndex), [1, 3])
        XCTAssertTrue(videos.allSatisfy { $0.imageIndex == nil && !$0.hasPairedVideo })
        XCTAssertEqual(result.candidates.filter { $0.kind == .image }.map(\.imageIndex), [2, 4, 5, 6, 7, 8, 9, 10, 11, 12])
        XCTAssertNil(result.diagnostic)
    }

    func testExplicitVideoClipDoesNotRequireItsCover() throws {
        let result = try parse([video(1, withPoster: false)])
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates[0].kind, .video)
        XCTAssertEqual(result.candidates[0].albumIndex, 1)
        XCTAssertNil(result.candidates[0].imageIndex)
        XCTAssertEqual(result.candidates[0].url.absoluteString, motion)
    }

    func testDefaultClipWithoutVideoDoesNotSavePoster() throws {
        let result = try parse([["clip_type": 4, "url_list": [still]], photo()])
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates[0].imageIndex, 2)
        XCTAssertTrue(result.diagnostic?.contains("第1项视频未取得") == true)
        XCTAssertFalse(result.unavailable)
    }

    func testAllMissingExplicitVideosProduceMeaningfulDiagnostic() throws {
        let result = try parse([["clip_type": 1, "url_list": [still]], ["clip_type": 4, "url_list": [still]]])
        XCTAssertTrue(result.candidates.isEmpty)
        XCTAssertTrue(result.unavailable)
        XCTAssertTrue(result.diagnostic?.contains("第1项") == true)
        XCTAssertTrue(result.diagnostic?.contains("第2项") == true)
        XCTAssertFalse(result.diagnostic?.contains("已删除") == true)
    }

    func testExplicitLivePhotoClipRemainsImageWithPairedMotion() throws {
        let result = try parse([video(3)])
        XCTAssertEqual(result.candidates[0].kind, .image)
        XCTAssertEqual(result.candidates[0].imageIndex, 1)
        XCTAssertTrue(result.candidates[0].hasPairedVideo)
        XCTAssertEqual(result.candidates[0].pairedVideoURLs.map(\.absoluteString), [motion])
    }

    func testExplicitImageClipIgnoresIncidentalVideoField() throws {
        let result = try parse([video(2)])
        XCTAssertEqual(result.candidates[0].kind, .image)
        XCTAssertFalse(result.candidates[0].hasPairedVideo)
    }

    func testExplicitLiveWithoutMotionReturnsStaticWithWarning() throws {
        let result = try parse([photo(3)])
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates[0].kind, .image)
        XCTAssertFalse(result.candidates[0].hasPairedVideo)
        XCTAssertTrue(result.diagnostic?.contains("实况动态未取得") == true)
        XCTAssertFalse(result.unavailable)
    }

    func testUntypedLegacyPerPhotoMotionStillWorks() throws {
        let result = try parse([["url_list": [still], "video": ["play_addr": ["url_list": [motion]]]]])
        XCTAssertEqual(result.candidates[0].kind, .image)
        XCTAssertTrue(result.candidates[0].hasPairedVideo)
    }

    func testSameURLInDifferentVideoSlotsIsNotCollapsed() throws {
        let result = try parse([video(1), video(4)])
        XCTAssertEqual(result.candidates.count, 2)
        XCTAssertEqual(result.candidates.map(\.albumIndex), [1, 2])
        XCTAssertNotEqual(result.candidates[0].id, result.candidates[1].id)
        XCTAssertEqual(result.candidates[0].url, result.candidates[1].url)
    }

    func testVideoAlbumIndexNeverComesFromLegacyImageIndex() {
        let legacy = VideoCandidate(url: URL(string: motion)!, source: "legacy", kind: .video, imageIndex: 99)
        XCTAssertNil(legacy.albumIndex)
        XCTAssertEqual(legacy.id, motion)
        let indexed = VideoCandidate(url: URL(string: motion)!, source: "slot", kind: .video, albumIndex: 3)
        XCTAssertEqual(indexed.albumIndex, 3)
        XCTAssertEqual(indexed.id, "video:3:\(motion)")
    }

    func test365ygIsVideoOnlyAndRejectsSpoofHosts() {
        XCTAssertNotNil(VideoParser.mediaURL(motion))
        XCTAssertNil(VideoParser.imageURL("https://v11-default.365yg.com/cover.jpg"))
        for raw in ["https://365yg.com.evil.example/video.mp4", "https://not365yg.com/video.mp4", "http://v11-default.365yg.com/video.mp4", "https://user:pass@v11-default.365yg.com/video.mp4"] {
            XCTAssertNil(VideoParser.mediaURL(raw), raw)
        }
    }

    func testMixedSlidesResponsePreservesClipPositions() throws {
        let data = try ParserFixtures.data(ParserFixtures.mixed)
        let outer = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entries = try XCTUnwrap(outer["entries"] as? [[String: Any]])
        let text = try XCTUnwrap(entries.first(where: { ($0["url"] as? String ?? "").contains("/slidesinfo") })?["text"] as? String)
        let source = ParserFixtures.supplied(ParserFixtures.mixed) ? page : try XCTUnwrap(URL(string: "https://www.iesdouyin.com/share/slides/\(ParserFixtures.id)/"))
        let parsed = VideoParser.parse(html: "<script>window._ROUTER_DATA=\(text);</script>", pageURL: source)
        XCTAssertEqual(parsed.candidates.map { $0.imageIndex ?? $0.albumIndex }, (1...12).map(Optional.some))
        XCTAssertEqual(parsed.candidates.filter { $0.kind == .video }.map(\.albumIndex), [1, 3])
        XCTAssertEqual(parsed.candidates.filter { $0.kind == .image }.count, 10)
        XCTAssertTrue(parsed.candidates.allSatisfy { !$0.hasPairedVideo })
    }
}
