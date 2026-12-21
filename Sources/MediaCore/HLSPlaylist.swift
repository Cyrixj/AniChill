import Foundation

/// The parts of an HLS multivariant playlist the app needs for quality menus.
public struct HLSPlaylist: Equatable, Sendable {
    public struct Variant: Equatable, Sendable, Identifiable {
        public var url: URL
        public var bandwidth: Int
        public var width: Int?
        public var height: Int?
        public var frameRate: Double?
        public var codecs: String?
        public var id: String { url.absoluteString + "#\(bandwidth)" }
    }

    public struct Rendition: Equatable, Sendable {
        public var type: String
        public var name: String
        public var language: String?
        public var url: URL?
        public var isDefault: Bool
    }

    public var variants: [Variant]
    public var renditions: [Rendition]
    public var isMedia: Bool
    public var isLive: Bool
    public var isEncryptedWithDRM: Bool

    public init?(_ text: String, base: URL) {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = lines.first, first.replacingOccurrences(of: "\u{feff}", with: "").hasPrefix("#EXTM3U") else { return nil }
        variants = []
        renditions = []
        isMedia = lines.contains { $0.hasPrefix("#EXTINF") }
        isLive = isMedia && !lines.contains { $0.hasPrefix("#EXT-X-ENDLIST") }
        isEncryptedWithDRM = lines.contains {
            ($0.hasPrefix("#EXT-X-KEY") || $0.hasPrefix("#EXT-X-SESSION-KEY"))
                && ($0.contains("com.apple.streamingkeydelivery") || $0.contains("com.widevine") || $0.contains("edef8ba9") || $0.contains("com.microsoft.playready"))
        }
        var waiting: [String: String]?
        for line in lines {
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                waiting = Self.attributes(line)
            } else if line.hasPrefix("#EXT-X-MEDIA:") {
                let fields = Self.attributes(line)
                renditions.append(Rendition(
                    type: fields["TYPE"] ?? "", name: fields["NAME"] ?? "", language: fields["LANGUAGE"],
                    url: fields["URI"].flatMap { URL(string: $0, relativeTo: base)?.absoluteURL }, isDefault: fields["DEFAULT"] == "YES"
                ))
            } else if !line.hasPrefix("#"), !line.isEmpty, let fields = waiting {
                waiting = nil
                guard let url = URL(string: line, relativeTo: base)?.absoluteURL else { continue }
                let size = fields["RESOLUTION"]?.lowercased().split(separator: "x").compactMap { Int($0) } ?? []
                variants.append(Variant(
                    url: url, bandwidth: Int(fields["BANDWIDTH"] ?? "") ?? 0,
                    width: size.count == 2 ? size[0] : nil, height: size.count == 2 ? size[1] : nil,
                    frameRate: fields["FRAME-RATE"].flatMap(Double.init), codecs: fields["CODECS"]
                ))
            }
        }
        guard isMedia || !variants.isEmpty else { return nil }
    }

    /// One entry per resolution, best first, each keeping its highest bandwidth.
    public var qualities: [Variant] {
        var best: [Int: Variant] = [:]
        for variant in variants {
            guard let height = variant.height else { continue }
            if variant.bandwidth > best[height]?.bandwidth ?? -1 { best[height] = variant }
        }
        return best.values.sorted { ($0.height ?? 0) > ($1.height ?? 0) }
    }

    static func attributes(_ line: String) -> [String: String] {
        guard let colon = line.firstIndex(of: ":") else { return [:] }
        var fields: [String: String] = [:]
        var key = "", value = "", readingValue = false, quoted = false
        func store() {
            let name = key.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { fields[name] = value }
            key = ""; value = ""; readingValue = false
        }
        for character in line[line.index(after: colon)...] {
            switch character {
            case "\"" where readingValue: quoted.toggle()
            case "," where !quoted: store()
            case "=" where !readingValue: readingValue = true
            default: if readingValue { value.append(character) } else { key.append(character) }
            }
        }
        store()
        return fields
    }
}
