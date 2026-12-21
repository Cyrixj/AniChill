import Foundation

public enum MetadataError: LocalizedError, Equatable {
    case offline
    case busy
    case unavailable(Int)
    case unreadable
    case signedOut

    public var errorDescription: String? {
        switch self {
        case .offline: return "You're offline, so AniList can't be reached."
        case .busy: return "AniList is limiting requests right now. Try again in a minute."
        case .unavailable(let code): return "AniList isn't available right now (HTTP \(code))."
        case .unreadable: return "AniList sent something AniChill couldn't read."
        case .signedOut: return "Connect AniList again to keep syncing."
        }
    }
}

public struct TitlePage: Codable, Hashable, Sendable {
    public var titles: [Title]
    public var page: Int
    public var hasMore: Bool
}

public struct AiringEpisode: Codable, Hashable, Sendable, Identifiable {
    public var title: Title
    public var episode: Int
    public var airsAt: Date
    public var id: String { "\(title.key)#\(episode)" }
}

public struct HomeFeed: Codable, Hashable, Sendable {
    public var trending: [Title]
    public var season: [Title]
    public var popular: [Title]
    public var topRated: [Title]
    public var upcoming: [Title]
}

public struct RelatedTitle: Codable, Hashable, Sendable, Identifiable {
    public var title: Title
    public var relation: String
    public var id: String { relation + title.key }
}

public struct TitleDetails: Codable, Hashable, Sendable {
    public var title: Title
    public var relations: [RelatedTitle]
    public var recommendations: [Title]
    public var trailerYouTubeId: String?
}

public enum BrowseSort: String, CaseIterable, Codable, Sendable, Identifiable {
    case trending = "TRENDING_DESC", popular = "POPULARITY_DESC", score = "SCORE_DESC", newest = "START_DATE_DESC"
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .trending: return "Trending"
        case .popular: return "Most popular"
        case .score: return "Highest rated"
        case .newest: return "Newest"
        }
    }
}

public struct BrowseFilter: Hashable, Codable, Sendable {
    public var query: String?
    public var genres: [String]
    public var year: Int?
    public var format: String?
    public var status: String?
    public var sort: BrowseSort

    public init(query: String? = nil, genres: [String] = [], year: Int? = nil, format: String? = nil, status: String? = nil, sort: BrowseSort = .trending) {
        self.query = query
        self.genres = genres
        self.year = year
        self.format = format
        self.status = status
        self.sort = sort
    }

    public var isNarrowed: Bool { !genres.isEmpty || year != nil || format != nil || status != nil }
}

/// AniList's public GraphQL API. Responses are cached on disk; when AniList is
/// down or limiting requests, the last saved answer is used instead.
public actor AniListClient {
    public static let genres = ["Action", "Adventure", "Comedy", "Drama", "Fantasy", "Horror", "Mahou Shoujo", "Mecha", "Music", "Mystery",
                                "Psychological", "Romance", "Sci-Fi", "Slice of Life", "Sports", "Supernatural", "Thriller"]

    private let store: LibraryStore?
    private let session: URLSession
    private let endpoint: URL
    private var running: [String: Task<Data, Error>] = [:]
    private var recent: [Date] = []
    private var blockedUntil = Date.distantPast
    private let perMinute = 25

    public init(store: LibraryStore?, session: URLSession = .shared, endpoint: URL = URL(string: "https://graphql.anilist.co")!) {
        self.store = store
        self.session = session
        self.endpoint = endpoint
    }

    // MARK: Queries

    private static let card = """
    fragment card on Media { id idMal title { romaji english native userPreferred } synonyms description(asHtml: false) coverImage { extraLarge large color }
      bannerImage genres averageScore seasonYear season startDate { year } format status episodes duration
      studios(isMain: true) { nodes { name } } nextAiringEpisode { episode airingAt } }
    """

    public func home(now: Date = Date(), force: Bool = false) async throws -> HomeFeed {
        let (season, year) = Self.season(at: now)
        let query = """
        query($season: MediaSeason, $year: Int) {
          trending: Page(perPage: 20) { media(type: ANIME, sort: TRENDING_DESC, isAdult: false) { ...card } }
          season: Page(perPage: 20) { media(type: ANIME, season: $season, seasonYear: $year, status: RELEASING, sort: POPULARITY_DESC, isAdult: false) { ...card } }
          popular: Page(perPage: 20) { media(type: ANIME, sort: POPULARITY_DESC, isAdult: false) { ...card } }
          top: Page(perPage: 20) { media(type: ANIME, sort: SCORE_DESC, popularity_greater: 20000, isAdult: false) { ...card } }
          upcoming: Page(perPage: 20) { media(type: ANIME, status: NOT_YET_RELEASED, sort: POPULARITY_DESC, isAdult: false) { ...card } }
        } \(Self.card)
        """
        struct Reply: Decodable { var trending, season, popular, top, upcoming: MediaPage }
        let reply: Reply = try await fetch(query, ["season": season, "year": year], maxAge: force ? 0 : 3 * 3600)
        return HomeFeed(trending: reply.trending.titles, season: reply.season.titles, popular: reply.popular.titles,
                        topRated: reply.top.titles, upcoming: reply.upcoming.titles)
    }

    public func recentlyAired(now: Date = Date(), force: Bool = false) async throws -> [AiringEpisode] {
        // Rounded so repeat visits share one cached answer.
        let end = Int(now.timeIntervalSince1970) / 1800 * 1800
        let query = """
        query($end: Int, $start: Int) { Page(perPage: 50) { airingSchedules(airingAt_lesser: $end, airingAt_greater: $start, sort: TIME_DESC) {
          episode airingAt media { ...card isAdult countryOfOrigin } } } } \(Self.card)
        """
        return try await schedule(query, ["end": end, "start": end - 3 * 86_400], maxAge: force ? 0 : 1800)
    }

    /// Episodes airing on the given day.
    public func airing(on day: Date, calendar: Calendar = .current) async throws -> [AiringEpisode] {
        let start = Int(calendar.startOfDay(for: day).timeIntervalSince1970)
        let query = """
        query($start: Int, $end: Int) { Page(perPage: 50) { airingSchedules(airingAt_greater: $start, airingAt_lesser: $end, sort: TIME) {
          episode airingAt media { ...card isAdult countryOfOrigin } } } } \(Self.card)
        """
        return try await schedule(query, ["start": start - 1, "end": start + 86_400], maxAge: 6 * 3600)
    }

    private func schedule(_ query: String, _ variables: [String: Any], maxAge: TimeInterval) async throws -> [AiringEpisode] {
        struct Entry: Decodable { var episode: Int; var airingAt: Double; var media: Media? }
        struct Page: Decodable { var airingSchedules: [Entry?]? }
        struct Reply: Decodable { var Page: Page }
        let reply: Reply = try await fetch(query, variables, maxAge: maxAge)
        var seen = Set<String>()
        return (reply.Page.airingSchedules ?? []).compactMap { entry -> AiringEpisode? in
            guard let entry, let media = entry.media, media.isAdult != true else { return nil }
            let episode = AiringEpisode(title: media.asTitle(), episode: entry.episode, airsAt: Date(timeIntervalSince1970: entry.airingAt))
            return seen.insert(episode.id).inserted ? episode : nil
        }
    }

    public func browse(_ filter: BrowseFilter, page: Int = 1) async throws -> TitlePage {
        var declared = ["$page: Int", "$sort: [MediaSort]"], used = ["type: ANIME", "isAdult: false", "sort: $sort"]
        var variables: [String: Any] = ["page": page, "sort": [filter.sort.rawValue]]
        if let text = filter.query?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            declared.append("$search: String"); used.append("search: $search"); variables["search"] = text
            if filter.sort == .trending { variables["sort"] = ["SEARCH_MATCH", "POPULARITY_DESC"] }
        }
        if !filter.genres.isEmpty { declared.append("$genres: [String]"); used.append("genre_in: $genres"); variables["genres"] = filter.genres }
        if let year = filter.year { declared.append("$year: Int"); used.append("seasonYear: $year"); variables["year"] = year }
        if let format = filter.format { declared.append("$format: MediaFormat"); used.append("format: $format"); variables["format"] = format }
        if let status = filter.status { declared.append("$status: MediaStatus"); used.append("status: $status"); variables["status"] = status }
        let query = """
        query(\(declared.joined(separator: ", "))) { Page(page: $page, perPage: 30) { pageInfo { hasNextPage } media(\(used.joined(separator: ", "))) { ...card } } } \(Self.card)
        """
        struct Reply: Decodable { var Page: MediaPage }
        let reply: Reply = try await fetch(query, variables, maxAge: 6 * 3600)
        return TitlePage(titles: reply.Page.titles, page: page, hasMore: reply.Page.pageInfo?.hasNextPage ?? false)
    }

    public func details(_ id: Int, force: Bool = false) async throws -> TitleDetails {
        let query = """
        query($id: Int) { Media(id: $id, type: ANIME) { ...card trailer { id site }
          relations { edges { relationType(version: 2) node { ...card type isAdult } } }
          recommendations(perPage: 14, sort: RATING_DESC) { nodes { mediaRecommendation { ...card type isAdult } } } } } \(Self.card)
        """
        struct Edge: Decodable { var relationType: String?; var node: Media? }
        struct Relations: Decodable { var edges: [Edge?]? }
        struct Node: Decodable { var mediaRecommendation: Media? }
        struct Recommendations: Decodable { var nodes: [Node?]? }
        struct Trailer: Decodable { var id: String?; var site: String? }
        struct Extra: Decodable { var relations: Relations?; var recommendations: Recommendations?; var trailer: Trailer? }
        struct Full: Decodable {
            var media: Media
            var extra: Extra
            init(from decoder: Decoder) throws { media = try Media(from: decoder); extra = try Extra(from: decoder) }
        }
        struct Reply: Decodable { var Media: Full }
        let reply: Reply = try await fetch(query, ["id": id], maxAge: force ? 0 : 12 * 3600)
        let order = ["PREQUEL", "SEQUEL", "PARENT", "SIDE_STORY", "ALTERNATIVE", "SPIN_OFF", "SUMMARY", "OTHER"]
        var relations: [RelatedTitle] = []
        for edge in reply.Media.extra.relations?.edges ?? [] {
            guard let edge, let node = edge.node, node.type == "ANIME", node.isAdult != true, let kind = edge.relationType, order.contains(kind) else { continue }
            relations.append(RelatedTitle(title: node.asTitle(), relation: kind))
        }
        relations.sort { (order.firstIndex(of: $0.relation) ?? 99) < (order.firstIndex(of: $1.relation) ?? 99) }
        var recommendations: [Title] = []
        for node in reply.Media.extra.recommendations?.nodes ?? [] {
            if let media = node?.mediaRecommendation, media.type == "ANIME", media.isAdult != true { recommendations.append(media.asTitle()) }
        }
        let trailer = reply.Media.extra.trailer
        return TitleDetails(title: reply.Media.media.asTitle(), relations: relations, recommendations: recommendations,
                            trailerYouTubeId: trailer?.site == "youtube" ? trailer?.id : nil)
    }

    // MARK: Account sync

    public struct Viewer: Codable, Hashable, Sendable {
        public var id: Int
        public var name: String
        public var avatar: String?
    }

    public func viewer(token: String) async throws -> Viewer {
        struct Avatar: Decodable { var large: String? }
        struct Raw: Decodable { var id: Int; var name: String; var avatar: Avatar? }
        struct Reply: Decodable { var Viewer: Raw }
        let reply: Reply = try await send("query { Viewer { id name avatar { large } } }", [:], token: token)
        return Viewer(id: reply.Viewer.id, name: reply.Viewer.name, avatar: reply.Viewer.avatar?.large)
    }

    /// Raises the viewer's AniList progress. It never lowers it, and leaves
    /// scores and notes alone.
    public func syncProgress(mediaId: Int, episode: Int, total: Int?, token: String) async throws {
        struct Entry: Decodable { var progress: Int?; var status: String? }
        struct Found: Decodable { var mediaListEntry: Entry? }
        struct Current: Decodable { var Media: Found }
        let current: Current = try await send("query($id: Int) { Media(id: $id) { mediaListEntry { progress status } } }", ["id": mediaId], token: token)
        guard episode > current.Media.mediaListEntry?.progress ?? 0 else { return }
        let finished = total.map { episode >= $0 } ?? false
        let status = finished ? "COMPLETED" : (current.Media.mediaListEntry?.status == "REPEATING" ? "REPEATING" : "CURRENT")
        struct Saved: Decodable { var id: Int }
        struct Reply: Decodable { var SaveMediaListEntry: Saved }
        let _: Reply = try await send(
            "mutation($id: Int, $progress: Int, $status: MediaListStatus) { SaveMediaListEntry(mediaId: $id, progress: $progress, status: $status) { id } }",
            ["id": mediaId, "progress": total.map { min(episode, $0) } ?? episode, "status": status], token: token)
    }

    /// The viewer's planning and current lists, for a one-tap watchlist import.
    public func watchlist(viewerId: Int, token: String) async throws -> [Title] {
        let query = """
        query($user: Int) { MediaListCollection(userId: $user, type: ANIME, status_in: [CURRENT, PLANNING]) { lists { entries { media { ...card isAdult } } } } } \(Self.card)
        """
        struct Entry: Decodable { var media: Media? }
        struct List: Decodable { var entries: [Entry?]? }
        struct Collection: Decodable { var lists: [List?]? }
        struct Reply: Decodable { var MediaListCollection: Collection? }
        let reply: Reply = try await send(query, ["user": viewerId], token: token)
        var titles: [Title] = []
        for list in reply.MediaListCollection?.lists ?? [] {
            for entry in list?.entries ?? [] {
                if let media = entry?.media, media.isAdult != true { titles.append(media.asTitle()) }
            }
        }
        return titles
    }

    // MARK: Transport

    private struct Envelope<T: Decodable>: Decodable { var data: T? }

    private func fetch<T: Decodable>(_ query: String, _ variables: [String: Any], maxAge: TimeInterval) async throws -> T {
        let body = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables], options: [.sortedKeys])
        let key = "anilist:" + String(decoding: body, as: UTF8.self).stableHash
        if maxAge > 0, let hit = try? await store?.cached(key, maxAge: maxAge), let value = Self.decode(T.self, hit) { return value }
        do {
            let data = try await shared(key, body)
            guard let value = Self.decode(T.self, data) else { throw MetadataError.unreadable }
            try? await store?.cache(key, data)
            return value
        } catch {
            if !(error is CancellationError), let old = try? await store?.cached(key, maxAge: 14 * 86_400), let value = Self.decode(T.self, old) { return value }
            throw error
        }
    }

    private func send<T: Decodable>(_ query: String, _ variables: [String: Any], token: String) async throws -> T {
        let body = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        guard let value = Self.decode(T.self, try await perform(body, token: token)) else { throw MetadataError.unreadable }
        return value
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) -> T? {
        try? JSONDecoder().decode(Envelope<T>.self, from: data).data
    }

    /// Identical requests made at the same time share one network call.
    private func shared(_ key: String, _ body: Data) async throws -> Data {
        if let task = running[key] { return try await task.value }
        let task = Task { try await perform(body, token: nil) }
        running[key] = task
        defer { running[key] = nil }
        return try await task.value
    }

    private func perform(_ body: Data, token: String?, attempt: Int = 0) async throws -> Data {
        try await waitForTurn()
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .notConnectedToInternet, .dataNotAllowed: throw MetadataError.offline
            default:
                if attempt == 0 {
                    try await Task.sleep(nanoseconds: 800_000_000)
                    return try await perform(body, token: token, attempt: 1)
                }
                throw error
            }
        }
        guard let http = response as? HTTPURLResponse else { throw MetadataError.unreadable }
        switch http.statusCode {
        case 200: return data
        case 401: throw MetadataError.signedOut
        case 429:
            let wait = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60
            blockedUntil = Date().addingTimeInterval(min(wait, 120))
            throw MetadataError.busy
        case 500...599 where attempt == 0:
            try await Task.sleep(nanoseconds: 1_200_000_000)
            return try await perform(body, token: token, attempt: 1)
        default: throw MetadataError.unavailable(http.statusCode)
        }
    }

    private func waitForTurn() async throws {
        while true {
            let now = Date()
            if blockedUntil > now { throw MetadataError.busy }
            recent.removeAll { now.timeIntervalSince($0) > 60 }
            if recent.count < perMinute {
                recent.append(now)
                return
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    public static func season(at date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> (String, Int) {
        let parts = calendar.dateComponents([.year, .month], from: date)
        let month = parts.month ?? 1, year = parts.year ?? 2026
        switch month {
        case 1...3: return ("WINTER", year)
        case 4...6: return ("SPRING", year)
        case 7...9: return ("SUMMER", year)
        default: return ("FALL", year)
        }
    }

    // MARK: Response shapes

    private struct MediaPage: Decodable {
        struct Info: Decodable { var hasNextPage: Bool? }
        var pageInfo: Info?
        var media: [Media?]?
        var titles: [Title] { (media ?? []).compactMap { $0?.asTitle() } }
    }

    struct Media: Decodable {
        struct Names: Decodable { var romaji, english, native, userPreferred: String? }
        struct Cover: Decodable { var extraLarge, large, color: String? }
        struct Day: Decodable { var year: Int? }
        struct Studio: Decodable { var name: String }
        struct Studios: Decodable { var nodes: [Studio?]? }
        struct Next: Decodable { var episode: Int; var airingAt: Double }
        var id: Int
        var idMal: Int?
        var title: Names?
        var synonyms: [String?]?
        var description: String?
        var coverImage: Cover?
        var bannerImage: String?
        var genres: [String?]?
        var averageScore: Int?
        var seasonYear: Int?
        var season: String?
        var startDate: Day?
        var format: String?
        var status: String?
        var episodes: Int?
        var duration: Int?
        var studios: Studios?
        var nextAiringEpisode: Next?
        var type: String?
        var isAdult: Bool?

        func asTitle() -> Title {
            Title(key: "anilist:\(id)", anilistId: id, malId: idMal, name: title?.english ?? title?.userPreferred ?? title?.romaji ?? title?.native ?? "Untitled",
                  romaji: title?.romaji, native: title?.native, synonyms: (synonyms ?? []).compactMap { $0 }, summary: description.map(Self.plain),
                  poster: coverImage?.extraLarge ?? coverImage?.large, banner: bannerImage, accent: coverImage?.color,
                  genres: (genres ?? []).compactMap { $0 }, score: averageScore, year: seasonYear ?? startDate?.year, season: season, format: format,
                  status: status, episodes: episodes, minutes: duration, studio: studios?.nodes?.compactMap { $0?.name }.first,
                  nextEpisode: nextAiringEpisode?.episode, nextAirsAt: nextAiringEpisode.map { Date(timeIntervalSince1970: $0.airingAt) })
        }

        static func plain(_ html: String) -> String {
            var text = html.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            for (entity, value) in [("&quot;", "\""), ("&#039;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&mdash;", "—"), ("&amp;", "&")] {
                text = text.replacingOccurrences(of: entity, with: value)
            }
            return text.replacingOccurrences(of: #"\n\s*\n\s*(\n\s*)+"#, with: "\n\n", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

extension String {
    /// FNV-1a; stable between launches, unlike `hashValue`.
    var stableHash: String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return String(hash, radix: 16) + "-\(utf8.count)"
    }
}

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
