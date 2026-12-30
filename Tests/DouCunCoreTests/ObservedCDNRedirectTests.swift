import XCTest
@testable import DouCunCore

/// The user screenshot supplies the two hosts; paths/signatures here are synthetic.
final class ObservedCDNRedirectTests: XCTestCase {
    private let source = URL(string: "https://v5-jx-daily-cold.douyinvod.com/fixture/clip.mp4?signature=old")!
    private let delivery = URL(string: "https://down-updatekh18.hbtl.cn/fixture/clip.mp4?signature=fresh%2Fvalue")!

    func testScreenshotDeliveryHostAcceptsTrustedVideoRedirect() {
        XCTAssertNil(MediaRedirectPolicy.rejectionReason(delivery, from: source, kind: .video, hop: 2))
    }

    func testObservedHostMayReturnToAnExistingTrustedVideoCDN() {
        XCTAssertTrue(MediaRedirectPolicy.allows(source, from: delivery, kind: .video, hop: 3))
    }

    func testObservedHostIsNotAnInitialMediaSourceOrAnImageHost() {
        XCTAssertNil(VideoParser.allowedURL(delivery.absoluteString, kind: .video))
        XCTAssertNil(VideoParser.allowedURL(delivery.absoluteString, kind: .image))
        XCTAssertFalse(MediaRedirectPolicy.allows(delivery, from: source, kind: .image))
    }

    func testOtherHostsAndSpoofedSuffixesRemainRejected() {
        for host in ["hbtl.cn", "other.hbtl.cn", "down-updatekh18.hbtl.cn.evil.example", "evil-down-updatekh18.hbtl.cn"] {
            let url = URL(string: "https://\(host)/fixture/clip.mp4")!
            XCTAssertEqual(MediaRedirectPolicy.rejectionReason(url, from: source, kind: .video), .untrustedDestination)
        }
        XCTAssertEqual(MediaRedirectPolicy.rejectionReason(delivery,
            from: URL(string: "https://unknown.example/clip.mp4")!, kind: .video), .untrustedSource)
    }

    func testObservedHostStillRequiresHTTPSNormalPortAndNoCredentials() {
        for raw in ["http://down-updatekh18.hbtl.cn/clip.mp4", "https://down-updatekh18.hbtl.cn:8443/clip.mp4",
                    "https://user:password@down-updatekh18.hbtl.cn/clip.mp4"] {
            XCTAssertEqual(MediaRedirectPolicy.rejectionReason(URL(string: raw)!, from: source, kind: .video), .unsafeDestination)
        }
        XCTAssertEqual(MediaRedirectPolicy.rejectionReason(delivery, from: source, kind: .video, hop: 9), .redirectLimit)
    }
}

extension ObservedCDNRedirectTests {
    func testDeliveryHopStaysHTTPSAndVideoOnly() {
        let edge = URL(string: "https://v123456789012345678901234.free-lbv3.idouyinvod.com/video/x?sig=a%2Fb")!
        XCTAssertTrue(MediaRedirectPolicy.allows(edge, from: source, kind: .video, hop: 2))
        XCTAssertTrue(MediaRedirectPolicy.allows(source, from: edge, kind: .video))
        XCTAssertNil(VideoParser.mediaURL(edge.absoluteString))
        XCTAssertFalse(MediaRedirectPolicy.allows(edge, from: source, kind: .image))
        XCTAssertFalse(MediaRedirectPolicy.allows(edge, from: URL(string: "https://www.douyin.com/video/x")!, kind: .video))
        XCTAssertFalse(MediaRedirectPolicy.allows(edge, from: edge, kind: .video))
        for raw in ["http://", "https://user@", "https://"] {
            let url = URL(string: raw + edge.host! + (raw == "https://" ? ".example.org" : "") + "/video/x")!
            XCTAssertFalse(MediaRedirectPolicy.allows(url, from: source, kind: .video))
            XCTAssertNil(MediaRedirectPolicy.secureVideoRedirect(url, from: source, kind: .video, hop: 2))
        }
    }

    func testExpiredAndNearExpiryVideoOrdering() {
        let base = "https://v3.douyinvod.com/a.mp4?"
        let expired = URL(string: base + "x-expires=1700000000")!
        let short = URL(string: base + "Expires=1700000030000")!
        let fresh = URL(string: base + "x-expires=1700000500&sig=a%2Fb")!
        let relative = URL(string: base + "expire=60")!
        XCTAssertEqual(VideoDownloadPolicy.current([expired, short, fresh, relative], now: 1700000000), [fresh, relative, short])
        XCTAssertEqual(VideoDownloadPolicy.current([fresh], now: 1700000500), [])
        var plan = VideoAttempts([expired, source, delivery])
        XCTAssertEqual(plan.next(), source)
        XCTAssertEqual(plan.tried.count, 1)
    }
}

extension ObservedCDNRedirectTests {
    func testRefreshBeforeMirrorsRunOut() {
        let first = URL(string: "https://v3.douyinvod.com/video/x?sig=old")!
        let second = URL(string: "https://v4.douyinvod.com/video/x?sig=alt")!
        let third = URL(string: "https://v5.douyinvod.com/video/x?sig=alt")!
        let new = URL(string: "https://v3.douyinvod.com/video/x?sig=new%2Fvalue")!
        var plan = VideoAttempts([first, second, third])
        XCTAssertEqual(plan.next(), first)
        plan.reject(first)
        plan.refresh([new])
        XCTAssertEqual(plan.next(), new)
        plan.reject(new)
        XCTAssertEqual(plan.next(), second)
        for _ in 4...6 { XCTAssertNotNil(plan.next()) }
        XCTAssertNil(plan.next())
        var denied = VideoAttempts([first])
        XCTAssertEqual(denied.next(), first)
        denied.reject(first)
        XCTAssertNil(denied.next())
    }
}

extension ObservedCDNRedirectTests {
    func testAutomaticRecoveryAfterRejectedRoute() {
        var plan = VideoAttempts([source])
        XCTAssertEqual(plan.next(), source)
        plan.refresh([])
        XCTAssertEqual(plan.next(), source)
        plan.refresh([])
        XCTAssertEqual(plan.next(), source)
        for _ in 4...6 { XCTAssertNotNil(plan.next()) }
        XCTAssertNil(plan.next())
    }

    func testSwitchesHostBeforeRetryingSameDeliveryRoute() {
        let same = source.appendingPathComponent("alt")
        let other = URL(string: "https://v4.douyinvod.com/video/x")!
        var plan = VideoAttempts([source, same, other])
        XCTAssertEqual(plan.next(), source)
        plan.refresh([same, source])
        XCTAssertEqual(plan.next(), other)
        XCTAssertEqual(plan.next(), same)
        for _ in 4...6 { XCTAssertNotNil(plan.next()) }
        XCTAssertNil(plan.next())
    }
}

extension ObservedCDNRedirectTests {
    func testIndependentMirrorAndFreshSignatureGetTheirOwnAttempt() throws {
        let base = try XCTUnwrap(URL(string: "https://aweme.snssdk.com/aweme/v1/play/?line=0&video_id=test_1"))
        let mirror = try XCTUnwrap(URL(string: "https://v3.douyinvod.com/fixture/movie.mp4?sig=a%2F1"))
        let fresh = try XCTUnwrap(URL(string: "https://v3.douyinvod.com/fixture/movie.mp4?sig=b%2F2"))
        var plan = VideoAttempts([base, mirror])
        XCTAssertEqual(plan.next(), base)
        XCTAssertTrue(plan.switchLine())
        XCTAssertEqual(plan.next(), mirror)
        XCTAssertTrue(plan.switchLine())
        plan.refresh([fresh])
        XCTAssertEqual(plan.next(), fresh)
        for _ in 4...6 { XCTAssertNotNil(plan.next()) }
        XCTAssertNil(plan.next())
    }

    func testPlaybackSwitchUsesOnlyUnsignedPublicEntry() throws {
        let base = "https://aweme.snssdk.com/aweme/v1/play/?line=0&ratio=720p&video_id=test_1&logo_name=abc"
        let url = try XCTUnwrap(URL(string: base))
        var plan = VideoAttempts([url])
        XCTAssertEqual(plan.next(), url)
        for n in 1...2 {
            XCTAssertTrue(plan.switchLine())
            XCTAssertEqual(plan.next()?.absoluteString, base.replacingOccurrences(of: "line=0", with: "line=\(n)"))
        }
        for _ in 4...6 { XCTAssertNotNil(plan.next()) }
        XCTAssertNil(plan.next())
        for raw in [base + "&sig=x", base + "&line=0", base + "&video_id=x", base + "#x",
                    base.replacingOccurrences(of: "snssdk.com", with: "snssdk.com.example"),
                    base.replacingOccurrences(of: "play/", with: "other/")] {
            var blocked = VideoAttempts([try XCTUnwrap(URL(string: raw))])
            _ = blocked.next()
            XCTAssertFalse(blocked.switchLine())
        }
    }

    func testAlbumTransfersIncludePrefetchAndStopAtSix() {
        let images = (1...8).map { URL(string: "https://p\($0).douyinpic.com/image.jpg")! }
        var plan = VideoAttempts(images, kind: .image, prefetched: true)
        XCTAssertEqual(plan.next(), images[1])
        XCTAssertEqual(plan.next(), images[2])
        for index in 3...5 { XCTAssertEqual(plan.next(), images[index]) }
        XCTAssertNil(plan.next())
        var photo = VideoAttempts([images[0]], kind: .image)
        XCTAssertEqual((0...6).compactMap { _ in photo.next() }.count, 6)
    }
}

extension ObservedCDNRedirectTests {
    func testXHSRetriesKeepOriginalLinkAndDelay() throws {
        XCTAssertEqual(VideoDownloadPolicy.inspectionDelay, 1_500_000_000)
        for link in ["https://xhslink.com/o/example", "https://www.xiaohongshu.com/explore/6789abcdef0123456789abcd?xsec_token=sample"] {
            let original = try XCTUnwrap(URL(string: link))
            XCTAssertEqual(VideoDownloadPolicy.inspectionPages(original), Array(repeating: original, count: 6))
        }
    }

    func testWebRetriesKeepOriginalWorkAndSlidesRoute() throws {
        for kind in ["note", "video", "slides"] {
            let original = try XCTUnwrap(URL(string: "https://www.douyin.com/\(kind)/123456789"))
            let pages = VideoDownloadPolicy.inspectionPages(original)
            XCTAssertEqual(pages.count, 6)
            XCTAssertEqual(pages.first, original)
            XCTAssertTrue(pages.allSatisfy { AlbumSavePolicy.workID(from: $0) == "123456789" })
            if kind == "slides" { XCTAssertTrue(pages.allSatisfy { $0 == original }) }
            else { XCTAssertNotEqual(pages[1], original) }
        }
    }
}
