import XCTest
@testable import DouCunCore

final class SingleShareTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func page(_ id: Int) -> URL { URL(string: "https://www.douyin.com/video/\(id)")! }

    func testSingleLinkOnly() throws {
        let link = page(1).absoluteString
        XCTAssertEqual(try ShareLink.extract(from: link + " " + link), page(1))
        XCTAssertThrowsError(try ShareLink.extract(from: link + " " + page(2).absoluteString)) {
            guard case DouCunError.tooManyLinks = $0 else { return XCTFail("wrong error") }
        }
        XCTAssertThrowsError(try SharedLinkBatch(pages: [page(1), page(2)]))
    }

    func testInboxKeepsConsecutiveSharesInOrder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try ShareInbox.write(SharedLinkBatch(pages: [page(1)]), in: folder)
        let second = try ShareInbox.write(SharedLinkBatch(pages: [page(2)], now: Date().addingTimeInterval(1)), in: folder)
        XCTAssertEqual(try ShareInbox.pending(in: folder).flatMap { $0.1.pages }, [page(1),page(2)])
        try ShareInbox.acknowledge(file, in: folder)
        XCTAssertEqual(try ShareInbox.pending(in: folder).first?.1.pages, [page(2)])
        try ShareInbox.acknowledge(second, in: folder)
        XCTAssertTrue(try ShareInbox.pending(in: folder).isEmpty)
        _ = try ShareInbox.write(SharedLinkBatch(pages: [page(2)]), in: folder)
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
