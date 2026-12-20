import Foundation
import XCTest
@testable import AniChillCore

final class NetworkDemoTests: XCTestCase {
    @MainActor
    func testRequestScope() {
        XCTAssertTrue(ModuleFetchBroker.permits(url: NetworkDemo.catalog, method: "GET"))
        for url in ["http://raw.githubusercontent.com", "https://127.0.0.1", NetworkDemo.catalog + "?other=1", NetworkDemo.video] {
            XCTAssertFalse(ModuleFetchBroker.permits(url: url, method: "GET"))
        }
        XCTAssertFalse(ModuleFetchBroker.permits(url: NetworkDemo.catalog, method: "POST"))
    }

    @MainActor
    func testDetailedRequestDenials() {
        let broker = ModuleFetchBroker()
        XCTAssertNil(broker.denial(url: NetworkDemo.catalog, method: "GET", headers: ["Accept":"application/json, text/html;q=0.9, */*;q=0.1"]))
        XCTAssertEqual(broker.denial(url: NetworkDemo.catalog, method: "DELETE", headers: [:]), .method)
        XCTAssertEqual(broker.denial(url: NetworkDemo.video, method: "GET", headers: [:]), .endpoint)
        XCTAssertEqual(broker.denial(url: NetworkDemo.catalog, method: "GET", headers: ["Authorization":"secret"]), .headers)
        XCTAssertFalse(ModuleFetchBroker.acceptsHeaders(["Accept":"text/plain\r\nX-Test: secret"], method: "GET"))
        XCTAssertFalse(ModuleFetchBroker.acceptsHeaders(["Accept":"text/plain;q=2"], method: "GET"))
        let diagnostic = SourceRequestDiagnostic(reason: .endpoint, url: "https://example.com/api/search?token=secret", method: "GET")
        XCTAssertEqual(diagnostic.suggestedRoute, "https://example.com/api/search")
        XCTAssertFalse(diagnostic.message.contains("secret"))
        XCTAssertNil(SourceRequestDiagnostic(reason: .endpoint, url: "https://example.com/api/", method: "GET").suggestedRoute)
        XCTAssertNil(SourceRequestDiagnostic(reason: .endpoint, url: "https://example.com/api/search", method: "POST").suggestedRoute)
    }

    @MainActor
    func testStreamScope() throws {
        let decoder = JSONDecoder()
        let approved = try decoder.decode(ModuleStream.self, from: JSONEncoder().encode(NetworkDemo.video))
        let other = try decoder.decode(ModuleStream.self, from: JSONEncoder().encode("https://example.com/movie.mp4"))
        XCTAssertNotNil(ModuleFetchBroker.approvedStream(approved))
        XCTAssertNil(ModuleFetchBroker.approvedStream(other))
    }

    @MainActor
    func testLiveNetworkModuleWhenRequested() async throws {
        guard let path = ProcessInfo.processInfo.environment["ANICHILL_NETWORK_FIXTURE"] else { throw XCTSkip("Live fixture not requested") }
        let package = try ModulePackageInspector.inspect(Data(contentsOf: URL(fileURLWithPath: path)))
        let runtime = try IsolatedModulePreview(reviewedFixture: package, pinnedDigest: NetworkDemo.packageDigest, broker: ModuleFetchBroker())
        try await runtime.prepare()
        let cards = try await runtime.search("motion")
        let card = try XCTUnwrap(cards.first)
        let details = try await runtime.details(card.href)
        XCTAssertEqual(details.title, card.title)
        let episodes = try await runtime.episodes(card.href)
        let episode = try XCTUnwrap(episodes.first)
        let stream = try await runtime.stream(episode.href, language: "sub")
        XCTAssertEqual(ModuleFetchBroker.approvedStream(stream)?.absoluteString, NetworkDemo.video)
        let key = LocalEpisodeKey(title: .init(sourceID: NetworkDemo.builtInSourceID, reference: card.href), reference: episode.href, language: "sub")
        let next = try XCTUnwrap(LocalWatch.nextAfter(episodes, current: key))
        XCTAssertEqual(next.number, 2)
        let nextStream = try await runtime.stream(next.href, language: key.language, fresh: true)
        XCTAssertEqual(ModuleFetchBroker.approvedStream(nextStream)?.absoluteString, NetworkDemo.video)
        let empty = try await runtime.search("no-match")
        XCTAssertTrue(empty.isEmpty)
        let small = try await ModuleFetchBroker.fetchCatalog(limit: 1)
        XCTAssertEqual(small["bodyDropped"] as? Bool, true)
    }
}
