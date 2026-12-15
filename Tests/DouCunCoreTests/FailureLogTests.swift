import XCTest
@testable import DouCunCore

final class FailureLogTests: XCTestCase {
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
