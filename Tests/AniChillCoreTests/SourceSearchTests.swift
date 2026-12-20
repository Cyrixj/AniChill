import Foundation
import XCTest
@testable import AniChillCore

final class SourceSearchTests: XCTestCase {
    @MainActor
    func testCombinedSearchPartialFailureAndDeduplication() async throws {
        let card = ModuleCard(id: "one", href: "ref", title: "Test", image: nil)
        let result = await UnifiedSourceSearch.run(query: " test ", sourceIDs: ["a", "b", "a", "c"]) { id, term in
            XCTAssertEqual(term, "test")
            if id == "b" { throw ModuleRuntimeError.rejected("Test failure") }
            return [card, card]
        }
        XCTAssertEqual(result.results.map(\.sourceID), ["a","c"])
        XCTAssertEqual(result.reports.map(\.count), [1,0,1])
        XCTAssertNotNil(result.reports[1].failure)
    }

    @MainActor
    func testReportedSearchPreservesPartialResultsAndDenials() async {
        let diagnostic = SourceRequestDiagnostic(reason: .endpoint, url: "https://example.com/api/catalog?token=hidden", method: "GET")
        let card = ModuleCard(id: "one", href: "ref", title: "Test", image: nil)
        let batch = await UnifiedSourceSearch.runReported(query: "test", sourceIDs: ["partial", "blocked", "empty"]) { id, _ in
            if id == "empty" { return SourceSearchObservation(cards: []) }
            return SourceSearchObservation(cards: id == "partial" ? [card] : [], issue: diagnostic.message, diagnostic: diagnostic)
        }
        XCTAssertEqual(batch.results.map(\.sourceID), ["partial"])
        XCTAssertEqual(batch.reports.map(\.count), [1, 0, 0])
        XCTAssertEqual(batch.reports[0].diagnostic, diagnostic)
        XCTAssertEqual(batch.reports[1].diagnostic, diagnostic)
        XCTAssertNotNil(batch.reports[1].failure)
        XCTAssertNil(batch.reports[2].failure)
    }

    func testCompatibilityStatus() throws {
        let bytes = Data("""
        {"moduleId":"demo","contentType":"video","packageUrl":"https://example.com/demo.zip","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","signature":"unverified","compatibility":{"contractVersion":4}}
        """.utf8)
        let module = try JSONDecoder().decode(ModuleInfo.self, from: bytes)
        XCTAssertTrue(SourceCompatibility.evaluate(module).readyForInspection)
        XCTAssertTrue(SourceCompatibility.evaluate(module).notes.contains(where: { $0.contains("unavailable") }))
        var unsupported = module
        unsupported.compatibility = ["contractVersion":99]
        XCTAssertFalse(SourceCompatibility.evaluate(unsupported).readyForInspection)
    }

    func testExpandedDirectMediaAndFMP4Graph() throws {
        XCTAssertTrue(ReviewedNetworkScope.directMedia("https://media.example.com/movie.mov"))
        XCTAssertTrue(ReviewedNetworkScope.directMedia("https://media.example.com/video.mp4"))
        XCTAssertFalse(ReviewedNetworkScope.directMedia("https://media.example.com/video.mp4?token=secret"))
        XCTAssertFalse(ReviewedNetworkScope.directMedia("https://127.0.0.1/video.mp4"))
        let base = HLSFixture.moduleBase + "hls/"
        let root = try XCTUnwrap(URL(string: base + "fmp4.m3u8"))
        let allowed = Set([root.absoluteString, base + "init.mp4", base + "part.m4s"])
        let playlist = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:2,\npart.m4s\n#EXT-X-ENDLIST"
        XCTAssertEqual(try ModuleHLSPreflight.references(playlist, playlist: root, allowed: allowed).map(\.lastPathComponent), ["init.mp4","part.m4s"])
        XCTAssertThrowsError(try ModuleHLSPreflight.references(playlist, playlist: root, allowed: allowed.subtracting([base + "init.mp4"])))
        let timed = playlist.replacingOccurrences(of: "#EXTINF:2,", with: "#EXT-X-DISCONTINUITY\n#EXT-X-PROGRAM-DATE-TIME:2026-12-20T00:00:00Z\n#EXTINF:2,")
        XCTAssertEqual(try ModuleHLSPreflight.references(timed, playlist: root, allowed: allowed).count, 2)
        XCTAssertThrowsError(try ModuleHLSPreflight.references(playlist.replacingOccurrences(of: "init.mp4", with: "../init.mp4"), playlist: root, allowed: allowed))
    }

    func testJavaScriptExceptionClassification() {
        let error = NSError(domain: "WKErrorDomain", code: 4, userInfo: ["WKJavaScriptExceptionMessage":"ReferenceError: secret is not defined"])
        let message = SourceFailure.message(stage: "Search", error: error)
        XCTAssertTrue(message.contains("unavailable JavaScript"))
        XCTAssertFalse(message.contains("secret"))
    }

    func testDiagnosticsDoNotExposeTransportURL() {
        let error = NSError(domain: NSURLErrorDomain, code: -1001, userInfo: [NSLocalizedDescriptionKey:"https://example.com/?token=secret"])
        let text = SourceFailure.message(stage: "Search", error: error)
        XCTAssertFalse(text.contains("secret"))
        XCTAssertTrue(text.contains("-1001"))
    }
}
