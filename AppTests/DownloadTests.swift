import AVFoundation
import LibraryCore
import MediaCore
import SourceEngine
import XCTest
@testable import AniChill

@MainActor
final class DownloadTests: XCTestCase {
    private var store: LibraryStore!
    private var settings: AppSettings!
    private var folder: URL!
    private var file: URL!
    private let base = PlayerTests.base

    override func setUp() async throws {
        folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("library.sqlite")
        store = try LibraryStore(url: file)
        let defaults = UserDefaults(suiteName: "download-tests")!
        defaults.removePersistentDomain(forName: "download-tests")
        settings = AppSettings(defaults: defaults)
        settings.downloadsOnWiFiOnly = false
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func manager(_ identifier: String = UUID().uuidString, path: String, subtitles: [ExternalSubtitle] = []) async -> DownloadManager {
        let manager = DownloadManager(store: store, settings: settings, folder: folder.appendingPathComponent("media"), identifier: identifier)
        let candidate = StreamCandidate(url: base.appendingPathComponent(path), isHLS: path.hasSuffix("m3u8"), label: path, sourceName: "Fixture")
        manager.resolve = { _, _ in ResolvedEpisode(candidates: [candidate], subtitles: subtitles) }
        await manager.restore()
        return manager
    }

    private func record(_ number: Double, quality: QualityPreference = .height(360)) -> DownloadRecord {
        DownloadRecord(titleKey: "t", titleName: "Fixture", poster: nil, episodeNumber: number, episodeName: nil, moduleId: "m", sourceName: "Fixture",
                       itemRef: "i", episodeRef: "\(number)", audio: "sub", quality: quality)
    }

    private func wait(_ what: String, seconds: Double = 60, _ condition: @MainActor () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        XCTFail("Timed out waiting for \(what)")
        throw CancellationError()
    }

    private func play(_ episode: ResolvedEpisode) async throws -> PlayerController {
        let player = PlayerController(settings: settings)
        player.resolve = { _, _ in episode }
        player.open(PlaybackItem(title: Title(key: "t", name: "Fixture"), episode: SourceEpisode(ref: "1", number: 1), moduleId: "m", sourceName: "Fixture", itemRef: "i", audio: .sub))
        try await wait("offline playback", seconds: 30) { player.phase == .playing && player.position > 1.5 }
        return player
    }

    func testMP4DownloadsSurvivesRestartAndPlaysFromDisk() async throws {
        let first = await manager(path: "episode.mp4", subtitles: [ExternalSubtitle(url: base.appendingPathComponent("external.vtt"), label: "English", language: "en")])
        first.add([record(1), record(2)])
        first.add([record(1)])
        XCTAssertEqual(first.records.count, 2, "an episode is queued once")
        try await wait("both files: \(first.records.map(\.state))") { first.finished.count == 2 }
        XCTAssertGreaterThan(first.usedBytes, 1_500_000)

        // A new manager on the same files stands in for an app restart.
        store = try LibraryStore(url: file)
        let second = await manager(path: "gone.mp4")
        let saved = try XCTUnwrap(second.finished.first)
        let local = try XCTUnwrap(second.localEpisode(saved))
        XCTAssertTrue(local.candidates[0].url.isFileURL)
        XCTAssertTrue(local.isOffline)
        let player = try await play(local)
        try await wait("saved captions") { player.subtitleText == "Outside file caption." || player.subtitleText == "Outside file, second line." }
        player.close()

        let url = local.candidates[0].url
        second.remove(saved.id)
        try await wait("deletion") { !FileManager.default.fileExists(atPath: url.path) }
        XCTAssertEqual(second.records.count, 1)
    }

    func testHLSDownloadPlaysFromDisk() async throws {
        let manager = await manager(path: "master.m3u8")
        manager.add([record(1)])
        try await wait("HLS package", seconds: 120) { manager.finished.count == 1 || manager.records.first?.state == .failed }
        let saved = try XCTUnwrap(manager.finished.first, "state \(String(describing: manager.records.first?.state)): \(manager.records.first?.error ?? "")")
        XCTAssertTrue(saved.isHLS)
        let local = try XCTUnwrap(manager.localEpisode(saved))
        let asset = AVURLAsset(url: local.candidates[0].url)
        XCTAssertEqual(asset.assetCache?.isPlayableOffline, true)
        let player = try await play(local)
        XCTAssertEqual(player.currentHeight, 360, "the chosen quality was saved")
        player.close()
        manager.remove(saved.id)
    }

    func testPauseAndResume() async throws {
        let manager = await manager(path: "slow/episode.mp4")
        manager.add([record(1)])
        try await wait("some progress") { manager.records[0].state == .downloading && manager.records[0].receivedBytes > 60_000 }
        manager.pause(manager.records[0].id)
        XCTAssertEqual(manager.records[0].state, .paused)
        let received = manager.records[0].receivedBytes
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(manager.records[0].state, .paused)
        manager.resume(manager.records[0].id)
        try await wait("completion") { manager.finished.count == 1 }
        XCTAssertGreaterThan(manager.records[0].receivedBytes, received)
    }

    func testMissingFileReportsAnErrorAndRetries() async throws {
        let manager = await manager(path: "gone.mp4")
        manager.add([record(1)])
        try await wait("error") { manager.records.first?.error != nil }
        XCTAssertEqual(manager.records.first?.error, "The video server answered with HTTP 404.")
        XCTAssertEqual(manager.records.first?.state, .queued, "it retries by itself first")
        manager.remove(manager.records[0].id)
        XCTAssertTrue(manager.records.isEmpty)
    }
}
