import Foundation
import XCTest
@testable import AniChillCore

final class HLSFixtureTests: XCTestCase {
    func testSimpleVODPlaylist() throws {
        XCTAssertEqual(try HLSFixture.segmentNames(in: "#EXTM3U\n#EXTINF:2,\na.ts\n#EXT-X-ENDLIST"), ["a.ts"])
        for path in ["../a.ts", "https://other.com/a.ts", "a.ts?token=1", "a%2ets", "/a.ts"] {
            XCTAssertThrowsError(try HLSFixture.segmentNames(in: "#EXTM3U\n#EXTINF:2,\n\(path)\n#EXT-X-ENDLIST"))
        }
        XCTAssertThrowsError(try HLSFixture.segmentNames(in: "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128\n#EXTINF:2,\na.ts\n#EXT-X-ENDLIST"))
        XCTAssertThrowsError(try HLSFixture.segmentNames(in: "#EXTM3U\n#EXTINF:2,\na.ts"))
    }

    func testLiveHLSFixtureWhenRequested() async throws {
        guard let root = ProcessInfo.processInfo.environment["ANICHILL_HLS_FIXTURE"] else { throw XCTSkip("HLS fixture not requested") }
        let directory = URL(fileURLWithPath: root)
        let endpoint = try XCTUnwrap(URL(string: HLSFixture.previewURL))
        let base = endpoint.deletingLastPathComponent()
        let playlist = try String(contentsOf: directory.appendingPathComponent("motion.m3u8"), encoding: .utf8)
        let names = try HLSFixture.segmentNames(in: playlist)
        for name in ["master.m3u8", "motion.m3u8", "captions.m3u8", "captions.vtt"] + names {
            let (data, response) = try await URLSession.shared.data(from: base.appendingPathComponent(name))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertEqual(data, try Data(contentsOf: directory.appendingPathComponent(name)))
            if name.hasSuffix(".ts") {
                XCTAssertEqual(data.count % 188, 0)
                XCTAssertEqual(data.first, 0x47)
            }
        }
    }
}
