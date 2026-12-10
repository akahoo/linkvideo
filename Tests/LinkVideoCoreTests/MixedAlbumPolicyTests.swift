import Foundation
import XCTest
@testable import LinkVideoCore

final class MixedAlbumPolicyTests: XCTestCase {
    private let work = "7716015052012271695"
    private func photo(_ index: Int) -> VideoCandidate {
        VideoCandidate(url: URL(string: "https://p3.douyinpic.com/photo-\(index).jpg")!, source: "photo", kind: .image, imageIndex: index)
    }
    private func clip(_ index: Int, token: String = "a") -> VideoCandidate {
        VideoCandidate(url: URL(string: "https://v5-se-ex-mc-default.365yg.com/clip.mp4?token=\(token)")!, source: "clip", kind: .video, albumIndex: index)
    }
    private func legacyVideo() -> VideoCandidate {
        VideoCandidate(url: URL(string: "https://aweme.snssdk.com/aweme/v1/playwm/?video_id=main")!, source: "background")
    }

    func testSantaBarbaraSelectionRetainsTwelveSlotsAndTwoFullVideos() {
        let items = (1...12).map { [1, 3].contains($0) ? clip($0) : photo($0) }
        let selected = AlbumSavePolicy.preferredCandidates([legacyVideo()] + Array(items.reversed()))
        XCTAssertEqual(selected.count, 12)
        XCTAssertEqual(selected.filter { $0.kind == .video }.count, 2)
        XCTAssertEqual(selected.filter { $0.kind == .image }.count, 10)
        XCTAssertEqual(selected.map { $0.albumIndex ?? $0.imageIndex ?? 0 }, Array(1...12))
        XCTAssertTrue(selected.filter { $0.kind == .video }.allSatisfy { !$0.hasPairedVideo })
    }

    func testAllVideoAlbumDoesNotMergeIndependentClipsIntoOne() {
        let selected = AlbumSavePolicy.preferredCandidates([clip(3), legacyVideo(), clip(1)])
        XCTAssertEqual(selected.count, 2)
        XCTAssertEqual(selected.compactMap(\.albumIndex), [1, 3])
    }

    func testSameVideoURLInDifferentSlotsHasDistinctIdentity() {
        XCTAssertNotEqual(clip(1).id, clip(3).id)
        XCTAssertNotEqual(AlbumSavePolicy.itemKey(workID: work, candidate: clip(1)), AlbumSavePolicy.itemKey(workID: work, candidate: clip(3)))
    }

    func testIndependentClipKeyDoesNotDependOnCDNSignature() {
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: work, candidate: clip(3)), AlbumSavePolicy.itemKey(workID: work, candidate: clip(3, token: "new")))
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: work, candidate: clip(3)), "v2:\(work):video:3")
    }

    func testLegacyOneVideoRecordCannotHideAlbumClips() {
        var ledger = AlbumSaveLedger()
        ledger.record(AlbumSavePolicy.itemKey(workID: work, candidate: legacyVideo()))
        XCTAssertFalse(ledger.contains(AlbumSavePolicy.itemKey(workID: work, candidate: clip(1))))
        XCTAssertFalse(ledger.contains(AlbumSavePolicy.itemKey(workID: work, candidate: clip(3))))
    }

    func testOldPosterSaveCannotHideTheCorrectVideo() {
        var ledger = AlbumSaveLedger()
        ledger.record(AlbumSavePolicy.itemKey(workID: work, candidate: photo(1)))
        XCTAssertFalse(ledger.contains(AlbumSavePolicy.itemKey(workID: work, candidate: clip(1))))
    }

    func testPreviouslySavedTwelveCoversOnlyNeedTheTwoVideosAfterUpdate() {
        var oldLedger = AlbumSaveLedger()
        for index in 1...12 { oldLedger.record(AlbumSavePolicy.itemKey(workID: work, candidate: photo(index))) }
        let items = (1...12).map { [1, 3].contains($0) ? clip($0) : photo($0) }
        let pending = AlbumSavePolicy.preferredCandidates(items).filter { !oldLedger.contains(AlbumSavePolicy.itemKey(workID: work, candidate: $0)) }
        XCTAssertEqual(pending.count, 2)
        XCTAssertEqual(pending.compactMap(\.albumIndex), [1, 3])
        XCTAssertTrue(pending.allSatisfy { $0.kind == .video })
    }

    func testPartialMixedRetryRetainsOnlyTheMissingVideo() {
        let items = (1...12).map { [1, 3].contains($0) ? clip($0) : photo($0) }
        var ledger = AlbumSaveLedger()
        for item in items where !(item.kind == .video && item.albumIndex == 3) {
            ledger.record(AlbumSavePolicy.itemKey(workID: work, candidate: item))
        }
        let pending = AlbumSavePolicy.preferredCandidates(items).filter { !ledger.contains(AlbumSavePolicy.itemKey(workID: work, candidate: $0)) }
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.kind, .video)
        XCTAssertEqual(pending.first?.albumIndex, 3)
    }

    func testNewClipKeysSurviveLedgerRoundTrip() throws {
        let keys = [photo(2), clip(1), clip(3)].map { AlbumSavePolicy.itemKey(workID: work, candidate: $0) }
        let ledger = AlbumSaveLedger(savedItemKeys: keys)
        let restored = try JSONDecoder().decode(AlbumSaveLedger.self, from: JSONEncoder().encode(ledger))
        XCTAssertEqual(restored.savedItemKeys, keys)
        XCTAssertTrue(restored.contains("v2:\(work):video:1"))
        XCTAssertTrue(restored.contains("v2:\(work):video:3"))
    }

    func testNewNamespaceRejectsMalformedOrNonVideoKeys() {
        let invalid = ["v2:\(work):image:1", "v2:\(work):video:0", "v2:\(work):video:01", "v2:bad:video:1", "v1:\(work):video:3", "v2:\(work):video:1?token=secret"]
        let ledger = AlbumSaveLedger(savedItemKeys: invalid)
        XCTAssertEqual(ledger.count, 0)
    }

    func testIndependentVideoCannotBeRecordedAsLivePhoto() {
        var ledger = AlbumSaveLedger()
        let key = AlbumSavePolicy.itemKey(workID: work, candidate: clip(1))
        ledger.record(key); ledger.recordLivePhoto(key)
        XCTAssertTrue(ledger.contains(key))
        XCTAssertFalse(ledger.containsLivePhoto(key))
    }

    func testLivePhotoImageRemainsPairedRatherThanIndependentVideo() {
        let live = VideoCandidate(url: photo(2).url, source: "Live", kind: .image, imageIndex: 2,
                                  pairedVideoURLs: [URL(string: "https://v3.douyinvod.com/live.mov")!])
        let selected = AlbumSavePolicy.preferredCandidates([clip(1), live, photo(3)])
        XCTAssertEqual(selected.map(\.kind), [.video, .image, .image])
        XCTAssertTrue(selected[1].hasPairedVideo)
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: work, candidate: live), "v1:\(work):image:2")
    }
}
