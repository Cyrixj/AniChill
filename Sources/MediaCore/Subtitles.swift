import Foundation

public struct SubtitleCue: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String
    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// Parsed captions with fast lookup by time. Reads WebVTT, SRT and the
/// dialogue lines of ASS/SSA files.
public struct SubtitleTrack: Equatable, Sendable {
    public let cues: [SubtitleCue]
    private let longest: Double

    public init(cues: [SubtitleCue]) {
        self.cues = cues.filter { $0.end > $0.start && !$0.text.isEmpty }.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        longest = self.cues.map { $0.end - $0.start }.max() ?? 0
    }

    public init?(data: Data) {
        let text: String
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]), let wide = String(data: data, encoding: .utf16) { text = wide }
        else if let utf8 = String(data: data, encoding: .utf8) { text = utf8 }
        else if let latin = String(data: data, encoding: .windowsCP1252) { text = latin }
        else { return nil }
        self.init(text: text)
    }

    public init?(text raw: String) {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{feff}", with: "")
        let cues = text.contains("[Events]") ? Self.parseASS(text) : Self.parseTimed(text)
        guard !cues.isEmpty else { return nil }
        self.init(cues: cues)
    }

    /// Text to show at `time`; overlapping cues are stacked in order.
    public func text(at time: Double) -> String? {
        guard !cues.isEmpty else { return nil }
        var low = 0, high = cues.count
        while low < high {
            let middle = (low + high) / 2
            if cues[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        var active: [String] = []
        var index = low - 1
        while index >= 0, cues[index].start >= time - longest {
            if cues[index].end > time { active.insert(cues[index].text, at: 0) }
            index -= 1
        }
        var seen = Set<String>()
        let lines = active.filter { seen.insert($0).inserted }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func parseTimed(_ text: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        let lines = text.components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let parts = lines[index].components(separatedBy: "-->")
            index += 1
            guard parts.count == 2, let start = seconds(parts[0]),
                  let endText = parts[1].split(separator: " ").first, let end = seconds(String(endText)) else { continue }
            var body: [String] = []
            while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                if lines[index].contains("-->") { break }
                body.append(lines[index])
                index += 1
            }
            cues.append(SubtitleCue(start: start, end: end, text: clean(body.joined(separator: "\n"))))
        }
        return cues
    }

    private static func parseASS(_ text: String) -> [SubtitleCue] {
        guard let events = text.components(separatedBy: "[Events]").last else { return [] }
        var order = ["Layer", "Start", "End", "Style", "Name", "MarginL", "MarginR", "MarginV", "Effect", "Text"]
        var cues: [SubtitleCue] = []
        for line in events.components(separatedBy: "\n") {
            if line.hasPrefix("[") { break }
            if line.hasPrefix("Format:") {
                order = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            } else if line.hasPrefix("Dialogue:") {
                let fields = line.dropFirst(9).split(separator: ",", maxSplits: max(0, order.count - 1), omittingEmptySubsequences: false).map(String.init)
                guard let s = order.firstIndex(of: "Start"), let e = order.firstIndex(of: "End"), let t = order.firstIndex(of: "Text"),
                      fields.count > max(s, e, t), let start = seconds(fields[s]), let end = seconds(fields[e]) else { continue }
                // Vector drawings aren't text.
                if fields[t].range(of: #"\\p[1-9]"#, options: .regularExpression) != nil { continue }
                let body = fields[t].replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\h", with: " ")
                cues.append(SubtitleCue(start: start, end: end, text: clean(body)))
            }
        }
        return cues
    }

    static func seconds(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":").map { Double($0) }
        guard (2...3).contains(parts.count), !parts.contains(where: { $0 == nil }) else { return nil }
        return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }

    private static func clean(_ text: String) -> String {
        var value = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\{\\[^}]*\}"#, with: "", options: .regularExpression)
        for (entity, plain) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&lrm;", ""), ("&rlm;", ""), ("&amp;", "&")] {
            value = value.replacingOccurrences(of: entity, with: plain)
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
