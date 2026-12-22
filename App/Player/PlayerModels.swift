import Foundation
import LibraryCore
import MediaCore
import SourceEngine

/// One episode, from one source, ready to be opened.
struct PlaybackItem: Hashable, Sendable {
    var title: Title
    var episode: SourceEpisode
    var moduleId: String
    var sourceName: String
    var itemRef: String
    var audio: AudioTrack

    var heading: String { title.name }
    var subheading: String {
        if title.format == "MOVIE" || title.format == "LIVE" { return sourceName }
        let name = EpisodeInfo.realName(episode.title).flatMap { $0.lowercased() == title.name.lowercased() ? nil : $0 }
        return ["Episode \(episode.label)", name].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Everything the player needs once a source has answered.
struct ResolvedEpisode: Sendable {
    var candidates: [StreamCandidate]
    var subtitles: [ExternalSubtitle] = []
    var skips: [SkipRange] = []
    var isLive = false
    var isOffline = false
}

struct AudioOption: Identifiable, Hashable {
    var id: Int
    var name: String
    var language: String?
}

enum SubtitleChoice: Hashable, Identifiable {
    case off
    case embedded(Int, name: String, language: String?)
    case external(ExternalSubtitle)

    var id: String {
        switch self {
        case .off: return "off"
        case .embedded(let index, _, _): return "embedded-\(index)"
        case .external(let subtitle): return subtitle.id
        }
    }

    var name: String {
        switch self {
        case .off: return "Off"
        case .embedded(_, let name, _): return name
        case .external(let subtitle): return subtitle.label
        }
    }

    var language: String? {
        switch self {
        case .off: return nil
        case .embedded(_, _, let language): return language
        case .external(let subtitle): return subtitle.language
        }
    }

    /// Matches "en" against "en-US", "eng" or a label such as "English".
    func matches(_ wanted: String) -> Bool {
        let wanted = wanted.lowercased().prefix(2)
        if let language = language?.lowercased(), language.hasPrefix(wanted) { return true }
        let english = Locale(identifier: "en_US").localizedString(forLanguageCode: String(wanted))?.lowercased()
        return english.map { name.lowercased().contains($0) } ?? languageCode.map { $0 == wanted } ?? false
    }

    /// Two letters where they exist: "eng", "en-US" and "English [Full]" all give "en".
    var languageCode: String? {
        if let language, !language.isEmpty, let code = Locale(identifier: language).language.languageCode?.identifier(.alpha2) { return code }
        let label = name.lowercased(), english = Locale(identifier: "en_US")
        return ["en", "es", "pt", "fr", "de", "it", "ar", "ru", "pl", "tr", "id", "ja", "hr", "sr", "sl"].first {
            english.localizedString(forLanguageCode: $0).map { label.contains($0.lowercased()) } ?? false
        }
    }

    var plainName: String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// Tracks with only on-screen text and lyrics.
    private var isPartial: Bool { ["sign", "song", "forced", "lyric"].contains { plainName.contains($0) } }

    /// The track picked last time, else the same language, full dialogue first.
    static func best(of choices: [SubtitleChoice], name: String?, language: String) -> SubtitleChoice? {
        if let name, let same = choices.first(where: { $0.plainName == name }) { return same }
        let spoken = choices.filter { $0.matches(language) }
        return spoken.first { !$0.isPartial } ?? spoken.first
    }
}

enum PlayerPhase: Equatable {
    case idle
    /// Working; the text says on what.
    case preparing(String)
    case playing
    case paused
    case buffering
    case failed(String)
    case finished

    var isBusy: Bool {
        if case .preparing = self { return true }
        return self == .buffering
    }
}
