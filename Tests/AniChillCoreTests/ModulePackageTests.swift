import Foundation
import XCTest
import ZIPFoundation
@testable import AniChillCore

final class ModulePackageTests: XCTestCase {
    private let manifest = """
    {"id":"test-video","name":"Test Video","contentType":"video","contractVersion":3,"moduleVersion":"1.0.0","config":{"runtime":{"mode":"local","entry":"index.js"}}}
    """
    private let script = "globalThis.searchResults = async () => [];"
    private func zip(_ entries: [(String, String)]) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try Archive(url: url, accessMode: .create)
        for (path, value) in entries {
            let bytes = Data(value.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: .deflate, provider: { position, size in
                bytes.subdata(in: Int(position)..<(Int(position) + size))
            })
        }
        return try Data(contentsOf: url)
    }
    func testValidArchiveAndDigest() throws {
        let data = try zip([("video/module.json", manifest), ("video/index.js", script)])
        let item = try ModulePackageInspector.inspect(data)
        XCTAssertEqual(item.manifest.id, "test-video")
        XCTAssertEqual(item.script, script)
        XCTAssertEqual(item.digest, PackageIntegrity.sha256(data))
    }
    func testHashAndIdentityMatches() throws {
        let data = try zip([("video/module.json", manifest), ("video/index.js", script)])
        let expected = try JSONDecoder().decode(ModuleInfo.self, from: Data("""
        {"moduleId":"test-video","version":"1.0.0","sha256":"\(PackageIntegrity.sha256(data))"}
        """.utf8))
        XCTAssertNoThrow(try ModulePackageInspector.inspect(data, expected: expected))
        let wrong = try JSONDecoder().decode(ModuleInfo.self, from: Data("""
        {"moduleId":"other","version":"1.0.0","sha256":"\(PackageIntegrity.sha256(data))"}
        """.utf8))
        XCTAssertThrowsError(try ModulePackageInspector.inspect(data, expected: wrong))
    }
    func testRejectBadHash() throws {
        let data = try zip([("video/module.json", manifest), ("video/index.js", script)])
        let expected = try JSONDecoder().decode(ModuleInfo.self, from: Data("""
        {"moduleId":"test-video","sha256":"\(String(repeating:"0",count:64))"}
        """.utf8))
        XCTAssertThrowsError(try ModulePackageInspector.inspect(data, expected: expected))
    }
    func testRejectMissingEntry() throws {
        XCTAssertThrowsError(try ModulePackageInspector.inspect(try zip([("video/module.json", manifest)])))
    }
    func testRejectUnexpectedExecutable() throws {
        XCTAssertThrowsError(try ModulePackageInspector.inspect(try zip([("video/module.json", manifest), ("video/index.js", script), ("video/binary.dylib", "x")])))
    }
    func testRejectMultipleManifests() throws {
        XCTAssertThrowsError(try ModulePackageInspector.inspect(try zip([("video/module.json", manifest), ("video/again.json", manifest), ("video/index.js", script)])))
    }
    func testRejectMultipleRoots() throws {
        XCTAssertThrowsError(try ModulePackageInspector.inspect(try zip([("video/module.json", manifest), ("other/index.js", script)])))
    }
    func testRejectTraversal() throws {
        XCTAssertThrowsError(try ModulePackageInspector.inspect(try zip([("video/module.json", manifest), ("video/../index.js", script)])))
    }
    func testRejectCaseDuplicate() throws {
        XCTAssertThrowsError(try ModulePackageInspector.inspect(try zip([("video/module.json", manifest), ("video/index.js", script), ("video/INDEX.js", script)])))
    }
    func testRejectInvalidZip() {
        XCTAssertThrowsError(try ModulePackageInspector.inspect(Data("not a zip".utf8)))
    }
    func testAsyncWebKitPreviewWhenRequested() async throws {
        guard let path = ProcessInfo.processInfo.environment["ANICHILL_ASYNC_FIXTURE"] else { throw XCTSkip("WebKit fixture not provided") }
        let item = try ModulePackageInspector.inspect(Data(contentsOf: URL(fileURLWithPath: path)))
        let runtime = try await IsolatedModulePreview(reviewedFixture: item, pinnedDigest: "952708d90145a0f07bfd314842f35e362d6e8caa6eb2d3a39f625f73ceb99afe")
        try await runtime.prepare()
        let cards = try await runtime.search("async")
        let card = try XCTUnwrap(cards.first)
        let details = try await runtime.details(card.href)
        XCTAssertEqual(details.id, card.id)
        let episodes = try await runtime.episodes(card.href)
        let episode = try XCTUnwrap(episodes.first)
        let result = try await runtime.stream(episode.href, language: "sub")
        XCTAssertEqual(result.validatedURL?.absoluteString, "https://example.com/anichill-original-demo.mp4")
    }

    @MainActor
    func testCommonJSFetchAdapterWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["ANICHILL_ASYNC_FIXTURE"] != nil else { throw XCTSkip("Live WebKit fixture not requested") }
        let source = """
        module.exports.default = {loaded:false};
        module.exports.default.searchResults = async function() {
          const request = new Request("\(NetworkDemo.catalog)", {headers: {Accept:"application/json", "Accept-Language":"en-US"}, credentials:"omit"});
          const response = await fetch(request);
          if (!response.ok || response.url !== "\(NetworkDemo.catalog)") throw new Error("HTTP");
          const rows = await response.json();
          this.loaded = true;
          return {results:rows.map(row => ({id:row.id,href:row.id,title:row.title}))};
        };
        module.exports.default.extractDetails = function(ref) { if (!this.loaded) throw new Error("State lost"); return {id:ref,href:ref,title:"Motion",description:"Test",genres:["Animation"],year:2026}; };
        module.exports.default.extractEpisodes = async () => ({episodes:[{number:"1",href:"one",subAvailable:true}]});
        """
        let item = try ModulePackageInspector.inspect(zip([("video/module.json", manifest), ("video/index.js", source)]))
        let runtime = try IsolatedModulePreview(reviewedFixture: item, pinnedDigest: item.digest, broker: ModuleFetchBroker())
        try await runtime.prepare()
        let cards = try await runtime.search("motion")
        XCTAssertEqual(cards.first?.id, "motion")
        let details = try await runtime.details("motion")
        XCTAssertEqual(details.genres, ["Animation"])
        XCTAssertEqual(details.year, 2026)
        let episodes = try await runtime.episodes("motion")
        XCTAssertEqual(episodes.first?.number, 1)
        XCTAssertEqual(episodes.first?.title, "Episode 1")
        let blockedSource = """
        async function searchResults(q) {
          try { await fetch("https://example.com/api/catalog?query=test"); } catch (_) {}
          return [];
        }
        """
        let blocked = try ModulePackageInspector.inspect(zip([("video/module.json", manifest), ("video/index.js", blockedSource)]))
        let blockedRuntime = try IsolatedModulePreview(reviewedFixture: blocked, pinnedDigest: blocked.digest, broker: ModuleFetchBroker())
        try await blockedRuntime.prepare()
        let observation = await blockedRuntime.catalogueObservation("test")
        XCTAssertTrue(observation.cards.isEmpty)
        XCTAssertNotNil(observation.issue)
        XCTAssertEqual(observation.diagnostic?.reason, .endpoint)
        XCTAssertFalse(observation.issue?.contains("query=test") ?? true)
    }

    func testFlatArchiveFormat() throws {
        let data = try zip([("module.json", manifest), ("index.js", script)])
        let item = try ModulePackageInspector.inspect(data)
        XCTAssertEqual(item.manifest.id, "test-video")
        XCTAssertEqual(item.script, script)
        XCTAssertThrowsError(try ModulePackageInspector.inspect(zip([("module.json",manifest), ("index.js",script), ("native.dylib","data")])))
        XCTAssertThrowsError(try ModulePackageInspector.inspect(zip([("module.json",manifest), ("index.js",script), ("nested/module.json",manifest)])))
    }

    func testLiveSynthetiqArchiveInspectionWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["ANICHILL_SYNTHETIQ_INSPECT"] == "1" else { throw XCTSkip("Live external archive inspection not requested") }
        let index = try await RepositoryParser.fetch(BuiltInRepositories.synthetiq)
        for id in ["synthetiq-anime-v1","anipm-v1"] {
            let entry = try XCTUnwrap(index.modules.first(where: {$0.id == id}))
            let bytes = try await ModulePackageDownload.fetch(entry)
            let actual = try ModulePackageInspector.inspect(bytes, expected: entry)
            XCTAssertEqual(actual.manifest.id, id)
            XCTAssertEqual(actual.digest, entry.sha256)
            XCTAssertTrue(actual.files.contains("module.json"))
            XCTAssertTrue(actual.files.contains("index.js"))
            XCTAssertEqual(actual.manifest.contractVersion, 4)
            // Only archive and metadata inspection; external JS is not executed.
        }
    }
}
