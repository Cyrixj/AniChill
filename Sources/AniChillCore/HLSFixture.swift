import Foundation

/// Validator for simple, unencrypted, on-demand test media playlists. This is
/// not a generic HLS network sandbox and is not used to authorize module streams.
public enum HLSFixture {
    public static let previewURL = "https://raw.githubusercontent.com/Cyrixj/AniChill/main/Fixtures/hls/master.m3u8"

    public static let moduleDigest = "85946edbfe536f8c47a355189ff9d0c1b40521213da822ebcb903d803e386fa3"
    public static let moduleBase = "https://raw.githubusercontent.com/Cyrixj/AniChill/3a256ba48fdeae50c0c480aaaf70e86af341c17c/Fixtures/"
    public static let moduleMetadata = moduleBase + "network-catalog.json"
    public static let moduleMedia = ["master.m3u8", "captions.m3u8", "motion.m3u8", "captions.vtt", "motion-00.ts", "motion-01.ts", "motion-02.ts"].map { moduleBase + "hls/" + $0 }

    public static func segmentNames(in playlist: String) throws -> [String] {
        let lines = playlist.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.first == "#EXTM3U", lines.contains("#EXT-X-ENDLIST"),
              !lines.contains(where: { $0.hasPrefix("#EXT-X-KEY") || $0.hasPrefix("#EXT-X-MAP") || $0.hasPrefix("#EXT-X-STREAM-INF") }) else {
            throw ModuleRuntimeError.invalidResult
        }
        let paths = lines.filter { !$0.hasPrefix("#") }
        guard !paths.isEmpty, paths.count <= 30, paths.allSatisfy({ path in
            path.utf8.count <= 100 && !path.contains("..") && path.hasSuffix(".ts") &&
            path.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,46,95].contains($0) }
        }) else { throw ModuleRuntimeError.invalidResult }
        return paths
    }
}
