import Foundation
import XCTest
@testable import DouCunCore

final class TransferTests: XCTestCase {
    func testMeterUsesElapsedTimeAndByteDeltas() {
        var meter = TransferMeter(now: 10)
        XCTAssertNil(meter.sample(bytes: 100, now: 10.2))
        XCTAssertEqual(meter.sample(bytes: 800_000, now: 10.5), "1.6 MB/s")
        XCTAssertEqual(meter.sample(bytes: 806_000, now: 12), "4 KB/s")
        XCTAssertNil(meter.sample(bytes: 0, now: 13))
        XCTAssertEqual(meter.sample(bytes: 806_000, now: 14), "0 KB/s")
    }

    func testTimeoutUsesAnotherExistingMirrorWithoutLosingOriginal() {
        let a = URL(string: "https://a.douyinvod.com/1")!
        let b = URL(string: "https://a.douyinvod.com/2")!
        let c = URL(string: "https://b.douyinvod.com/1")!
        var pending = [b,c]
        TransferMeter.requeue(a, after: URLError(.timedOut), pending: &pending)
        XCTAssertEqual(pending, [c,a,b])
        pending = [b,c]
        TransferMeter.requeue(a, after: URLError(.networkConnectionLost), pending: &pending)
        XCTAssertEqual(pending, [a,b,c])
    }
    func testDownloadProgressLabelsOnlyActualRetries() {
        var plan = VideoAttempts([URL(string: "https://v3.douyinvod.com/test.mp4")!])
        XCTAssertNotNil(plan.next())
        XCTAssertEqual(plan.progressText, "正在下载视频")
        for retry in 1...5 {
            XCTAssertNotNil(plan.next())
            XCTAssertEqual(plan.progressText, "正在下载视频（第 \(retry) 次重试）")
        }
        XCTAssertNil(plan.next())
    }

    func testRetryBackoffAndCap() {
        XCTAssertEqual(TransferMeter.retryDelay(URLError(.networkConnectionLost), attempt: 0), 1)
        XCTAssertEqual(TransferMeter.retryDelay(DouCunError.http(503), attempt: 1), 3)
        XCTAssertEqual(TransferMeter.retryDelay(URLError(.timedOut), attempt: 4), 3)
        XCTAssertNil(TransferMeter.retryDelay(URLError(.timedOut), attempt: 5))
    }

    func testCancellationBadMediaAndRefusalAreNotRetried() {
        let errors: [Error] = [CancellationError(), URLError(.cancelled), DouCunError.invalidDownload,
                                DouCunError.http(403), DouCunError.unsafeURL, DouCunError.http(429)]
        for error in errors { XCTAssertNil(TransferMeter.retryDelay(error, attempt: 0)) }
    }

    func testOnlyKnownDirectHTTPSResourcesUseBackgroundSession() {
        XCTAssertTrue(TransferMeter.directCDN(URL(string: "https://v3.douyinvod.com/path/clip.mp4")!, kind: .video))
        XCTAssertTrue(TransferMeter.directCDN(URL(string: "https://p3.douyinpic.com/album.jpg")!, kind: .image))
        for url in ["https://www.douyin.com/video/123", "http://v3.douyinvod.com/a.mp4",
                    "https://v3.douyinvod.com.example.org/a.mp4", "https://v3.douyinvod.com/a.m3u8"] {
            XCTAssertFalse(TransferMeter.directCDN(URL(string: url)!, kind: .video))
        }
    }

    func testNotifyOnlyOnConfirmedSaveAndTerminalOutcome() {
        XCTAssertEqual(SaveAlertPolicy.message(saved: 3, failed: 0, finished: true, enabled: true), "已存入 App 3 项。")
        XCTAssertEqual(SaveAlertPolicy.message(saved: 3, failed: 0, exported: 3, finished: true, enabled: true),
                       "已存入 App 3 项，已存入本地相册 3 项。")
        XCTAssertEqual(SaveAlertPolicy.message(saved: 3, failed: 0, exported: 2, exportFailures: 1, finished: true, enabled: true),
                       "已存入 App 3 项，已存入本地相册 2 项，1 项未存入相册。")
        XCTAssertEqual(SaveAlertPolicy.message(saved: 1, failed: 0, exportFailures: 1, finished: true, enabled: true),
                       "已存入 App 1 项，1 项未存入相册。")
        XCTAssertNil(SaveAlertPolicy.message(saved: 0, failed: 1, finished: true, enabled: true))
        XCTAssertNil(SaveAlertPolicy.message(saved: 2, failed: 0, finished: false, enabled: true))
        XCTAssertNil(SaveAlertPolicy.message(saved: 1, failed: 0, finished: true, enabled: false))
        XCTAssertEqual(SaveAlertPolicy.message(saved: 2, failed: 1, finished: true, enabled: true), "已存入 App 2 项，1 项失败。")
    }
}

final class DNSRecoveryTests: XCTestCase {
    func testOnlyNameResolutionErrorsAdvanceWithoutExtraDownload() {
        var policy = DNSRecovery()
        XCTAssertNil(policy.provider)
        XCTAssertTrue(policy.advance(URLError(.cannotFindHost), enabled: true))
        XCTAssertEqual(policy.provider, .ali)
        XCTAssertTrue(policy.advance(URLError(.dnsLookupFailed), enabled: true))
        XCTAssertEqual(policy.provider, .tencent)
        XCTAssertFalse(policy.advance(URLError(.cannotFindHost), enabled: true))
        XCTAssertNil(policy.provider)
    }

    func testDiagnosticDoesNotOverrideHTTPOrPermission() {
        let tags = ["DNS 解析失败"]
        XCTAssertEqual(FailureLog.classify(tags, permission: false, live: false), tags[0])
        XCTAssertEqual(FailureLog.classify(tags + ["HTTP 403"], permission: false, live: false), "HTTP 403")
        XCTAssertEqual(FailureLog.classify(tags, permission: true, live: false), "相册权限")
    }
    func testNoSwitchOnHTTPOrCertificateErrors() {
        var policy = DNSRecovery()
        for error in [DouCunError.http(403) as Error, URLError(.serverCertificateUntrusted),
                      URLError(.cancelled), URLError(.timedOut), URLError(.notConnectedToInternet)] {
            XCTAssertFalse(policy.advance(error, enabled: true))
        }
        XCTAssertFalse(policy.advance(URLError(.dnsLookupFailed), enabled: false))
        XCTAssertNil(policy.provider)
    }
}
