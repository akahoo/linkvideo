import XCTest
@testable import DouCunCore

final class RecentSavesTests: XCTestCase {
    func testSingleMovieUsesNativeURLWithoutChangingOtherShareRoutes() {
        XCTAssertFalse(ShareSelection.useProviders(media: true, images: [false]))
        XCTAssertTrue(ShareSelection.useProviders(media: true, images: [true]))
        XCTAssertTrue(ShareSelection.useProviders(media: true, images: [true, true]))
        XCTAssertTrue(ShareSelection.useProviders(media: true, images: [true, false]))
        XCTAssertTrue(ShareSelection.useProviders(media: true, images: [false, false]))
        XCTAssertFalse(ShareSelection.useProviders(media: false, images: [true, false]))
    }

    func testHomeSummarizesSixWorksWithoutChangingSelectionItems() {
        var index = RecentSaves()
        for work in ["old", "c", "d", "e", "a", "b"] {
            index.add(work: work, key: "1", cover: nil, video: true, duration: 5, live: false)
        }
        for n in 1...50 {
            index.add(work: "gallery", key: String(n), cover: n == 1 ? nil : Data([UInt8(n)]),
                      video: false, duration: nil, live: false, assetID: String(n), position: n)
        }
        XCTAssertEqual(index.homeCovers.compactMap(\.workID), ["gallery", "b", "a", "e", "d", "c"])
        XCTAssertEqual(index.homeCovers.first?.cover, Data([2]))
        XCTAssertEqual(index.homeCovers.first?.keys.count, 50)
        XCTAssertEqual(index.entries.count, 56)
        XCTAssertEqual(index.entries.compactMap(\.assetID), (1...50).map(String.init))
        XCTAssertTrue(index.entries.allSatisfy { $0.keys.count == 1 })
    }

    func testCoverSelectsWholeWorkInOrderAndHeaderStartsEmpty() {
        var index = RecentSaves()
        for i in [3, 1, 2] {
            index.add(work: "a", key: String(i), cover: i == 2 ? Data([1]) : nil, video: i == 3, duration: nil,
                      live: false, assetID: "asset-\(i)", position: i)
        }
        for n in 1...5 {
            index.add(work: String(n), key: "1", cover: nil, video: true, duration: nil, live: false, assetID: "v\(n)")
        }
        let session = index.sharingSession(for: index.homeCovers.last)
        XCTAssertEqual(session.selection, ["a|1","a|2","a|3"])
        XCTAssertEqual(session.focusIndex, 5)
        XCTAssertEqual(index.sharingSession(for: index.homeCovers.first).selection, ["5|1"])
        XCTAssertTrue(index.sharingSession().selection.isEmpty)
        XCTAssertNil(index.sharingSession().focusIndex)
        XCTAssertEqual(session.entries.count, 8)
    }

    func testNoPreselectionOfMissingOriginals() {
        var index = RecentSaves()
        index.add(work: "work", key: "1", cover: nil, video: false, duration: nil, live: false)
        index.add(work: "work", key: "2", cover: nil, video: false, duration: nil, live: false, assetID: "asset")
        XCTAssertEqual(index.sharingSession(for: index.homeCovers.first).selection, ["work|2"])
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

final class RefreshedVideoTests: XCTestCase {
    func testRefreshKeepsOnlyUntriedTrustedAddressesOfSameVideo() throws {
        let old = URL(string: "https://v3.douyinvod.com/a.mp4?sig=1")!
        let new = URL(string: "https://v5.douyinvod.com/b.mp4?sig=2")!
        let bad = URL(string: "https://unknown.example/ignored.mp4")!
        let page = URL(string: "https://www.douyin.com/video/123456789")!
        let clip = VideoCandidate(url: old, source: "test", alternativeURLs: [new, bad, new])
        XCTAssertEqual(VideoDownloadPolicy.refreshedURLs(workID: "123456789", page: page, candidates: [clip], attempted: [old]), [new])
        XCTAssertEqual(VideoDownloadPolicy.refreshedURLs(workID: "987654321", page: page, candidates: [clip], attempted: [old]), [])
        XCTAssertTrue(VideoDownloadPolicy.refreshedURLs(workID: "123456789", page: page, candidates: [clip], attempted: [old,new]).isEmpty)
        let indexed = VideoCandidate(url: new, source: "test", albumIndex: 2)
        XCTAssertTrue(VideoDownloadPolicy.refreshedURLs(workID: "123456789", page: page, candidates: [indexed], attempted: [old]).isEmpty)
    }
}

final class ShareContinuationTests: XCTestCase {
    func testPromptOnceAfterForegroundAndDismissal() {
        var state = ShareContinuation(id: URL(fileURLWithPath: "/batch"))
        state.finish(completed: true, failed: false, index: 0, count: 2)
        XCTAssertNil(state.takeNext(active: true))
        state.sheetClosed()
        XCTAssertNil(state.takeNext(active: false))
        XCTAssertEqual(state.takeNext(active: true), 1)
        XCTAssertNil(state.takeNext(active: true))
    }

    func testLateCompletionAfterDismissal() {
        var state = ShareContinuation(id: URL(fileURLWithPath: "/batch"))
        state.sheetClosed()
        XCTAssertNil(state.takeNext(active: true))
        state.finish(completed: true, failed: false, index: 1, count: 4)
        XCTAssertEqual(state.takeNext(active: true), 2)
    }

    func testNoPromptForCancelFailureBatchOrLast() {
        for (completed, failed, index) in [(false, false, 0), (true, true, 0), (true, false, nil), (true, false, 1)] as [(Bool, Bool, Int?)] {
            var state = ShareContinuation(id: URL(fileURLWithPath: "/batch"))
            state.finish(completed: completed, failed: failed, index: index, count: 2)
            state.sheetClosed()
            XCTAssertNil(state.takeNext(active: true))
        }
    }
}

extension RecentSavesTests {
    func testTapMixedCoverThenToggleAndReselectInOrder() throws {
        var recent = RecentSaves()
        for i in 1...5 {
            recent.add(work: "mix", key: "\(i)", cover: Data([UInt8(i)]), video: i == 2 || i == 5,
                       duration: nil, live: false, assetID: "item-\(i)", position: i)
        }
        let session = recent.sharingSession(for: try XCTUnwrap(recent.homeCovers.first))
        var selection = session.selection
        XCTAssertEqual(selection.count, 5)
        let video = session.entries[1]
        ShareSelection.toggle(video, in: &selection)
        ShareSelection.toggle(session.entries[0], in: &selection)
        ShareSelection.toggle(video, in: &selection)
        XCTAssertEqual(ShareSelection.assetIDs(selection, in: session.entries), ["item-3","item-4","item-5","item-2"])
        XCTAssertTrue(recent.sharingSession().selection.isEmpty)
    }

    func testEmptyPickerTogglesAndSkipsMissingIDs() {
        var recent = RecentSaves()
        for (i, id) in ["photo", "movie", "", nil].enumerated() {
            recent.add(work: "mix", key: "\(i)", cover: nil, video: i == 1, duration: nil,
                       live: false, assetID: id, position: i)
        }
        let session = recent.sharingSession()
        var selection = session.selection
        for item in session.entries { ShareSelection.toggle(item, in: &selection) }
        XCTAssertEqual(ShareSelection.assetIDs(selection, in: session.entries), ["photo","movie"])
        for item in session.entries { ShareSelection.toggle(item, in: &selection) }
        XCTAssertTrue(selection.isEmpty)
    }
}

extension RecentSavesTests {
    func testMixedHomePreviewUsesVideoFromSameWorkWithoutReorderingSelection() throws {
        var recent = RecentSaves()
        for i in 1...4 {
            recent.add(work: "mix", key: "k\(i)", cover: Data([UInt8(i)]), video: i >= 3,
                       duration: nil, live: i == 2, assetID: i == 3 ? nil : "a\(i)", position: i)
        }
        recent.add(work: "other", key: "b", cover: nil, video: true, duration: 8, live: false, assetID: "b")
        let cover = try XCTUnwrap(recent.homeCovers.last)
        XCTAssertEqual(cover.assetID, "a4")
        XCTAssertEqual(cover.cover, Data([4]))
        XCTAssertEqual(cover.keys.count, 4)
        XCTAssertEqual(recent.sharingSession(for: cover).selection, ["mix|k1","mix|k2","mix|k4"])
    }
}

extension RecentSavesTests {
    func testVideoPreviewRecognizesLegacyDurationAndVideoKey() {
        var entry = RecentSaves.Entry(id: "test", assetID: "asset", date: Date())
        XCTAssertFalse(entry.isVideo)
        entry.duration = 5
        XCTAssertTrue(entry.isVideo)
        entry.duration = nil
        entry.keys = ["v2:123456789:video:2"]
        XCTAssertTrue(entry.isVideo)
        entry.keys.insert("v1:123456789:image:1")
        XCTAssertFalse(entry.isVideo)
    }
}
