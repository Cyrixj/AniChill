import XCTest

/// Walks the app the way a viewer would, over the real network, and keeps a
/// screenshot of every stop.
final class JourneyTests: XCTestCase {
    /// Version 2.0 opens in Premiere; these journeys were written for the first look.
    private static let original = ["-metPremiere", "YES", "-look", "original"]
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        guard let run = testRun, run.failureCount > 0 else { return }
        shot("99-failed-" + name.filter(\.isLetter).suffix(24))
        // The visible element list, so a failure can be read from the log.
        print("TREE " + app.debugDescription.split(separator: "\n").filter { $0.contains("label:") || $0.contains("identifier:") }.prefix(45).joined(separator: "\nTREE "))
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func tab(_ name: String) {
        // iPad shows the tabs in the navigation bar instead.
        let bar = app.tabBars.buttons[name].firstMatch
        (bar.exists ? bar : app.buttons[name].firstMatch).tap()
        // The first tap after a restart can come before the page listens.
        sleep(1)
        if bar.exists, !bar.isSelected { bar.tap() }
    }

    /// Brings the player's controls up. A tap takes a moment to count, since it could become a double tap.
    private func showControls() {
        let close = app.buttons["player-close"]
        if !close.waitForExistence(timeout: 1.5) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap() }
        XCTAssertTrue(close.waitForExistence(timeout: 5), "player controls")
    }

    private func seconds(_ text: String) -> Int { text.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 } }

    private func expectPlayback(_ name: String, live: Bool = false) {
        let toggle = app.buttons["player-toggle"]
        let clock = app.staticTexts["player-time"]
        let end = Date().addingTimeInterval(75)
        var reached = 0
        while Date() < end {
            // Controls hide themselves; a tap away from the centre brings them back.
            if !app.buttons["player-close"].exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap() }
            if live { if (try? toggle.snapshot())?.label == "Pause" { reached = 5; break } }
            // A snapshot can't fail the test if the controls hide in between.
            else if let shown = try? clock.snapshot() { reached = seconds(shown.label); if reached >= 4 { break } }
            usleep(700_000)
        }
        shot(name)
        XCTAssertGreaterThanOrEqual(reached, 4, "\(name): video never started")
    }

    func testDiscoverPlayAndResume() {
        app.launchArguments = Self.original + ["-uitest", "-opencinema"]
        app.launch()
        XCTAssertTrue(app.buttons["View details"].firstMatch.waitForExistence(timeout: 40), "home feed")
        sleep(4)
        shot("01-home")
        app.buttons["Popular"].tap()
        sleep(3)
        app.swipeLeft()
        sleep(2)
        shot("01b-home-popular")
        app.swipeUp()
        sleep(3)
        shot("02-home-shelves")
        tab("Discover")
        sleep(5)
        shot("03-discover")
        tab("Search")
        shot("04-search-start")
        app.searchFields.firstMatch.tap()
        app.searchFields.firstMatch.typeText("caminandes\n")
        let result = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Caminandes'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 40))
        sleep(2)
        shot("05-search-results")
        result.tap()
        XCTAssertTrue(app.buttons["episode-1"].waitForExistence(timeout: 30))
        sleep(2)
        shot("06-title")
        app.buttons["Add to watchlist"].tap()
        app.buttons["episode-1"].tap()
        expectPlayback("07-player")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
        start.press(forDuration: 0.8, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5)))
        shot("07b-hold-and-slide")
        XCTAssertTrue(app.descendants(matching: .any)["hold-readout"].firstMatch.exists, "time readout while holding")
        sleep(6)
        showControls()
        XCTAssertGreaterThan(seconds(app.staticTexts["player-time"].label), 25, "sliding moves forward")
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6))
        right.press(forDuration: 0.4)
        XCTAssertTrue(app.descendants(matching: .any)["boost-badge"].firstMatch.exists, "double speed while holding the right side")
        shot("07c-double-speed")
        sleep(6)
        showControls()
        let clock = seconds(app.staticTexts["player-time"].label)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)).press(forDuration: 0.5, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertFalse(app.descendants(matching: .any)["hold-readout"].firstMatch.exists, "sliding does nothing while the speed is doubled")
        showControls()
        XCTAssertLessThan(seconds(app.staticTexts["player-time"].label), clock + 18, "sliding at double speed doesn't skip")
        sleep(6)
        for (x, name) in [(0.7, "Volume"), (0.3, "Brightness")] {
            app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.6)).press(forDuration: 0.01, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.35)))
            let readout = app.descendants(matching: .any)["level-readout"].firstMatch
            XCTAssertTrue(readout.exists && readout.label.hasPrefix(name), "\(name) by swiping")
            shot("07d-\(name.lowercased())")
            sleep(6)
        }
        // Back towards the start, so the short episode doesn't end during the steps below.
        showControls()
        let late = seconds(app.staticTexts["player-time"].label)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.5)).press(forDuration: 0.8, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)))
        sleep(2)
        showControls()
        let early = seconds(app.staticTexts["player-time"].label)
        XCTAssertLessThan(early, late - 12, "sliding back goes back, from \(late) to \(early)")
        app.buttons["player-more"].tap()
        sleep(1)
        shot("08a-player-more")
        app.buttons["Strong"].tap()
        XCTAssertTrue(app.buttons["player-compare"].waitForExistence(timeout: 5))
        app.buttons["player-compare"].tap()
        sleep(4)
        shot("08e-compare")
        let handle = app.descendants(matching: .any)["compare-handle"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        let before = handle.frame.midX
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.45)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.45)))
        sleep(1)
        XCTAssertLessThan(handle.frame.midX, before - 100, "the line follows the finger")
        shot("08e2-compare-moved")
        app.buttons["compare-done"].tap()
        XCTAssertTrue(handle.waitForNonExistence(timeout: 5))
        sleep(2)
        shot("08f-enhanced")
        app.buttons["player-more"].tap()
        app.buttons["player-quality"].tap()
        sleep(1)
        shot("08-player-quality")
        app.buttons["panel-close"].tap()
        XCTAssertTrue(app.buttons["player-episodes"].waitForExistence(timeout: 5))
        app.buttons["player-tracks"].tap()
        sleep(1)
        shot("08b-player-tracks")
        app.buttons["panel-close"].tap()
        app.buttons["player-episodes"].tap()
        let second = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Gran Dillama'")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 15), "episode list in the player")
        sleep(1)
        shot("08c-player-episodes")
        second.tap()
        expectPlayback("08d-second-episode")
        if !app.buttons["player-close"].waitForExistence(timeout: 2) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap() }
        app.buttons["player-close"].tap()
        XCTAssertTrue(app.buttons["episode-1"].waitForExistence(timeout: 15))
        tab("Library")
        sleep(2)
        shot("09-library")

        // Restart: the watchlist, position and source must still be there.
        app.terminate()
        app.launchArguments = Self.original + ["-uitest", "-keep"]
        app.launch()
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Continue Caminandes'")).firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 30), "continue bar on Home after a restart")
        sleep(3)
        shot("09b-home-continue")
        tab("Library")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Caminandes'")).firstMatch.waitForExistence(timeout: 10), "watchlist after a restart")
        XCTAssertFalse(app.staticTexts["Continue watching"].exists, "Library leaves continuing to Home")
        tab("Home")
        XCTAssertTrue(resume.waitForExistence(timeout: 20))
        resume.tap()
        expectPlayback("10-resumed")
    }

    /// A source that only numbers its episodes gets names and pictures from the
    /// catalogue. An open film stands in for the episode.
    func testEpisodeNamesAndPlayerDownload() {
        app.launchArguments = Self.original + ["-uitest", "-opencinema", "-downloadsOnWiFiOnly", "NO"]
        app.launch()
        XCTAssertTrue(app.buttons["View details"].firstMatch.waitForExistence(timeout: 40))
        tab("Search")
        app.searchFields.firstMatch.tap()
        app.searchFields.firstMatch.typeText("cowboy bebop\n")
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Cowboy Bebop'")).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 40))
        show.tap()
        let byHand = app.buttons["Find it by hand on Open Cinema"].firstMatch
        XCTAssertTrue(byHand.waitForExistence(timeout: 40))
        byHand.tap()
        XCTAssertTrue(app.navigationBars["Find on Open Cinema"].waitForExistence(timeout: 10))
        let field = app.navigationBars["Find on Open Cinema"].searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        if field.buttons["Clear text"].exists { field.buttons["Clear text"].tap() }
        field.typeText("big buck\n")
        let film = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Big Buck Bunny'")).firstMatch
        XCTAssertTrue(film.waitForExistence(timeout: 30))
        film.tap()
        let named = app.buttons.matching(NSPredicate(format: "identifier == 'episode-1' AND label CONTAINS 'Asteroid Blues'")).firstMatch
        XCTAssertTrue(named.waitForExistence(timeout: 40), "episode name from the catalogue")
        sleep(3)
        shot("40-named-episode")
        named.press(forDuration: 1.2)
        sleep(1)
        shot("41-episode-preview")
        XCTAssertTrue(app.buttons["Play"].firstMatch.exists, "holding an episode offers Play")
        XCTAssertTrue(app.buttons["Mark as watched"].firstMatch.exists)
        app.buttons["Play"].firstMatch.tap()
        expectPlayback("42-named-player")
        let save = app.buttons["player-download"].firstMatch
        if !save.waitForExistence(timeout: 2) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap() }
        XCTAssertTrue(save.waitForExistence(timeout: 5), "download button in the player")
        XCTAssertTrue(app.staticTexts["player-episode"].label.contains("Asteroid Blues"), app.staticTexts["player-episode"].label)
        XCTAssertEqual(save.label, "Download")
        save.tap()
        let started = app.buttons.matching(NSPredicate(format: "identifier == 'player-download' AND label CONTAINS 'ownload' AND label != 'Download'")).firstMatch
        XCTAssertTrue(started.waitForExistence(timeout: 20), "download starts from the player")
        sleep(3)
        shot("43-player-downloading")
        app.buttons["player-episodes"].tap()
        sleep(2)
        shot("44-player-episode-pictures")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Asteroid Blues'")).firstMatch.press(forDuration: 1.2)
        sleep(1)
        shot("44b-player-episode-menu")
        XCTAssertTrue(app.buttons["Play"].firstMatch.exists, "holding an episode in the player offers Play")
    }

    func testEpisodeMap() {
        app.launchArguments = Self.original + ["-uitest", "-opencinema", "-longshow"]
        app.launch()
        XCTAssertTrue(app.buttons["View details"].firstMatch.waitForExistence(timeout: 40))
        tab("Search")
        app.searchFields.firstMatch.tap()
        app.searchFields.firstMatch.typeText("caminandes\n")
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Caminandes'")).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 40))
        show.tap()
        XCTAssertTrue(app.buttons["cell-1"].waitForExistence(timeout: 30), "a long show opens as a map")
        app.swipeUp()
        sleep(1)
        app.buttons["go-to-episode"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.typeText("285")
        app.alerts.buttons["Go"].tap()
        XCTAssertTrue(app.buttons["cell-285"].waitForExistence(timeout: 10), "the map jumps to the episode")
        XCTAssertTrue(app.buttons["episode-285"].exists, "the chosen episode is shown above the map")
        // Everything up to here counts as watched, then the next one plays.
        app.buttons["Select"].tap()
        app.buttons["Select these"].tap()
        app.buttons["Watched state"].tap()
        app.buttons["Mark as watched"].tap()
        sleep(2)
        XCTAssertTrue(app.buttons["cell-290"].label.contains("filler"), "filler episodes are marked")
        XCTAssertFalse(app.buttons["cell-289"].label.contains("filler"))
        XCTAssertTrue(app.descendants(matching: .any)["filler-count"].firstMatch.label.contains("18 episodes"))
        shot("50-episode-map")
        app.buttons["block-7"].tap()
        XCTAssertTrue(app.buttons["cell-366"].waitForExistence(timeout: 5))
        app.buttons["cell-350"].tap()
        XCTAssertTrue(app.buttons["episode-350"].waitForExistence(timeout: 5))
        sleep(1)
        shot("51-episode-map-end")
        app.buttons["cell-352"].press(forDuration: 1.2)
        sleep(1)
        shot("51b-cell-menu")
        XCTAssertTrue(app.buttons["Play"].firstMatch.exists, "holding a square offers Play")
        app.buttons["Play"].firstMatch.tap()
        expectPlayback("52-map-player")
        app.buttons["player-close"].tap()
        XCTAssertTrue(app.buttons["episode-layout"].waitForExistence(timeout: 15))
        app.buttons["episode-layout"].tap()
        XCTAssertTrue(app.buttons["cell-350"].waitForNonExistence(timeout: 5), "list view")
        sleep(1)
        shot("53-episode-list")
        for _ in 0..<4 where !app.buttons["episode-349"].isHittable { app.swipeUp() }
        sleep(1)
        shot("53b-filler-list")
    }

    func testCinemaLook() {
        app.launchArguments = Self.original + ["-uitest", "-opencinema", "-longshow"]
        app.launch()
        XCTAssertTrue(app.buttons["View details"].firstMatch.waitForExistence(timeout: 40))
        tab("Settings")
        let cinema = app.buttons["look-cinema"]
        for _ in 0..<5 where !cinema.isHittable { app.swipeUp() }
        sleep(1)
        shot("60-look-picker")
        cinema.tap()
        XCTAssertTrue(app.buttons["tab-Home"].waitForExistence(timeout: 10), "Cinema brings its own tab bar")
        for _ in 0..<5 where !cinema.isHittable { app.swipeUp() }
        sleep(1)
        shot("60b-settings-cinema")
        app.buttons["tab-Home"].tap()
        XCTAssertTrue(app.buttons["tab-Home"].isSelected)
        XCTAssertFalse(app.buttons["tab-Settings"].isSelected)
        XCTAssertTrue(app.buttons["View details"].firstMatch.waitForExistence(timeout: 20))
        sleep(4)
        shot("61-cinema-home")
        app.swipeUp()
        sleep(2)
        shot("61b-cinema-shelves")
        app.buttons["tab-Discover"].tap()
        sleep(3)
        shot("61c-cinema-discover")
        app.buttons["tab-Search"].tap()
        app.searchFields.firstMatch.tap()
        app.searchFields.firstMatch.typeText("caminandes\n")
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Caminandes'")).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 40))
        show.tap()
        XCTAssertTrue(app.buttons["cell-1"].waitForExistence(timeout: 30))
        sleep(2)
        shot("62-cinema-show")
        app.buttons["play-main"].tap()
        expectPlayback("63-cinema-player")
        app.buttons["player-more"].tap()
        app.buttons["Strong"].tap()
        XCTAssertTrue(app.buttons["player-compare"].waitForExistence(timeout: 5))
        sleep(1)
        shot("63b-cinema-more")
        app.buttons["player-compare"].tap()
        // The networks take a moment to get ready the first time.
        sleep(6)
        shot("63c-strong-compare")
        app.buttons["compare-done"].tap()
        sleep(1)
        showControls()
        app.buttons["player-close"].tap()
        XCTAssertTrue(app.buttons["cell-1"].waitForExistence(timeout: 15))
        app.swipeUp()
        sleep(1)
        app.buttons["Select"].tap()
        app.buttons["Select these"].tap()
        app.buttons["Watched state"].tap()
        app.buttons["Mark as watched"].tap()
        sleep(2)
        app.buttons["block-0"].tap()
        sleep(1)
        shot("62b-cinema-map")
        app.buttons["block-2"].tap()
        sleep(1)
        shot("62c-cinema-filler")

        // The look is still there after a restart.
        app.terminate()
        app.launchArguments = ["-metPremiere", "YES", "-uitest", "-keep"]
        app.launch()
        XCTAssertTrue(app.buttons["tab-Home"].waitForExistence(timeout: 20), "the look is remembered")
        sleep(5)
        shot("64-cinema-continue")
        app.buttons["tab-Library"].tap()
        sleep(2)
        shot("65-cinema-library")
    }

    func testAnimePageAndSettings() {
        app.launchArguments = Self.original + ["-uitest", "-opencinema"]
        app.launch()
        XCTAssertTrue(app.buttons["View details"].firstMatch.waitForExistence(timeout: 40))
        // The page is still settling right after it appears.
        sleep(4)
        shot("10-first-screen")
        app.buttons["View details"].firstMatch.tap()
        if !app.buttons["source-menu"].waitForExistence(timeout: 12) {
            // Seen on the iPad simulator only: a tap that arrives nowhere. A second one tells whether the button works.
            print("TREE lost tap, hittable \(app.buttons["View details"].firstMatch.isHittable), frame \(app.buttons["View details"].firstMatch.frame)")
            app.buttons["View details"].firstMatch.tap()
        }
        XCTAssertTrue(app.buttons["source-menu"].waitForExistence(timeout: 12), "show page opens")
        sleep(4)
        shot("11-anime-title")
        app.swipeUp()
        sleep(2)
        shot("12-anime-title-lower")
        tab("Settings")
        sleep(1)
        shot("13-settings")
    }

    func testAddSynthetiqRepositoryAndWatchBroadcaster() {
        app.launchArguments = Self.original + ["-uitest"]
        app.launch()
        XCTAssertTrue(app.buttons["Add a module repository"].waitForExistence(timeout: 20))
        shot("20-welcome")
        app.buttons["Add a module repository"].tap()
        XCTAssertTrue(app.buttons["add-repository"].waitForExistence(timeout: 10))
        app.buttons["add-repository"].tap()
        let field = app.textFields["repository-address"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("github.com/kas021/Synthetiq-Modules\n")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 30), "repository opens")
        search.tap()
        search.typeText("DW Live")
        let module = app.buttons["module-dw-live-v1"]
        XCTAssertTrue(module.waitForExistence(timeout: 10))
        module.tap()
        shot("21-repository")
        let review = app.buttons["review-install"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.tap()
        XCTAssertTrue(app.buttons["approve-install"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.descendants(matching: .any)["responsibility"].firstMatch.exists, "responsibility warning")
        sleep(1)
        shot("22-quick-review")
        app.buttons["approve-install"].tap()
        XCTAssertTrue(app.buttons["approve-install"].waitForNonExistence(timeout: 20))
        if app.navigationBars.buttons["Close"].exists { app.navigationBars.buttons["Close"].tap() }
        tab("Discover")
        let source = app.buttons.matching(NSPredicate(format: "label CONTAINS 'DW Live'")).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        source.tap()
        let channel = app.buttons["Watch DW English live"]
        XCTAssertTrue(channel.waitForExistence(timeout: 30))
        shot("23-live-channels")
        channel.tap()
        expectPlayback("24-live-player", live: true)
    }

    func testLaunchTime() {
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTApplicationLaunchMetric()], options: options) {
            app.launchArguments = ["-uitest", "-keep"]
            app.launch()
        }
    }

    func testDownloadFromTheApp() {
        app.launchArguments = Self.original + ["-uitest", "-opencinema", "-downloadsOnWiFiOnly", "NO"]
        app.launch()
        tab("Discover")
        let source = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Open Cinema'")).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 20))
        source.tap()
        let film = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Caminandes'")).firstMatch
        XCTAssertTrue(film.waitForExistence(timeout: 20))
        sleep(2)
        shot("30-source-shelves")
        film.tap()
        XCTAssertTrue(app.buttons["episode-3"].waitForExistence(timeout: 20))
        app.buttons["Download"].firstMatch.tap()
        tab("Library")
        app.buttons["open-downloads"].tap()
        sleep(4)
        shot("31-downloads")
        let saved = app.buttons["saved-1"]
        XCTAssertTrue(saved.waitForExistence(timeout: 240), "download finishes")
        sleep(2)
        shot("32-downloaded")
        app.navigationBars.buttons.firstMatch.tap()
        sleep(2)
        shot("34-library-downloads-card")
        app.buttons["open-downloads"].tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        saved.tap()
        expectPlayback("33-offline-player")
    }
}
