import XCTest
@testable import DouCunCore

final class ImageAudioTests: XCTestCase {
    private let image = URL(string: "https://p3.douyinpic.com/photo.jpg")!
    private let audio = "https://sf3-cdn-tos.douyinstatic.com/obj/ies-music/voice.mp3?token=a%2Fb"
    private let page = URL(string: "https://www.douyin.com/note/1234567890123456789")!
    private func parse(_ work: [String: Any]) throws -> ParsedPage {
        let data = try JSONSerialization.data(withJSONObject: work)
        return VideoParser.parse(html: "<script>window._ROUTER_DATA=" + String(decoding: data, as: UTF8.self) + ";</script>", pageURL: page)
    }
    private var work: [String: Any] {
        ["aweme_id": "1234567890123456789", "images": [["url_list": [image.absoluteString]]],
         "music": ["play_url": ["url_list": [audio]]]]
    }

    func testSingleImageRetainsItsOwnAudioAndGetsSeparateSaveIdentity() throws {
        let parsed = try parse(work)
        let item = try XCTUnwrap(parsed.candidates.first)
        XCTAssertTrue(item.isSingleImagePost)
        XCTAssertEqual(item.imageAudio?.urls.first?.absoluteString, audio)
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: "1234567890123456789", candidate: item), "v3:1234567890123456789:video:1")
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: "1234567890123456789", candidate: item.withoutImageAudio()), "v1:1234567890123456789:image:1")
    }
    func testMusicDoesNotBecomeAnOrdinaryVideoOrLivePhoto() throws {
        let item = try XCTUnwrap(try parse(work).candidates.first)
        XCTAssertEqual(item.kind, .image)
        XCTAssertFalse(item.hasPairedVideo)
        XCTAssertTrue(item.isSingleImagePost)
    }
    func testPartialHydrationCannotTurnOneSlotOfAMultiPhotoWorkIntoAnAudioMovie() throws {
        var full = work
        full["images"] = [["url_list": [image.absoluteString]], ["url_list": ["https://p3.douyinpic.com/two.jpg"]]]
        let parsed = try parse(["items": [full, work]])
        XCTAssertEqual(parsed.candidates.count, 2)
        XCTAssertTrue(parsed.candidates.allSatisfy { !$0.isSingleImagePost && $0.imageAudio == nil })
    }
    func testMultiplePhotosRemainPhotosEvenIfOnlyOneURLIsValid() throws {
        for second in [["url_list": [image.absoluteString]], ["url_list": ["http://bad.local/a.jpg"]]] {
            var value = work; value["images"] = [["url_list": [image.absoluteString]], second]
            let parsed = try parse(value)
            XCTAssertTrue(parsed.candidates.allSatisfy { !$0.isSingleImagePost && $0.imageAudio == nil })
        }
    }
    func testActualLivePhotoAndMixedVideoKeepTheirExistingTypes() throws {
        var value = work
        value["images"] = [["clip_type": 3, "url_list": [image.absoluteString],
                            "video": ["play_addr": ["url_list": ["https://v3.douyinvod.com/live.mp4"]]]]]
        let live = try XCTUnwrap(try parse(value).candidates.first)
        XCTAssertTrue(live.hasPairedVideo); XCTAssertFalse(live.isSingleImagePost)
        value["images"] = [["clip_type": 1, "url_list": [image.absoluteString],
                            "video": ["play_addr": ["url_list": ["https://v3.douyinvod.com/clip.mp4"]]]]]
        let video = try XCTUnwrap(try parse(value).candidates.first)
        XCTAssertEqual(video.kind, .video); XCTAssertFalse(video.isSingleImagePost)
    }
    func testMissingAudioIsExplicitlyIdentifiableForSinglePhoto() throws {
        var value = work; value.removeValue(forKey: "music")
        let item = try XCTUnwrap(try parse(value).candidates.first)
        XCTAssertTrue(item.isSingleImagePost); XCTAssertNil(item.imageAudio)
    }
    func testUnrelatedRecommendationsAndCoversCannotSupplyAudio() throws {
        var value = work
        value["music"] = ["cover_hd": ["url_list": [audio]]]
        value["recommendations"] = [["aweme_id": "9999999999999999999", "music": ["play_url": ["url_list": [audio]]]]]
        XCTAssertNil(try parse(value).candidates.first?.imageAudio)
    }
    func testTrustedAudioURLsPreserveSignaturesAndRejectUnsafeResources() {
        XCTAssertEqual(ImageAudioTrack.allowedURL(audio)?.absoluteString, audio)
        for raw in ["http://sf3-cdn-tos.douyinstatic.com/a.mp3", "https://evil.example/a.mp3", "https://douyinstatic.com.evil.example/a.mp3", "file:///tmp/a.mp3", "https://u:p@sf3-cdn-tos.douyinstatic.com/a.mp3", "https://sf3-cdn-tos.douyinstatic.com/a.m3u8", "https://sf3-cdn-tos.douyinstatic.com/a.jpg"] {
            XCTAssertNil(ImageAudioTrack.allowedURL(raw), raw)
        }
    }
    func testAudioRangeUsesOnlyValidatedExplicitSeconds() throws {
        let track = try XCTUnwrap(ImageAudioTrack(urls: [URL(string: audio)!], startSeconds: 1, durationSeconds: 2.5))
        let range = try track.range(assetDuration: 10)
        XCTAssertEqual(range.start, 1); XCTAssertEqual(range.duration, 2.5)
        XCTAssertThrowsError(try track.range(assetDuration: .nan))
        XCTAssertNil(ImageAudioTrack(urls: [URL(string: audio)!], startSeconds: -1))
        XCTAssertNil(ImageAudioTrack(urls: [URL(string: audio)!], durationSeconds: .infinity))
        XCTAssertThrowsError(try track.range(assetDuration: 0.5))
    }
    func testAudioHeadersDoNotAcceptHTMLImagesOrEmptyData() {
        XCTAssertEqual(MediaValidation.audioFileExtension(Data("ID3testdata".utf8)), "mp3")
        XCTAssertEqual(MediaValidation.audioFileExtension(Data("RIFF0000WAVEfmt ".utf8)), "wav")
        XCTAssertNil(MediaValidation.audioFileExtension(Data("<html>not audio</html>".utf8)))
        XCTAssertNil(MediaValidation.audioFileExtension(Data([0x89,0x50,0x4e,0x47,0x0d,0x0a,0x1a,0x0a])))
        XCTAssertNil(MediaValidation.audioFileExtension(Data()))
    }
    func testAudioVideoLedgerAndRecoveryDoNotHideOldStaticSave() throws {
        let item = try XCTUnwrap(try parse(work).candidates.first)
        let key = AlbumSavePolicy.itemKey(workID: "1234567890123456789", candidate: item)
        var ledger = AlbumSaveLedger(savedItemKeys: ["v1:1234567890123456789:image:1"])
        XCTAssertFalse(ledger.contains(key)); ledger.record(key); XCTAssertTrue(ledger.contains(key))
        let job = try XCTUnwrap(PendingAlbumSave(page: page, remainingKeys: [key], force: false))
        XCTAssertEqual(try PendingAlbumSave.decode(JSONEncoder().encode(job)).remainingKeys, [key])
    }
}
