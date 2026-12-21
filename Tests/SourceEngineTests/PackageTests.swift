import XCTest
@testable import SourceEngine

final class PackageTests: XCTestCase {
    func testLayouts() throws {
        let nested = try Fixture.package("function searchResults(){return []}")
        XCTAssertEqual(nested.manifest.id, "test-module")
        let flat = try ModulePackage(data: Fixture.zip(["module.json": Fixture.manifest(), "index.js": "1"]))
        XCTAssertEqual(flat.script, "1")
        let legacy = try ModulePackage(data: Fixture.zip(["a.json": #"{"id":"old","name":"Old","version":"3","contractVersion":2}"#, "main.js": "2"]))
        XCTAssertEqual(legacy.manifest.version, "3")
        XCTAssertEqual(legacy.script, "2")
    }

    func testRejections() throws {
        func error(_ files: [String: String]) -> PackageError? {
            do { _ = try ModulePackage(data: Fixture.zip(files)); return nil } catch { return error as? PackageError }
        }
        XCTAssertEqual(error(["../module.json": Fixture.manifest(), "index.js": ""]), .unsafePath)
        XCTAssertEqual(error(["index.js": ""]), .missingManifest)
        XCTAssertEqual(error(["module.json": Fixture.manifest()]), .missingScript)
        XCTAssertEqual(error(["module.json": #"{"id":"x","contentType":"image"}"#, "index.js": ""]), .unsupportedType("image"))
        XCTAssertEqual(error(["module.json": #"{"id":"x","contractVersion":9}"#, "index.js": ""]), .unsupportedContract(9))
        XCTAssertEqual(error(["module.json": #"{"id":"x","config":{"runtime":{"mode":"remote"}}}"#, "index.js": ""]), .remoteCode)
        XCTAssertThrowsError(try ModulePackage(data: Data("not a zip".utf8))) { XCTAssertEqual($0 as? PackageError, .unreadable) }
    }

    func testListingIsEnforced() throws {
        let data = try Fixture.zip(["module.json": Fixture.manifest(), "index.js": ""])
        let base = URL(string: "https://e.com/")!
        func listing(_ id: String, _ digest: String) -> ModuleListing {
            ModuleListing(.object(["moduleId": .string(id), "file": .string("a.zip"), "sha256": .string(digest)]), base: base)!
        }
        XCTAssertNoThrow(try ModulePackage(data: data, listing: listing("test-module", ModulePackage.digest(data).uppercased())))
        XCTAssertThrowsError(try ModulePackage(data: data, listing: listing("test-module", "00"))) { XCTAssertEqual($0 as? PackageError, .digestMismatch) }
        XCTAssertThrowsError(try ModulePackage(data: data, listing: listing("other", ModulePackage.digest(data)))) { XCTAssertEqual($0 as? PackageError, .identityMismatch) }
    }

    func testPermissionsAndReviewDecisions() throws {
        let first = try Fixture.package("const A='https://api.example.org/v1'; // https://site.example.com/x")
        let permissions = ModulePermissions(package: first)
        XCTAssertEqual(permissions.declaredHosts, ["site.example.com"])
        XCTAssertEqual(permissions.referencedHosts, ["api.example.org"])
        let approval = ModuleApproval(moduleId: "test-module", sha256: first.sha256, permissions: permissions)
        func need(_ package: ModulePackage, verified: Bool = true) -> ReviewNeed {
            .evaluate(sha256: package.sha256, permissions: ModulePermissions(package: package), approval: approval, updateIsVerified: verified)
        }
        XCTAssertEqual(ReviewNeed.evaluate(sha256: first.sha256, permissions: permissions, approval: nil, updateIsVerified: true), .firstTime)
        XCTAssertEqual(need(first), .none)
        let sameAccess = try Fixture.package("const A='https://api.example.org/v2'; // https://site.example.com/x")
        XCTAssertEqual(need(sameAccess), .carryOver)
        guard case .changed = need(sameAccess, verified: false) else { return XCTFail("unsigned update must be reviewed") }
        let wider = try Fixture.package("const A='https://api.example.org/v2', B='https:\\/\\/new.example.net\\/x'")
        XCTAssertEqual(need(wider), .changed(["Connects to new.example.net"]))
    }

    func testNetworkPolicy() {
        let open = NetworkPolicy()
        for good in ["https://example.com/a", "https://8.8.8.8/", "https://172.32.0.1/"] { XCTAssertNoThrow(try open.check(URL(string: good)!), good) }
        for bad in ["http://example.com", "https://localhost/", "https://router.local/", "https://192.168.1.1/", "https://10.0.0.1/", "https://127.0.0.1/",
                    "https://169.254.169.254/", "https://[::1]/", "https://[fd00::1]/", "https://[::ffff:10.0.0.1]/", "https://nas/", "file:///etc/passwd"] {
            XCTAssertThrowsError(try open.check(URL(string: bad)!), bad)
        }
        let limited = NetworkPolicy(allowedHosts: ["example.com"])
        XCTAssertNoThrow(try limited.check(URL(string: "https://cdn.example.com/")!))
        XCTAssertThrowsError(try limited.check(URL(string: "https://notexample.com/")!))
    }
}
