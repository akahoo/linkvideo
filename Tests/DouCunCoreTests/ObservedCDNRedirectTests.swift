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
