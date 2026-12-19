import Foundation
import XCTest
@testable import AniChillCore

final class DynamicScopeTests: XCTestCase {
    func testRouteMatchingAndTraversal() {
        let endpoint = "https://api.example.com/search"
        XCTAssertTrue(ReviewedNetworkScope.route(endpoint, permits: endpoint + "?q=motion%20preview"))
        XCTAssertFalse(ReviewedNetworkScope.route(endpoint, permits: endpoint + "/more"))
        let prefix = "https://api.example.com/catalog/"
        XCTAssertTrue(ReviewedNetworkScope.route(prefix, permits: prefix + "episodes/1?q=sub"))
        for url in ["https://api.example.com/catalogue/1", "https://api.example.com/catalog/../private", "https://api.example.com/catalog/%2e%2e/private", "https://api.example.com/catalog/%2Fprivate", "https://api.example.com.evil.test/catalog/1", "https://user@api.example.com/catalog/1"] {
            XCTAssertFalse(ReviewedNetworkScope.route(prefix, permits: url), url)
        }
        XCTAssertFalse(ReviewedNetworkScope.supportsRoute("https://api.example.com/"))
        XCTAssertFalse(ReviewedNetworkScope.supportsRoute(endpoint + "?x=1"))
    }
    func testDirectVideoRouteDoesNotPermitOtherFormatsOrHosts() {
        let scope = "https://media.example.com/videos/"
        XCTAssertTrue(ReviewedNetworkScope.mediaRoute(scope, permits: scope + "episode.mp4?token=sample"))
        XCTAssertFalse(ReviewedNetworkScope.mediaRoute(scope, permits: scope + "episode.m3u8"))
        XCTAssertFalse(ReviewedNetworkScope.mediaRoute(scope, permits: "https://media.example.com.evil.test/videos/episode.mp4"))
        XCTAssertFalse(ReviewedNetworkScope.mediaRoute(scope, permits: scope + "%2e%2e/private.mp4"))
        XCTAssertFalse(ReviewedNetworkScope.supportsMediaRoute("https://media.example.com/"))
    }
    @MainActor
    func testLiveDynamicModuleWhenRequested() async throws {
        guard let path = ProcessInfo.processInfo.environment["ANICHILL_DYNAMIC_FIXTURE"] else { throw XCTSkip("Dynamic module not requested") }
        let repository = try await RepositoryParser.fetch("https://raw.githubusercontent.com/Cyrixj/AniChill/main/repository.json")
        let info = try XCTUnwrap(repository.modules.first { $0.id == "anichill-dynamic-demo" })
        let data = try await ModulePackageDownload.fetch(info)
        XCTAssertEqual(data, try Data(contentsOf: URL(fileURLWithPath: path)))
        let package = try ModulePackageInspector.inspect(data, expected: info)
        XCTAssertEqual(package.digest, NetworkDemo.dynamicDigest)
        let grant = try VerifiedModuleGrant.locallyReviewed(package: package, metadataURLs: [], mediaURLs: [NetworkDemo.video, NetworkDemo.dynamicLow], metadataRoutes: [NetworkDemo.catalog], jsonPostURLs: ["https://api.example.com/graphql"])
        XCTAssertTrue(grant.permits(url: NetworkDemo.catalog + "?q=motion", method: "GET"))
        XCTAssertTrue(grant.permits(url: "https://api.example.com/graphql", method: "POST"))
        XCTAssertFalse(grant.permits(url: "https://api.example.com/graphql?x=1", method: "POST"))
        XCTAssertFalse(grant.permits(url: NetworkDemo.catalog, method: "POST"))
        let engine = try IsolatedModulePreview(authorizedPackage: package, grant: grant)
        try await engine.prepare()
        let result = try await engine.search("motion")
        XCTAssertFalse(result.isEmpty)
        let missing = try await engine.search("unknown title")
        XCTAssertTrue(missing.isEmpty)
        let card = try XCTUnwrap(result.first)
        let episodes = try await engine.episodes(card.href)
        let stream = try await engine.stream(XCTUnwrap(episodes.first).href, language: "sub", fresh: true)
        XCTAssertEqual(stream.choices.count, 2)
        XCTAssertNotNil(grant.approvedStream(stream))
    }
    @MainActor
    func testEmptyDiscoveryOptIn() async {
        let result = await UnifiedSourceSearch.run(query: "", sourceIDs:["one"], allowEmpty:true) { _, _ in
            [ModuleCard(id:"a",href:"a",title:"Example",image:nil)]
        }
        XCTAssertEqual(result.results.count,1)
    }
}
