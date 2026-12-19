import Foundation
import XCTest
@testable import AniChillCore

final class RepositoryTests: XCTestCase {
    private func parse(_ string: String) throws -> RepositoryIndex { try RepositoryParser.decode(Data(string.utf8)) }
    func testSignedIndexMetadata() throws {
        let index = try parse("""
        {"schemaVersion":1,"repositoryId":"demo","name":"Demo sources","publicKeyJwk":{"kty":"EC","crv":"P-256","x":"demo","y":"demo"},"modules":[{"moduleId":"a","name":"Demo anime","contentType":"video","version":"1.2.0","packageUrl":"https://example.com/a.zip","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","signature":"demo","presentation":{"category":"Anime","languages":["sub","dub"],"recommended":true}},{"moduleId":"b","contentType":"image","packageUrl":"https://example.com/b.zip"}]}
        """)
        XCTAssertEqual(index.modules.count, 2)
        XCTAssertEqual(index.modules.filter(\.isVideo).map(\.id), ["a"])
        XCTAssertEqual(index.modules[0].presentation?.languages, ["sub", "dub"])
        XCTAssertEqual(index.publicKeyJwk?.crv, "P-256")
    }
    func testLegacyIndex() throws {
        let index = try parse("""
        {"name":"Legacy","modules":[{"id":"sample","packageUrl":"https://example.com/sample.zip"}]}
        """)
        XCTAssertEqual(index.modules.first?.id, "sample")
    }
    func testRelativeCatalogue() throws {
        let index = try parse("""
        {"schemaVersion":1,"name":"Catalogue","modules":[{"file":"modules/sample.zip","presentation":{"category":"Anime"}}]}
        """)
        XCTAssertTrue(index.modules[0].isVideo)
    }
    func testRejectDuplicates() { XCTAssertThrowsError(try parse("""
        {"name":"Duplicate","modules":[{"id":"a"},{"id":"a"}]}
        """)) }
    func testRejectSchema() { XCTAssertThrowsError(try parse("""
        {"schemaVersion":9,"name":"Bad","modules":[]}
        """)) }
    func testRejectInsecurePackage() { XCTAssertThrowsError(try parse("""
        {"name":"Bad","modules":[{"id":"a","packageUrl":"http://example.com/a.zip"}]}
        """)) }
    func testRejectTraversal() { XCTAssertThrowsError(try parse("""
        {"name":"Bad","modules":[{"file":"../a.zip"}]}
        """)) }
    func testRejectBadHash() { XCTAssertThrowsError(try parse("""
        {"name":"Bad","modules":[{"id":"a","sha256":"invalid"}]}
        """)) }
    func testGitHubNormalization() throws {
        XCTAssertEqual(try RepositoryParser.indexURL("https://github.com/example/modules").absoluteString, "https://raw.githubusercontent.com/example/modules/main/repository.json")
        XCTAssertThrowsError(try RepositoryParser.indexURL("file:///tmp/a"))
    }
    func testManifestAndHandlerNames() throws {
        let manifest = try ModuleManifest.decode(Data("""
        {"id":"demo","name":"Demo","contentType":"video","contractVersion":3,"moduleVersion":"1.0.0","config":{"runtime":{"mode":"local","entry":"index.js"},"caps":{"timeoutMs":12000}}}
        """.utf8))
        XCTAssertEqual(manifest.config.runtime.entry, "index.js")
        XCTAssertEqual(ModuleManifest.videoHandlers.count, 4)
    }
}
