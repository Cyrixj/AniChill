import Foundation

/// Decides whether a source's listing is the same anime as a catalogue title.
public enum TitleMatcher {
    public struct Normalized: Equatable, Sendable {
        public var base: String
        public var season: Int
        public var tokens: Set<String>
    }

    /// Scores at or above this are accepted without asking.
    public static let confident = 0.84

    private static let numerals = ["ii": 2, "iii": 3, "iv": 4, "v": 5, "vi": 6]
    private static let words = ["first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "final": 99]
    private static let noise: Set<String> = ["tv", "sub", "dub", "subbed", "dubbed", "uncensored", "uncut", "hd", "the", "a", "an", "anime"]

    public static func normalize(_ text: String) -> Normalized {
        var value = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US")).lowercased()
        value = value.replacingOccurrences(of: "&", with: " and ")
        value = value.replacingOccurrences(of: #"['’`]"#, with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: #"\((19|20)\d{2}\)"#, with: " ", options: .regularExpression)
        value = value.replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
        var parts = value.split(separator: " ").map(String.init)
        var season = 1

        var index = 0
        while index < parts.count {
            let word = parts[index], next = index + 1 < parts.count ? parts[index + 1] : nil
            if ["season", "cour"].contains(word), let next, let number = Int(next) ?? numerals[next] {
                if word == "season" { season = number }
                parts.removeSubrange(index...(index + 1))
                continue
            }
            if next == "season", let number = ordinal(word) ?? words[word] {
                season = number
                parts.removeSubrange(index...(index + 1))
                continue
            }
            if word.count <= 3, word.first == "s", let number = Int(word.dropFirst()), number < 20, index > 0 {
                season = number
                parts.remove(at: index)
                continue
            }
            index += 1
        }
        // "Title II", "Title 2"
        if season == 1, parts.count > 1, let last = parts.last {
            if let number = numerals[last] { season = number; parts.removeLast() }
            else if let number = Int(last), (2...9).contains(number), parts[parts.count - 2] != "part" { season = number; parts.removeLast() }
        }
        let meaningful = parts.filter { !noise.contains($0) }
        let kept = meaningful.isEmpty ? parts : meaningful
        return Normalized(base: kept.joined(separator: " "), season: season, tokens: Set(kept))
    }

    private static func ordinal(_ word: String) -> Int? {
        for suffix in ["st", "nd", "rd", "th"] where word.hasSuffix(suffix) { return Int(word.dropLast(2)) }
        return nil
    }

    public static func similarity(_ left: String, _ right: String) -> Double {
        let a = normalize(left), b = normalize(right)
        guard !a.base.isEmpty, !b.base.isEmpty else { return 0 }
        var score: Double
        if a.base == b.base || a.base.replacingOccurrences(of: " ", with: "") == b.base.replacingOccurrences(of: " ", with: "") {
            score = 1
        } else {
            let overlap = Double(a.tokens.intersection(b.tokens).count)
            let tokens = 2 * overlap / Double(a.tokens.count + b.tokens.count)
            score = max(tokens * 0.94, bigrams(a.base, b.base) * 0.96)
            // "Title" against "Title: Some Arc" is usually a different entry.
            if a.tokens.isSubset(of: b.tokens) || b.tokens.isSubset(of: a.tokens) { score = min(score, 0.8) }
        }
        if a.season != b.season { score -= 0.35 }
        return max(0, score)
    }

    private static func bigrams(_ a: String, _ b: String) -> Double {
        func pairs(_ text: String) -> [String: Int] {
            let characters = Array(text.replacingOccurrences(of: " ", with: ""))
            guard characters.count > 1 else { return [text: 1] }
            var counts: [String: Int] = [:]
            for index in 0..<(characters.count - 1) { counts[String(characters[index...index + 1]), default: 0] += 1 }
            return counts
        }
        let x = pairs(a), y = pairs(b)
        let shared = x.reduce(0) { $0 + min($1.value, y[$1.key] ?? 0) }
        return 2 * Double(shared) / Double(x.values.reduce(0, +) + y.values.reduce(0, +))
    }

    /// Best score across every known name on both sides, adjusted by year and format.
    public static func score(_ title: Title, names: [String], year: Int? = nil, format: String? = nil, anilistId: Int? = nil) -> Double {
        if let anilistId, let own = title.anilistId { return anilistId == own ? 1 : 0 }
        var best = 0.0
        for name in title.allNames { for other in names { best = max(best, similarity(name, other)) } }
        if let year, let own = title.year, abs(year - own) > 1 { best -= 0.12 }
        if let format = format?.lowercased(), let own = title.format {
            if format.contains("movie") != (own == "MOVIE"), format.contains("movie") || format == "tv" || format.contains("series") { best -= 0.15 }
        }
        return max(0, best)
    }
}
