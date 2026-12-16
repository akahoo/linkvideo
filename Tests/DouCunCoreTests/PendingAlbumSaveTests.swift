import XCTest
@testable import DouCunCore

final class PendingAlbumSaveTests: XCTestCase {
    func testRepeatedForegroundCopiesQueueInOrderAndCanRetryFailedPage() throws {
        let a = URL(string: "https://v.douyin.com/First/")!
        let b = URL(string: "https://v.douyin.com/Second/")!
        let c = URL(string: "https://www.douyin.com/video/1234567890123456789")!
        var q = DownloadQueue()
        XCTAssertFalse(q.offer(a, active: [a]))
        XCTAssertTrue(q.offer(b, active: [a]))
        XCTAssertFalse(q.offer(URL(string: "https://v.douyin.com/Second/?x=2")!))
        XCTAssertTrue(q.offer(c))
        XCTAssertFalse(q.offer(URL(string: "https://www.iesdouyin.com/share/video/1234567890123456789/")!))
        XCTAssertFalse(q.offer(URL(string: "https://example.org/video/1234567890123456789")!))
        XCTAssertEqual(q.waiting, [b,c])
        q.record(a, failure: true)
        q.retryFailures()
        XCTAssertEqual(q.waiting, [b,c,a])
        q.remove(c)
        XCTAssertEqual(q.waiting, [b,a])
        q.clearWaiting()
        XCTAssertTrue(q.waiting.isEmpty && q.failed.isEmpty)
    }

    func testDifferentSharesOfSameConfirmedWorkUseOneFailureAndSuccessClearsIt() throws {
        let work = URL(string: "https://www.douyin.com/video/1234567890123456789")!
        let a = URL(string: "https://v.douyin.com/Alpha/")!
        let b = URL(string: "https://v.douyin.com/Beta/")!
        let other = URL(string: "https://v.douyin.com/Other/")!
        var q = DownloadQueue()
        q.record(other, failure: true)
        q.record(a, failure: true, resolved: work)
        q.record(b, failure: true, resolved: work)
        XCTAssertEqual(q.failed, [other, work])
        q.record(a, failure: false, resolved: work)
        XCTAssertEqual(q.failed, [other])
    }

    func testQueueRestartsWithoutReplayingCheckpointOrLosingPendingLinks() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let b = URL(string: "https://v.douyin.com/b/")!, c = URL(string: "https://v.douyin.com/c/")!
        var q = DownloadQueue()
        q.offer(page)
        q.offer(b)
        q.record(c, failure: true)
        try q.write(to: file)
        var restored = try DownloadQueue.load(from: file, active: [page])
        XCTAssertEqual(restored.waiting, [b])
        XCTAssertEqual(restored.failed, [c])
        XCTAssertTrue(restored.offer(c))
        XCTAssertEqual(restored.waiting, [b,c])
        XCTAssertTrue(restored.failed.isEmpty)
    }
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
