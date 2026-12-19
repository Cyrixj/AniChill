import Foundation
import XCTest
@testable import AniChillCore

final class DiscoveryTests: XCTestCase {
    func testQualityAlternativesAndSafeSelection() throws {
        let data = Data("""
        {"streams":["270p","https://example.com/270.mp4","144p","https://example.com/144.mp4"],"streamType":"mp4"}
        """.utf8)
        let stream = try JSONDecoder().decode(ModuleStream.self, from: data)
        XCTAssertEqual(stream.choices.map(\.label), ["270p","144p"])
        XCTAssertEqual(stream.selecting(stream.choices[1])?.url, "https://example.com/144.mp4")
        XCTAssertNil(stream.selecting(ModuleStreamChoice(label:"unknown",url:"https://example.com/no.mp4")))
        for invalid in [
            "{\"streams\":[\"720p\"]}",
            "{\"streams\":[\"a\",\"file:///tmp/x\"]}",
            "{\"streams\":[\"a\",\"https://example.com/a\",\"b\",\"https://example.com/a\"]}"
        ] { XCTAssertThrowsError(try JSONDecoder().decode(ModuleStream.self, from: Data(invalid.utf8))) }
    }

    func testV4RequiresIdentityAndCaps() throws {
        let invalid = Data("""
        {"id":"v4","name":"V4","contentType":"video","contractVersion":4,"moduleVersion":"1","config":{"runtime":{"mode":"local","entry":"index.js"},"capabilities":{"discovery_v1":true}}}
        """.utf8)
        XCTAssertThrowsError(try ModuleManifest.decode(invalid))
    }

    func testModuleUpdateScope() throws {
        let candidate = try JSONDecoder().decode(ModuleInfo.self, from: Data("""
        {"moduleId":"demo","contentType":"video","version":"2","packageUrl":"https://example.com/demo.zip","sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}
        """.utf8))
        let repo = "https://example.com/repository.json"
        XCTAssertEqual(ModuleUpdateStatus.compare(id:"demo",version:"1",digest:String(repeating:"a",count:64),repositoryURL:repo,candidate:candidate,candidateRepository:repo),.versionChanged)
        XCTAssertEqual(ModuleUpdateStatus.compare(id:"demo",version:"2",digest:String(repeating:"a",count:64),repositoryURL:repo,candidate:candidate,candidateRepository:repo),.republished)
        XCTAssertEqual(ModuleUpdateStatus.compare(id:"demo",version:"2",digest:String(repeating:"b",count:64),repositoryURL:repo,candidate:candidate,candidateRepository:repo),.current)
        XCTAssertEqual(ModuleUpdateStatus.compare(id:"demo",version:"1",digest:String(repeating:"a",count:64),repositoryURL:nil,candidate:candidate,candidateRepository:repo),.differentRepository)
    }

    @MainActor
    func testLiveDiscoveryFixtureWhenRequested() async throws {
        guard let root = ProcessInfo.processInfo.environment["ANICHILL_DISCOVERY_FIXTURE"] else { throw XCTSkip("Discovery fixture not requested") }
        let directory = URL(fileURLWithPath: root)
        let repo = try await RepositoryParser.fetch("https://raw.githubusercontent.com/Cyrixj/AniChill/main/repository.json")
        let entry = try XCTUnwrap(repo.modules.first(where: { $0.id == "anichill-discovery-demo" }))
        let downloaded = try await ModulePackageDownload.fetch(entry)
        XCTAssertEqual(downloaded, try Data(contentsOf: directory.appendingPathComponent("anichill-discovery-demo.zip")))
        let package = try ModulePackageInspector.inspect(downloaded, expected: entry)
        XCTAssertTrue(package.manifest.supportsDiscovery)
        let key = try XCTUnwrap(Data(base64Encoded: String(contentsOf: directory.appendingPathComponent("anichill-discovery-publisher.txt"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        let grant = try VerifiedModuleGrant.verify(Data(contentsOf: directory.appendingPathComponent("anichill-discovery-grant.json")), trustedKey: key, manifest: package.manifest, digest: package.digest)
        let runtime = try IsolatedModulePreview(authorizedPackage: package, grant: grant)
        try await runtime.prepare()
        let home = try await runtime.discoveryHome()
        let section = try XCTUnwrap(home.sections.first)
        let card = try XCTUnwrap(section.items.first)
        let feed = try await runtime.discoveryFeed(section.id, page: 1)
        XCTAssertEqual(feed.items, section.items)
        let search = try await runtime.search("motion")
        XCTAssertEqual(search, section.items)
        let details = try await runtime.details(card.href)
        XCTAssertEqual(details.id, card.id)
        let episodes = try await runtime.episodes(card.href)
        let episode = try XCTUnwrap(episodes.first)
        let stream = try await runtime.stream(episode.href, language: "sub", fresh: true)
        XCTAssertEqual(stream.choices.count, 2)
        for choice in stream.choices {
            let selected = try XCTUnwrap(stream.selecting(choice))
            XCTAssertNotNil(grant.approvedStream(selected))
        }
    }
}
