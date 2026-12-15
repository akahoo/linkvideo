import XCTest
@testable import DouCunCore

final class RecentSavesTests: XCTestCase {
    func testHomeSummarizesThreeWorksWithoutChangingSelectionItems() {
        var index = RecentSaves()
        for work in ["old", "a", "b"] {
            index.add(work: work, key: "1", cover: nil, video: true, duration: 5, live: false)
        }
        for n in 1...50 {
            index.add(work: "gallery", key: String(n), cover: n == 1 ? nil : Data([UInt8(n)]),
                      video: false, duration: nil, live: false, assetID: String(n), position: n)
        }
        XCTAssertEqual(index.homeCovers.compactMap(\.workID), ["gallery", "b", "a"])
        XCTAssertEqual(index.homeCovers.first?.cover, Data([2]))
        XCTAssertEqual(index.homeCovers.first?.keys.count, 50)
        XCTAssertEqual(index.entries.count, 53)
        XCTAssertEqual(index.entries.compactMap(\.assetID), (1...50).map(String.init))
        XCTAssertTrue(index.entries.allSatisfy { $0.keys.count == 1 })
    }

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

extension RecentSavesTests {
    func testShareAllSelectedAssetsInTapOrder() {
        var index = RecentSaves()
        for i in 1...50 {
            index.add(work: "album", key: String(i), cover: nil, video: i == 5, duration: nil,
                      live: i == 6, assetID: "photo-\(i)", position: i)
        }
        let reverse = index.entries.reversed().map(\.id)
        XCTAssertEqual(ShareSelection.assetIDs(reverse, in: index.entries), (1...50).reversed().map { "photo-\($0)" })
        XCTAssertEqual(ShareSelection.assetIDs(Array(reverse.prefix(3)), in: index.entries), ["photo-50","photo-49","photo-48"])
    }

    func testShareCannotSilentlyDropAnUnavailablePhoto() {
        var index = RecentSaves()
        index.add(work: "w", key: "1", cover: nil, video: false, duration: nil, live: false, assetID: "asset")
        index.add(work: "w", key: "2", cover: nil, video: false, duration: nil, live: false)
        for keys in [[], ["w|1","missing"], ["w|1","w|2"], ["w|1","w|1"]] {
            XCTAssertNil(ShareSelection.assetIDs(keys, in: index.entries))
        }
        XCTAssertEqual(ShareSelection.assetIDs(["w|1"], in: index.entries), ["asset"])
    }
}
