import Foundation
import XCTest
@testable import AniChillCore

final class ReviewedSourceTests: XCTestCase {
    func testExactPublicHTTPSMetadata() {
        XCTAssertTrue(ReviewedNetworkScope.supportsMetadata("https://api.example.com/catalog?q=motion"))
        for url in ["http://example.com/a","https://127.0.0.1/a","https://router.local/a","https://example.com:8443/a","https://user@example.com/a","https://example.com/a#x","https://localhost/a"] {
            XCTAssertFalse(ReviewedNetworkScope.supportsMetadata(url), url)
        }
        XCTAssertFalse(ReviewedNetworkScope.immutableHLSResource(HLSFixture.previewURL))
        XCTAssertTrue(HLSFixture.moduleMedia.allSatisfy(ReviewedNetworkScope.immutableHLSResource))
    }

    func testHLSReferences() throws {
        let urls = Set(HLSFixture.moduleMedia)
        let root = try XCTUnwrap(URL(string: HLSFixture.moduleMedia[0]))
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\nmotion.m3u8"
        XCTAssertEqual(try ModuleHLSPreflight.references(master, playlist: root, allowed: urls).map(\.lastPathComponent), ["motion.m3u8"])
        XCTAssertThrowsError(try ModuleHLSPreflight.references(master, playlist: root, allowed: [root.absoluteString]))
        let media = try XCTUnwrap(URL(string: HLSFixture.moduleMedia[2]))
        XCTAssertEqual(try ModuleHLSPreflight.references("#EXTM3U\n#EXTINF:2,\nmotion-00.ts\n#EXT-X-ENDLIST", playlist: media, allowed: urls).count, 1)
        for path in ["../motion-00.ts","https://elsewhere.example/a.ts","motion-00.ts?x=1","unknown.ts"] {
            XCTAssertThrowsError(try ModuleHLSPreflight.references("#EXTM3U\n#EXTINF:2,\n\(path)\n#EXT-X-ENDLIST", playlist: media, allowed: urls))
        }
        XCTAssertThrowsError(try ModuleHLSPreflight.references("#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"key\"\n#EXTINF:2,\nmotion-00.ts\n#EXT-X-ENDLIST", playlist: media, allowed: urls))
        XCTAssertThrowsError(try ModuleHLSPreflight.references("#EXTM3U\n#EXTINF:2,\nmotion-00.ts", playlist: media, allowed: urls))
    }

    @MainActor
    func testLiveReviewedHLSModuleWhenRequested() async throws {
        guard let root = ProcessInfo.processInfo.environment["ANICHILL_REVIEWED_FIXTURE"] else { throw XCTSkip("Reviewed fixture not requested") }
        let repo = try await RepositoryParser.fetch("https://raw.githubusercontent.com/Cyrixj/AniChill/main/repository.json")
        let entry = try XCTUnwrap(repo.modules.first(where: { $0.id == "anichill-hls-demo" }))
        let downloaded = try await ModulePackageDownload.fetch(entry)
        XCTAssertEqual(downloaded, try Data(contentsOf: URL(fileURLWithPath: root)))
        let package = try ModulePackageInspector.inspect(downloaded, expected: entry)
        XCTAssertEqual(package.digest, HLSFixture.moduleDigest)
        let grant = try VerifiedModuleGrant.locallyReviewed(package: package, metadataURLs: [HLSFixture.moduleMetadata], mediaURLs: HLSFixture.moduleMedia)
        XCTAssertFalse(grant.publisherVerified)
        XCTAssertTrue(grant.permits(url: HLSFixture.moduleMetadata, method: "HEAD"))
        XCTAssertFalse(grant.permits(url: HLSFixture.moduleMetadata, method: "POST"))
        XCTAssertFalse(grant.permits(url: HLSFixture.moduleMetadata + "?other=1", method: "GET"))
        let runtime = try IsolatedModulePreview(authorizedPackage: package, grant: grant)
        try await runtime.prepare()
        let home = try await runtime.discoveryHome()
        let card = try XCTUnwrap(home.sections.first?.items.first)
        let cards = try await runtime.search("motion")
        XCTAssertEqual(cards.first, card)
        let detail = try await runtime.details(card.href)
        XCTAssertEqual(detail.id, card.id)
        let episodes = try await runtime.episodes(card.href)
        let episode = try XCTUnwrap(episodes.first)
        let stream = try await runtime.stream(episode.href, language: "sub", fresh: true)
        let url = try XCTUnwrap(grant.approvedStream(stream))
        XCTAssertEqual(url.absoluteString, HLSFixture.moduleMedia[0])
        try await ModuleHLSPreflight.verify(url, grant: grant)
        let incomplete = try VerifiedModuleGrant.locallyReviewed(package: package, metadataURLs: [], mediaURLs: [url.absoluteString])
        do {
            try await ModuleHLSPreflight.verify(url, grant: incomplete)
            XCTFail("Incomplete graph authorized")
        } catch { }
    }
}
