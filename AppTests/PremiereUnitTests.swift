import SwiftUI
import XCTest
@testable import AniChill

@MainActor
final class PremiereUnitTests: XCTestCase {
    func testJapaneseNamesThatCanStandUpright() {
        XCTAssertEqual(VerticalName.fitting("葬送のフリーレン"), "葬送のフリーレン")
        XCTAssertNil(VerticalName.fitting("BLEACH 千年血戦篇"), "Latin letters don't turn well")
        XCTAssertNil(VerticalName.fitting("転生したらスライムだった件 第二期 第二部"), "too long for the side of a cover")
        XCTAssertNil(VerticalName.fitting(nil))
    }

    func testHeaderFollowsThePage() {
        let header = HeaderState()
        header.moved(to: 0)
        XCTAssertEqual(header.cover, 0)
        header.moved(to: 200)
        XCTAssertEqual(header.cover, 1)
        XCTAssertFalse(header.isCompact)
        for offset in stride(from: 210.0, through: 500, by: 20) { header.moved(to: offset) }
        XCTAssertTrue(header.isCompact, "the choices make room while scrolling down")
        for offset in stride(from: 500.0, through: 380, by: -20) { header.moved(to: offset) }
        XCTAssertFalse(header.isCompact, "and come back on the way up")
    }

    func testNewLookOpensOnceAndThenTheChoiceStands() throws {
        let name = "premiere-tests", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defaults.set("cinema", forKey: "look")
        XCTAssertEqual(AppSettings(defaults: defaults).look, .premiere)
        let settings = AppSettings(defaults: defaults)
        let before = Looks.shared.current
        settings.look = .cinema
        XCTAssertEqual(AppSettings(defaults: defaults).look, .cinema)
        Looks.shared.current = before
        defaults.removePersistentDomain(forName: name)
    }

    func testFontsAndIntroFilesAreInTheApp() {
        XCTAssertNotNil(UIFont(name: Font.poster, size: 20))
        XCTAssertNotNil(Bundle.main.url(forResource: "Intro", withExtension: "m4a"))
    }

    /// The opening must end with nothing left on the screen, and start by covering all of it.
    func testIntroCoversAndThenClears() throws {
        func corners(_ time: Double) throws -> [UInt8] {
            let size = CGSize(width: 220, height: 478)
            let renderer = ImageRenderer(content: Canvas { context, area in IntroScene.draw(context, area, time) }.frame(width: size.width, height: size.height))
            let image = try XCTUnwrap(renderer.cgImage)
            var pixels = [UInt8](repeating: 0, count: 22 * 48 * 4)
            let context = try XCTUnwrap(CGContext(data: &pixels, width: 22, height: 48, bitsPerComponent: 8, bytesPerRow: 88, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 22, height: 48))
            return stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
        }
        XCTAssertTrue(try corners(0.2).allSatisfy { $0 > 250 }, "black from edge to edge")
        XCTAssertTrue(try corners(IntroScene.end).allSatisfy { $0 < 5 }, "nothing stays behind")
    }
}
