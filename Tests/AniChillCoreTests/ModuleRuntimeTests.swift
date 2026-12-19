import Foundation
import XCTest
import CryptoKit
@testable import AniChillCore

final class ModuleRuntimeTests: XCTestCase {
    func testCompleteDemoContract() async throws {
        try await MainActor.run {
            let runtime = try BundledDemoRuntime()
            let cards = try runtime.search("motion")
            XCTAssertEqual(cards.count, 1)
            let card = try XCTUnwrap(cards.first)
            let details = try runtime.details(card.href)
            XCTAssertEqual(details.id, card.id)
            let episodes = try runtime.episodes(card.href)
            let episode = try XCTUnwrap(episodes.first)
            XCTAssertTrue(episode.subAvailable)
            XCTAssertFalse(episode.dubAvailable)
            let stream = try runtime.stream(episode.href, language: "sub")
            XCTAssertEqual(stream.validatedURL?.absoluteString, BundledDemoRuntime.mediaReference)
            XCTAssertEqual(stream.streamType, "mp4")
            XCTAssertEqual(stream.isLive, false)
        }
    }
    func testEmptyAndUnknownReferences() async throws {
        try await MainActor.run {
            let runtime = try BundledDemoRuntime()
            XCTAssertTrue(try runtime.search("not present").isEmpty)
            XCTAssertThrowsError(try runtime.details("unknown"))
            XCTAssertThrowsError(try runtime.stream("unknown", language: "sub"))
        }
    }
    func testInvalidURLRejected() throws {
        XCTAssertThrowsError(try JSONDecoder().decode(ModuleStream.self, from: Data("\"file:///etc/passwd\"".utf8)))
    }
    func testStringStream() throws {
        let result = try JSONDecoder().decode(ModuleStream.self, from: Data("\"https://example.com/test.mp4\"".utf8))
        XCTAssertEqual(result.validatedURL?.host, "example.com")
    }
    func testPackageHash() throws {
        let bytes = Data("abc".utf8)
        let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        try PackageIntegrity.verifyHash(bytes, expected: digest)
        XCTAssertThrowsError(try PackageIntegrity.verifyHash(Data("tampered".utf8), expected: digest))
    }
    func testPublisherSignature() throws {
        let key = P256.Signing.PrivateKey()
        let data = Data("original message".utf8)
        let signature = try key.signature(for: data).rawRepresentation
        try PackageIntegrity.verifyP256(signedBytes: data, rawSignature: signature, pinnedX963Key: key.publicKey.x963Representation)
        XCTAssertThrowsError(try PackageIntegrity.verifyP256(signedBytes: Data("different".utf8), rawSignature: signature, pinnedX963Key: key.publicKey.x963Representation))
        XCTAssertThrowsError(try PackageIntegrity.verifyP256(signedBytes: data, rawSignature: signature, pinnedX963Key: P256.Signing.PrivateKey().publicKey.x963Representation))
    }
    func testLiveRepositorySchemaWhenProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["ANICHILL_LIVE_INDEX"] else { throw XCTSkip("Live index not provided") }
        let index = try RepositoryParser.decode(Data(contentsOf: URL(fileURLWithPath: path)))
        XCTAssertFalse(index.modules.isEmpty)
        XCTAssertFalse(index.modules.filter(\.isVideo).isEmpty)
        XCTAssertNotNil(index.publicKeyJwk)
        print("Live repository schema: \(index.modules.count) entries; \(index.modules.filter(\.isVideo).count) video")
    }
}
