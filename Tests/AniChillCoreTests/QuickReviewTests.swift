import XCTest
import Foundation
@testable import AniChillCore

final class QuickReviewTests: XCTestCase {
    private func package(_ config: String, digest: String = String(repeating: "a", count: 64), script: String = "function searchResults() {}") throws -> InspectedModulePackage {
        let json = """
        {"id":"fixture","name":"Fixture","moduleVersion":"1","contentType":"video","contractVersion":2,"config":{"runtime":{"mode":"local","entry":"index.js"}\(config)}}
        """
        return InspectedModulePackage(manifest: try ModuleManifest.decode(Data(json.utf8)), digest: digest, script: script, files: ["module.json","index.js"])
    }

    func testConsolidatedApprovalUsesExistingGrantBoundaries() throws {
        let fixture = try package("""
        ,"requestedPermissions":{"metadataURLs":["https://api.example.com/catalog"],"metadataRoutes":["https://api.example.com/search"],"jsonPostURLs":["https://api.example.com/query"],"mediaURLs":["https://media.example.com/film.mp4"]},"streamHeaders":{"Accept":"video/mp4"}
        """)
        let grant = try QuickReview.proposal(for: fixture)
        XCTAssertTrue(grant.matches(fixture))
        XCTAssertFalse(grant.publisherVerified)
        XCTAssertTrue(grant.permits(url: "https://api.example.com/search?q=test", method: "GET"))
        XCTAssertTrue(grant.permits(url: "https://api.example.com/query", method: "POST"))
        XCTAssertFalse(grant.permits(url: "https://api.example.com/search?q=test", method: "POST"))
        XCTAssertFalse(grant.permits(url: "https://api.example.com/private", method: "GET"))
        XCTAssertEqual(QuickReview.entries(grant.payload).count, 5)
    }

    func testLegacyBaseDoesNotGrantEntireHost() throws {
        let fixture = try package(#","baseUrl":"https://api.example.com/catalog""#)
        let grant = try QuickReview.proposal(for: fixture)
        XCTAssertTrue(grant.permits(url: "https://api.example.com/catalog", method: "GET"))
        XCTAssertFalse(grant.permits(url: "https://api.example.com/catalog?q=more", method: "GET"))
        XCTAssertFalse(grant.permits(url: "https://api.example.com/other", method: "GET"))
    }

    func testInvalidDeclaredScopeFailsRatherThanSilentlyTruncating() throws {
        for config in [
            #","requestedPermissions":{"metadataURLs":["https://127.0.0.1/"]}"#,
            #","requestedPermissions":{"metadataRoutes":["https://example.com/"]}"#,
            #","streamHeaders":{"Cookie":"token=secret"}"#,
            #","requestedPermissions":{"mediaURLs":["https://example.com/live.m3u8"]}"#
        ] {
            XCTAssertThrowsError(try QuickReview.proposal(for: package(config)))
        }
        XCTAssertThrowsError(try QuickReview.proposal(for: package("", script: String(repeating: "x", count: ModulePackageInspector.maxReviewBytes + 1))))
    }

    func testChangedPermissionDiffAndPackageBinding() throws {
        let old = try package(#","requestedPermissions":{"metadataURLs":["https://example.com/old"]}"#)
        let new = try package(#","requestedPermissions":{"metadataURLs":["https://example.com/new"]}"#, digest: String(repeating: "b", count: 64))
        let before = try QuickReview.proposal(for: old)
        let after = try QuickReview.proposal(for: new)
        XCTAssertFalse(before.matches(new))
        let delta = QuickReview.changes(from: before.payload, to: after.payload)
        XCTAssertEqual(delta.added, ["GET / HEAD: https://example.com/new"])
        XCTAssertEqual(delta.removed, ["GET / HEAD: https://example.com/old"])
    }
}
