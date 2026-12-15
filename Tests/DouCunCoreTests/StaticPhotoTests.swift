import Foundation
import XCTest
@testable import DouCunCore

final class StaticPhotoTests: XCTestCase {
    private let work = "1234567890123456789"
    private let photo = "https://p3.douyinpic.com/original.jpg?signature=a%2Fb"

    private func parse(_ images: [[String: Any]], music: [String: Any] = [:]) throws -> [VideoCandidate] {
        let data = try JSONSerialization.data(withJSONObject: ["aweme_id": work, "images": images, "music": music])
        return VideoParser.parse(html: "<script>\(String(decoding: data, as: UTF8.self))</script>",
            pageURL: URL(string: "https://www.douyin.com/note/\(work)")!).candidates
    }

    func testAlbumKeepsPhotoOrderAndIdentityRegardlessOfMusic() throws {
        let urls = [photo, "https://p3.douyinpic.com/second.jpg", photo]
        for music: [String: Any] in [[:], ["play_url": ["url_list": ["https://sf3.douyinstatic.com/music.mp3"]]]] {
            let items = try parse(urls.map { ["url_list": [$0]] }, music: music)
            XCTAssertEqual(items.map { $0.url.absoluteString }, urls)
            XCTAssertTrue(items.allSatisfy { $0.kind == .image && !$0.hasPairedVideo })
            XCTAssertEqual(items.map { AlbumSavePolicy.itemKey(workID: work, candidate: $0) },
                           (1...3).map { "v1:\(work):image:\($0)" })
        }
    }

    func testSinglePhotoWithMusicKeepsOriginalPhotoAndLegacyIdentity() throws {
        let item = try XCTUnwrap(parse([["url_list": [photo]]], music: ["play_url": ["url_list": ["https://sf3-cdn-tos.douyinstatic.com/music.mp3"]]]).first)
        XCTAssertEqual(item.kind, .image)
        XCTAssertEqual(item.url.absoluteString, photo)
        XCTAssertFalse(item.hasPairedVideo)
        XCTAssertEqual(AlbumSavePolicy.itemKey(workID: work, candidate: item), "v1:\(work):image:1")
    }

    func testMissingOrInvalidMusicCannotBlockSingleStaticPhoto() throws {
        for music: [String: Any] in [[:], ["play_url": ["url_list": ["http://bad.local/audio.mp3"]]]] {
            let item = try XCTUnwrap(parse([["url_list": [photo]]], music: music).first)
            XCTAssertEqual(AlbumSavePolicy.itemKey(workID: work, candidate: item), "v1:\(work):image:1")
        }
    }

    func testMultiplePhotosAndLivePhotoRetainTheirOriginalKinds() throws {
        let images = try parse([["url_list": [photo]], ["url_list": [photo]]])
        XCTAssertEqual(images.compactMap(\.imageIndex), [1, 2])
        let live = try XCTUnwrap(parse([["clip_type": 3, "url_list": [photo],
            "video": ["play_addr": ["url_list": ["https://v3.douyinvod.com/live.mov"]]]]]).first)
        XCTAssertTrue(live.hasPairedVideo)
    }

    func testHistoricalSoundtrackVideoRecordDoesNotBlockStaticPhoto() throws {
        let item = try XCTUnwrap(parse([["url_list": [photo]]]).first)
        let ledger = AlbumSaveLedger(savedItemKeys: ["v3:\(work):video:1"])
        XCTAssertTrue(ledger.contains("v3:\(work):video:1"))
        XCTAssertFalse(ledger.contains(AlbumSavePolicy.itemKey(workID: work, candidate: item)))
    }

    func testRetiredAudioMetadataCannotBecomeAnExtraVideoCandidate() throws {
        for key in ["audio", "original_audio", "original_sound", "audio_track"] {
            let data = try JSONSerialization.data(withJSONObject: ["aweme_id": work,
                "images": [["url_list": [photo]]], key: ["play_addr": ["url_list": ["https://v3.douyinvod.com/voice.mp4"]]]])
            let parsed = VideoParser.parse(html: "<script>\(String(decoding: data, as: UTF8.self))</script>")
            XCTAssertEqual(parsed.candidates.count, 1)
            XCTAssertEqual(parsed.candidates.first?.kind, .image)
        }
    }
}
