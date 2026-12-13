import XCTest
@testable import DouCunCore

final class SaveDiagnosticsTests: XCTestCase {
    func testSignedURLsRetainHostWithoutPathQueryOrCredentials() {
        let result = SaveDiagnostics.redacted("HTTP 403 https://user:password@v3.douyinvod.com/private-path.mp4?signature=secret&token=private reason=expired")
        XCTAssertTrue(result.contains("v3.douyinvod.com"))
        XCTAssertTrue(result.contains("reason=expired"))
        for secret in ["user:", "password", "private-path", "signature", "secret", "token=private"] {
            XCTAssertFalse(result.contains(secret), secret)
        }
    }

    func testHeadersAndStandaloneCredentialsAreRemovedCaseInsensitively() {
        for line in ["Cookie: session=secret", "authorization = Bearer secret", "\"access_token\": \"secret\"",
                     "X-Bogus=secret", "API_KEY=secret", "Bearer secret"] {
            XCTAssertFalse(SaveDiagnostics.redacted(line).contains("secret"), line)
        }
    }

    func testRedirectReasonAndHostsRemainUseful() {
        let message = "下载第 2 次跳转被拒绝：v3.douyinvod.com → unknown.example（目标域名不受支持，untrustedDestination）。"
        XCTAssertEqual(SaveDiagnostics.redacted(message), message)
    }

    func testLocalPathsAreOmitted() {
        let text = "文件 /Users/someone/private/clip.mp4 与 file:///private/var/tmp/secret.jpg 无法读取"
        let result = SaveDiagnostics.redacted(text)
        for privateValue in ["someone", "secret.jpg", "/private/", "clip.mp4"] {
            XCTAssertFalse(result.contains(privateValue))
        }
    }

    func testReportBoundsLongMessagesAndKeepsNewestDiagnostics() {
        let report = SaveDiagnostics.report(version: "1.7.4", build: "17", system: "18.2", workID: "123456",
            images: 3, videos: 1, saved: 2, failed: 1,
            messages: ["oldest-should-be-dropped"] + (1...18).map { "entry-\($0) " + String(repeating: "x", count: 10_000) })
        XCTAssertFalse(report.contains("oldest-should-be-dropped"))
        XCTAssertTrue(report.contains("entry-18"))
        XCTAssertLessThan(report.utf8.count, 20_000)
        XCTAssertTrue(report.contains("作品编号：123456"))
        XCTAssertTrue(report.contains("失败：1"))
    }

    func testUnconfirmedWorkIDCannotInjectTextIntoReport() {
        let report = SaveDiagnostics.report(version: "1.7.4", build: "17", system: "18.2", workID: "123\nprivate-value",
            images: 0, videos: 0, saved: 0, failed: 0, messages: [])
        XCTAssertTrue(report.contains("作品编号：未确认"))
        XCTAssertFalse(report.contains("private-value"))
    }

    func testCopiedDiagnosticsCannotBecomeAnAutomaticShareLinkSave() {
        let report = SaveDiagnostics.report(version: "1.7.4", build: "17", system: "18.2", workID: "123456",
            images: 0, videos: 0, saved: 0, failed: 0,
            messages: ["无法解析 https://www.douyin.com/note/123456?share_sign=secret"])
        XCTAssertTrue(report.contains("www.douyin.com"))
        XCTAssertThrowsError(try ShareLink.extract(from: report))
        XCTAssertFalse(report.contains("secret"))
    }
}
