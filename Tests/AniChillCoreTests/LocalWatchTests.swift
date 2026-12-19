import Foundation
import XCTest
@testable import AniChillCore

final class LocalWatchTests: XCTestCase {
    func testEpisodeIdentityIndependentOfStreamURL() throws {
        let title = LocalTitleKey(sourceID: "source-a", reference: "series")
        let a = LocalEpisodeKey(title: title, reference: "episode-1", language: "sub")
        let b = LocalEpisodeKey(title: title, reference: "episode-2", language: "sub")
        let c = LocalEpisodeKey(title: title, reference: "episode-1", language: "dub")
        let d = LocalEpisodeKey(title: .init(sourceID: "source-b", reference: "series"), reference: "episode-1", language: "sub")
        XCTAssertEqual(Set([a,a,b,c,d]).count, 4)
        XCTAssertEqual(try JSONDecoder().decode(LocalEpisodeKey.self, from: JSONEncoder().encode(a)), a)
    }
    func testContinueUsesEpisodeOrderAndSkipsUnavailable() {
        let e1 = ModuleEpisode(number: 1, href: "one", title: "First", subAvailable: true, dubAvailable: false)
        let e2 = ModuleEpisode(number: 2, href: "two", title: "Second", subAvailable: false, dubAvailable: false)
        let e3 = ModuleEpisode(number: 3, href: "three", title: "Third", subAvailable: false, dubAvailable: true)
        XCTAssertEqual(LocalWatch.next([e3,e1,e2], watched: ["one"]), e3)
        XCTAssertEqual(LocalWatch.sorted([e3,e1,e2], descending: true).map(\.href), ["three","two","one"])
        XCTAssertNil(LocalWatch.next([e3,e1,e2], watched: ["one","three"]))
    }
    func testLocalProgressBounds() {
        XCTAssertEqual(LocalWatch.fraction(position: 5, duration: 10), 0.5)
        XCTAssertEqual(LocalWatch.fraction(position: 20, duration: 10), 1)
        XCTAssertEqual(LocalWatch.fraction(position: -1, duration: 10), 0)
        XCTAssertNil(LocalWatch.fraction(position: .nan, duration: 10))
        XCTAssertNil(LocalWatch.fraction(position: 1, duration: 0))
    }
}
