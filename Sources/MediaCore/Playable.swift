import Foundation

public enum QualityPreference: Codable, Hashable, Sendable {
    /// The player adapts to the connection.
    case auto
    /// At most this many lines, stepping down when unavailable.
    case height(Int)

    public static let choices: [QualityPreference] = [.auto, .height(2160), .height(1080), .height(720), .height(480), .height(360)]

    public var label: String {
        switch self {
        case .auto: return "Auto"
        case .height(2160): return "4K"
        case .height(let value): return "\(value)p"
        }
    }

    public var maxHeight: Int? {
        if case .height(let value) = self { return value }
        return nil
    }
}

public struct ExternalSubtitle: Codable, Hashable, Sendable, Identifiable {
    public var url: URL
    public var label: String
    public var language: String?
    public var headers: [String: String]
    public var id: String { url.absoluteString }

    public init(url: URL, label: String, language: String? = nil, headers: [String: String] = [:]) {
        self.url = url
        self.label = label
        self.language = language
        self.headers = headers
    }
}

public struct SkipRange: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case intro, outro, recap
        public var label: String {
            switch self {
            case .intro: return "Skip intro"
            case .outro: return "Skip credits"
            case .recap: return "Skip recap"
            }
        }
    }
    public var kind: Kind
    public var start: Double
    public var end: Double
    public init(kind: Kind, start: Double, end: Double) {
        self.kind = kind
        self.start = start
        self.end = end
    }
    public func contains(_ time: Double) -> Bool { time >= start && time < end - 1 }
}

/// One address the player can try.
public struct StreamCandidate: Codable, Hashable, Sendable, Identifiable {
    public var url: URL
    public var headers: [String: String]
    public var isHLS: Bool
    public var height: Int?
    public var label: String
    public var sourceName: String
    public var id: String { sourceName + "|" + url.absoluteString }

    public init(url: URL, headers: [String: String] = [:], isHLS: Bool, height: Int? = nil, label: String, sourceName: String) {
        self.url = url
        self.headers = headers
        self.isHLS = isHLS
        self.height = height
        self.label = label
        self.sourceName = sourceName
    }
}

public enum StreamPlanner {
    /// Orders candidates for playback. The sort is stable, so a source's own
    /// order decides ties. Addresses that already failed go last.
    public static func order(_ candidates: [StreamCandidate], preference: QualityPreference, failed: Set<String> = []) -> [StreamCandidate] {
        func rank(_ candidate: StreamCandidate) -> (Int, Int) {
            let failure = failed.contains(candidate.id) ? 1 : 0
            switch preference {
            case .auto:
                // Adaptive playlists first, then the best fixed file up to 1080p.
                if candidate.isHLS && candidate.height == nil { return (failure, -10_000) }
                let height = candidate.height ?? 720
                return (failure, height <= 1080 ? -height : height)
            case .height(let wanted):
                if candidate.isHLS && candidate.height == nil { return (failure, 1) }
                guard let height = candidate.height else { return (failure, 5_000) }
                if height == wanted { return (failure, 0) }
                return (failure, height < wanted ? 10 + wanted - height : 6_000 + height)
            }
        }
        return candidates.enumerated().sorted {
            let a = rank($0.element), b = rank($1.element)
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
    }
}

/// Decides the next step when playback stops making progress. Pure logic, so
/// the whole ladder is unit tested without a player.
public struct RecoveryLadder: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        /// Seek a little and ask the player to continue.
        case nudge
        /// Ask for a lower bitrate and keep playing.
        case lowerQuality
        /// Load the same address again at the current position.
        case reload
        /// Ask the source for a fresh address; signed links expire.
        case refresh
        /// Move to another stream.
        case nextCandidate
        /// Nothing left to try.
        case giveUp
    }

    private var stalls = 0
    private var reloads = 0
    public private(set) var refreshes = 0
    /// Servers often recover within seconds, so a second try is worth it.
    public static let maxRefreshes = 2

    public init() {}

    /// Playback has frozen while waiting for data.
    public mutating func stalled(canLower: Bool, hasAlternative: Bool, canRefresh: Bool) -> Step {
        stalls += 1
        switch stalls {
        case 1: return .nudge
        case 2 where canLower: return .lowerQuality
        case 2, 3: return .reload
        default: return exhausted(hasAlternative: hasAlternative, canRefresh: canRefresh)
        }
    }

    /// The player reported an error for the current address.
    public mutating func failed(startedPlaying: Bool, hasAlternative: Bool, canRefresh: Bool) -> Step {
        if startedPlaying, reloads == 0 {
            reloads += 1
            return .reload
        }
        return exhausted(hasAlternative: hasAlternative, canRefresh: canRefresh)
    }

    private mutating func exhausted(hasAlternative: Bool, canRefresh: Bool) -> Step {
        if hasAlternative { return .nextCandidate }
        if canRefresh, refreshes < Self.maxRefreshes {
            refreshes += 1
            return .refresh
        }
        return .giveUp
    }

    /// A new address was loaded; its own attempts start over.
    public mutating func movedOn() {
        stalls = 0
        reloads = 0
    }

    /// Playback has been healthy for a while, so earlier trouble is forgiven.
    public mutating func recovered() {
        stalls = 0
        reloads = 0
        refreshes = 0
    }
}

public enum PlaybackProblem {
    /// Turns a player or network error into something the viewer can act on.
    public static func message(for error: Error?) -> String {
        var chain: [NSError] = []
        var next = error as NSError?
        while let current = next, chain.count < 6 {
            chain.append(current)
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        for item in chain {
            switch (item.domain, item.code) {
            case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet), (NSURLErrorDomain, NSURLErrorDataNotAllowed):
                return "You're offline. Reconnect, or play a downloaded episode."
            case (NSURLErrorDomain, NSURLErrorTimedOut):
                return "The video server isn't responding. Try again or choose another source."
            case (NSURLErrorDomain, NSURLErrorCannotFindHost), (NSURLErrorDomain, NSURLErrorCannotConnectToHost), (NSURLErrorDomain, NSURLErrorDNSLookupFailed):
                return "The video server can't be reached. Choose another source."
            case (NSURLErrorDomain, NSURLErrorNetworkConnectionLost):
                return "The connection dropped. Try again."
            case ("CoreMediaErrorDomain", -12660), (NSURLErrorDomain, NSURLErrorNoPermissionsToReadFile):
                return "The video server refused access to this stream. Choose another stream or source."
            case ("CoreMediaErrorDomain", -12938), (NSURLErrorDomain, NSURLErrorFileDoesNotExist), (NSURLErrorDomain, NSURLErrorResourceUnavailable):
                return "This stream no longer exists. Choose another stream or source."
            case ("AVFoundationErrorDomain", -11828), ("AVFoundationErrorDomain", -11833), ("CoreMediaErrorDomain", -12927), ("CoreMediaErrorDomain", -12646):
                return "This stream uses a format iOS can't play. Choose another stream or source."
            case ("AVFoundationErrorDomain", -11835), ("AVFoundationErrorDomain", -11831):
                return "This stream is copy-protected and can't be played here."
            default: continue
            }
        }
        return "This stream stopped working. Try again or choose another source."
    }
}
