import XCTest
@testable import DouCunCore

final class SaveRecoveryTests: XCTestCase {
    private let page = URL(string: "https://www.douyin.com/note/123456")!

    func testSharedVideoExportAfterRecovery() throws {
        let job = try XCTUnwrap(PendingAlbumSave(page: page, remainingKeys: nil, force: false, fromShare: true))
        let restored = try PendingAlbumSave.decode(JSONEncoder().encode(job))
        XCTAssertTrue(restored.shouldExportVideo(enabled: true, alreadyDownloaded: false))
        XCTAssertFalse(restored.shouldExportVideo(enabled: false, alreadyDownloaded: false))
        XCTAssertFalse(restored.shouldExportVideo(enabled: true, alreadyDownloaded: true))
        let manual = try XCTUnwrap(PendingAlbumSave(page: page, remainingKeys: nil, force: false))
        XCTAssertFalse(manual.shouldExportVideo(enabled: true, alreadyDownloaded: false))
    }

    private func image(_ index: Int, signature: String = "fresh") -> VideoCandidate {
        VideoCandidate(url: URL(string: "https://p3.douyinpic.com/\(index).jpg?signature=\(signature)")!,
                       source: "测试图集", kind: .image, imageIndex: index)
    }

    func testPartialRetryUsesFreshURLWithoutIncludingSuccessfulSibling() throws {
        let old = image(2, signature: "expired")
        let key = AlbumSavePolicy.itemKey(workID: "123456", candidate: old)
        let job = try XCTUnwrap(PendingAlbumSave(page: page, remainingKeys: [key], force: false))
        let fresh = image(2)
        let selected = try job.selectCandidates(from: [image(1), fresh, image(3)], resolvedPage: page)
        XCTAssertEqual(selected.map(\.url), [fresh.url])
        XCTAssertNotEqual(selected.first?.url, old.url)
    }

    func testMissingRequestedItemFailsBeforeReturningAnyPartialBatch() throws {
        let job = try XCTUnwrap(PendingAlbumSave(page: page,
            remainingKeys: ["v1:123456:image:1", "v1:123456:image:2"], force: false))
        XCTAssertThrowsError(try job.selectCandidates(from: [image(1)], resolvedPage: page)) { error in
            guard case PendingAlbumSave.SelectionError.missingItems = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testRetryRejectsRedirectToAnotherValidWork() throws {
        let job = try XCTUnwrap(PendingAlbumSave(page: page, remainingKeys: nil, force: false))
        XCTAssertThrowsError(try job.selectCandidates(from: [image(1)],
            resolvedPage: URL(string: "https://www.douyin.com/note/999999")!))
    }

    func testUnresolvedShareLinkCanResolveToOneTrustedWork() throws {
        let job = try XCTUnwrap(PendingAlbumSave(page: URL(string: "https://v.douyin.com/abc/")!,
            remainingKeys: nil, force: false))
        XCTAssertEqual(try job.selectCandidates(from: [image(2), image(1)], resolvedPage: page).compactMap(\.imageIndex), [1, 2])
        XCTAssertThrowsError(try job.selectCandidates(from: [image(1)],
            resolvedPage: URL(string: "https://example.com/note/123456")!))
    }

    func testMixedVideoRetryDoesNotSelectSamePositionPhoto() throws {
        let clip = VideoCandidate(url: URL(string: "https://v3.douyinvod.com/fresh.mp4")!,
            source: "独立视频", kind: .video, albumIndex: 2)
        let job = try XCTUnwrap(PendingAlbumSave(page: page, remainingKeys: ["v2:123456:video:2"], force: false))
        let selected = try job.selectCandidates(from: [image(1), image(2), clip], resolvedPage: page)
        XCTAssertEqual(selected.count, 1)
        XCTAssertEqual(selected.first?.url, clip.url)
    }

    func testForcedRetryPreservesOnlyUnfinishedSelection() throws {
        let job = try XCTUnwrap(PendingAlbumSave(page: page, remainingKeys: ["v1:123456:image:2"], force: true))
        XCTAssertTrue(job.force)
        XCTAssertEqual(try job.selectCandidates(from: [image(1), image(2)], resolvedPage: page).compactMap(\.imageIndex), [2])
    }

    func testCompletedIntentCannotSelectNewMedia() throws {
        let job = try XCTUnwrap(PendingAlbumSave(page: page, remainingKeys: [], force: true))
        XCTAssertTrue(try job.selectCandidates(from: [image(1)], resolvedPage: page).isEmpty)
    }
}
