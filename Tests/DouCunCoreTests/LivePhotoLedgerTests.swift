import Foundation
import XCTest
@testable import DouCunCore

final class LivePhotoLedgerTests: XCTestCase {
    private let photo = "v1:7706822829946416271:image:1"
    private let second = "v1:7706822829946416271:image:2"
    private let video = "v1:7706822829946416271:video:1"

    func testLegacyStaticLedgerDoesNotClaimLiveSuccess() throws {
        let data = Data(#"{"savedItemKeys":["v1:7706822829946416271:image:1"]}"#.utf8)
        let ledger = try JSONDecoder().decode(AlbumSaveLedger.self, from: data)
        XCTAssertTrue(ledger.contains(photo))
        XCTAssertFalse(ledger.containsLivePhoto(photo))
        XCTAssertTrue(ledger.livePhotoItemKeys.isEmpty)
    }

    func testLiveSuccessIsRecordedOnlyExplicitly() {
        var ledger = AlbumSaveLedger()
        ledger.record(photo)
        XCTAssertFalse(ledger.containsLivePhoto(photo))
        ledger.recordLivePhoto(photo)
        XCTAssertTrue(ledger.contains(photo))
        XCTAssertTrue(ledger.containsLivePhoto(photo))
        XCTAssertEqual(ledger.count, 1)
        ledger.recordLivePhoto(photo)
        XCTAssertEqual(ledger.livePhotoItemKeys, [photo])
    }

    func testStaticResaveDoesNotEraseEarlierLiveSuccess() {
        var ledger = AlbumSaveLedger()
        ledger.recordLivePhoto(photo)
        ledger.record(photo)
        XCTAssertTrue(ledger.containsLivePhoto(photo))
    }

    func testLiveMarkersRequireActualSavedImageKeys() {
        let ledger = AlbumSaveLedger(savedItemKeys: [photo, video], livePhotoItemKeys: [photo, second, video, "https://example.com/private"])
        XCTAssertEqual(ledger.livePhotoItemKeys, [photo])
        XCTAssertFalse(ledger.containsLivePhoto(second))
        XCTAssertFalse(ledger.containsLivePhoto(video))
    }

    func testVideoCannotBeRecordedAsLivePhoto() {
        var ledger = AlbumSaveLedger()
        ledger.recordLivePhoto(video)
        XCTAssertFalse(ledger.contains(video))
        XCTAssertTrue(ledger.livePhotoItemKeys.isEmpty)
    }

    func testLiveMarkersSurviveCodableRoundTrip() throws {
        var ledger = AlbumSaveLedger()
        ledger.record(photo); ledger.recordLivePhoto(second)
        let data = try JSONEncoder().encode(ledger)
        let restored = try JSONDecoder().decode(AlbumSaveLedger.self, from: data)
        XCTAssertTrue(restored.contains(photo)); XCTAssertFalse(restored.containsLivePhoto(photo))
        XCTAssertTrue(restored.containsLivePhoto(second))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), Set(["savedItemKeys", "livePhotoItemKeys"]))
    }

    func testStaticOnlyEncodingKeepsOldFileShape() throws {
        let ledger = AlbumSaveLedger(savedItemKeys: [photo])
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(ledger)) as? [String: Any])
        XCTAssertNil(object["livePhotoItemKeys"])
    }

    func testEvictionAlsoRemovesLiveMarker() {
        var ledger = AlbumSaveLedger()
        ledger.recordLivePhoto(photo)
        for index in 1...AlbumSaveLedger.maximumRecords {
            ledger.record("v1:1234567890123456789:image:\(index)")
        }
        XCTAssertFalse(ledger.contains(photo))
        XCTAssertFalse(ledger.containsLivePhoto(photo))
        XCTAssertEqual(ledger.count, AlbumSaveLedger.maximumRecords)
    }

    func testMalformedLiveListFailsInsteadOfPretendingSuccess() {
        let data = Data(#"{"savedItemKeys":["v1:7706822829946416271:image:1"],"livePhotoItemKeys":"bad"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(AlbumSaveLedger.self, from: data))
    }
}

extension LivePhotoLedgerTests {
    func testMotionFallbackIsDurableButNotLive() throws {
        var ledger = AlbumSaveLedger()
        ledger.recordMotion(photo)
        ledger.recordMotion(photo)
        ledger.recordMotion(video)
        let restored = try JSONDecoder().decode(AlbumSaveLedger.self, from: JSONEncoder().encode(ledger))
        XCTAssertEqual(restored.motionItemKeys, [photo])
        XCTAssertTrue(restored.contains(photo))
        XCTAssertFalse(restored.containsLivePhoto(photo))
    }

    private func jpeg(_ attributes: String) -> Data {
        let xmp = Data(("http://ns.adobe.com/xap/1.0/\0<rdf:Description " + attributes + "/>").utf8)
        return Data([255,216,255,225,0,UInt8(xmp.count+2)]) + xmp + Data([255,217,0,0,0,16]) + Data("ftypisom0000".utf8)
    }

    func testJPEGWithEmbeddedMP4() {
        for attrs in [#"GCamera:MicroVideo="1" GCamera:MicroVideoOffset="16""#,
                      #"Camera:MotionPhoto="1"><Container:Item Item:Length="16" Item:Semantic="MotionPhoto" Item:Mime="video/mp4""#] {
            let file = jpeg(attrs)
            XCTAssertEqual(MediaValidation.motionClip(in: file), Data(file.suffix(16)))
        }
    }

    func testStillOrMalformedJPEGDoesNotCreateVideo() {
        for attrs in ["", #"Camera:MicroVideo="0" Camera:MicroVideoOffset="16""#,
                      #"Camera:MicroVideo="1" Camera:MicroVideoOffset="9999999999999999999""#] {
            XCTAssertNil(MediaValidation.motionClip(in: jpeg(attrs)))
        }
        let file = jpeg(#"GCamera:MicroVideo="1" GCamera:MicroVideoOffset="16""#)
        for length in 0..<file.count { XCTAssertNil(MediaValidation.motionClip(in: file.prefix(length))) }
    }
}
