import AVFoundation
import LibraryCore
import MediaCore
import Metal
import SourceEngine
import XCTest
@testable import AniChill

/// Real AVPlayer playback against Tools/fixture_server.py.
@MainActor
final class PlayerTests: XCTestCase {
    static let base = URL(string: ProcessInfo.processInfo.environment["ANICHILL_MEDIA"] ?? "http://127.0.0.1:8123")!
    private var player: PlayerController!
    private var settings: AppSettings!
    private var saved: [(episode: Double, position: Double, finished: Bool)] = []

    override func setUp() async throws {
        let defaults = UserDefaults(suiteName: "player-tests")!
        defaults.removePersistentDomain(forName: "player-tests")
        settings = AppSettings(defaults: defaults)
        player = PlayerController(settings: settings)
        player.stallLimit = 3
        player.startLimit = 8
        saved = []
        player.saveProgress = { [unowned self] item, position, _, finished in self.saved.append((item.episode.number, position, finished)) }
    }

    override func tearDown() async throws { player.close() }

    private func candidate(_ path: String, height: Int? = nil, headers: [String: String] = [:]) -> StreamCandidate {
        StreamCandidate(url: Self.base.appendingPathComponent(path), headers: headers, isHLS: path.hasSuffix("m3u8"), height: height, label: path, sourceName: "Fixture")
    }

    private func item(_ number: Double = 1) -> PlaybackItem {
        PlaybackItem(title: Title(key: "test:1", name: "Fixture"), episode: SourceEpisode(ref: "\(number)", number: number), moduleId: "fixture", sourceName: "Fixture", itemRef: "x", audio: .sub)
    }

    private func serve(_ candidates: [StreamCandidate], subtitles: [ExternalSubtitle] = [], skips: [SkipRange] = []) {
        player.resolve = { _, _ in ResolvedEpisode(candidates: candidates, subtitles: subtitles, skips: skips) }
    }

    private func wait(_ what: String, seconds: Double = 25, _ condition: @MainActor () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("Timed out waiting for \(what); phase \(player.phase), position \(player.position), stream \(player.current?.label ?? "none")")
        throw CancellationError()
    }

    func testHLSPlaysWithTracksAndQualities() async throws {
        serve([candidate("master.m3u8")])
        player.open(item())
        try await wait("playback") { player.phase == .playing && player.position > 2 }
        try await wait("tracks") { player.audioOptions.count == 2 && player.variantHeights == [1080, 720, 360] }
        XCTAssertEqual(player.duration, 40, accuracy: 0.6)
        let english = try XCTUnwrap(player.audioOptions.first { $0.language?.hasPrefix("en") == true })
        player.selectAudio(english)
        XCTAssertEqual(player.selectedAudio, english.id)
        XCTAssertEqual(settings.audioLanguage, english.language)
        XCTAssertTrue(player.selectedSubtitle.matches("en"), "English captions start by default")
        player.seek(to: 20)
        try await wait("seek") { player.position > 20.5 }
        player.pause()
        XCTAssertEqual(player.phase, .paused)
        XCTAssertGreaterThan(try XCTUnwrap(saved.last).position, 20)
    }

    func testEnhancedPicture() async throws {
        settings.enhanceLevel = .light
        settings.streamQuality = .height(360)
        // The picture needs a place on screen before it is drawn.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 360))
        window.addSubview(player.surface)
        player.surface.frame = window.bounds
        window.isHidden = false
        serve([candidate("master.m3u8")])
        player.open(item())
        try await wait("enhanced frames") { player.isEnhancing && player.enhancer.framesDrawn > 30 && !player.enhancer.layer.isHidden }
        print("MEASURED enhance \(player.enhancer.averageCost * 1000) ms at \(player.enhancer.layer.drawableSize)")
        try await wait("captions from the stream") { player.caption != nil }
        player.setEnhance(.strong)
        try await wait("the anime networks") { player.enhancer.isAtFullStrength }
        let drawn = player.enhancer.framesDrawn
        try await wait("frames at full strength") { player.enhancer.framesDrawn > drawn + 20 }
        print("MEASURED enhance strong \(player.enhancer.averageCost * 1000) ms at \(player.enhancer.layer.drawableSize)")
        player.setEnhance(.off)
        XCTAssertTrue(player.enhancer.layer.isHidden)
        XCTAssertFalse(player.isEnhancing)
        let position = player.position
        try await wait("playback goes on") { player.position > position + 1 }
    }

    /// Flat colours must come out as they went in; an edge must get steeper.
    func testFilterKeepsColours() throws {
        let filter = try XCTUnwrap(PictureFilter())
        filter.use(try XCTUnwrap(PictureFilter.makeNetworks(filter.device), "the anime networks compile"))
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let frame = try XCTUnwrap(made)
        CVBufferSetAttachment(frame, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVPixelBufferLockBaseAddress(frame, [])
        let light = CVPixelBufferGetBaseAddressOfPlane(frame, 0)!.assumingMemoryBound(to: UInt8.self), color = CVPixelBufferGetBaseAddressOfPlane(frame, 1)!.assumingMemoryBound(to: UInt8.self)
        // Red in video range, BT.709.
        for y in 0..<36 { for x in 0..<64 { light[y * CVPixelBufferGetBytesPerRowOfPlane(frame, 0) + x] = 63 } }
        for y in 0..<18 { for x in 0..<32 { let i = y * CVPixelBufferGetBytesPerRowOfPlane(frame, 1) + x * 2; color[i] = 102; color[i + 1] = 240 } }
        CVPixelBufferUnlockBaseAddress(frame, [])
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 128, height: 72, mipmapped: false)
        description.usage = [.renderTarget, .shaderRead]
        for level in [EnhanceLevel.light, .strong] {
            let target = try XCTUnwrap(filter.device.makeTexture(descriptor: description)), buffer = try XCTUnwrap(filter.queue.makeCommandBuffer())
            XCTAssertTrue(filter.draw(frame, into: target, level: level, split: 0, buffer: buffer))
            buffer.commit()
            buffer.waitUntilCompleted()
            XCTAssertNil(buffer.error)
            var pixel = [UInt8](repeating: 0, count: 4)
            target.getBytes(&pixel, bytesPerRow: 512, from: MTLRegionMake2D(64, 36, 1, 1), mipmapLevel: 0)
            XCTAssertLessThan(pixel[0], 8, "\(level)"); XCTAssertLessThan(pixel[1], 8, "\(level)"); XCTAssertGreaterThan(pixel[2], 247, "\(level)")
        }
    }

    /// Strong has to be visibly stronger: the step across a soft grey edge grows with each level.
    func testStrongerLevelsMakeSteeperEdges() throws {
        let filter = try XCTUnwrap(PictureFilter())
        filter.use(try XCTUnwrap(PictureFilter.makeNetworks(filter.device)))
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let frame = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(frame, [])
        let light = CVPixelBufferGetBaseAddressOfPlane(frame, 0)!.assumingMemoryBound(to: UInt8.self), color = CVPixelBufferGetBaseAddressOfPlane(frame, 1)!.assumingMemoryBound(to: UInt8.self)
        let ramp: [Int: UInt8] = [30: 172, 31: 148, 32: 108, 33: 84]
        for y in 0..<36 { for x in 0..<64 { light[y * CVPixelBufferGetBytesPerRowOfPlane(frame, 0) + x] = x < 30 ? 180 : ramp[x] ?? 76 } }
        for y in 0..<18 { for x in 0..<64 { color[y * CVPixelBufferGetBytesPerRowOfPlane(frame, 1) + x] = 128 } }
        CVPixelBufferUnlockBaseAddress(frame, [])
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 128, height: 72, mipmapped: false)
        description.usage = [.renderTarget, .shaderRead]
        func steepest(_ level: EnhanceLevel, split: Float) throws -> Int {
            let target = try XCTUnwrap(filter.device.makeTexture(descriptor: description)), buffer = try XCTUnwrap(filter.queue.makeCommandBuffer())
            XCTAssertTrue(filter.draw(frame, into: target, level: level, split: split, buffer: buffer))
            buffer.commit()
            buffer.waitUntilCompleted()
            var row = [UInt8](repeating: 0, count: 512)
            target.getBytes(&row, bytesPerRow: 512, from: MTLRegionMake2D(0, 36, 128, 1), mipmapLevel: 0)
            return (50..<78).map { abs(Int(row[$0 * 4 + 1]) - Int(row[($0 + 1) * 4 + 1])) }.max() ?? 0
        }
        // The untouched side of a comparison is the original picture.
        let plain = try steepest(.light, split: 0.95), soft = try steepest(.light, split: 0), strong = try steepest(.strong, split: 0)
        print("MEASURED edge plain \(plain), light \(soft), strong \(strong)")
        XCTAssertGreaterThan(soft, plain)
        XCTAssertGreaterThan(strong, soft)
    }

    func testSubtitleChoiceIsRemembered() async throws {
        func track(_ label: String, _ language: String?) -> ExternalSubtitle { ExternalSubtitle(url: Self.base.appendingPathComponent("external.vtt?\(label.count)"), label: label, language: language) }
        // No language given, and the partial track comes first.
        let offered = [track("English Signs", nil), track("English Full", nil), track("German", "ger")]
        serve([candidate("episode.mp4")], subtitles: offered)
        player.open(item())
        try await wait("tracks") { player.subtitleOptions.count >= 4 }
        try await wait("full dialogue first") { player.selectedSubtitle.name == "English Full" }
        player.selectSubtitle(try XCTUnwrap(player.subtitleOptions.first { $0.name == "English Signs" }))
        player.close()
        player.open(item(2))
        try await wait("the same track") { player.selectedSubtitle.name == "English Signs" }
        player.selectSubtitle(try XCTUnwrap(player.subtitleOptions.first { $0.name == "German" }))
        XCTAssertEqual(settings.subtitleLanguage, "de")
        player.selectSubtitle(.off)
        player.close()
        player.open(item(3))
        try await wait("tracks again") { player.subtitleOptions.count >= 4 && player.phase == .playing }
        XCTAssertEqual(player.selectedSubtitle, .off, "off stays off")
    }

    func testHoldDoublesTheSpeed() async throws {
        settings.playbackSpeed = 1.25
        serve([candidate("episode.mp4")])
        player.open(item())
        try await wait("playback") { player.phase == .playing && player.player.rate == 1.25 }
        // What counts is when the picture itself runs faster.
        let clock = try XCTUnwrap(player.player.currentItem?.timebase), started = Date()
        player.setBoost(true)
        XCTAssertEqual(player.player.rate, 2)
        while CMTimebaseGetRate(clock) != 2, Date().timeIntervalSince(started) < 3 { try await Task.sleep(nanoseconds: 4_000_000) }
        print("MEASURED double speed after \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        XCTAssertEqual(CMTimebaseGetRate(clock), 2)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        player.setBoost(false)
        XCTAssertEqual(player.player.rate, 1.25)
        XCTAssertEqual(settings.playbackSpeed, 1.25)
    }

    func testQualityLimitIsApplied() async throws {
        settings.streamQuality = .height(360)
        serve([candidate("master.m3u8")])
        player.open(item())
        try await wait("360p") { player.position > 2 && player.currentHeight == 360 }
        player.setQuality(.height(1080))
        try await wait("1080p") { player.currentHeight == 1080 && player.phase == .playing }
        XCTAssertGreaterThan(player.position, 1.5, "the position is kept")
    }

    func testHLSResumesWhereItWasLeft() async throws {
        serve([candidate("master.m3u8")])
        player.savedPosition = { _ in 22 }
        player.open(item())
        try await wait("resume", seconds: 12) { player.phase == .playing && player.position > 22 }
        XCTAssertLessThan(player.position, 27)
        XCTAssertGreaterThan(player.player.currentTime().seconds, 21)
    }

    func testMP4ResumesAndShowsOutsideSubtitles() async throws {
        serve([candidate("episode.mp4")], subtitles: [ExternalSubtitle(url: Self.base.appendingPathComponent("external.vtt"), label: "English", language: "en")])
        player.savedPosition = { _ in 10 }
        player.open(item())
        try await wait("resume") { player.phase == .playing }
        XCTAssertGreaterThan(player.position, 6.5, "it continues instead of starting over")
        try await wait("progress") { player.position > 9 }
        XCTAssertLessThan(player.position, 16)
        try await wait("caption") { player.subtitleText == "Outside file, second line." }
        player.setSpeed(2)
        try await wait("speed") { player.player.rate == 2 }
    }

    func testBrokenStreamFallsBackToTheNext() async throws {
        serve([candidate("broken.m3u8"), candidate("missing.mp4"), candidate("master.m3u8", height: 100)])
        player.open(item())
        try await wait("fallback") { player.position > 1 && player.current?.label == "master.m3u8" }
    }

    func testStreamThatDiesContinuesElsewhereAtTheSamePoint() async throws {
        serve([candidate("dies.m3u8"), candidate("master.m3u8", height: 100)])
        player.open(item())
        try await wait("first stream") { player.position > 2 }
        XCTAssertEqual(player.current?.label, "dies.m3u8")
        try await wait("switch", seconds: 60) { player.current?.label == "master.m3u8" && player.phase == .playing && player.position > 9 }
    }

    func testExpiredAddressIsRefreshed() async throws {
        var refreshes = 0
        player.resolve = { [unowned self] _, refresh in
            if refresh { refreshes += 1 }
            return ResolvedEpisode(candidates: [self.candidate(refresh ? "master.m3u8" : "broken.m3u8")])
        }
        player.open(item())
        try await wait("fresh stream") { player.position > 1 }
        XCTAssertEqual(refreshes, 1)
    }

    func testRequestHeadersReachTheVideoServer() async throws {
        serve([candidate("guarded/master.m3u8", headers: ["Referer": "https://fixtures.example/"])])
        player.open(item())
        try await wait("guarded stream") { player.position > 1 }
        player.close()
        serve([candidate("guarded/master.m3u8")])
        player.open(item())
        try await wait("refusal") { if case .failed = player.phase { return true } else { return false } }
        XCTAssertEqual(player.phase, .failed("The video server refused access to this stream. Choose another stream or source."))
    }

    func testAnotherSourceIsTriedLast() async throws {
        player.resolve = { [unowned self] item, _ in
            guard item.moduleId == "second" else { throw ModuleError.script("This source is down.") }
            return ResolvedEpisode(candidates: [self.candidate("episode.mp4")])
        }
        player.alternative = { item, tried in
            guard !tried.contains("second") else { return nil }
            var next = item
            next.moduleId = "second"
            next.sourceName = "Second"
            return next
        }
        player.open(item())
        try await wait("second source") { player.position > 1 }
        XCTAssertEqual(player.item?.sourceName, "Second")
        settings.tryOtherSources = false
        player.close()
        player.open(item())
        try await wait("message") { player.phase == .failed("This source is down.") }
    }

    func testEndSavesAndStartsTheNextEpisode() async throws {
        serve([candidate("episode.mp4")])
        player.neighbour = { [unowned self] item, offset in item.episode.number == 1 && offset == 1 ? self.item(2) : nil }
        player.open(item(1), at: 36)
        try await wait("countdown", seconds: 40) { player.nextCountdown != nil }
        XCTAssertTrue(saved.contains { $0.episode == 1 && $0.finished })
        try await wait("next episode", seconds: 30) { player.item?.episode.number == 2 && player.position > 1 }
    }

    func testIntroSkipping() async throws {
        serve([candidate("episode.mp4")], skips: [SkipRange(kind: .intro, start: 1, end: 20)])
        player.open(item())
        try await wait("button") { player.skip?.kind == .intro }
        player.skipCurrentRange()
        try await wait("skip") { player.position >= 20 }
        XCTAssertNil(player.skip)
    }
}
