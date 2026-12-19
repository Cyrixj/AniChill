import Foundation

/// Episode identity is independent of temporary playback URLs and quality.
public struct LocalTitleKey: Codable, Hashable, Sendable {
    public let sourceID: String
    public let reference: String
    public init(sourceID: String, reference: String) { self.sourceID = sourceID; self.reference = reference }
}
public struct LocalEpisodeKey: Codable, Hashable, Sendable {
    public let title: LocalTitleKey
    public let reference: String
    public let language: String
    public init(title: LocalTitleKey, reference: String, language: String) {
        self.title = title; self.reference = reference; self.language = language
    }
}
public struct LocalEpisodeInfo: Codable, Hashable, Sendable {
    public let key: LocalEpisodeKey
    public let seriesTitle: String
    public let episodeTitle: String
    public let number: Double
    public init(key: LocalEpisodeKey, seriesTitle: String, episodeTitle: String, number: Double) {
        self.key = key; self.seriesTitle = seriesTitle; self.episodeTitle = episodeTitle; self.number = number
    }
}
public struct LocalWatchTitle: Codable, Identifiable, Hashable, Sendable {
    public let key: LocalTitleKey
    public let title: String
    public let sourceName: String
    public let cardID: String
    public var id: LocalTitleKey { key }
    public init(key: LocalTitleKey, title: String, sourceName: String, cardID: String) {
        self.key = key; self.title = title; self.sourceName = sourceName; self.cardID = cardID
    }
    public var card: ModuleCard { ModuleCard(id: cardID, href: key.reference, title: title, image: nil) }
}
public enum LocalWatch {
    public static func fraction(position: Double?, duration: Double?) -> Double? {
        guard let position, let duration, position.isFinite, duration.isFinite, duration > 0 else { return nil }
        return min(1, max(0, position / duration))
    }
    public static func sorted(_ episodes: [ModuleEpisode], descending: Bool = false) -> [ModuleEpisode] {
        episodes.sorted {
            if $0.number == $1.number { return $0.href < $1.href }
            return descending ? $0.number > $1.number : $0.number < $1.number
        }
    }
    /// Follow the exact current episode, never jump back to an earlier unwatched title.
    /// Preserve language; unavailable episodes are not silently played in another language.
    public static func nextAfter(_ episodes: [ModuleEpisode], current: LocalEpisodeKey) -> ModuleEpisode? {
        let ordered = sorted(episodes)
        guard let index = ordered.firstIndex(where: { $0.href == current.reference }) else { return nil }
        return ordered.dropFirst(index + 1).first {
            $0.number > ordered[index].number &&
            (current.language == "sub" ? $0.subAvailable : current.language == "dub" && $0.dubAvailable)
        }
    }

    public static func preferredChoice(_ choices: [ModuleStreamChoice], label: String?) -> ModuleStreamChoice? {
        if let label, let exact = choices.first(where: { $0.label == label }) { return exact }
        return choices.first
    }

    /// Prefer the earliest still-unwatched playable episode.
    public static func next(_ episodes: [ModuleEpisode], watched: Set<String>) -> ModuleEpisode? {
        sorted(episodes).first { !watched.contains($0.href) && ($0.subAvailable || $0.dubAvailable) }
    }
}
