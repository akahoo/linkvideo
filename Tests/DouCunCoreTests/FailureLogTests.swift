import XCTest
@testable import DouCunCore

final class FailureLogTests: XCTestCase {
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
