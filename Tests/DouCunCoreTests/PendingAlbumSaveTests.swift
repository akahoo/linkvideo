import XCTest
@testable import DouCunCore

final class PendingAlbumSaveTests: XCTestCase {
    private let page = URL(string: "https://www.douyin.com/note/123456")!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let first = "v1:123456:image:1"
    private let second = "v1:123456:image:2"

    func testUnresolvedLinkAndResolvedSelectionHaveDifferentCompletionStates() throws {
        let unresolved = try XCTUnwrap(PendingAlbumSave(page: URL(string: "https://v.douyin.com/abc/")!,
            remainingKeys: nil, force: false, createdAt: now, now: now))
        XCTAssertFalse(unresolved.isComplete)
        let complete = try XCTUnwrap(PendingAlbumSave(page: page, remainingKeys: [], force: false, createdAt: now, now: now))
        XCTAssertTrue(complete.isComplete)
    }

    func testPartialForcedResaveRoundTripsOnlyUnfinishedItems() throws {
        var job = try XCTUnwrap(PendingAlbumSave(page: page, remainingKeys: [first, second], force: true, createdAt: now, now: now))
        job.markProcessed(first)
        job.markProcessed(first)
        let restored = try PendingAlbumSave.decode(JSONEncoder().encode(job), now: now)
        XCTAssertEqual(restored.remainingKeys, [second])
        XCTAssertTrue(restored.force)
        XCTAssertEqual(restored.createdAt, now)
    }

    func testRejectsUnsafeOrUnrelatedWorkAndDuplicateKeys() {
        XCTAssertNil(PendingAlbumSave(page: URL(string: "https://example.com/note/123456")!, remainingKeys: nil, force: false))
        XCTAssertNil(PendingAlbumSave(page: page, remainingKeys: ["v1:999:image:1"], force: false))
        XCTAssertNil(PendingAlbumSave(page: page, remainingKeys: [first, first], force: false))
        XCTAssertNil(PendingAlbumSave(page: page, remainingKeys: ["v1:123456:video:2"], force: false))
        XCTAssertNil(PendingAlbumSave(page: page, remainingKeys: ["v2:123456:image:1"], force: false))
    }

    func testRejectsExpiredFutureAndOversizedPlans() {
        XCTAssertNil(PendingAlbumSave(page: page, remainingKeys: [first], force: false, createdAt: now.addingTimeInterval(-86_401), now: now))
        XCTAssertNil(PendingAlbumSave(page: page, remainingKeys: [first], force: false, createdAt: now.addingTimeInterval(301), now: now))
        XCTAssertNil(PendingAlbumSave(page: page, remainingKeys: (1...101).map { "v1:123456:image:\($0)" }, force: false))
    }

    func testDecodedPlanCannotBypassWorkValidation() throws {
        let data = Data("{\"page\":\"https://www.douyin.com/note/123456\",\"remainingKeys\":[\"v1:999:image:1\"],\"force\":false,\"createdAt\":0}".utf8)
        XCTAssertThrowsError(try PendingAlbumSave.decode(data, now: Date(timeIntervalSinceReferenceDate: 0)))
    }

    func testIndependentVideoAndLiveUpgradeIdentitiesRemainDistinct() throws {
        let keys = ["v1:123456:image:1", "v2:123456:video:2", "v1:123456:video:1"]
        var job = try XCTUnwrap(PendingAlbumSave(page: page, remainingKeys: keys, force: false, createdAt: now, now: now))
        job.markProcessed("v2:123456:video:2")
        XCTAssertEqual(job.remainingKeys, [keys[0], keys[2]])
        job.markProcessed(keys[0]); job.markProcessed(keys[2])
        XCTAssertTrue(job.isComplete)
    }

    func testRetiredSoundtrackTaskResumesAsOneStaticPhoto() throws {
        let old = try XCTUnwrap(PendingAlbumSave(page: page, remainingKeys: ["v3:123456:video:1"], force: true, createdAt: now, now: now))
        let restored = try PendingAlbumSave.decode(JSONEncoder().encode(old), now: now)
        XCTAssertEqual(restored.remainingKeys, [first])
        XCTAssertTrue(restored.force)
        XCTAssertEqual(restored.createdAt, now)
    }

    func testRetiredTaskMigrationCollapsesAnExistingStaticIdentity() throws {
        let old = try XCTUnwrap(PendingAlbumSave(page: page, remainingKeys: [first, "v3:123456:video:1"], force: false, createdAt: now, now: now))
        XCTAssertEqual(try PendingAlbumSave.decode(JSONEncoder().encode(old), now: now).remainingKeys, [first])
    }
}
