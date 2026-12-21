import Foundation

/// A title as the app shows it, whichever service it came from.
public struct Title: Codable, Hashable, Sendable, Identifiable {
    /// "anilist:<id>" or "source:<module>|<ref>".
    public var key: String
    public var anilistId: Int?
    public var malId: Int?
    public var name: String
    public var romaji: String?
    public var native: String?
    public var synonyms: [String]
    public var summary: String?
    public var poster: String?
    public var banner: String?
    public var accent: String?
    public var genres: [String]
    /// 0–100.
    public var score: Int?
    public var year: Int?
    public var season: String?
    public var format: String?
    public var status: String?
    public var episodes: Int?
    public var minutes: Int?
    public var studio: String?
    public var nextEpisode: Int?
    public var nextAirsAt: Date?

    public var id: String { key }

    public init(key: String, anilistId: Int? = nil, malId: Int? = nil, name: String, romaji: String? = nil, native: String? = nil,
                synonyms: [String] = [], summary: String? = nil, poster: String? = nil, banner: String? = nil, accent: String? = nil,
                genres: [String] = [], score: Int? = nil, year: Int? = nil, season: String? = nil, format: String? = nil,
                status: String? = nil, episodes: Int? = nil, minutes: Int? = nil, studio: String? = nil,
                nextEpisode: Int? = nil, nextAirsAt: Date? = nil) {
        self.key = key
        self.anilistId = anilistId
        self.malId = malId
        self.name = name
        self.romaji = romaji
        self.native = native
        self.synonyms = synonyms
        self.summary = summary
        self.poster = poster
        self.banner = banner
        self.accent = accent
        self.genres = genres
        self.score = score
        self.year = year
        self.season = season
        self.format = format
        self.status = status
        self.episodes = episodes
        self.minutes = minutes
        self.studio = studio
        self.nextEpisode = nextEpisode
        self.nextAirsAt = nextAirsAt
    }

    public var allNames: [String] {
        var seen = Set<String>()
        return ([name, romaji, native].compactMap { $0 } + synonyms).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public var statusLabel: String? {
        switch status {
        case "RELEASING": return "Airing"
        case "FINISHED": return "Finished"
        case "NOT_YET_RELEASED": return "Upcoming"
        case "CANCELLED": return "Cancelled"
        case "HIATUS": return "On hiatus"
        default: return status?.capitalized
        }
    }

    public var formatLabel: String? {
        switch format {
        case "TV": return "Series"
        case "TV_SHORT": return "Short series"
        case "MOVIE": return "Movie"
        case "SPECIAL": return "Special"
        case "OVA", "ONA": return format
        case "MUSIC": return "Music"
        default: return format?.capitalized
        }
    }

    /// Episodes that have aired so far, when known.
    public var airedEpisodes: Int? {
        if let nextEpisode { return nextEpisode - 1 }
        return episodes
    }
}

public struct WatchProgress: Codable, Hashable, Sendable, Identifiable {
    public var titleKey: String
    public var episode: Double
    public var position: Double
    public var duration: Double
    public var watched: Bool
    public var moduleId: String?
    public var updatedAt: Date

    public var id: String { "\(titleKey)#\(episode)" }
    public var fraction: Double { duration > 0 ? min(1, max(0, position / duration)) : (watched ? 1 : 0) }

    public init(titleKey: String, episode: Double, position: Double, duration: Double, watched: Bool = false, moduleId: String? = nil, updatedAt: Date = Date()) {
        self.titleKey = titleKey
        self.episode = episode
        self.position = position
        self.duration = duration
        self.watched = watched
        self.moduleId = moduleId
        self.updatedAt = updatedAt
    }

    /// Close enough to the end to count as seen.
    public static func isComplete(position: Double, duration: Double) -> Bool {
        duration > 0 && (position / duration >= 0.9 || (duration > 600 && duration - position < 90))
    }
}

public struct ContinueEntry: Hashable, Sendable, Identifiable {
    public var title: Title
    public var progress: WatchProgress
    public var id: String { title.key }
    /// The episode to offer: the unfinished one, or the one after it.
    public var nextEpisode: Double { progress.watched ? progress.episode.rounded(.down) + 1 : progress.episode }
}

public enum LibraryList: String, Codable, CaseIterable, Sendable {
    case watchlist, favorites
}

public struct SourceBinding: Codable, Hashable, Sendable {
    public var titleKey: String
    public var moduleId: String
    public var ref: String
    public var name: String
    /// Chosen by the user, so automatic matching must not replace it.
    public var manual: Bool

    public init(titleKey: String, moduleId: String, ref: String, name: String, manual: Bool = false) {
        self.titleKey = titleKey
        self.moduleId = moduleId
        self.ref = ref
        self.name = name
        self.manual = manual
    }
}
