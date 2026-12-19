import Foundation
import XCTest
import CryptoKit
@testable import AniChillCore

final class ModuleAuthorizationTests: XCTestCase {
    private let manifestJSON = """
    {"id":"signed-source","name":"Signed Source","contentType":"video","contractVersion":3,"moduleVersion":"1.0.0","config":{"runtime":{"mode":"local","entry":"index.js"}}}
    """
    private let digest = String(repeating: "a", count: 64)
    private func makeGrant(key: P256.Signing.PrivateKey, url: String = NetworkDemo.catalog, digest: String? = nil) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: [
            "version": 1, "moduleId": "signed-source", "moduleVersion": "1.0.0",
            "sha256": digest ?? self.digest, "metadataURLs": [url], "mediaURLs": [NetworkDemo.video]
        ])
        return try JSONSerialization.data(withJSONObject: [
            "payload": data.base64EncodedString(),
            "signature": try key.signature(for: data).rawRepresentation.base64EncodedString()
        ])
    }

    func testSignedGrantBindsPackageAndLimitsRequests() throws {
        let key = P256.Signing.PrivateKey()
        let manifest = try ModuleManifest.decode(Data(manifestJSON.utf8))
        let envelope = try makeGrant(key: key)
        let grant = try VerifiedModuleGrant.verify(envelope, trustedKey: key.publicKey.x963Representation, manifest: manifest, digest: digest)
        XCTAssertTrue(grant.permits(url: NetworkDemo.catalog, method: "GET"))
        XCTAssertFalse(grant.permits(url: NetworkDemo.video, method: "GET"))
        XCTAssertFalse(grant.permits(url: NetworkDemo.catalog, method: "POST"))
        XCTAssertEqual(grant.approvedStream(try JSONDecoder().decode(ModuleStream.self, from: JSONEncoder().encode(NetworkDemo.video)))?.absoluteString, NetworkDemo.video)
        XCTAssertThrowsError(try VerifiedModuleGrant.verify(envelope, trustedKey: P256.Signing.PrivateKey().publicKey.x963Representation, manifest: manifest, digest: digest))
        XCTAssertThrowsError(try VerifiedModuleGrant.verify(envelope, trustedKey: key.publicKey.x963Representation, manifest: manifest, digest: String(repeating: "b", count: 64)))
        var changed = try JSONSerialization.jsonObject(with: envelope) as! [String: String]
        changed["payload"] = Data("changed".utf8).base64EncodedString()
        XCTAssertThrowsError(try VerifiedModuleGrant.verify(JSONSerialization.data(withJSONObject: changed), trustedKey: key.publicKey.x963Representation, manifest: manifest, digest: digest))
    }

    func testRejectUnapprovedOrAmbiguousURLs() throws {
        let key = P256.Signing.PrivateKey()
        let manifest = try ModuleManifest.decode(Data(manifestJSON.utf8))
        for url in ["https://127.0.0.1/a/b/c/d", NetworkDemo.catalog + "?x=1", NetworkDemo.catalog + "#x",
                    "https://raw.githubusercontent.com:443/a/b/c/d", "https://raw.githubusercontent.com/a/b/c/../d",
                    "https://raw.githubusercontent.com/a/b/c/%2e%2e/d", "https://raw.githubusercontent.com.evil.example/a/b/c/d"] {
            XCTAssertThrowsError(try VerifiedModuleGrant.verify(makeGrant(key: key, url: url), trustedKey: key.publicKey.x963Representation, manifest: manifest, digest: digest))
        }
    }

    @MainActor
    func testSignedInstalledSourceWhenRequested() async throws {
        guard let root = ProcessInfo.processInfo.environment["ANICHILL_SIGNED_FIXTURE"] else { throw XCTSkip("Signed fixture not requested") }
        let dir = URL(fileURLWithPath: root)
        let repository = try await RepositoryParser.fetch("https://raw.githubusercontent.com/Cyrixj/AniChill/main/repository.json")
        let entry = try XCTUnwrap(repository.modules.first(where: { $0.id == "anichill-network-demo" }))
        let downloaded = try await ModulePackageDownload.fetch(entry)
        XCTAssertEqual(downloaded, try Data(contentsOf: dir.appendingPathComponent("anichill-network-demo.zip")))
        let package = try ModulePackageInspector.inspect(downloaded, expected: entry)
        let key = try XCTUnwrap(Data(base64Encoded: String(contentsOf: dir.appendingPathComponent("anichill-demo-publisher.txt"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        let envelope = try Data(contentsOf: dir.appendingPathComponent("anichill-demo-grant.json"))
        let grant = try VerifiedModuleGrant.verify(envelope, trustedKey: key, manifest: package.manifest, digest: package.digest)
        let engine = try IsolatedModulePreview(authorizedPackage: package, grant: grant)
        try await engine.prepare()
        let cards = try await engine.search("motion")
        let card = try XCTUnwrap(cards.first)
        let details = try await engine.details(card.href)
        let episodes = try await engine.episodes(card.href)
        XCTAssertEqual(details.title, card.title)
        let episode = try XCTUnwrap(episodes.first)
        let stream = try await engine.stream(episode.href, language: "sub")
        XCTAssertEqual(grant.approvedStream(stream)?.absoluteString, NetworkDemo.video)
    }
}
