import XCTest

/// Walks through the look version 2.0 opens in.
final class PremiereTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        guard let run = testRun, run.failureCount > 0 else { return }
        shot("99-failed-" + name.filter(\.isLetter).suffix(24))
        print("TREE " + app.debugDescription.split(separator: "\n").filter { $0.contains("label:") || $0.contains("identifier:") }.prefix(45).joined(separator: "\nTREE "))
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func at(_ x: Double, _ y: Double) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
    private func seconds(_ text: String) -> Int { text.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 } }

    /// Brings the player's controls up without pausing or seeking.
    private func showControls() {
        let close = app.buttons["player-close"]
        // A tap takes a moment to count, since it could become a double tap.
        if !close.waitForExistence(timeout: 1.5) { at(0.2, 0.35).tap() }
        XCTAssertTrue(close.waitForExistence(timeout: 5), "player controls")
    }

    private func waitForPicture() {
        let clock = app.staticTexts["player-time"], end = Date().addingTimeInterval(75)
        while Date() < end {
            if !app.buttons["player-close"].exists { at(0.2, 0.35).tap() }
            if let shown = try? clock.snapshot(), seconds(shown.label) >= 3 { return }
            usleep(700_000)
        }
        XCTFail("video never started")
    }

    private func waitForEpisodes() {
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'play-main' AND label CONTAINS 'episode 1'")).firstMatch.waitForExistence(timeout: 30), "episodes are found")
    }

    private func open(_ query: String) {
        app.buttons["tab-Search"].tap()
        app.searchFields.firstMatch.tap()
        app.searchFields.firstMatch.typeText(query + "\n")
    }

    func testPremiereHomeShowAndPlayer() {
        app.launchArguments = ["-uitest", "-opencinema"]
        app.launch()
        XCTAssertTrue(app.buttons["Add to watchlist"].firstMatch.waitForExistence(timeout: 40), "the new look opens by itself")
        XCTAssertTrue(app.buttons["tab-Home"].isSelected)
        sleep(5)
        shot("70-home")
        at(0.8, 0.45).press(forDuration: 0.02, thenDragTo: at(0.15, 0.45))
        sleep(3)
        shot("70b-home-next-card")
        for (index, name) in ["70c-home-rows", "70d-home-rows", "70e-home-rows", "70f-home-rows"].enumerated() {
            app.swipeUp()
            sleep(index == 0 ? 4 : 5)
            shot(name)
        }
        for _ in 0..<8 where !app.buttons["kind-Movies"].isHittable { app.swipeDown() }
        app.buttons["kind-Movies"].tap()
        XCTAssertTrue(app.buttons["Show everything"].waitForExistence(timeout: 5))
        sleep(6)
        shot("71-home-movies")
        XCTAssertTrue(app.buttons["Add to watchlist"].firstMatch.isHittable, "a new choice starts at the top")
        app.buttons["Show everything"].tap()
        XCTAssertTrue(app.buttons["kind-Series"].waitForExistence(timeout: 5))
        app.buttons["tab-Discover"].tap()
        sleep(5)
        shot("72-discover")
        app.buttons["tab-Search"].tap()
        sleep(3)
        shot("73-search")
        open("caminandes")
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Caminandes'")).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 40))
        sleep(2)
        shot("73b-search-results")
        show.tap()
        waitForEpisodes()
        sleep(2)
        shot("74-show")
        app.buttons["Add to watchlist"].firstMatch.tap()
        app.swipeUp()
        XCTAssertTrue(app.buttons["episode-1"].waitForExistence(timeout: 10))
        sleep(2)
        shot("74b-show-episodes")
        app.buttons["About"].tap()
        sleep(1)
        shot("74c-show-about")
        for _ in 0..<4 where !app.buttons["play-main"].isHittable { app.swipeDown() }
        app.buttons["play-main"].tap()
        usleep(900_000)
        shot("75-opening-card")
        waitForPicture()
        shot("75b-player")
        app.buttons["Lock controls"].tap()
        sleep(1)
        shot("75c-locked")
        XCTAssertFalse(app.buttons["player-close"].exists, "locked controls are gone")
        if !app.buttons["Unlock"].exists { at(0.2, 0.35).tap() }
        app.buttons["Unlock"].tap()
        showControls()
        app.buttons["player-tracks"].tap()
        sleep(1)
        shot("76-tracks")
        app.buttons["panel-close"].tap()
        showControls()
        app.buttons["player-episodes"].tap()
        sleep(3)
        shot("76b-episodes")
        app.buttons["panel-close"].tap()
        showControls()
        app.buttons["player-toggle"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["pause-story"].firstMatch.waitForExistence(timeout: 12), "a long pause tells what is playing")
        sleep(1)
        shot("77-pause-story")
        at(0.5, 0.3).tap()
        showControls()
        shot("77b-paused")
        app.buttons["Forward 10 seconds"].tap()
        app.buttons["player-toggle"].tap()
        sleep(2)
        showControls()
        XCTAssertTrue(app.buttons["Next episode"].exists, "the next episode is offered")
        app.buttons["Next episode"].tap()
        usleep(700_000)
        shot("78-next-opening")
        waitForPicture()
        app.buttons["player-close"].tap()
        XCTAssertTrue(app.buttons["play-main"].waitForExistence(timeout: 15))
        sleep(1)
        shot("79-show-continue")
        app.buttons["tab-Library"].tap()
        sleep(2)
        shot("79b-library")

        app.terminate()
        app.launchArguments = ["-uitest", "-keep"]
        app.launch()
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Continue Caminandes'")).firstMatch
        XCTAssertTrue(app.buttons["tab-Home"].waitForExistence(timeout: 20))
        for _ in 0..<3 where !resume.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(resume.waitForExistence(timeout: 20), "continue watching after a restart")
        sleep(3)
        shot("79c-home-continue")
        resume.tap()
        waitForPicture()
    }

    func testPremiereAnimePage() {
        app.launchArguments = ["-uitest", "-opencinema"]
        app.launch()
        XCTAssertTrue(app.buttons["Add to watchlist"].firstMatch.waitForExistence(timeout: 40))
        sleep(4)
        shot("80a-home")
        open("frieren")
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Frieren'")).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 40))
        sleep(1)
        show.tap()
        XCTAssertTrue(app.buttons["More like this"].waitForExistence(timeout: 20))
        sleep(5)
        shot("80-anime")
        let similar = app.buttons["More like this"]
        similar.tap()
        sleep(2)
        if !similar.isSelected {
            let point = CGPoint(x: similar.frame.midX, y: similar.frame.midY)
            print("TREE not selected, frame \(similar.frame), hittable \(similar.isHittable), window \(app.windows.firstMatch.frame)")
            func walk(_ node: XCUIElementSnapshot, _ depth: Int) {
                if node.frame.contains(point) { print("TREE \(depth) type \(node.elementType.rawValue) \(node.identifier) '\(node.label)' \(node.frame)") }
                node.children.forEach { walk($0, depth + 1) }
            }
            if let root = try? app.snapshot() { walk(root, 0) }
            similar.tap()
            sleep(2)
            print("TREE after a second tap: \(similar.isSelected)")
            app.buttons["About"].tap()
            sleep(2)
            print("TREE About: \(app.buttons["About"].isSelected)")
        }
        XCTAssertTrue(similar.isSelected, "the section opens")
        sleep(3)
        app.swipeUp()
        sleep(2)
        shot("80b-similar")
        if UIDevice.current.userInterfaceIdiom == .pad {
            // A wide page shows the banner instead of the poster.
            app.swipeDown()
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(3)
            app.buttons["About"].tap()
            sleep(2)
            shot("80c-wide")
            XCTAssertTrue(app.buttons["About"].isSelected, "the section opens on a wide page")
            app.buttons["Episodes"].tap()
            sleep(1)
            XCTAssertTrue(app.buttons["Episodes"].isSelected, "and back")
            XCUIDevice.shared.orientation = .portrait
            sleep(3)
        }
        app.navigationBars.buttons.firstMatch.tap()
        sleep(1)
        app.buttons["tab-Settings"].tap()
        for _ in 0..<5 where !app.buttons["look-cinema"].isHittable { app.swipeUp() }
        sleep(1)
        shot("81-settings-looks")
        XCTAssertTrue(app.buttons["look-premiere"].isSelected)
        app.buttons["look-cinema"].tap()
        XCTAssertTrue(app.buttons["tab-Home"].waitForExistence(timeout: 10))
        app.buttons["tab-Home"].tap()
        XCTAssertTrue(app.buttons["View details"].firstMatch.waitForExistence(timeout: 20), "Cinema is one tap away")
    }

    /// Recorded on video in CI: the opening, a swipe, a card growing into its page, and the player.
    func testMotion() {
        app.launchArguments = ["-uitest", "-opencinema", "-intro", "-motion"]
        app.launch()
        XCTAssertTrue(app.buttons["Add to watchlist"].firstMatch.waitForExistence(timeout: 40))
        sleep(4)
        at(0.8, 0.45).press(forDuration: 0.02, thenDragTo: at(0.2, 0.45))
        sleep(2)
        app.swipeUp()
        sleep(3)
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'rated'")).element(boundBy: 1)
        if card.exists, card.isHittable { card.tap() } else { at(0.5, 0.5).tap() }
        sleep(4)
        app.navigationBars.buttons.firstMatch.tap()
        sleep(2)
        app.buttons["tab-Library"].tap()
        sleep(1)
        open("caminandes")
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Caminandes'")).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 40))
        show.tap()
        waitForEpisodes()
        app.buttons["play-main"].tap()
        waitForPicture()
        app.buttons["Forward 10 seconds"].tap()
        sleep(1)
        at(0.2, 0.35).tap()
        sleep(1)
        at(0.85, 0.5).doubleTap()
        sleep(1)
        XCTAssertFalse(app.descendants(matching: .any)["boost-badge"].firstMatch.exists, "a double tap doesn't leave the speed doubled")
        sleep(1)
        showControls()
        XCTAssertGreaterThan(seconds(app.staticTexts["player-time"].label), 20, "two skips of ten seconds")
        sleep(2)
        app.buttons["player-close"].tap()
        sleep(2)
    }
}
