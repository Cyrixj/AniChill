import Foundation

/// Community-submitted opening and ending times from aniskip.com.
public struct AniSkipClient: Sendable {
    public struct Mark: Hashable, Sendable {
        public var isOpening: Bool
        public var isRecap: Bool
        public var start: Double
        public var end: Double
    }

    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func marks(malId: Int, episode: Double, duration: Double) async -> [Mark] {
        let number = episode == episode.rounded() ? String(Int(episode)) : String(episode)
        guard duration > 60, let url = URL(string: "https://api.aniskip.com/v2/skip-times/\(malId)/\(number)?types%5B%5D=op&types%5B%5D=ed&types%5B%5D=recap&episodeLength=\(Int(duration))"),
              let (data, response) = try? await session.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return Self.decode(data, duration: duration)
    }

    static func decode(_ data: Data, duration: Double) -> [Mark] {
        struct Interval: Decodable { var startTime, endTime: Double }
        struct Entry: Decodable { var interval: Interval; var skipType: String; var episodeLength: Double? }
        struct Reply: Decodable { var found: Bool; var results: [Entry]? }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.found else { return [] }
        return (reply.results ?? []).compactMap { entry -> Mark? in
            // A different cut of the episode would skip the wrong part.
            if let length = entry.episodeLength, length > 0, abs(length - duration) > 20 { return nil }
            guard entry.interval.endTime > entry.interval.startTime + 5, entry.interval.startTime < duration else { return nil }
            return Mark(isOpening: entry.skipType == "op", isRecap: entry.skipType == "recap", start: entry.interval.startTime, end: min(entry.interval.endTime, duration))
        }
    }
}
