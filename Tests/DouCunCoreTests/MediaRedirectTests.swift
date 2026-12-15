import Foundation
import XCTest
@testable import DouCunCore

final class MediaRedirectTests: XCTestCase {
    private let original = URL(string: "https://v5-ex-wha.douyinvod.com/hash/video/tos/clip/?a=1128&signature=a%2Fb&ratio=720p")!
    private let first = URL(string: "https://route.vegslb.com/v5-ex-wha.douyinvod.com/hash/video/tos/clip/?a=1128&signature=a%2Fb&ratio=720p&bdcdn_rkey=one&real_host=v5-ex-wha.douyinvod.com")!
    private let second = URL(string: "https://route.bdcgslb.com/v5-ex-wha.douyinvod.com/hash/video/tos/clip/?signature=a%2Fb&ratio=720p&real_host=v5-ex-wha.douyinvod.com&jump_ttl=1&bdcdn_rkey=two&a=1128")!

    func testSecureRedirectRevalidatesBothEnds() {
        let path = "v3.douyinvod.com/clip.mp4?signature=a%2Fb+%3D&x=1&x=2"
        let valid = URL(string: "http://" + path)!
        for target in [valid, URL(string: "http://" + path.replacingOccurrences(of: ".com/", with: ".com:80/"))!] {
            XCTAssertFalse(MediaRedirectPolicy.allows(target, from: original, kind: .video))
            XCTAssertEqual(MediaRedirectPolicy.secureVideoRedirect(target, from: original, kind: .video, hop: 1)?.absoluteString, "https://" + path)
        }
        for raw in ["http://user@" + path, "http://127.0.0.1/a", "http://unknown.example/a",
                    "http://v3.douyinvod.com:8080/a", "ftp://" + path, original.absoluteString.replacingOccurrences(of: "https:", with: "http:")] {
            XCTAssertNil(MediaRedirectPolicy.secureVideoRedirect(URL(string: raw)!, from: original, kind: .video, hop: 1))
        }
        XCTAssertNil(MediaRedirectPolicy.secureVideoRedirect(valid, from: original, kind: .image, hop: 1))
        XCTAssertNil(MediaRedirectPolicy.secureVideoRedirect(valid, from: original, kind: .video, hop: 9))
        XCTAssertNil(MediaRedirectPolicy.secureVideoRedirect(valid, from: valid, kind: .video, hop: 1))
    }

    func testOnlyDestinationRefusalsRefresh() {
        typealias Reason = MediaRedirectPolicy.RejectionReason
        XCTAssertTrue(Reason.unsafeDestination.canRefreshVideo)
        XCTAssertTrue(Reason.untrustedDestination.canRefreshVideo)
        XCTAssertFalse(Reason.unsafeSource.canRefreshVideo)
        XCTAssertFalse(Reason.untrustedSource.canRefreshVideo)
        XCTAssertFalse(Reason.redirectLimit.canRefreshVideo)
    }

    func testObservedTwoStageDeliveryChainIsAcceptedAsSameVideo() {
        XCTAssertTrue(MediaRedirectPolicy.allows(first, from: original, kind: .video))
        XCTAssertTrue(MediaRedirectPolicy.allows(second, from: first, kind: .video, hop: 3))
        XCTAssertNil(VideoParser.mediaURL(first.absoluteString), "Delivery hosts remain redirect-only")
        XCTAssertNil(VideoParser.mediaURL(second.absoluteString))
    }

    func testOrdinaryTrustedCDNRedirectStillWorks() {
        let source = URL(string: "https://aweme.snssdk.com/aweme/v1/play/?video_id=v1test")!
        XCTAssertTrue(MediaRedirectPolicy.allows(original, from: source, kind: .video))
    }

    func testDeliveryNodeMayRefreshSignedQueryFromTrustedHTTPSResponse() {
        let refreshed = URL(string: first.absoluteString
            .replacingOccurrences(of: "signature=a%2Fb", with: "signature=new%2Fsignature") + "&edge_cache=hit")!
        XCTAssertTrue(MediaRedirectPolicy.allows(refreshed, from: original, kind: .video))
    }

    func testDeliveryNodeMayNormalizeEquivalentQueryEscaping() {
        let normalized = URL(string: first.absoluteString.replacingOccurrences(of: "signature=a%2Fb", with: "signature=a/b"))!
        XCTAssertTrue(MediaRedirectPolicy.allows(normalized, from: original, kind: .video))
    }

    func testTrustedRedirectCanReissueTheCDNResourcePath() {
        let relocated = URL(string: first.absoluteString.replacingOccurrences(of: "/hash/video/", with: "/new-signature/video/"))!
        XCTAssertTrue(MediaRedirectPolicy.allows(relocated, from: original, kind: .video))
        XCTAssertTrue(MediaRedirectPolicy.allows(second, from: relocated, kind: .video, hop: 3))
    }

    func testObservedBase64RealHostIsAcceptedAcrossBothDeliveryHops() {
        // The captured CDN chain uses base64 here; its second hop percent-encodes '='.
        let encodedHost = "djUtZXgtd2hhLmRvdXlpbnZvZC5jb20="
        let a = URL(string: first.absoluteString.replacingOccurrences(of: "real_host=v5-ex-wha.douyinvod.com", with: "real_host=" + encodedHost))!
        let b = URL(string: second.absoluteString.replacingOccurrences(of: "real_host=v5-ex-wha.douyinvod.com", with: "real_host=" + encodedHost.replacingOccurrences(of: "=", with: "%3D")))!
        XCTAssertTrue(MediaRedirectPolicy.allows(a, from: original, kind: .video, hop: 2))
        XCTAssertTrue(MediaRedirectPolicy.allows(b, from: a, kind: .video, hop: 3))
    }

    func testEncodedRealHostMustStillMatchTheTrustedAsset() {
        for host in ["evil.example", "v3.douyinvod.com", "127.0.0.1"] {
            let encodedHost = Data(host.utf8).base64EncodedString()
            let changed = URL(string: first.absoluteString.replacingOccurrences(of: "real_host=v5-ex-wha.douyinvod.com", with: "real_host=" + encodedHost))!
            XCTAssertFalse(MediaRedirectPolicy.allows(changed, from: original, kind: .video))
        }
        let malformed = URL(string: first.absoluteString.replacingOccurrences(of: "real_host=v5-ex-wha.douyinvod.com", with: "real_host=%%%"))!
        XCTAssertFalse(MediaRedirectPolicy.allows(malformed, from: original, kind: .video))
        let duplicate = URL(string: first.absoluteString + "&real_host=djUtZXgtd2hhLmRvdXlpbnZvZC5jb20%3D")!
        XCTAssertFalse(MediaRedirectPolicy.allows(duplicate, from: original, kind: .video))
    }

    func testDeliveryWrapperCannotIntroduceUntrustedOriginsOrMismatchedRoutingHost() {
        for value in [first.absoluteString.replacingOccurrences(of: "v5-ex-wha.douyinvod.com", with: "evil.example"),
                      first.absoluteString.replacingOccurrences(of: "/v5-ex-wha.douyinvod.com/", with: "/evil.example/"),
                      first.absoluteString.replacingOccurrences(of: "real_host=v5-ex-wha.douyinvod.com", with: "real_host=evil.example")] {
            XCTAssertFalse(MediaRedirectPolicy.allows(URL(string: value)!, from: original, kind: .video), value)
        }
    }

    func testRejectionReportsTheFailedTrustBoundary() {
        XCTAssertEqual(MediaRedirectPolicy.rejectionReason(first, from: original, kind: .video, hop: 9), .redirectLimit)
        XCTAssertEqual(MediaRedirectPolicy.rejectionReason(URL(string: "http://v3.douyinvod.com/clip.mp4")!, from: original, kind: .video), .unsafeDestination)
        XCTAssertEqual(MediaRedirectPolicy.rejectionReason(URL(string: "https://unknown.example/clip.mp4")!, from: original, kind: .video), .untrustedDestination)
        XCTAssertEqual(MediaRedirectPolicy.rejectionReason(first, from: URL(string: "https://unknown.example/clip.mp4")!, kind: .video), .untrustedSource)
    }

    func testUnknownDeliveryHostsDowngradesCredentialsAndPortsAreRejected() {
        for value in [first.absoluteString.replacingOccurrences(of: "route.vegslb.com", with: "vegslb.com.evil.example"),
                      first.absoluteString.replacingOccurrences(of: "route.vegslb.com", with: "unknown.example"),
                      first.absoluteString.replacingOccurrences(of: "https:", with: "http:"),
                      first.absoluteString.replacingOccurrences(of: "https://", with: "https://user:pass@"),
                      first.absoluteString.replacingOccurrences(of: "route.vegslb.com", with: "route.vegslb.com:8443"),
                      first.absoluteString.replacingOccurrences(of: "v5-ex-wha.douyinvod.com", with: "127.0.0.1")] {
            XCTAssertFalse(MediaRedirectPolicy.allows(URL(string: value)!, from: original, kind: .video), value)
        }
        XCTAssertFalse(MediaRedirectPolicy.allows(first, from: URL(string: "https://evil.example/video.mp4")!, kind: .video))
    }

    func testHopLimitAndPhotoPolicyRemainBounded() {
        XCTAssertTrue(MediaRedirectPolicy.allows(first, from: original, kind: .video, hop: 8))
        XCTAssertFalse(MediaRedirectPolicy.allows(first, from: original, kind: .video, hop: 9))
        XCTAssertFalse(MediaRedirectPolicy.allows(first, from: original, kind: .video, hop: 0))
        XCTAssertFalse(MediaRedirectPolicy.allows(first, from: original, kind: .image))
        let photo = URL(string: "https://p3.douyinpic.com/a.jpg?signature=a%2Fb")!
        XCTAssertTrue(MediaRedirectPolicy.allows(photo, from: photo, kind: .image))
    }
}
