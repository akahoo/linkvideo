import XCTest
import UniformTypeIdentifiers
@testable import DouCunCore

final class RecentSavesTests: XCTestCase {
    func testRecentStartsBrowsingAndShareShortcutStartsSelecting() {
        var recent = RecentSaves()
        recent.add(work: "live", key: "p", cover: nil, video: false, duration: nil, live: true, assetID: "p")
        XCTAssertFalse(recent.sharingSession().selecting)
        XCTAssertTrue(recent.sharingSession().selection.isEmpty)
        XCTAssertTrue(recent.sharingSession(selecting: true).selecting)
        XCTAssertTrue(recent.sharingSession(selecting: true).selection.isEmpty)
    }

    func testPreviewShareUsesOnlyCurrentMedia() {
        var history = RecentSaves()
        for key in ["video", "live", "photo", "missing"] {
            history.add(work: key, key: key, cover: nil, video: key == "video", duration: nil,
                        live: key == "live", assetID: key == "missing" ? nil : key)
        }
        let entries = history.entries
        for (index, item) in entries.enumerated() {
            let current = ShareSelection.previewMedia(at: index, in: entries)
            XCTAssertEqual(current?.map { $0.id }, item.hasOriginalID ? [item.id] : nil)
            XCTAssertEqual(ShareSelection.Route.files.includesPreviewMotion(item), item.live)
            XCTAssertFalse(ShareSelection.Route.media.includesPreviewMotion(item))
        }
        XCTAssertNil(ShareSelection.previewMedia(at: entries.count, in: entries))
        XCTAssertNil(ShareSelection.previewMedia(at: -1, in: entries))
    }

    func testPreviewTapPausesAndResumesAtCurrentPosition() {
        XCTAssertEqual(PreviewPlayback.tap(playing: true, position: 6, duration: 12), .pause)
        XCTAssertEqual(PreviewPlayback.tap(playing: false, position: 6, duration: 12), .resume)
        XCTAssertEqual(PreviewPlayback.tap(playing: true, position: 11.99, duration: 12), .pause)
    }

    func testPreviewTapReplaysOnlyAtKnownEnd() {
        XCTAssertEqual(PreviewPlayback.tap(playing: false, position: 12, duration: 12), .replay)
        XCTAssertEqual(PreviewPlayback.tap(playing: false, position: 0, duration: 0), .resume)
        XCTAssertEqual(PreviewPlayback.tap(playing: false, position: 2, duration: .nan), .resume)
    }

    func testPreviewSwipePrefersDiagonalExitInAllQuadrants() {
        for y: CGFloat in [-40, 40] {
            for x: CGFloat in [-58, 58] {
                XCTAssertTrue(PreviewSwipe.prefersExit(dx: x, dy: y))
                XCTAssertTrue(PreviewSwipe.shouldDismiss(dx: x, dy: y, velocityY: 0, turning: false))
                XCTAssertFalse(PreviewSwipe.prefersExit(dx: x * 1.01, dy: y))
            }
        }
    }

    func testPreviewSwipeRequiresDistanceOrFastFlickInSameDirection() {
        for sign: CGFloat in [-1, 1] {
            func exits(_ distance: CGFloat, _ velocity: CGFloat) -> Bool {
                PreviewSwipe.shouldDismiss(dx: 20, dy: sign * distance, velocityY: sign * velocity, turning: false)
            }
            XCTAssertFalse(exits(39, 0))
            XCTAssertTrue(exits(40, 0))
            XCTAssertFalse(exits(19, 900))
            XCTAssertFalse(exits(20, 299))
            XCTAssertFalse(exits(20, -450))
            XCTAssertTrue(exits(20, 300))
        }
    }

    func testPreviewSwipeDoesNotInterruptPaging() {
        XCTAssertFalse(PreviewSwipe.prefersExit(dx: 0, dy: 0))
        XCTAssertFalse(PreviewSwipe.prefersExit(dx: -30, dy: 0))
        XCTAssertFalse(PreviewSwipe.shouldDismiss(dx: 110, dy: 70, velocityY: 800, turning: false))
        XCTAssertFalse(PreviewSwipe.shouldDismiss(dx: 50, dy: 110, velocityY: 800, turning: true))
    }

    func testPreviewSwipeRechecksDirectionAtRelease() {
        XCTAssertTrue(PreviewSwipe.prefersExit(dx: 14, dy: 12))
        XCTAssertFalse(PreviewSwipe.shouldDismiss(dx: 120, dy: 50, velocityY: 600, turning: false))
        XCTAssertTrue(PreviewSwipe.shouldDismiss(dx: 50, dy: 41, velocityY: 0, turning: false))
    }

    func testSelectionKeepsUnselectedSibling() {
        var history = RecentSaves()
        for key in ["one","two"] {
            history.add(work: "group", key: key, cover: nil, video: false, duration: nil, live: false, assetID: key)
        }
        history.removeSelected(["group|one"])
        XCTAssertEqual(history.entries.map { $0.id }, ["group|two"])
    }

    func testSelectedAlbumReceiptsIncludeOnlyMatchingPair() {
        let receipts = ["one":"still", "one:clip":"motion", "two":"other"]
        XCTAssertEqual(DownloadRemoval.receiptIDs(keys: ["one"], receipts: receipts), ["still","motion"])
        XCTAssertTrue(DownloadRemoval.receiptIDs(keys: ["unknown"], receipts: receipts).isEmpty)
        var plan = DownloadRemoval.Plan()
        plan.selection = ["one"]
        XCTAssertFalse(plan.message.contains("清空最近保存"))
    }

    func testRemovalRequiresAnExactRecordedIdentifier() {
        let name = UUID().uuidString + ".mp4"
        XCTAssertFalse(DownloadRemoval.eligible(id: "other", created: ["original"], legacy: ["old"], original: name))
        XCTAssertFalse(DownloadRemoval.eligible(id: "", created: [""], legacy: [], original: name))
        XCTAssertTrue(DownloadRemoval.eligible(id: "original", created: ["original"], legacy: [], original: nil))
    }

    func testRemovalRejectsUnverifiedLegacyNames() {
        for name in ["IMG_2345.jpg", "vacation.mp4", "../" + UUID().uuidString + ".jpg", ""] {
            XCTAssertFalse(DownloadRemoval.eligible(id: "old", created: [], legacy: ["old"], original: name))
        }
        XCTAssertTrue(DownloadRemoval.eligible(id: "old", created: [], legacy: ["old"],
                                              original: UUID().uuidString + ".jpg"))
    }

    func testRemovalCountsCacheAndAlbumSeparately() {
        var plan = DownloadRemoval.Plan()
        plan.videos = ["clip", "clip"]
        plan.photos = ["photo", "live"]
        plan.appPhotos = 4
        plan.appVideos = 3
        XCTAssertEqual(plan.ids.count, 3)
        XCTAssertTrue(plan.message.contains("照片 2 张、视频 1 个"))
        XCTAssertTrue(plan.message.contains("照片 4 张、视频 3 个"))
        XCTAssertTrue(plan.message.contains("未导出的内容也会删除"))
    }

    func testSwipeRangeOrderAndReversal() {
        let ids: [String?] = ["a", "b", nil, "d", "e", "f"]
        let initial = ["e", "b"]
        XCTAssertEqual(ShareSelection.swipe(initial, ids: ids, from: 0, to: 5), ["e", "b", "a", "d", "f"])
        XCTAssertEqual(ShareSelection.swipe(initial, ids: ids, from: 5, to: 0), ["e", "b", "f", "d", "a"])
        XCTAssertEqual(ShareSelection.swipe(initial, ids: ids, from: 4, to: 0), [])
        XCTAssertEqual(ShareSelection.swipe(initial, ids: ids, from: 4, to: 3), ["b"])
        XCTAssertEqual(ShareSelection.swipe(initial, ids: ids, from: 2, to: 4), initial)
    }

    func testWeChatKeepsOriginalMoviesUnlessCompatibilityIsRequested() {
        let selection = [true, false, true]
        XCTAssertEqual(selection.map { ShareSelection.Route.media.representation(video: $0) },
                       [.movie, .image, .movie])
        XCTAssertEqual(selection.map { ShareSelection.Route.compatible.representation(video: $0) },
                       [.compatibleMovie, .original, .compatibleMovie])
        for route in [ShareSelection.Route.files, .singleFile] {
            XCTAssertEqual(selection.map { route.representation(video: $0) }, [.original, .original, .original])
            XCTAssertFalse(route.isWeChat)
        }
    }

    func testWeChatOneMovieLoadsSameURLByGenericAndSpecificType() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let payload = Data("test movie bytes".utf8)
        try payload.write(to: url)
        let movie = ShareSelection.ExportedFile(url: url, type: UTType.mpeg4Movie.identifier,
                                                representation: ShareSelection.Route.media.representation(video: true))
        guard case .providers(let items) = ShareSelection.activityItems(for: [movie]) else {
            return XCTFail("Movie sent as a document")
        }
        XCTAssertEqual(items.count, 1)
        let provider = try XCTUnwrap(items.first)
        XCTAssertEqual(provider.suggestedName, url.lastPathComponent)
        XCTAssertEqual(provider.registeredTypeIdentifiers, [UTType.mpeg4Movie.identifier, UTType.movie.identifier])
        for type in [UTType.movie, .mpeg4Movie] {
            let item = try await provider.loadItem(forTypeIdentifier: type.identifier, options: nil)
            let received = try XCTUnwrap(item as? URL)
            XCTAssertEqual(received, url)
            XCTAssertEqual(try Data(contentsOf: received), payload)
        }
    }

    func testWeChatMixedMediaPreservesOrderAndOneProviderPerAsset() {
        let files = [
            ShareSelection.ExportedFile(url: URL(fileURLWithPath: "/batch/3.mov"),
                                        type: "com.apple.quicktime-movie", representation: .movie),
            .init(url: URL(fileURLWithPath: "/batch/1.jpg"), type: "public.jpeg", representation: .image),
            .init(url: URL(fileURLWithPath: "/batch/2.mp4"), type: "public.movie", representation: .movie)
        ]
        guard case .providers(let providers) = ShareSelection.activityItems(for: files) else {
            return XCTFail("Missing media providers")
        }
        XCTAssertEqual(providers.compactMap(\.suggestedName), ["3.mov", "1.jpg", "2.mp4"])
        XCTAssertEqual(providers.map(\.registeredTypeIdentifiers),
                       [["com.apple.quicktime-movie", "public.movie"], ["public.jpeg"], ["public.movie"]])
    }

    func testCompatibleRetryHandsUIKitOnlyTheConvertedFileURL() {
        let movie = ShareSelection.ExportedFile(url: URL(fileURLWithPath: "/batch/DouCun-video-001.mp4"),
                                                type: "public.mpeg-4", representation: .compatibleMovie)
        guard case .fileURLs(let urls) = ShareSelection.activityItems(for: [movie]) else {
            return XCTFail("A custom file provider cannot substitute for the native movie URL")
        }
        XCTAssertEqual(urls, [movie.url])
    }

    func testCompatibleRetryBatchesUseFileURLsInSelectionOrder() {
        let image = ShareSelection.ExportedFile(url: URL(fileURLWithPath: "/batch/1.jpg"),
                                                type: "public.jpeg", representation: .original)
        let first = ShareSelection.ExportedFile(url: URL(fileURLWithPath: "/batch/2.mp4"),
                                                type: "public.mpeg-4", representation: .compatibleMovie)
        let last = ShareSelection.ExportedFile(url: URL(fileURLWithPath: "/batch/3.mp4"),
                                               type: "public.mpeg-4", representation: .compatibleMovie)
        for files in [[image, first], [last, image, first], [last, first]] {
            guard case .fileURLs(let urls) = ShareSelection.activityItems(for: files) else {
                return XCTFail("Use native URLs for every item when a movie is present")
            }
            XCTAssertEqual(urls, files.map(\.url))
        }
    }

    func testImageOnlyMediaAndOriginalFilesKeepTheirOwnRoutes() {
        let url = URL(fileURLWithPath: "/batch/1.jpg")
        let image = ShareSelection.ExportedFile(url: url, type: "public.jpeg", representation: .image)
        let original = ShareSelection.ExportedFile(url: url, type: "public.jpeg", representation: .original)
        guard case .providers(let providers) = ShareSelection.activityItems(for: [image]),
              case .fileURLs(let urls) = ShareSelection.activityItems(for: [original]) else {
            return XCTFail("Changed image sharing")
        }
        XCTAssertEqual(providers.map(\.registeredTypeIdentifiers), [["public.jpeg"]])
        XCTAssertEqual(urls, [url])
    }

    func testHomeGroupsWorksWithoutChangingSelectionItems() {
        var index = RecentSaves()
        for work in ["old", "c", "d", "e", "a", "b"] {
            index.add(work: work, key: "1", cover: nil, video: true, duration: 5, live: false)
        }
        for n in 1...50 {
            index.add(work: "gallery", key: String(n), cover: n == 1 ? nil : Data([UInt8(n)]),
                      video: false, duration: nil, live: false, assetID: String(n), position: n)
        }
        XCTAssertEqual(index.homeCovers.compactMap(\.workID), ["gallery", "b", "a", "e", "d", "c", "old"])
        XCTAssertEqual(index.homeCovers.first?.assetID, "1")
        XCTAssertNil(index.homeCovers.first?.cover)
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

    func testMergeAndHomeLimit() {
        var index = RecentSaves()
        for n in 0...20 {
            index.add(work: String(n), key: "a", cover: nil, video: false, duration: nil, live: false)
        }
        XCTAssertEqual(index.entries.count, 21)
        XCTAssertEqual(index.homeCovers.count, 12)
        XCTAssertEqual(index.homeCovers.last?.workID, "9")
        XCTAssertTrue(index.entries.contains { $0.workID == "0" })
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
        try index.write(to: file)
        XCTAssertEqual(RecentSaves.load(from: file).entries.count, 70)
    }

    func testAlbumDeletionOnlyRemovesBoundPhotoAndItsMotionCache() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = RecentMediaCache(root: root.appendingPathComponent("cache"))
        let photo = root.appendingPathComponent("p.jpg"), motion = root.appendingPathComponent("m.mov")
        try Data([1,2]).write(to: photo)
        try Data([3,4]).write(to: motion)
        let pair = try cache.store(photo, motion: motion, cover: Data([5]))
        let local = try cache.store(photo), video = try cache.store(motion)
        var history = RecentSaves()
        history.add(work: "work", key: "live", cover: nil, video: false, duration: nil, live: true, cache: pair)
        history.add(work: "work", key: "local", cover: nil, video: false, duration: nil, live: false, cache: local)
        history.add(work: "work", key: "movie", cover: nil, video: true, duration: nil, live: false, cache: video)
        let receipts = [pair.primary.name: "asset", video.primary.name: "movie"]
        XCTAssertTrue(history.confirmedPhotoRemovals(receipts: receipts, deleted: ["other"]).isEmpty)
        let remove = history.confirmedPhotoRemovals(receipts: receipts, deleted: ["asset","movie"])
        XCTAssertEqual(remove, ["work|live"])
        history.removeSelected(remove)
        _ = try cache.sweep(keeping: Set(history.entries.flatMap { $0.cache?.names ?? [] }))
        XCTAssertNil(cache.resolve(pair))
        XCTAssertNil(cache.resolve(pair, motion: true))
        XCTAssertNil(cache.poster(pair))
        XCTAssertNotNil(cache.resolve(local))
        XCTAssertNotNil(cache.resolve(video))
        XCTAssertEqual(history.entries.count, 2)
    }

    func testCachePairSurvivesAlbumDeletionAndStagedShareSurvivesClear() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = RecentMediaCache(root: folder.appendingPathComponent("cache"))
        let source = folder.appendingPathComponent("p.jpg"), video = folder.appendingPathComponent("v.mov")
        let share = folder.appendingPathComponent("share.jpg"), index = folder.appendingPathComponent("i.plist")
        try Data([1,2]).write(to: source)
        try Data([3,4,5]).write(to: video)
        let copy = try cache.store(source, motion: video, cover: Data([9]))
        var recent = RecentSaves()
        recent.add(work: "p", key: "1", cover: Data([0]), video: false, duration: nil, live: true, cache: copy)
        try recent.write(to: index)
        recent = RecentSaves.load(from: index)
        try FileManager.default.removeItem(at: source)
        try FileManager.default.removeItem(at: video)
        let selected = try XCTUnwrap(ShareSelection.ordered(["p|1"], in: recent.entries)?.first?.cache)
        XCTAssertEqual(try cache.sweep(keeping: [], removingOnly: ["another.jpg"]), 6)
        XCTAssertEqual(try cache.sweep(keeping: Set(selected.names)), 6)
        XCTAssertEqual(cache.poster(selected), Data([9]))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(cache.resolve(selected, motion: true))), Data([3,4,5]))
        try cache.stage(selected, to: share)
        let clip = folder.appendingPathComponent("share.mov")
        try cache.stage(selected, motion: true, to: clip)
        recent = RecentSaves()
        try recent.write(to: index)
        XCTAssertTrue(RecentSaves.load(from: index).entries.isEmpty)
        XCTAssertEqual(try cache.sweep(keeping: []), 0)
        XCTAssertNil(cache.poster(selected))
        XCTAssertNil(cache.resolve(selected, motion: true))
        XCTAssertNil(cache.resolve(selected))
        XCTAssertThrowsError(try cache.stage(selected, to: source))
        XCTAssertEqual(try Data(contentsOf: share), Data([1,2]))
        XCTAssertEqual(try Data(contentsOf: clip), Data([3,4,5]))
    }

    func testAlbumExportStagesOrderedMixedSelectionAndCleansUpMissingFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = RecentMediaCache(root: dir.appendingPathComponent("media"))
        let photo = dir.appendingPathComponent("p.jpg"), video = dir.appendingPathComponent("v.mov")
        try Data([1]).write(to: photo)
        try Data([2, 3]).write(to: video)
        let pair = try cache.store(photo, motion: video), movie = try cache.store(video)
        var history = RecentSaves()
        history.add(work: "a", key: "p", cover: nil, video: false, duration: nil, live: true, cache: pair)
        history.add(work: "b", key: "v", cover: nil, video: true, duration: 4, live: false, cache: movie)
        let selected = try XCTUnwrap(ShareSelection.ordered(["a|p", "b|v"], in: history.entries))
        let ready = try cache.albumItems(selected, in: dir.appendingPathComponent("ready"))
        XCTAssertEqual(ready.map(\.video), [false,true])
        XCTAssertNil(ready[1].motion)
        try FileManager.default.removeItem(at: XCTUnwrap(cache.resolve(movie)))
        let failed = dir.appendingPathComponent("failed")
        XCTAssertThrowsError(try cache.albumItems(selected, in: failed))
        XCTAssertFalse(FileManager.default.fileExists(atPath: failed.path))
        XCTAssertEqual(try cache.sweep(keeping: []), 0)
        XCTAssertEqual(try Data(contentsOf: ready[0].primary), Data([1]))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(ready[0].motion)), Data([2,3]))
        XCTAssertEqual(try Data(contentsOf: ready[1].primary), Data([2,3]))
    }

    func testExpiryAndSizeUseSaveTimeAndPreserveAlbumIDs() {
        let now = Date()
        var recent = RecentSaves()
        for age in [0, 2, 1] {
            let date = now.addingTimeInterval(-Double(age)*86400)
            let file = RecentMediaCache.File(token: UUID(), ext: "jpg", bytes: 4)
            recent.add(work: String(age), key: "1", cover: Data([0]), video: false, duration: nil, live: false,
                       assetID: "a\(age)", now: date, cache: .init(primary: file, motion: nil, saved: date))
        }
        for days in [7,15,30] {
            var history = recent
            history.expire(days: days, now: now.addingTimeInterval(Double(days-2)*86400))
            XCTAssertEqual(history.entries.compactMap(\.cache).count, 2)
            history.expire(days: days, now: now.addingTimeInterval(Double(days)*86400))
            XCTAssertTrue(history.entries.allSatisfy { $0.cache == nil && $0.cover == nil })
        }
        XCTAssertFalse(recent.expire(days: 15, now: now, maxBytes: 15))
        XCTAssertTrue(recent.expire(days: 15, now: now, maxBytes: 10))
        XCTAssertEqual(recent.entries.filter { $0.cache == nil }.compactMap(\.assetID), ["a2"])
        XCTAssertTrue(recent.expire(days: 15, clear: true))
        XCTAssertEqual(recent.entries.compactMap(\.assetID).count, 3)
    }

    func testSharePickerRefreshKeepsTapOrderAndDoesNotSelectNewDownloads() {
        var history = RecentSaves()
        for key in ["a","b","c"] {
            history.add(work: "album", key: key, cover: nil, video: false, duration: nil, live: false, assetID: key)
        }
        let chosen = ["album|b","album|a"]
        history.add(work: "new", key: "video", cover: nil, video: true, duration: 5, live: false, assetID: "v")
        XCTAssertEqual(history.entries.first?.id, "new|video")
        XCTAssertEqual(history.retainedSelection(chosen), chosen)
        XCTAssertTrue(history.retainedSelection([]).isEmpty)
        history.add(work: "album", key: "b", cover: nil, video: false, duration: nil, live: false)
        XCTAssertEqual(history.retainedSelection(chosen), ["album|a"])
    }

    func testAlbumChecksExistenceBeforeSkippingAndOnlyRestoresDeletedItems() throws {
        let keys = ["photo","movie","live"]
        let receipts = ["photo":"p","movie":"v","live":"pair"]
        let all = AlbumExport.plan(keys: keys, receipts: receipts, present: ["p","v","pair"], fullAccess: true)
        XCTAssertEqual(all.existing, 3)
        XCTAssertTrue(all.missing.isEmpty)
        let partial = AlbumExport.plan(keys: keys, receipts: receipts, present: ["p","pair"], fullAccess: true)
        XCTAssertEqual(partial.existing, 2)
        XCTAssertEqual(partial.missing, [1])
        let limited = AlbumExport.plan(keys: keys, receipts: receipts, present: ["p","pair"], fullAccess: false)
        XCTAssertEqual(limited.unverified, 1)
        XCTAssertTrue(limited.missing.isEmpty)
        let first = AlbumExport.plan(keys: keys + ["movie"], receipts: [:], present: [], fullAccess: true)
        XCTAssertEqual(first.missing, [0,1,2])
    }

    func testAlbumFingerprintUsesFileContentAndBothLiveResources() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.jpg"), b = dir.appendingPathComponent("b.jpg")
        try Data([1,2,3]).write(to: a)
        try Data([1,2,3]).write(to: b)
        let key = try AlbumExport.fingerprint(.init(primary: a, video: false, motion: nil))
        XCTAssertEqual(try AlbumExport.fingerprint(.init(primary: b, video: false, motion: nil)), key)
        let pair = try AlbumExport.fingerprint(.init(primary: a, video: false, motion: b))
        XCTAssertNotEqual(pair, key)
        try Data([1,2,4]).write(to: b)
        XCTAssertNotEqual(try AlbumExport.fingerprint(.init(primary: b, video: false, motion: nil)), key)
        XCTAssertNotEqual(try AlbumExport.fingerprint(.init(primary: a, video: false, motion: b)), pair)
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
    func testSingleVideoSharesSixAttemptsAcrossRefresh() {
        let a = URL(string: "https://v3.douyinvod.com/a.mp4")!
        let b = URL(string: "https://v4.douyinvod.com/b.mp4")!
        let c = URL(string: "https://v5.douyinvod.com/c.mp4")!
        var plan = VideoAttempts([a, a, b])
        XCTAssertEqual(plan.next(), a)
        XCTAssertEqual(plan.next(), b)
        plan.refresh([b, c, a])
        XCTAssertEqual(plan.next(), c)
        for _ in 4...6 { XCTAssertNotNil(plan.next()) }
        XCTAssertNil(plan.next())
        var single = VideoAttempts([a])
        XCTAssertEqual((0..<7).compactMap { _ in single.next() }, Array(repeating: a, count: 6))
    }

    func testConfirmedPlaybackEntryCanIssueAnotherRouteWithoutChangingQuery() {
        let page = URL(string: "https://www.douyin.com/video/123456789")!
        let play = URL(string: "https://aweme.snssdk.com/aweme/v1/play/?video_id=sample_1&sig=a%2Fb")!
        let fresh = URL(string: "https://v3.douyinvod.com/new.mp4")!
        func refresh(_ urls: [URL], attempted: [URL]) -> [URL] {
            VideoDownloadPolicy.refreshedURLs(workID: "123456789", page: page,
                candidates: urls.map { VideoCandidate(url: $0, source: "test") }, attempted: attempted)
        }
        XCTAssertEqual(refresh([play], attempted: [play]), [play])
        XCTAssertEqual(refresh([play, fresh], attempted: [play]), [fresh, play])
        for raw in ["https://aweme.snssdk.com/aweme/v1/play/?video_id=a&video_id=b",
                    "https://aweme.snssdk.com/aweme/v1/play/?video_id=bad%2Fid",
                    "https://other.snssdk.com/aweme/v1/play/?video_id=a",
                    "https://aweme.snssdk.com/aweme/v1/play/?other=a"] {
            let address = URL(string: raw)!
            XCTAssertTrue(refresh([address], attempted: [address]).isEmpty)
        }
    }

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
    func testWeChatFallbackOnlyAfterDismissalWithoutSuccess() {
        for (completed, failed) in [(false, false), (false, true), (true, true), (true, false)] {
            var state = ShareContinuation(id: URL(fileURLWithPath: "/batch"), weChat: true)
            state.finish(completed: completed, failed: failed, index: nil, count: 1)
            XCTAssertFalse(state.offerWeChatFallback)
            state.sheetClosed()
            XCTAssertEqual(state.offerWeChatFallback, !completed || failed)
        }
    }

    func testWeChatFallbackHandlesNoCallbackLateSuccessAndOriginalShare() {
        let id = URL(fileURLWithPath: "/batch")
        var state = ShareContinuation(id: id, weChat: true)
        state.sheetClosed()
        XCTAssertTrue(state.offerWeChatFallback)
        state.finish(completed: true, failed: false, index: nil, count: 1)
        XCTAssertFalse(state.offerWeChatFallback)
        var original = ShareContinuation(id: id)
        original.sheetClosed()
        XCTAssertFalse(original.offerWeChatFallback)
    }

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
    func testFirstSlotWinsRegardlessOfTypeAndCompletionOrder() {
        for first in ["photo", "live", "video"] {
            var recent = RecentSaves()
            for (slot, kind) in [(3,"video"), (1,first), (2,"live")] {
                recent.add(work: "album", key: String(slot), cover: Data([UInt8(slot)]),
                           video: kind == "video", duration: nil, live: kind == "live",
                           assetID: String(slot), position: slot)
            }
            XCTAssertEqual(recent.homeCovers.first?.id, "album|1")
            XCTAssertEqual(recent.homeCovers.first?.id, recent.entries.first?.id)
            XCTAssertEqual(recent.entries.compactMap { $0.position }, [1,2,3])
        }
    }

    func testMixedHomePreviewKeepsFirstSourceSlotWithoutReorderingSelection() throws {
        var recent = RecentSaves()
        for i in 1...4 {
            recent.add(work: "mix", key: "k\(i)", cover: Data([UInt8(i)]), video: i >= 3,
                       duration: nil, live: i == 2, assetID: i == 3 ? nil : "a\(i)", position: i)
        }
        recent.add(work: "other", key: "b", cover: nil, video: true, duration: 8, live: false, assetID: "b")
        let cover = try XCTUnwrap(recent.homeCovers.last)
        XCTAssertEqual(cover.assetID, "a1")
        XCTAssertEqual(cover.cover, Data([1]))
        XCTAssertEqual(cover.keys.count, 4)
        XCTAssertEqual(recent.sharingSession(for: cover).selection, ["mix|k1","mix|k2","mix|k4"])
    }
}

extension RecentSavesTests {
    func testScrubbingPreviewsWhileHeldAndKeepsOnlyLatestTarget() {
        var scrub = PreviewScrub()
        scrub.begin(playing: true)
        scrub.update(2, duration: 10)
        XCTAssertEqual(scrub.takeTarget(), 2)
        XCTAssertFalse(scrub.finish())
        scrub.update(7, duration: 10)
        scrub.update(4, duration: 10)
        scrub.end()
        XCTAssertFalse(scrub.finish())
        XCTAssertEqual(scrub.takeTarget(), 4)
        XCTAssertTrue(scrub.finish())
        XCTAssertFalse(scrub.active)
    }

    func testPausedScrubStopsInsideFinalFrame() {
        var scrub = PreviewScrub()
        scrub.begin(playing: false)
        scrub.update(10, duration: 10)
        scrub.end()
        XCTAssertEqual(scrub.takeTarget(), 9.999)
        XCTAssertFalse(scrub.finish())
        XCTAssertFalse(scrub.active)
    }

    func testPreviewControlsExcludeLiveAndDetachedMotionButKeepMovies() {
        var entry = RecentSaves.Entry(id: "album|v2:123:video:1", date: Date(), video: true)
        XCTAssertTrue(entry.showsPreviewControls)
        entry.live = true
        XCTAssertFalse(entry.showsPreviewControls)
        let clip = RecentSaves.Entry(id: "album|v1:123:image:1", date: Date(), video: true)
        XCTAssertFalse(clip.showsPreviewControls)
        XCTAssertFalse(RecentSaves.Entry(id: "photo", date: Date()).showsPreviewControls)
    }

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

final class MotionRecoveryTests: XCTestCase {
    func testSeparateFailureCategories() {
        for tag in ["网页动态检测未完成", "动态片段下载失败", "实况转码失败", "实况配对校验失败", "实况缓存失败"] {
            XCTAssertEqual(FailureLog.classify([tag], permission: false, live: true), tag)
        }
    }
}

extension MotionRecoveryTests {
    func testBothOriginalsRemainExportableUntilUpgrade() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let still = folder.appendingPathComponent("a.jpg")
        let clip = folder.appendingPathComponent("a.mp4")
        try Data([1,2]).write(to: still)
        try Data([3,4,5]).write(to: clip)
        let cache = RecentMediaCache(root: folder.appendingPathComponent("cache"))
        let copy = try cache.store(still, motion: clip)
        var history = RecentSaves()
        for _ in 0..<2 {
            history.add(work: "w", key: "p", cover: nil, video: false, duration: nil, live: false, cache: copy)
        }
        XCTAssertEqual(history.homeCovers.first?.id, "w|p")
        XCTAssertEqual(history.entries.map { $0.id }, ["w|p", "w|p:motion-original"])
        XCTAssertFalse(history.entries[1].showsPreviewControls)
        let legacy = folder.appendingPathComponent("old.plist")
        let old = ["entries": Array(history.entries.reversed())]
        try PropertyListEncoder().encode(old).write(to: legacy)
        XCTAssertEqual(RecentSaves.load(from: legacy).entries.first?.id, "w|p")
        let files = try cache.albumItems(history.entries, in: folder.appendingPathComponent("stage"))
        XCTAssertEqual(files.count, 2)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.first { $0.video }).primary), Data([3,4,5]))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.first { !$0.video }).primary), Data([1,2]))
        history.add(work: "w", key: "p", cover: nil, video: false, duration: nil, live: true, cache: copy)
        XCTAssertEqual(history.entries.count, 1)
        XCTAssertTrue(history.entries[0].live)
    }
}
