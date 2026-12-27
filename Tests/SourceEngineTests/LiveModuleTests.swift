import XCTest
@testable import SourceEngine

/// Uses the real internet, so these run only when CI sets ANICHILL_LIVE=1.
/// They cover the Synthetiq repository format and Deutsche Welle's own
/// free-to-air channels from that catalogue.
final class LiveModuleTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ANICHILL_LIVE"] == "1", "live tests are off")
    }

    func testSynthetiqRepositoryAndBroadcasterModule() async throws {
        let url = try XCTUnwrap(ModuleRepository.candidates(for: "https://github.com/kas021/Synthetiq-Modules").first)
        let (index, response) = try await URLSession.shared.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        print("LIVE repository answer: HTTP \(status), \(index.count) bytes from \(url)")
        // GitHub limits its own shared test machines now and then; that says nothing about the repository.
        try XCTSkipIf(status == 429 || status >= 500, "GitHub answered HTTP \(status)")
        XCTAssertEqual(status, 200)
        let repository = try ModuleRepository.decode(index, url: url)
        XCTAssertEqual(repository.trust, .signed)
        XCTAssertEqual(repository.skippedEntries, 0)
        print("LIVE repository: \(repository.modules.count) modules, \(repository.videoModules.count) video")

        let listing = try XCTUnwrap(repository.modules.first { $0.moduleId == "dw-live-v1" })
        let (archive, _) = try await URLSession.shared.data(from: try XCTUnwrap(URL(string: listing.packageUrl)))
        let package = try ModulePackage(data: archive, listing: listing)
        let permissions = ModulePermissions(package: package)
        print("LIVE permissions: \(permissions.allHosts)")
        let client = try SourceClient(package: package, approval: ModuleApproval(moduleId: listing.moduleId, sha256: package.sha256, permissions: permissions),
                                      transport: URLSessionTransport())
        let sections = try await client.home()
        XCTAssertFalse(sections.flatMap(\.items).isEmpty)
        let found = try await client.search("english")
        let item = try XCTUnwrap(found.first)
        let details = try await client.details(item.ref)
        XCTAssertFalse(details.item.title.isEmpty)
        let episodes = try await client.episodes(item.ref)
        let stream = try await client.stream(try XCTUnwrap(episodes.first).ref, audio: .sub)
        XCTAssertTrue(stream.isLive)
        print("LIVE stream: \(stream.options.map { $0.url.host ?? "" }), traffic: \(client.runtime.traffic.map { "\($0.host) \($0.status)" })")
        let (playlist, response) = try await URLSession.shared.data(from: stream.options[0].url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: playlist, as: UTF8.self).contains("#EXTM3U"))
    }
}
