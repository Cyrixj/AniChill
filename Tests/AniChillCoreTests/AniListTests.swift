import Foundation
import XCTest
@testable import AniChillCore

final class AniListTests: XCTestCase {
    func testOAuthURLAndInputValidation() throws {
        let url = try XCTUnwrap(AniListClient.authorizationURL(clientID: "12345"))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "anilist.co")
        XCTAssertEqual(components.path, "/api/v2/oauth/authorize")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "client_id" })?.value, "12345")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "response_type" })?.value, "token")
        XCTAssertNil(AniListClient.authorizationURL(clientID: "123&x=bad"))
        XCTAssertFalse(AniListClient.validToken("fake\nheader"))
        XCTAssertTrue(AniListClient.validToken(String(repeating: "a", count: 30)))
    }
    func testProgressDoesNotDecreaseOrExceedEpisodeCount() throws {
        let entry = AniListEntry(id: 7, progress: 5, status: "CURRENT")
        XCTAssertNoThrow(try AniListClient.validateProgress(6, previous: entry, episodes: 12))
        XCTAssertThrowsError(try AniListClient.validateProgress(4, previous: entry, episodes: 12))
        XCTAssertThrowsError(try AniListClient.validateProgress(13, previous: entry, episodes: 12))
        XCTAssertThrowsError(try AniListClient.validateProgress(0, previous: nil, episodes: nil))
        XCTAssertNoThrow(try AniListClient.validateProgress(10, previous: nil, episodes: nil))
    }
    func testMetadataDecodes() throws {
        let data = Data("""
        {"id":12,"title":{"romaji":"Test","english":null,"native":null},"episodes":12,"seasonYear":2026,"format":"TV"}
        """.utf8)
        let title = try JSONDecoder().decode(AniListTitle.self, from: data)
        XCTAssertEqual(title.displayTitle, "Test")
        XCTAssertEqual(title.episodes, 12)
    }
    func testPublicAniListSearchWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["ANICHILL_ANILIST_PUBLIC_TEST"] == "1" else { throw XCTSkip("Live AniList test not requested") }
        let results = try await AniListClient.shared.search("Fullmetal Alchemist")
        XCTAssertFalse(results.isEmpty)
        XCTAssertTrue(results.contains { $0.displayTitle.localizedCaseInsensitiveContains("Fullmetal") })
    }
}
