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
    func testNextEpisodeKeepsLanguageAndDoesNotJumpBackward() {
        let title = LocalTitleKey(sourceID: "source", reference: "series")
        let episodes = [
            ModuleEpisode(number: 4, href: "four", title: "Fourth", subAvailable: true, dubAvailable: true),
            ModuleEpisode(number: 1, href: "one", title: "First", subAvailable: true, dubAvailable: true),
            ModuleEpisode(number: 2, href: "two", title: "Second", subAvailable: true, dubAvailable: true),
            ModuleEpisode(number: 3, href: "three", title: "Third", subAvailable: true, dubAvailable: false)
        ]
        XCTAssertEqual(LocalWatch.nextAfter(episodes, current: .init(title: title, reference: "two", language: "dub"))?.href, "four")
        XCTAssertEqual(LocalWatch.nextAfter(episodes, current: .init(title: title, reference: "two", language: "sub"))?.href, "three")
        XCTAssertNil(LocalWatch.nextAfter(episodes, current: .init(title: title, reference: "missing", language: "sub")))
        XCTAssertNil(LocalWatch.nextAfter(episodes, current: .init(title: title, reference: "four", language: "sub")))
    }
    func testVariantPreferenceUsesOnlyAvailableChoices() {
        let choices = [ModuleStreamChoice(label: "720p", url: "https://example.org/a.mp4"), ModuleStreamChoice(label: "1080p", url: "https://example.org/b.mp4")]
        XCTAssertEqual(LocalWatch.preferredChoice(choices, label: "1080p"), choices[1])
        XCTAssertEqual(LocalWatch.preferredChoice(choices, label: "4K"), choices[0])
        XCTAssertNil(LocalWatch.preferredChoice([], label: "1080p"))
    }
}
