import Foundation
import XCTest
@testable import DouCunCore

final class AlbumSavePolicyTests: XCTestCase {
    func testXHSIdentityAndIsolation() throws {
        let id = "abcdef0123456789abcdef01"
        let short = try ShareLink.extract(from: "分享 https://xhslink.com/o/Example 复制")
        XCTAssertNil(AlbumSavePolicy.workID(from: short))
        let page = try ShareLink.extract(from: "https://www.xiaohongshu.com/discovery/item/" + id + "?xsec_token=sample")
        let work = try XCTUnwrap(AlbumSavePolicy.workID(from: page))
        XCTAssertEqual(work, "xhs-" + id)
        XCTAssertTrue(AlbumSavePolicy.isPersistableItemKey(key(2, workID: work)))
        XCTAssertNil(FailureLog.publicLink(page))
        XCTAssertThrowsError(try ShareLink.extract(from: "https://xhslink.com.example.org/o/Test"))
        XCTAssertNotNil(VideoParser.mediaURL("https://cdn.xhscdn.com/file.mp4"))
        XCTAssertNil(VideoParser.mediaURL("https://cdn.xhscdn.com.example.org/file.mp4"))
    }

    private let work = "7705651021154486885"
    private let otherWork = "7705724908843786595"
    private func image(_ position: Int?, url: String = "https://p3-sign.douyinpic.com/album/photo.webp?signature=a") -> VideoCandidate {
        VideoCandidate(url: URL(string: url)!, source: "主作品图片", kind: .image, imageIndex: position)
    }
    private func video(_ url: String = "https://v3.douyinvod.com/video.mp4?signature=a", alternatives: [String] = [], source: String = "播放地址") -> VideoCandidate {
        VideoCandidate(url: URL(string: url)!, source: source, alternativeURLs: alternatives.map { URL(string: $0)! })
    }
    private func key(_ position: Int, workID: String? = nil) -> String {
        AlbumSavePolicy.itemKey(workID: workID ?? work, candidate: image(position))
    }

    func testExtractsKnownWorkRoutesOnTrustedHosts() {
        for host in ["www.douyin.com", "m.douyin.com", "www.iesdouyin.com"] {
            for route in ["video", "note", "slides", "share/video", "share/note", "share/slides"] {
                let url = URL(string: "https://\(host)/\(route)/\(work)/?share_sign=a&timestamp=123")!
                XCTAssertEqual(AlbumSavePolicy.workID(from: url), work, url.absoluteString)
            }
        }
    }
    func testModalIDOverridesPathAndIdentifiesOpenedWorkOnProfile() {
        for path in ["", "user/\(otherWork)", "video/\(otherWork)"] {
            let url = URL(string: "https://www.douyin.com/\(path)?modal_id=\(work)&token=changing")!
            XCTAssertEqual(AlbumSavePolicy.workID(from: url), work)
        }
        XCTAssertEqual(AlbumSavePolicy.workID(from: URL(string: "https://www.douyin.com/?modal_id=\(work)&modal_id=\(work)")!), work)
    }
    func testRejectsProfileIDsAndUnrecognizedNestedRoutes() {
        for path in ["user/\(work)", "\(work)", "share/user/\(work)", "user/name/video/\(work)", "video/\(work)/comments", "share/video", "notvideo/\(work)"] {
            XCTAssertNil(AlbumSavePolicy.workID(from: URL(string: "https://www.douyin.com/\(path)")!), path)
        }
        XCTAssertNil(AlbumSavePolicy.workID(from: URL(string: "https://v.douyin.com/Rdnz1bo5YP8/")!))
    }
    func testRejectsUntrustedOrUnsafeWorkPages() {
        for raw in [
            "http://www.douyin.com/video/\(work)", "https://douyin.com.evil.com/video/\(work)",
            "https://notdouyin.com/video/\(work)", "https://u:p@www.douyin.com/video/\(work)",
            "https://www.douyin.com:8443/video/\(work)", "https://127.0.0.1/video/\(work)",
            "file:///video/\(work)"
        ] {
            XCTAssertNil(AlbumSavePolicy.workID(from: URL(string: raw)!), raw)
        }
    }
    func testNumericIDValidationAndAmbiguousModalFailClosed() {
        for id in ["", "abc", "12a34", "-123", "١٢٣", String(repeating: "9", count: 33)] {
            let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
            XCTAssertNil(AlbumSavePolicy.workID(from: URL(string: "https://www.douyin.com/video/\(encoded)")!), id)
        }
        XCTAssertEqual(AlbumSavePolicy.workID(from: URL(string: "https://www.douyin.com/video/123")!), "123")
        XCTAssertNil(AlbumSavePolicy.workID(from: URL(string: "https://www.douyin.com/video/\(work)?modal_id=bad")!))
        XCTAssertNil(AlbumSavePolicy.workID(from: URL(string: "https://www.douyin.com/?modal_id=\(work)&modal_id=\(otherWork)")!))
    }
    func testWorkIdentityIgnoresTrackingQueryChanges() {
        let a = URL(string: "https://m.douyin.com/share/note/\(work)?share_sign=one&ts=1")!
        let b = URL(string: "https://m.douyin.com/share/note/\(work)?share_sign=two&ts=99")!
        XCTAssertEqual(AlbumSavePolicy.workID(from: a), AlbumSavePolicy.workID(from: b))
    }
    func testPrefersAll18ImagesOverGalleryVideo() {
        let images = (1...18).reversed().map { (index: Int) in image(index, url: "https://p3-sign.douyinpic.com/album/\(index).webp") }
        let selected = AlbumSavePolicy.preferredCandidates([video()] + images + [video("https://v3.douyinvod.com/slideshow.mp4")])
        XCTAssertEqual(selected.count, 18)
        XCTAssertTrue(selected.allSatisfy { $0.kind == .image })
        XCTAssertEqual(selected.compactMap(\.imageIndex), Array(1...18))
    }
    func testRepeatedPhotoPositionsRemainDistinct() {
        let repeated = [image(1), image(2)]
        XCTAssertEqual(AlbumSavePolicy.preferredCandidates(repeated), repeated)
        XCTAssertNotEqual(AlbumSavePolicy.itemKey(workID: work, candidate: repeated[0]), AlbumSavePolicy.itemKey(workID: work, candidate: repeated[1]))
    }
    func testEqualImagePositionsUseStableInputOrder() {
        let a = image(2, url: "https://p3-sign.douyinpic.com/a.webp")
        let b = image(2, url: "https://p3-sign.douyinpic.com/b.webp")
        XCTAssertEqual(AlbumSavePolicy.preferredCandidates([a, b, image(1)]), [image(1), a, b])
    }
    func testMissingPositionsPreserveSuppliedOrder() {
        let input = [image(8), image(nil), image(2)]
        XCTAssertEqual(AlbumSavePolicy.preferredCandidates(input), input)
        let unspecified = [image(nil, url: "https://p3-sign.douyinpic.com/z.webp"), image(nil, url: "https://p3-sign.douyinpic.com/a.webp")]
        XCTAssertEqual(AlbumSavePolicy.preferredCandidates(unspecified), unspecified)
    }
    func testMergesVideoCandidatesAndMirrorsIntoOneSave() throws {
        let a = "https://m.douyin.com/aweme/v1/playwm/?video_id=test"
        let b = "https://aweme.snssdk.com/aweme/v1/playwm/?video_id=test"
        let c = "https://v3.douyinvod.com/720.mp4?signature=1"
        let d = "https://v3.douyinvod.com/1080.mp4?signature=2"
        let result = AlbumSavePolicy.preferredCandidates([
            video(a, alternatives: [b, a], source: "首地址"),
            video(b, alternatives: [c, d, b], source: "备选")
        ])
        XCTAssertEqual(result.count, 1)
        let merged = try XCTUnwrap(result.first)
        XCTAssertEqual(merged.source, "首地址")
        XCTAssertEqual(merged.kind, .video)
        XCTAssertNil(merged.imageIndex)
        XCTAssertEqual(merged.url.absoluteString, a)
        XCTAssertEqual(merged.alternativeURLs.map(\.absoluteString), [b, c, d])
        XCTAssertEqual(merged.urls.map(\.absoluteString), [a, b, c, d])
    }
    func testEmptySelectionAndSingleVideo() {
        XCTAssertTrue(AlbumSavePolicy.preferredCandidates([]).isEmpty)
        XCTAssertEqual(AlbumSavePolicy.preferredCandidates([video()]), [video()])
    }
    func testOfficialWatermarkedEndpointUsesSameVideoPlaybackWithoutChangingQuery() throws {
        let raw = "https://aweme.snssdk.com/aweme/v1/playwm/?line=0&logo_name=aweme_diversion_search&ratio=720p&video_id=v1e00test&token=a%2Fb%2fc+e&x=1&x=2"
        let original = try XCTUnwrap(URL(string: raw))
        let playback = try XCTUnwrap(VideoDownloadPolicy.playbackEquivalent(of: original))
        XCTAssertEqual(playback.absoluteString, raw.replacingOccurrences(of: "/playwm/", with: "/play/"))
        XCTAssertEqual(VideoDownloadPolicy.downloadURLs([original]), [playback])
        XCTAssertFalse(VideoDownloadPolicy.downloadURLs([original]).contains(original))
    }
    func testReturnedPlaybackWinsBeforeDerivedEquivalentAndDuplicatesCollapse() throws {
        let marked = try XCTUnwrap(URL(string: "https://aweme.snssdk.com/aweme/v1/playwm/?video_id=v1test"))
        let playback = try XCTUnwrap(VideoDownloadPolicy.playbackEquivalent(of: marked))
        let direct = try XCTUnwrap(URL(string: "https://v3.douyinvod.com/actual.mp4?signature=a%2Fb"))
        XCTAssertEqual(VideoDownloadPolicy.downloadURLs([marked, direct, direct]), [direct, playback])
        XCTAssertEqual(VideoDownloadPolicy.downloadURLs([marked, playback]), [playback])
    }
    func testSignedCDNURLsAndUnrelatedWatermarkTextRemainUnmodified() throws {
        let direct = try XCTUnwrap(URL(string: "https://v3.douyinvod.com/real.mp4?signature=a%2Fb&watermark=1&comment=playwm"))
        XCTAssertEqual(VideoDownloadPolicy.downloadURLs([direct]), [direct])
        XCTAssertNil(VideoDownloadPolicy.playbackEquivalent(of: direct))
    }
    func testPlaybackEquivalentRejectsUnknownHostsInvalidIDsAndUnsafeURLs() throws {
        for raw in [
            "https://aweme.snssdk.com.evil.com/aweme/v1/playwm/?video_id=v1test",
            "https://m.douyin.com/aweme/v1/playwm/?video_id=v1test",
            "http://aweme.snssdk.com/aweme/v1/playwm/?video_id=v1test",
            "https://u:p@aweme.snssdk.com/aweme/v1/playwm/?video_id=v1test",
            "https://aweme.snssdk.com:8443/aweme/v1/playwm/?video_id=v1test",
            "https://aweme.snssdk.com/aweme/v1/playwm/?video_id=",
            "https://aweme.snssdk.com/aweme/v1/playwm/?video_id=one&video_id=two",
            "https://aweme.snssdk.com/aweme/v1/playwm/?video_id=one%2Ftwo",
            "https://aweme.snssdk.com/aweme/v1/playwm/?ratio=720p",
            "https://aweme.snssdk.com/other/playwm/?video_id=v1test"
        ] { XCTAssertNil(VideoDownloadPolicy.playbackEquivalent(of: try XCTUnwrap(URL(string: raw))), raw) }
    }
    func testUnsupportedWatermarkedHostIsNotSilentlyDownloaded() throws {
        let marked = try XCTUnwrap(URL(string: "https://m.douyin.com/aweme/v1/playwm/?video_id=v1test"))
        XCTAssertTrue(VideoDownloadPolicy.downloadURLs([marked]).isEmpty)
    }
    func testImageKeyIgnoresURLHostAndSignature() {
        let a = image(3, url: "https://p3-sign.douyinpic.com/a.webp?signature=expired")
        let b = image(3, url: "https://p5-sign.douyinpic.com/mirror.jpg?signature=fresh")
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: work, candidate: a), AlbumSavePolicy.itemKey(workID: work, candidate: b))
        XCTAssertFalse(AlbumSavePolicy.itemKey(workID: work, candidate: a).contains("signature"))
        XCTAssertFalse(AlbumSavePolicy.itemKey(workID: work, candidate: a).contains("https"))
    }
    func testVideoHasOneKeyRegardlessOfURLCodecOrPosition() {
        let a = video()
        let b = VideoCandidate(url: URL(string: "https://v9.douyinvod.com/hevc.mov?token=new")!, source: "HEVC", kind: .video, imageIndex: 99)
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: work, candidate: a), AlbumSavePolicy.itemKey(workID: work, candidate: b, fallbackIndex: 42))
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: work, candidate: a), "v1:\(work):video:1")
    }
    func testKeysSeparateWorkKindAndImagePosition() {
        XCTAssertNotEqual(key(1), key(2))
        XCTAssertNotEqual(key(1), key(1, workID: otherWork))
        XCTAssertNotEqual(key(1), AlbumSavePolicy.itemKey(workID: work, candidate: video()))
    }
    func testFallbackPositionIsUsedOnlyWhenImagePositionMissingOrInvalid() {
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: work, candidate: image(nil), fallbackIndex: 4), key(4))
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: work, candidate: image(0), fallbackIndex: 4), key(4))
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: work, candidate: image(-9), fallbackIndex: 4), key(4))
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: work, candidate: image(8), fallbackIndex: 4), key(8))
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: work, candidate: image(nil), fallbackIndex: 0), key(1))
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: work, candidate: image(nil), fallbackIndex: -3), key(1))
    }
    func testInvalidWorkNeverProducesPersistentClipboardOrURLKey() {
        for workID in ["", "https://v.douyin.com/abc", "复制打开抖音", "123\n", "١٢٣", String(repeating: "1", count: 33)] {
            XCTAssertEqual(AlbumSavePolicy.itemKey(workID: workID, candidate: image(1)), "")
        }
    }
    func testPartialGalleryRetrySkipsOnlySuccessfullySavedItems() {
        let firstPage = (1...5).map { image($0) }
        let laterPage = (1...18).map { (index: Int) in image(index, url: "https://p9-sign.douyinpic.com/\(index).webp?token=new") }
        var ledger = AlbumSaveLedger()
        for candidate in firstPage where candidate.imageIndex != 3 {
            ledger.record(AlbumSavePolicy.itemKey(workID: work, candidate: candidate))
        }
        let retry = AlbumSavePolicy.preferredCandidates(laterPage).filter {
            !ledger.contains(AlbumSavePolicy.itemKey(workID: work, candidate: $0))
        }
        XCTAssertEqual(retry.compactMap(\.imageIndex), [3] + Array(6...18))
        XCTAssertEqual(ledger.count, 4)
    }
    func testLedgerContainsOnlyRecordedSuccessesAndDeduplicates() {
        var ledger = AlbumSaveLedger()
        XCTAssertEqual(ledger.count, 0)
        XCTAssertFalse(ledger.contains(key(1)))
        ledger.record(key(1)); ledger.record(key(2)); ledger.record(key(1))
        XCTAssertEqual(ledger.savedItemKeys, [key(2), key(1)])
        XCTAssertEqual(ledger.count, 2)
        XCTAssertTrue(ledger.contains(key(1)))
        XCTAssertFalse(ledger.contains(key(3)))
    }
    func testLedgerInitializerKeepsRecentDistinctKeys() {
        let ledger = AlbumSaveLedger(savedItemKeys: [key(1), key(2), key(1), key(3), key(2)])
        XCTAssertEqual(ledger.savedItemKeys, [key(1), key(3), key(2)])
    }
    func testLedgerRejectsMalformedOrSensitiveKeys() {
        let invalid = ["", "https://v.douyin.com/a", "复制打开抖音", "v1:abc:image:1", "v1:\(work):photo:1",
                       "v1:\(work):image:0", "v1:\(work):image:-1", "v1:\(work):image:01", "v1:\(work):video:2",
                       "v1:\(work):image:1?token=secret", "v1:\(work):image:1\n", String(repeating: "x", count: 2048)]
        var ledger = AlbumSaveLedger(savedItemKeys: [key(1)] + invalid)
        for value in invalid { ledger.record(value) }
        XCTAssertEqual(ledger.savedItemKeys, [key(1)])
    }
    func testLedgerConstructorAndRecordStayBoundedAt5000() {
        XCTAssertEqual(AlbumSaveLedger.maximumRecords, 5000)
        var ledger = AlbumSaveLedger(savedItemKeys: (1...5007).map { key($0) })
        XCTAssertEqual(ledger.count, 5000)
        XCTAssertEqual(ledger.savedItemKeys.first, key(8))
        XCTAssertEqual(ledger.savedItemKeys.last, key(5007))
        ledger.record(key(8)); ledger.record(key(5008))
        XCTAssertEqual(ledger.count, 5000)
        XCTAssertTrue(ledger.contains(key(8)))
        XCTAssertFalse(ledger.contains(key(9)))
        XCTAssertEqual(ledger.savedItemKeys.last, key(5008))
    }
    func testLedgerCodableRoundTripPersistsOnlyItemKeys() throws {
        let original = AlbumSaveLedger(savedItemKeys: [key(1), key(2), AlbumSavePolicy.itemKey(workID: otherWork, candidate: video())])
        let data = try JSONEncoder().encode(original)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["savedItemKeys"])
        let decoded = try JSONDecoder().decode(AlbumSaveLedger.self, from: data)
        XCTAssertEqual(decoded.savedItemKeys, original.savedItemKeys)
        XCTAssertTrue(decoded.contains(key(2)))
        XCTAssertEqual(decoded.count, 3)
    }
    func testLedgerDecoderSanitizesDuplicatesAndNonStringEntries() throws {
        let object: [String: Any] = ["savedItemKeys": [key(1), 123, NSNull(), ["url": "https://private.example/token"], [1, 2], key(2), "bad", key(1)], "clipboard": "not persisted"]
        let decoded = try JSONDecoder().decode(AlbumSaveLedger.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(decoded.savedItemKeys, [key(2), key(1)])
        let encoded = String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self)
        XCTAssertFalse(encoded.contains("private"))
        XCTAssertFalse(encoded.contains("clipboard"))
    }
    func testLargeDecodedArrayRemainsBoundedAndKeepsLatestUniqueItems() throws {
        let keys = (1...12007).map { key($0) }
        let object: [String: Any] = ["savedItemKeys": keys + [key(1), key(12007), "not-a-key"]]
        let ledger = try JSONDecoder().decode(AlbumSaveLedger.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(ledger.count, 5000)
        XCTAssertEqual(ledger.savedItemKeys.suffix(2), [key(1), key(12007)])
        XCTAssertTrue(ledger.contains(key(1)))
        XCTAssertFalse(ledger.contains(key(2)))
        XCTAssertFalse(ledger.contains("not-a-key"))
    }
    func testMissingOrNullLedgerFieldIsEmptyButWrongContainerTypeFails() throws {
        for json in ["{}", "{\"savedItemKeys\":null}"] {
            XCTAssertEqual(try JSONDecoder().decode(AlbumSaveLedger.self, from: Data(json.utf8)).count, 0)
        }
        for json in ["[]", "{\"savedItemKeys\":123}", "{\"savedItemKeys\":{}}", "{invalid"] {
            XCTAssertThrowsError(try JSONDecoder().decode(AlbumSaveLedger.self, from: Data(json.utf8)))
        }
    }
    func testClipboardVersionGateIgnoresPermissionPromptReactivation() {
        var gate = ClipboardChangeGate()
        XCTAssertNil(gate.lastChangeCount)
        XCTAssertTrue(gate.shouldInspect(7))
        XCTAssertFalse(gate.shouldInspect(7))
        XCTAssertFalse(gate.shouldInspect(7))
        XCTAssertEqual(gate.lastChangeCount, 7)
        XCTAssertTrue(gate.shouldInspect(8))
        XCTAssertFalse(gate.shouldInspect(8))
    }
    func testClipboardGateAllowsExplicitResetAndCountRestart() {
        var gate = ClipboardChangeGate()
        XCTAssertTrue(gate.shouldInspect(0))
        XCTAssertTrue(gate.shouldInspect(2))
        XCTAssertTrue(gate.shouldInspect(0))
        gate.reset()
        XCTAssertNil(gate.lastChangeCount)
        XCTAssertTrue(gate.shouldInspect(0))
    }
}
