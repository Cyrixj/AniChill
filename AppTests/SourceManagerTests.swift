import LibraryCore
import SourceEngine
import XCTest
@testable import AniChill

@MainActor
final class SourceManagerTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func manager() async throws -> SourceManager {
        let manager = SourceManager(store: try LibraryStore(url: folder.appendingPathComponent("l.sqlite")), folder: folder.appendingPathComponent("modules"))
        await manager.load()
        return manager
    }

    private var archive: Data { get throws { try Data(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "open-cinema", withExtension: "zip"))) } }

    func testInstallApproveRestartRemove() async throws {
        let first = try await manager()
        let pending = try await first.inspect(archive)
        XCTAssertEqual(pending.need, .firstTime)
        XCTAssertTrue(pending.permissions.allHosts.contains("archive.org"))
        XCTAssertTrue(first.modules.isEmpty, "inspecting installs nothing")
        try await first.install([pending])

        // Same files, new manager: what a relaunch sees.
        let second = try await manager()
        XCTAssertEqual(second.enabled.map(\.id), ["anichill-open-cinema"])
        let again = try await second.inspect(archive)
        XCTAssertEqual(again.need, .none, "an approved package is not asked about again")
        let found = try await second.search("sintel", in: "anichill-open-cinema")
        XCTAssertEqual(found.map(\.title), ["Sintel"])
        let episodes = try await second.episodes("caminandes", in: "anichill-open-cinema")
        XCTAssertEqual(episodes.count, 3)

        await second.setEnabled(second.modules[0], false)
        XCTAssertTrue(second.enabled.isEmpty)
        await second.remove(second.modules[0])
        let third = try await manager()
        XCTAssertTrue(third.modules.isEmpty)
        XCTAssertNil(third.approval(for: "anichill-open-cinema"))
    }

    func testUpdateAsksOnlyAboutWhatChanged() async throws {
        func file(_ name: String) throws -> Data { try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "zip"))) }
        let manager = try await manager()
        try await manager.install([manager.inspect(archive), manager.inspect(file("updating-1"))])
        await manager.setEnabled(manager.modules[1], false)
        await manager.setEnabled(manager.modules[1], true)
        var found = try await manager.search("x", in: "fixture-updating")
        XCTAssertEqual(found.map(\.title), ["Version one"])

        let update = try await manager.inspect(file("updating-2"))
        XCTAssertEqual(update.need, .changed(["Connects to new.example.net"]))
        XCTAssertEqual(update.replacing, "1.1.0")
        found = try await manager.search("y", in: "fixture-updating")
        XCTAssertEqual(found.map(\.title), ["Version one"], "nothing changes before approval")
        try await manager.install([update])
        XCTAssertEqual(manager.modules.map(\.id), ["anichill-open-cinema", "fixture-updating"], "its place in the order is kept")
        found = try await manager.search("x", in: "fixture-updating")
        XCTAssertEqual(found.map(\.title), ["Version two"])
    }

    func testMatchingAndCombinedSearch() async throws {
        let manager = try await manager()
        try await manager.install([manager.inspect(archive)])
        let title = Title(key: "anilist:999", anilistId: 999, name: "Big Buck Bunny", year: 2008)
        let binding = try await manager.match(title, in: "anichill-open-cinema")
        XCTAssertEqual(binding?.ref, "big-buck-bunny")
        let none = try await manager.match(Title(key: "anilist:1", anilistId: 1, name: "Cowboy Bebop"), in: "anichill-open-cinema")
        XCTAssertNil(none)
        var answers = 0
        for await result in manager.searchEverywhere("comedy") {
            answers += 1
            XCTAssertGreaterThan(result.items.count, 2)
        }
        XCTAssertEqual(answers, 1)
    }

    /// Resolves a real film through the Internet Archive.
    func testOpenCinemaResolvesLiveStream() async throws {
        let manager = try await manager()
        try await manager.install([manager.inspect(archive)])
        let stream = try await manager.run("anichill-open-cinema") { try await $0.stream("sintel/1", audio: .sub) }
        XCTAssertGreaterThanOrEqual(stream.options.count, 2)
        XCTAssertTrue(stream.options.allSatisfy { $0.url.host == "archive.org" })
    }
}
