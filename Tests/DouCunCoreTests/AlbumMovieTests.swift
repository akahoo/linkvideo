import XCTest
@testable import DouCunCore

final class AlbumMovieTests: XCTestCase {
    func testOrderedMatchingAlbumOnly() throws {
        let html = #"<script>{"aweme_id":"1234567890123","images":[{"url_list":["https://p3.douyinpic.com/1.jpg"]},{"url_list":["https://p3.douyinpic.com/2.jpg"]}],"music":{"play_url":{"url_list":["https://sf3.douyinstatic.com/a.mp3"]}}}</script>"#
        let page = URL(string:"https://www.douyin.com/note/1234567890123")!
        let items = VideoParser.parse(html:html,pageURL:page).candidates
        XCTAssertTrue(AlbumMoviePolicy.complete(items))
        XCTAssertEqual(items.first?.albumAudio?.urls.first?.lastPathComponent, "a.mp3")
        XCTAssertFalse(AlbumMoviePolicy.complete(Array(items.reversed())))
        XCTAssertFalse(AlbumMoviePolicy.complete(Array(items.prefix(1))))
        XCTAssertTrue(VideoParser.parse(html:html,pageURL:URL(string:"https://www.douyin.com/note/9999999999999")).candidates.isEmpty)
    }
    func testTiming() throws {
        XCTAssertEqual(try AlbumMoviePolicy.seconds(count: 40,audio: 15),40)
        XCTAssertEqual(try AlbumMoviePolicy.seconds(count: 10,audio: 37.5),37.5)
        XCTAssertThrowsError(try AlbumMoviePolicy.seconds(count: 51,audio: 30))
        XCTAssertThrowsError(try AlbumMoviePolicy.seconds(count: 10,audio: 0))
    }
    func testRejectUnsafeAudio() {
        for url in ["http://v3.douyinvod.com/a.mp3","https://evil.example/a.mp3","https://v3.douyinvod.com/a.m3u8","https://v3.douyinvod.com/cover.jpg"] {
            XCTAssertNil(ImageAudioTrack.allowedURL(url))
        }
        XCTAssertNil(MediaValidation.audioFileExtension(Data("<html>blocked".utf8)))
    }
}
