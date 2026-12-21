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
        let name = episode.title.flatMap { name -> String? in
            let plain = name.lowercased()
            return plain == title.name.lowercased() || plain == "episode \(episode.label)" ? nil : name
        }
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
        return english.map { name.lowercased().contains($0) } ?? false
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
