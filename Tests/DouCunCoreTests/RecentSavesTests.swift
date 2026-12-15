import XCTest
@testable import DouCunCore

final class RecentSavesTests: XCTestCase {
    func testMergeAndLimit() {
        var index = RecentSaves()
        for n in 0...20 {
            index.add(work: String(n), key: "a", cover: nil, video: false, duration: nil, live: false)
        }
        XCTAssertEqual(index.entries.count, 20)
        XCTAssertFalse(index.entries.contains { $0.id == "0" })
        for key in ["b","b"] {
            index.add(work: "1", key: key, cover: Data([3]), video: false, duration: nil, live: true)
        }
        XCTAssertEqual(index.entries.first?.id, "1")
        XCTAssertEqual(index.entries.first?.keys.count, 2)
        XCTAssertEqual(index.entries.first?.live, true)
        XCTAssertEqual(index.entries.first?.cover, Data([3]))
    }

    func testPersistenceAndRemoval() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var index = RecentSaves()
        try Data([1]).write(to: file)
        XCTAssertTrue(RecentSaves.load(from: file).entries.isEmpty)
        index.add(work: "w", key: "a", cover: nil, video: true, duration: 70, live: false)
        try index.write(to: file)
        XCTAssertEqual(RecentSaves.load(from: file).entries.first?.duration, 70)
        try RecentSaves().write(to: file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}
