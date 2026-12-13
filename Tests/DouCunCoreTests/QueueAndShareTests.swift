import XCTest
@testable import DouCunCore

final class QueueAndShareTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func page(_ id: Int) -> URL { URL(string: "https://www.douyin.com/video/\(id)")! }

    func testBatchExtractionKeepsOnlyTrustedLinksAndDeduplicates() throws {
        let text = "作品 https://v.douyin.com/abc/ https://evil.example/a https://v.douyin.com/abc/\nhttps://www.douyin.com/video/123。"
        XCTAssertEqual(try ShareLink.extractAll(from: text).map(\.absoluteString), ["https://v.douyin.com/abc/", page(123).absoluteString])
        XCTAssertThrowsError(try ShareLink.extractAll(from: "https://evil.example/"))
    }

    func testBatchLimitsNeverSilentlyDropExtraLinks() {
        XCTAssertEqual(try? ShareLink.extractAll(from: (1...50).map { page($0).absoluteString }.joined(separator: "\n")).count, 50)
        XCTAssertThrowsError(try ShareLink.extractAll(from: (1...51).map { page($0).absoluteString }.joined(separator: "\n")))
        XCTAssertThrowsError(try ShareLink.extractAll(from: String(repeating: "x", count: 65_537)))
    }

    func testSameWorkAcrossRoutesIsOneUnfinishedTask() throws {
        var queue = SaveQueue()
        XCTAssertEqual(try queue.enqueue([page(123), URL(string: "https://m.douyin.com/share/video/123?share=one")!], now: now), 1)
        XCTAssertEqual(try queue.enqueue([page(123)], now: now), 0)
    }

    func testFIFOAndSingleRunningTask() throws {
        var queue = SaveQueue()
        try queue.enqueue([page(1), page(2)], now: now)
        let first = try XCTUnwrap(queue.next)
        XCTAssertEqual(first.page, page(1))
        XCTAssertTrue(queue.start(first.id))
        XCTAssertFalse(queue.start(queue.jobs[1].id))
        queue.finish(first.id, state: .completed)
        XCTAssertEqual(queue.next?.page, page(2))
    }

    func testPauseAndFailedTaskRequireExplicitResumeAndRetry() throws {
        var queue = SaveQueue(); try queue.enqueue([page(1)], now: now)
        let id = queue.jobs[0].id
        queue.pause(true); XCTAssertNil(queue.next)
        let restored = try SaveQueue.decode(JSONEncoder().encode(queue), now: now)
        XCTAssertTrue(restored.isPaused)
        queue.pause(false); XCTAssertTrue(queue.start(id))
        queue.finish(id, state: .failed, detail: "HTTP 403")
        XCTAssertNil(queue.next)
        XCTAssertTrue(queue.retry(id)); XCTAssertEqual(queue.next?.id, id)
    }

    func testProcessRestartReturnsRunningWorkToQueueWithoutClaimingSuccess() throws {
        var queue = SaveQueue(); try queue.enqueue([page(1)], now: now)
        XCTAssertTrue(queue.start(queue.jobs[0].id))
        let restored = try SaveQueue.decode(JSONEncoder().encode(queue), now: now)
        XCTAssertEqual(restored.jobs[0].state, .pending)
    }

    func testQueueCapacityFailureIsAtomic() throws {
        var queue = SaveQueue(); try queue.enqueue((1...49).map(page), now: now)
        let before = queue
        XCTAssertThrowsError(try queue.enqueue([page(50), page(51)], now: now))
        XCTAssertEqual(queue, before)
    }

    func testQueuePrunesExpiredTasksAndRejectsTamperedURLs() throws {
        var queue = SaveQueue(); try queue.enqueue([page(1)], now: now)
        let data = try JSONEncoder().encode(queue)
        XCTAssertTrue(try SaveQueue.decode(data, now: now.addingTimeInterval(86_401)).jobs.isEmpty)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var jobs = try XCTUnwrap(object["jobs"] as? [[String: Any]])
        jobs[0]["page"] = "https://evil.example/private"
        object["jobs"] = jobs
        XCTAssertThrowsError(try SaveQueue.decode(JSONSerialization.data(withJSONObject: object), now: now))
    }

    func testFailureDetailsDoNotPersistSignedURLsOrHeaders() throws {
        var queue = SaveQueue(); try queue.enqueue([page(1)], now: now)
        let id = queue.jobs[0].id; XCTAssertTrue(queue.start(id))
        queue.finish(id, state: .failed, detail: "https://v3.douyinvod.com/path?signature=secret\nCookie: secret")
        let encoded = String(decoding: try JSONEncoder().encode(queue), as: UTF8.self)
        XCTAssertFalse(encoded.contains("secret"))
        XCTAssertFalse(encoded.contains("signature="))
    }

    func testOnlyFinishedJobsAreCleared() throws {
        var queue = SaveQueue(); try queue.enqueue([page(1), page(2)], now: now)
        let id = queue.jobs[0].id; XCTAssertTrue(queue.start(id))
        queue.finish(id, state: .completed); queue.clearFinished()
        XCTAssertEqual(queue.jobs.map(\.page), [page(2)])
    }

    func testShareInboxCommitsDistinctBatchesAndAcknowledgesIndividually() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try ShareInbox.write(SharedLinkBatch(pages: [page(1)]), in: folder)
        _ = try ShareInbox.write(SharedLinkBatch(pages: [page(2)]), in: folder)
        XCTAssertEqual(try ShareInbox.pending(in: folder).count, 2)
        try ShareInbox.acknowledge(first, in: folder)
        XCTAssertEqual(try ShareInbox.pending(in: folder).map { $0.1.pages[0] }, [page(2)])
    }

    func testSharedImportCanPersistBeforeAcknowledging() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try ShareInbox.write(SharedLinkBatch(pages: [page(1), page(2)]), in: folder)
        let batch = try XCTUnwrap(ShareInbox.pending(in: folder).first?.1)
        var queue = SaveQueue(); try queue.enqueue(batch.pages)
        let restored = try SaveQueue.decode(JSONEncoder().encode(queue))
        XCTAssertEqual(restored.jobs.count, 2)
        XCTAssertEqual(try ShareInbox.pending(in: folder).count, 1, "Read must not consume the inbox")
        try ShareInbox.acknowledge(file, in: folder)
        XCTAssertTrue(try ShareInbox.pending(in: folder).isEmpty)
    }

    func testShareBatchRejectsStaleAndUntrustedPayloads() throws {
        let batch = try SharedLinkBatch(pages: [page(1)], now: now)
        XCTAssertThrowsError(try SharedLinkBatch.decode(JSONEncoder().encode(batch), now: now.addingTimeInterval(86_401)))
        XCTAssertThrowsError(try SharedLinkBatch(pages: [URL(string: "https://evil.example/clip")!]))
    }

    func testShareInboxRefusesSymlinkAndOutsideAcknowledgement() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("DouCunShareInbox"), withDestinationURL: outside)
        XCTAssertThrowsError(try ShareInbox.write(SharedLinkBatch(pages: [page(1)]), in: root))
        XCTAssertThrowsError(try ShareInbox.acknowledge(outside.appendingPathComponent(UUID().uuidString+".json"), in: outside))
    }

    func testPendingRecoveryKeepsQueueAssociationAndOldRecordsStillDecode() throws {
        let id = UUID()
        let job = try XCTUnwrap(PendingAlbumSave(page: page(1), remainingKeys: ["v1:1:video:1"], force: false, queueID: id, createdAt: now, now: now))
        XCTAssertEqual(try PendingAlbumSave.decode(JSONEncoder().encode(job), now: now).queueID, id)
        let legacy = try XCTUnwrap(PendingAlbumSave(page: page(1), remainingKeys: nil, force: false, createdAt: now, now: now))
        XCTAssertNil(try PendingAlbumSave.decode(JSONEncoder().encode(legacy), now: now).queueID)
    }

    func testUserPauseSurvivesRestartUntilExplicitResume() throws {
        var job = try XCTUnwrap(PendingAlbumSave(page: page(1), remainingKeys: ["v1:1:video:1"], force: true, createdAt: now, now: now))
        job.setUserPaused(true)
        var restored = try PendingAlbumSave.decode(JSONEncoder().encode(job), now: now)
        XCTAssertEqual(restored.pausedByUser, true)
        XCTAssertTrue(restored.force)
        XCTAssertEqual(restored.remainingKeys, ["v1:1:video:1"])
        restored.setUserPaused(false)
        XCTAssertEqual(try PendingAlbumSave.decode(JSONEncoder().encode(restored), now: now).pausedByUser, false)
    }
}
