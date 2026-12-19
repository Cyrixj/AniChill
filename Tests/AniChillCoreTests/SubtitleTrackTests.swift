import Foundation
import XCTest
@testable import AniChillCore
final class SubtitleTrackTests: XCTestCase {
    func testSRTAndVTT() {
        let a = SubtitleTrack.parse(Data("1\r\n00:00:01,500 --> 00:00:03,000\r\n<i>Hello</i>\r\n\r\n2\r\n00:00:04,000 --> 00:00:05,000\r\nWorld".utf8))
        XCTAssertEqual(a.count, 2)
        XCTAssertEqual(SubtitleTrack.text(at: 2, in: a), "Hello")
        XCTAssertEqual(SubtitleTrack.text(at: 3, in: a), "")
        let b = SubtitleTrack.parse(Data("WEBVTT\n\n00:04.000 --> 00:05.500 align:start\nSecond".utf8))
        XCTAssertEqual(SubtitleTrack.text(at: 4.5, in: b), "Second")
        XCTAssertTrue(SubtitleTrack.parse(Data("bad".utf8)).isEmpty)
    }
}
