import CryptoKit
import XCTest
@testable import SourceEngine

final class RepositoryTests: XCTestCase {
    private let url = URL(string: "https://raw.githubusercontent.com/a/b/main/repository.json")!

    func testAddressForms() throws {
        XCTAssertEqual(try ModuleRepository.candidates(for: " github.com/kas021/Synthetiq-Modules ").first?.absoluteString,
                       "https://raw.githubusercontent.com/kas021/Synthetiq-Modules/main/repository.json")
        XCTAssertEqual(try ModuleRepository.candidates(for: "https://github.com/a/b.git").map(\.absoluteString),
                       ["https://raw.githubusercontent.com/a/b/main/repository.json", "https://raw.githubusercontent.com/a/b/master/repository.json"])
        XCTAssertEqual(try ModuleRepository.candidates(for: "https://github.com/a/b/tree/dev/v9/live").first?.absoluteString,
                       "https://raw.githubusercontent.com/a/b/dev/v9/live/repository.json")
        XCTAssertEqual(try ModuleRepository.candidates(for: "https://example.com/index.json").map(\.absoluteString), ["https://example.com/index.json"])
        for bad in ["http://example.com/x.json", "ftp://a.com", "https://user:pw@example.com", "nonsense", ""] {
            XCTAssertThrowsError(try ModuleRepository.candidates(for: bad), bad)
        }
    }

    private func signedIndex(_ key: P256.Signing.PrivateKey, tamper: Bool = false) throws -> Data {
        func sign(_ text: String) throws -> String { try key.signature(for: Data(text.utf8)).rawRepresentation.base64EncodedString() }
        func b64(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let raw = key.publicKey.rawRepresentation
        let module = try sign("m1\n1.0\nfam\nID-1\n7\nvideo\n9.0\n1000\n/p/m1.zip\nabc")
        let bundle = "bundle-signature"
        let index = try sign("1\nrepo\nRepo\ntrue\n1000\n\(bundle)\n\(module)")
        return Data("""
        {"schemaVersion":1,"repositoryId":"repo","name":"Repo","enabled":true,"publishedAtMs":1000,
         "publicKeyJwk":{"kty":"EC","crv":"P-256","x":"\(b64(raw.prefix(32)))","y":"\(b64(raw.suffix(32)))"},
         "bundle":{"signature":"\(bundle)"},
         "modules":[{"moduleId":"m1","name":"M","moduleFamilyId":"fam","moduleIdentity":"ID-1","moduleIdentityNumber":7,"contentType":"video",
           "version":"1.0","minAppVersion":"9.0","packageUrl":"https://e.com/p/m1.zip","packagePath":"/p/m1.zip","sha256":"\(tamper ? "abd" : "abc")",
           "publishedAtMs":1000,"signature":"\(module)","presentation":{"category":"Anime"}}],
         "signature":"\(index)"}
        """.utf8)
    }

    func testSignaturesAndPinning() throws {
        let key = P256.Signing.PrivateKey()
        let repository = try ModuleRepository.decode(signedIndex(key), url: url)
        XCTAssertEqual(repository.trust, .signed)
        XCTAssertEqual(repository.videoModules.map(\.name), ["M"])
        XCTAssertNoThrow(try ModuleRepository.decode(signedIndex(key), url: url, pinned: repository.publisher))
        XCTAssertThrowsError(try ModuleRepository.decode(signedIndex(key, tamper: true), url: url)) { XCTAssertEqual($0 as? RepositoryError, .badSignature) }
        XCTAssertThrowsError(try ModuleRepository.decode(signedIndex(P256.Signing.PrivateKey()), url: url, pinned: repository.publisher)) {
            XCTAssertEqual($0 as? RepositoryError, .publisherChanged)
        }
    }

    func testMalformedEntriesAreSkipped() throws {
        let data = Data(#"{"name":"R","modules":[{"id":"ok","file":"mods/ok.zip"},{"name":"no id"},{"id":"insecure","packageUrl":"http://e.com/a.zip"},{"id":"ok","file":"dup.zip"}]}"#.utf8)
        let repository = try ModuleRepository.decode(data, url: url)
        XCTAssertEqual(repository.trust, .unsigned)
        XCTAssertEqual(repository.modules.map(\.packageUrl), ["https://raw.githubusercontent.com/a/b/main/mods/ok.zip"])
        XCTAssertEqual(repository.skippedEntries, 3)
        XCTAssertThrowsError(try ModuleRepository.decode(Data("<html>".utf8), url: url))
        XCTAssertThrowsError(try ModuleRepository.decode(Data(#"{"schemaVersion":9,"modules":[]}"#.utf8), url: url))
    }

    func testVersionOrder() {
        XCTAssertTrue(VersionOrder.isNewer("1.0.5-beta.11", than: "1.0.5-beta.9"))
        XCTAssertTrue(VersionOrder.isNewer("1.0.5", than: "1.0.5-beta.11"))
        XCTAssertTrue(VersionOrder.isNewer("1.10.0", than: "1.9.9"))
        XCTAssertFalse(VersionOrder.isNewer("4.1.0", than: "4.1"))
    }
}
