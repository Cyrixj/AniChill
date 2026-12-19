import Foundation

public struct SubtitleCue: Equatable, Sendable {
    public let start: Double
    public let end: Double
    public let text: String
}

public enum SubtitleTrack {
    public static func parse(_ data: Data) -> [SubtitleCue] {
        guard data.count <= 2 * 1024 * 1024, let raw = String(data: data, encoding: .utf8) else { return [] }
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: "\n")
        var cues: [SubtitleCue] = [], index = 0
        while index < lines.count && cues.count < 20000 {
            let line = lines[index]
            index += 1
            let parts = line.components(separatedBy: "-->")
            guard parts.count == 2, let start = timestamp(parts[0]),
                  let endText = parts[1].split(whereSeparator: \.isWhitespace).first,
                  let end = timestamp(String(endText)), end > start else { continue }
            var text: [String] = []
            while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                if lines[index].contains("-->") { break }
                if text.count < 8 { text.append(String(lines[index].prefix(500))) }
                index += 1
            }
            let caption = text.joined(separator: "\n").replacingOccurrences(of: "<[^>]{1,100}>", with: "", options: .regularExpression)
            if !caption.isEmpty { cues.append(.init(start: start, end: end, text: caption)) }
        }
        return cues.sorted { $0.start < $1.start }
    }
    public static func text(at time: Double, in cues: [SubtitleCue]) -> String {
        guard time.isFinite else { return "" }
        // Binary-search the start bound, then return the latest matching cue.
        var lo = 0, hi = cues.count
        while lo < hi { let m = (lo + hi) / 2; if cues[m].start <= time { lo = m + 1 } else { hi = m } }
        guard lo > 0 else { return "" }
        for i in stride(from: lo - 1, through: max(0,lo - 32), by: -1) { if cues[i].end > time { return cues[i].text } }
        return ""
    }
    private static func timestamp(_ input: String) -> Double? {
        let fields = input.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard fields.count == 2 || fields.count == 3, let seconds = Double(fields.last!), seconds.isFinite, seconds >= 0, seconds < 60,
              let minutes = Double(fields[fields.count - 2]), minutes.isFinite, minutes >= 0, minutes < 60 else { return nil }
        let hours = fields.count == 3 ? Double(fields[0]) : 0
        guard let hours, hours.isFinite, hours >= 0, hours <= 999 else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }
}
