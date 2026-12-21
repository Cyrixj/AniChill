import XCTest
@testable import MediaCore

final class MediaCoreTests: XCTestCase {
    func testMasterPlaylist() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Fixtures/media/master.m3u8").standardized
        let playlist = try XCTUnwrap(HLSPlaylist(String(contentsOf: url, encoding: .utf8), base: url))
        XCTAssertEqual(playlist.qualities.map(\.height), [1080, 720, 360])
        XCTAssertEqual(playlist.variants.last?.codecs, "avc1.640032,mp4a.40.2")
        XCTAssertEqual(playlist.renditions.filter { $0.type == "AUDIO" }.map(\.language), ["ja", "en"])
        XCTAssertFalse(playlist.isMedia)
    }

    func testMediaPlaylistFlags() throws {
        let base = URL(string: "https://e.com/a/")!
        XCTAssertTrue(try XCTUnwrap(HLSPlaylist("#EXTM3U\n#EXTINF:4,\na.ts", base: base)).isLive)
        XCTAssertFalse(try XCTUnwrap(HLSPlaylist("#EXTM3U\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST", base: base)).isLive)
        XCTAssertTrue(try XCTUnwrap(HLSPlaylist("#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,KEYFORMAT=\"com.apple.streamingkeydelivery\",URI=\"skd://x\"\n#EXTINF:4,\na.ts", base: base)).isEncryptedWithDRM)
        XCTAssertNil(HLSPlaylist("<html>", base: base))
    }

    func testSubtitles() throws {
        let vtt = try XCTUnwrap(SubtitleTrack(text: "WEBVTT\n\nNOTE x\n\n1\n00:01.000 --> 00:03.000 line:90%\n<i>Hello</i> &amp; hi\n\n00:02.000 --> 00:04.000\nSecond"))
        XCTAssertEqual(vtt.text(at: 1.5), "Hello & hi")
        XCTAssertEqual(vtt.text(at: 2.5), "Hello & hi\nSecond")
        XCTAssertNil(vtt.text(at: 4))
        XCTAssertNil(vtt.text(at: 0))
        let srt = try XCTUnwrap(SubtitleTrack(text: "1\r\n01:00:01,500 --> 01:00:02,000\r\n{\\an8}Top\r\nTwo\r\n\r\n"))
        XCTAssertEqual(srt.text(at: 3601.6), "Top\nTwo")
        let ass = try XCTUnwrap(SubtitleTrack(text: "[Script Info]\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:02.00,D,,0,0,0,,{\\i1}One, two\\Nthree\nDialogue: 0,0:00:01.00,0:00:02.00,D,,0,0,0,,{\\p1}m 0 0 l 1 1"))
        XCTAssertEqual(ass.text(at: 1.5), "One, two\nthree")
        XCTAssertNil(SubtitleTrack(text: "nothing here"))
    }

    private func candidate(_ height: Int?, hls: Bool = true, _ name: String = "S") -> StreamCandidate {
        StreamCandidate(url: URL(string: "https://e.com/\(name)/\(height ?? 0)")!, isHLS: hls, height: height, label: "", sourceName: name)
    }

    func testStreamOrder() {
        let all = [candidate(480), candidate(2160), candidate(nil), candidate(1080), candidate(720)]
        func heights(_ preference: QualityPreference, failed: Set<String> = []) -> [Int?] { StreamPlanner.order(all, preference: preference, failed: failed).map(\.height) }
        XCTAssertEqual(heights(.auto), [nil, 1080, 720, 480, 2160])
        XCTAssertEqual(heights(.height(1080)), [1080, nil, 720, 480, 2160])
        XCTAssertEqual(heights(.height(2160)).first, 2160)
        XCTAssertEqual(heights(.auto, failed: [all[2].id]).last, .some(nil))
    }

    func testRecoveryLadder() {
        var ladder = RecoveryLadder()
        XCTAssertEqual(ladder.stalled(canLower: true, hasAlternative: true, canRefresh: true), .nudge)
        XCTAssertEqual(ladder.stalled(canLower: true, hasAlternative: true, canRefresh: true), .lowerQuality)
        XCTAssertEqual(ladder.stalled(canLower: true, hasAlternative: true, canRefresh: true), .reload)
        XCTAssertEqual(ladder.stalled(canLower: true, hasAlternative: true, canRefresh: true), .nextCandidate)
        ladder.movedOn()
        XCTAssertEqual(ladder.failed(startedPlaying: true, hasAlternative: false, canRefresh: true), .reload)
        XCTAssertEqual(ladder.failed(startedPlaying: true, hasAlternative: false, canRefresh: true), .refresh)
        ladder.movedOn()
        XCTAssertEqual(ladder.failed(startedPlaying: false, hasAlternative: false, canRefresh: true), .refresh)
        ladder.movedOn()
        XCTAssertEqual(ladder.failed(startedPlaying: false, hasAlternative: false, canRefresh: true), .giveUp, "two refreshes per run of trouble")
        ladder.recovered()
        XCTAssertEqual(ladder.failed(startedPlaying: false, hasAlternative: false, canRefresh: true), .refresh)
    }

    private func record(_ episode: Double) -> DownloadRecord {
        DownloadRecord(titleKey: "t", titleName: "T", poster: nil, episodeNumber: episode, episodeName: nil, moduleId: "m", sourceName: "S",
                       itemRef: "i", episodeRef: "e\(episode)", audio: "sub", quality: .auto)
    }

    func testDownloadQueue() {
        var queue = DownloadQueue(limit: 2)
        for number in 1...4 { XCTAssertTrue(queue.add(record(Double(number)))) }
        XCTAssertFalse(queue.add(record(1)))
        XCTAssertEqual(queue.ready.map(\.episodeNumber), [1, 2])
        let first = queue.records[0].id
        queue.update(first) { $0.state = .downloading; $0.expectedBytes = 100; $0.receivedBytes = 40 }
        XCTAssertEqual(queue.ready.map(\.episodeNumber), [2])
        XCTAssertEqual(queue.remainingBytes, 60)
        XCTAssertEqual(queue.fail(first, message: "x", retryable: true), 3)
        XCTAssertEqual(queue[first]?.state, .queued)
        XCTAssertNil(queue.fail(first, message: "x", retryable: false))
        XCTAssertEqual(queue[first]?.state, .failed)
        XCTAssertTrue(queue.add(record(1)), "a failed episode can be queued again")
        queue.update(first) { $0.state = .downloading }
        queue.reconcile(liveTransfers: [])
        XCTAssertEqual(queue[first]?.state, .queued)
    }

    func testErrorMessages() {
        let blocked = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -12660)])
        XCTAssertTrue(PlaybackProblem.message(for: blocked).contains("refused"))
        XCTAssertTrue(PlaybackProblem.message(for: URLError(.notConnectedToInternet)).contains("offline"))
        XCTAssertFalse(PlaybackProblem.message(for: nil).isEmpty)
    }
}
