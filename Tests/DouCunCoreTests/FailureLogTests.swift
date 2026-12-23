import XCTest
@testable import DouCunCore

final class FailureLogTests: XCTestCase {
    func testTraceDropsQueryCredentialsAndErrorMessages() throws {
        let entry = try XCTUnwrap(URL(string: "https://aweme.snssdk.com/aweme/v1/play/?line=1&video_id=PRIVATE&sig=SECRET"))
        XCTAssertEqual(FailureLog.Trace.route(entry), "aweme.snssdk.com 线路1")
        XCTAssertEqual(FailureLog.Trace.code(DouCunError.http(403)), "HTTP 403")
        let error = NSError(domain: "SECRET", code: 23, userInfo: [NSLocalizedDescriptionKey:"Cookie=PRIVATE"])
        XCTAssertEqual(FailureLog.Trace.code(error), "其他错误 23")
        XCTAssertEqual(FailureLog.Trace.route(try XCTUnwrap(URL(string: "https://a:secret@v3.douyinvod.com/s"))), "未知地址")
    }

    func testGroupKeepsOnlyLatestBoundedTraceWithoutSplittingCounts() throws {
        var log = FailureLog(), trace = FailureLog.Trace()
        trace.failure("上次失败")
        log.record(sample(1), trace: trace)
        trace = FailureLog.Trace()
        for n in 1...20 { trace.page("检测 \(n)"); trace.failure("尝试 \(n)") }
        log.record(sample(1), trace: trace)
        XCTAssertEqual(log.groups.count, 1)
        XCTAssertEqual(log.groups.first?.count, 2)
        XCTAssertEqual(log.groups.first?.details?.count, 17)
        XCTAssertFalse(log.report.contains("上次失败"))
        XCTAssertTrue(log.report.contains("尝试 20"))
        XCTAssertEqual(try JSONDecoder().decode(FailureLog.self, from: JSONEncoder().encode(log)), log)
    }

    func testOneWriterCoalescesConcurrentErrorsAndRetriesWithoutAnotherTap() {
        var export = FailureExport()
        export.request()
        XCTAssertTrue(export.begin())
        export.request()
        export.request()
        XCTAssertFalse(export.begin())
        XCTAssertEqual(export.finish(success: true), .now)
        for seconds: UInt64 in [3, 15, 60] {
            XCTAssertTrue(export.begin())
            XCTAssertEqual(export.finish(success: false), .after(seconds))
        }
        XCTAssertTrue(export.begin())
        XCTAssertEqual(export.finish(success: false), .foreground)
        XCTAssertTrue(export.pending)
        export.request()
        XCTAssertTrue(export.begin())
        XCTAssertEqual(export.finish(success: true), .idle)
        XCTAssertFalse(export.pending)
        XCTAssertFalse(export.begin())
    }

    func testRedirectFieldsDoNotIncludeRequestPathsOrCredentials() throws {
        let origin = URL(string: "https://v3.douyinvod.com/file?token=SECRET")
        let target = URL(string: "https://edge.example/path?signature=SECRET")
        let route = try XCTUnwrap(FailureLog.Redirect(from: origin, to: target, hop: 2, refreshed: true))
        var issue = sample(0)
        issue.redirect = route
        var log = FailureLog()
        log.record(issue)
        XCTAssertTrue(log.report.contains("刷新后第 2 次跳转 v3.douyinvod.com → edge.example"))
        XCTAssertFalse(log.report.contains("SECRET"))
        XCTAssertNil(FailureLog.Redirect(from: origin, to: URL(string: "https://user:secret@edge.example/x"), hop: 1, refreshed: false))
        XCTAssertNil(FailureLog.Redirect(from: origin, to: URL(string: "https://127.0.0.1/"), hop: 1, refreshed: false))
    }

    func testOldQueueCollapsesOnlyConfirmedSharesUsingLocalJournal() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let work = URL(string: "https://www.douyin.com/video/1234567890123456789")!
        var log = FailureLog(), queue = DownloadQueue()
        for code in ["First", "Second", "Third", "Fourth"] {
            let short = URL(string: "https://v.douyin.com/\(code)/")!
            log.record(sample(0), page: work, input: short)
            queue.record(short, failure: true)
        }
        queue.record(work, failure: true)
        try queue.write(to: file)
        XCTAssertEqual(try DownloadQueue.load(from: file, active: [], history: log).failed, [work])
        XCTAssertEqual(try DownloadQueue.load(from: file, active: []).failed.count, 5)
    }

    func testWorkLinksKeepFailuresSeparateAndPersist() throws {
        var log = FailureLog()
        let original = URL(string: "https://v.douyin.com/Mock-X_3/?trace=PRIVATE")
        let first = URL(string: "https://www.iesdouyin.com/share/video/1234567890123456789/?mid=1&signature=SECRET#fragment")
        let next = URL(string: "https://www.douyin.com/note/1234567890123456790?token=HIDDEN")
        log.record(sample(1), page: first, input: original)
        log.record(sample(1), page: next)
        log.record(sample(1), page: first, input: original)
        XCTAssertEqual(log.groups.map(\.count), [2,1])
        XCTAssertTrue(log.report.contains("https://v.douyin.com/Mock-X_3/"))
        XCTAssertTrue(log.report.contains("https://www.douyin.com/video/1234567890123456789"))
        XCTAssertTrue(log.report.contains("https://www.douyin.com/note/1234567890123456790"))
        let data = try JSONEncoder().encode(log)
        XCTAssertEqual(try JSONDecoder().decode(FailureLog.self, from: data), log)
        for value in ["PRIVATE","SECRET","HIDDEN","fragment","mid="] {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(value))
            XCTAssertFalse(log.report.contains(value))
        }
    }
    func testOnlyShareOrWorkIdentifiersCanEnterReport() {
        var log = FailureLog()
        for raw in ["https://v.douyin.com/a/b","https://x.douyinvod.com/video/1234567890123",
                    "https://www.douyin.com/user/1234567890123","https://v.douyin.com/abc%0Adef",
                    "https://www.douyin.com/?modal_id=1234567890123&modal_id=1234567890124",
                    "https://user@v.douyin.com/ABC/", "https://www.douyin.com.evil.example/video/1234567890123"] {
            log.record(sample(1), page: URL(string: raw))
        }
        XCTAssertFalse(log.report.contains("https://"))
        log.record(sample(1), input: URL(string: "https://v.douyin.com/Fallback/?a=b"))
        XCTAssertTrue(log.report.contains("作品链接 https://v.douyin.com/Fallback/"))
        log.record(sample(1), page: URL(string: "https://www.douyin.com/?modal_id=1234567890123&foo=bar"))
        XCTAssertTrue(log.report.contains("https://www.douyin.com/video/1234567890123"))
        log.record(sample(1), page: URL(string: "https://www.douyin.com/slides/1234567890123"))
        XCTAssertTrue(log.report.contains("https://www.douyin.com/slides/1234567890123"))
    }
    func testPreLinkJournalDecodesWithoutInheritingNewWork() throws {
        let old = #"{"groups":[{"issue":{"build":"20","system":"18","stage":"下载","reason":"HTTP 403","web":false,"images":1,"videos":1,"failed":1},"count":3,"last":1000}]}"#
        var log = try JSONDecoder().decode(FailureLog.self, from: Data(old.utf8))
        log.record(sample(1), page: URL(string: "https://v.douyin.com/New/"), now: Date(timeIntervalSinceReferenceDate: 1001))
        XCTAssertEqual(log.groups.map(\.count), [1,3])
        XCTAssertEqual(log.report.components(separatedBy: "https://").count, 2)
    }
    func testSanitizedRedirectCategory() {
        let category = MediaRedirectPolicy.UnsafeCategory.classify(URL(string: "http://v3.douyinvod.com:8080/a"))
        XCTAssertEqual(FailureLog.classify(["unsafeDestination:" + category.rawValue + " ?signature=secret"], permission: false, live: false), "跳转拒绝 unsafeDestination:port")
    }
    func sample(_ n: Int) -> FailureLog.Signature {
        .init(build: "20", system: "18", stage: "下载", reason: "HTTP 403", web: false, images: n, videos: 1, failed: 1)
    }
    func testMergeAndPersistence() throws {
        var log = FailureLog()
        log.record(sample(1)); log.record(sample(2)); log.record(sample(1))
        XCTAssertEqual(log.groups.map(\.count), [2, 1])
        XCTAssertEqual(try JSONDecoder().decode(FailureLog.self, from: JSONEncoder().encode(log)), log)
    }
    func testBoundAndExpiry() {
        var log = FailureLog()
        let date = Date()
        for i in 0...51 { log.record(sample(i), now: date) }
        XCTAssertEqual(log.groups.count, 50)
        log.prune(now: date.addingTimeInterval(31 * 86400))
        XCTAssertTrue(log.groups.isEmpty)
    }
    func testNoRawMessages() {
        let input = "https://example.org/user/100?token=private Cookie: sensitive"
        XCTAssertEqual(FailureLog.classify([input], permission: false, live: false), "其他")
        XCTAssertEqual(FailureLog.classify([input + " HTTP 403"], permission: false, live: false), "HTTP 403")
        XCTAssertEqual(FailureLog.classify([input + " untrustedDestination"], permission: false, live: false), "跳转拒绝 untrustedDestination")
        XCTAssertEqual(FailureLog.classify([input], permission: true, live: false), "相册权限")
    }
}
