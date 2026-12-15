import XCTest
@testable import DouCunCore

final class RecentSavesTests: XCTestCase {
    func testMergeAndLimit() {
        var index = RecentSaves()
        for n in 0...20 {
            index.add(work: String(n), key: "a", cover: nil, video: false, duration: nil, live: false)
        }
        XCTAssertEqual(index.entries.count, 20)
        XCTAssertFalse(index.entries.contains { $0.workID == "0" })
        for key in ["b","b"] {
            index.add(work: "1", key: key, cover: Data([3]), video: false, duration: nil, live: true)
        }
        XCTAssertEqual(index.entries.filter { $0.workID == "1" }.count, 2)
        XCTAssertEqual(index.entries.first { $0.keys == ["b"] }?.live, true)
        XCTAssertEqual(index.entries.first { $0.keys == ["b"] }?.cover, Data([3]))
    }

    func testGalleryPersistsEveryAssetAndReplacesOnlyResavedPosition() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var index = RecentSaves()
        for i in (1...50).reversed() {
            index.add(work: "w", key: String(i), cover: Data([UInt8(i)]), video: i == 4,
                      duration: i == 4 ? 6 : nil, live: false, assetID: "asset-\(i)", position: i)
        }
        index.add(work: "w", key: "3", cover: nil, video: false, duration: nil, live: true, assetID: "new", position: 3)
        try index.write(to: file)
        let items = RecentSaves.load(from: file).entries
        XCTAssertEqual(items.compactMap(\.position), Array(1...50))
        XCTAssertEqual(Set(items.map(\.id)).count, 50)
        XCTAssertEqual(items.dropFirst(2).first?.assetID, "new")
        XCTAssertEqual(items.dropFirst(3).first?.duration, 6)
        XCTAssertEqual(items.last?.cover, Data([50]))
        for i in 1...20 { index.add(work: String(i), key: "1", cover: nil, video: false, duration: nil, live: false) }
        XCTAssertFalse(index.entries.contains { $0.workID == "w" })
    }

    func testLegacyCoverHasNoGuessedPhotoIdentifier() throws {
        let old: [String: Any] = ["entries": [["id":"42", "keys":["a","b"], "date":Date(), "live":false, "video":false]]]
        let data = try PropertyListSerialization.data(fromPropertyList: old, format: .binary, options: 0)
        var index = try PropertyListDecoder().decode(RecentSaves.self, from: data)
        XCTAssertNil(index.entries.first?.assetID)
        index.add(work: "42", key: "a", cover: nil, video: false, duration: nil, live: false, assetID: "saved")
        XCTAssertEqual(index.entries.map(\.assetID), ["saved"])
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
