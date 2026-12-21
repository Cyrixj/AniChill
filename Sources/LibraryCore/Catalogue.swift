import Foundation

public enum MetadataError: LocalizedError, Equatable {
    case offline
    case busy
    case unavailable(Int)
    case unreadable

    public var errorDescription: String? {
        switch self {
        case .offline: return "You're offline, so anime info can't be loaded."
        case .busy: return "The anime catalogue is limiting requests right now. Try again in a minute."
        case .unavailable(let code): return "The anime catalogue isn't available right now (HTTP \(code))."
        case .unreadable: return "The anime catalogue sent something AniChill couldn't read."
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
    public var airsAt: Date
    public var id: String { title.key }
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
}

/// What the catalogue knows about one episode.
public struct EpisodeInfo: Codable, Hashable, Sendable {
    public var number: Int
    /// Nil when the catalogue only has a stand-in such as "Episode 12".
    public var name: String?
    public var image: String?
    public var summary: String?
    public var airDate: String?

    public init(number: Int, name: String? = nil, image: String? = nil, summary: String? = nil, airDate: String? = nil) {
        self.number = number
        self.name = name
        self.image = image
        self.summary = summary
        self.airDate = airDate
    }

    /// A real name, or nil for "Episode 12", "Ep. 12", "12", "Full movie" and blanks.
    public static func realName(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let isStandIn = text.range(of: ##"^((episode|ep\.?|e|#)?\s*\d+(\.\d+)?|(full |complete )?(movie|film))$"##, options: [.regularExpression, .caseInsensitive]) != nil
        return isStandIn ? nil : text
    }
}

public enum BrowseSort: String, CaseIterable, Codable, Sendable, Identifiable {
    case popular = "-userCount", score = "-averageRating", newest = "-startDate"
    public var id: String { rawValue }
    public var label: String {
        switch self {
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

    public init(query: String? = nil, genres: [String] = [], year: Int? = nil, format: String? = nil, status: String? = nil, sort: BrowseSort = .popular) {
        self.query = query
        self.genres = genres
        self.year = year
        self.format = format
        self.status = status
        self.sort = sort
    }

    public var isNarrowed: Bool { !genres.isEmpty || year != nil || format != nil || status != nil }
}

/// Titles, artwork and schedules from Kitsu's public API, which needs no
/// account. Answers are cached on disk; when Kitsu can't be reached, the last
/// saved answer is used instead.
public actor CatalogueClient {
    /// Shown name and Kitsu's own category name.
    static let categories: [(name: String, slug: String)] = [
        ("Action", "action"), ("Adventure", "adventure"), ("Comedy", "comedy"), ("Drama", "drama"), ("Fantasy", "fantasy"), ("Horror", "horror"),
        ("Isekai", "isekai"), ("Magic", "magic"), ("Mecha", "mecha"), ("Music", "music"), ("Mystery", "mystery"), ("Psychological", "psychological"),
        ("Romance", "romance"), ("Sci-Fi", "science-fiction"), ("Slice of Life", "slice-of-life"), ("Sports", "sports"), ("Supernatural", "supernatural"),
        ("Thriller", "thriller")
    ]
    public static let genres = categories.map(\.name)

    private static let statuses = [("RELEASING", "current"), ("FINISHED", "finished"), ("NOT_YET_RELEASED", "upcoming")]
    private static let pageSize = 20

    private let store: LibraryStore?
    private let session: URLSession
    private let base: URL
    private var running: [String: Task<Data, Error>] = [:]
    private var blockedUntil = Date.distantPast

    public init(store: LibraryStore?, session: URLSession = .shared, base: URL = URL(string: "https://kitsu.io/api/edge")!) {
        self.store = store
        self.session = session
        self.base = base
    }

    // MARK: Queries

    public func home(now: Date = Date(), force: Bool = false) async throws -> HomeFeed {
        let age: TimeInterval = force ? 0 : 3 * 3600
        // Trending is the one row the page can't do without.
        async let trending = list("trending/anime", [("limit", "20")], maxAge: age)
        async let season = try? list("anime", Self.seasonItems(now), maxAge: age)
        async let popular = try? list("anime", [("sort", "-userCount")], maxAge: age)
        async let top = try? list("anime", [("sort", "-averageRating")], maxAge: age)
        async let upcoming = try? list("anime", [("filter[status]", "upcoming"), ("sort", "-userCount")], maxAge: age)
        return try await HomeFeed(trending: trending.titles, season: season?.titles ?? [], popular: popular?.titles ?? [],
                                  topRated: top?.titles ?? [], upcoming: upcoming?.titles ?? [])
    }

    /// Shows that are airing now with a known next broadcast, soonest first.
    public func upcomingEpisodes(now: Date = Date(), force: Bool = false) async throws -> [AiringEpisode] {
        let age: TimeInterval = force ? 0 : 2 * 3600
        let airing = [("filter[status]", "current"), ("sort", "-userCount")], season = Self.seasonItems(now)
        async let first = list("anime", airing, maxAge: age)
        async let second = try? list("anime", airing, page: 2, maxAge: age)
        async let third = try? list("anime", season, maxAge: age)
        async let fourth = try? list("anime", season, page: 2, maxAge: age)
        async let fifth = try? list("anime", season, page: 3, maxAge: age)
        var titles: [Title] = try await first.titles
        for page in await [second, third, fourth, fifth] { titles += page?.titles ?? [] }
        var seen = Set<String>()
        return titles.compactMap { title -> AiringEpisode? in
            guard let at = title.nextAirsAt, at > now, seen.insert(title.key).inserted else { return nil }
            return AiringEpisode(title: title, airsAt: at)
        }.sorted { $0.airsAt < $1.airsAt }
    }

    /// Kitsu's "current" status also covers shows that ended long ago, so the
    /// season itself is the better question.
    static func seasonItems(_ date: Date) -> [(String, String)] {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        let season = ["winter", "spring", "summer", "fall"][((parts.month ?? 1) - 1) / 3]
        return [("filter[seasonYear]", String(parts.year ?? 2026)), ("filter[season]", season), ("sort", "-userCount")]
    }

    public func browse(_ filter: BrowseFilter, page: Int = 1) async throws -> TitlePage {
        var items: [(String, String)] = []
        let text = filter.query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Kitsu orders text searches by relevance itself.
        if text.isEmpty { items.append(("sort", filter.sort.rawValue)) } else { items.append(("filter[text]", text)) }
        let slugs = filter.genres.compactMap { name in Self.categories.first { $0.name == name }?.slug }
        if !slugs.isEmpty { items.append(("filter[categories]", slugs.joined(separator: ","))) }
        if let year = filter.year { items.append(("filter[seasonYear]", String(year))) }
        if let format = filter.format { items.append(("filter[subtype]", format)) }
        if let status = Self.statuses.first(where: { $0.0 == filter.status })?.1 { items.append(("filter[status]", status)) }
        return try await list("anime", items, page: page, maxAge: 6 * 3600)
    }

    public func details(_ id: Int, force: Bool = false) async throws -> TitleDetails {
        let document = try await fetch("anime/\(id)", [("include", "categories,mappings,mediaRelationships.destination")], maxAge: force ? 0 : 12 * 3600)
        guard let main = document.data.first, let title = document.title(main) else { throw MetadataError.unreadable }
        let order = ["prequel", "sequel", "parent_story", "full_story", "side_story", "alternative_version", "alternative_setting", "spinoff", "summary", "other"]
        var relations: [RelatedTitle] = []
        for link in document.included ?? [] where link.type == "mediaRelationships" {
            guard let role = link.attributes?.role, order.contains(role), let target = link.relationships?["destination"]?.items.first, target.type == "anime",
                  let resource = document.find(target), let related = document.title(resource) else { continue }
            relations.append(RelatedTitle(title: related, relation: role))
        }
        relations.sort { (order.firstIndex(of: $0.relation) ?? 99) < (order.firstIndex(of: $1.relation) ?? 99) }
        // Kitsu has no recommendations, so offer well-liked titles that share
        // this one's leading genres.
        var similar: [Title] = []
        if !title.genres.isEmpty {
            let known = Set(relations.map(\.title.key) + [title.key])
            let page = try? await browse(BrowseFilter(genres: Array(title.genres.prefix(2)), sort: .popular))
            similar = (page?.titles ?? []).filter { !known.contains($0.key) }
        }
        return TitleDetails(title: title, relations: relations, recommendations: similar)
    }

    /// Episodes come in pages of twenty; `page` 0 holds numbers 1 to 20.
    public static func episodePage(for number: Int) -> Int { max(0, number - 1) / pageSize }

    public func episodes(_ id: Int, page: Int, isFinished: Bool) async throws -> [EpisodeInfo] {
        let document = try await fetch("episodes", [
            ("filter[mediaType]", "Anime"), ("filter[mediaId]", String(id)), ("sort", "number"),
            ("page[limit]", String(Self.pageSize)), ("page[offset]", String(page * Self.pageSize))
        ], maxAge: isFinished ? 14 * 86_400 : 12 * 3600)
        return document.data.compactMap(document.episode)
    }

    // MARK: Transport

    private func list(_ path: String, _ items: [(String, String)], page: Int = 1, maxAge: TimeInterval) async throws -> TitlePage {
        var query = items
        if path == "anime" {
            query += [("page[limit]", String(Self.pageSize)), ("page[offset]", String((page - 1) * Self.pageSize)), ("include", "categories")]
        }
        let document = try await fetch(path, query, maxAge: maxAge)
        return TitlePage(titles: document.data.compactMap(document.title), page: page, hasMore: document.links?.next != nil)
    }

    private func fetch(_ path: String, _ items: [(String, String)], maxAge: TimeInterval) async throws -> Document {
        var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        parts.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw MetadataError.unreadable }
        let key = "kitsu:" + url.absoluteString
        if maxAge > 0, let hit = try? await store?.cached(key, maxAge: maxAge), let value = Self.decode(hit) { return value }
        do {
            let data = try await shared(url)
            guard let value = Self.decode(data) else { throw MetadataError.unreadable }
            try? await store?.cache(key, data)
            return value
        } catch {
            if !(error is CancellationError), let old = try? await store?.cached(key, maxAge: 14 * 86_400), let value = Self.decode(old) { return value }
            throw error
        }
    }

    static func decode(_ data: Data) -> Document? { try? JSONDecoder().decode(Document.self, from: data) }

    /// Identical requests made at the same time share one network call.
    private func shared(_ url: URL) async throws -> Data {
        let key = url.absoluteString
        if let task = running[key] { return try await task.value }
        let task = Task { try await perform(url) }
        running[key] = task
        defer { running[key] = nil }
        return try await task.value
    }

    private func perform(_ url: URL, attempt: Int = 0) async throws -> Data {
        if blockedUntil > Date() { throw MetadataError.busy }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/vnd.api+json", forHTTPHeaderField: "Accept")
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .notConnectedToInternet, .dataNotAllowed: throw MetadataError.offline
            default:
                guard attempt == 0 else { throw error }
                try await Task.sleep(nanoseconds: 800_000_000)
                return try await perform(url, attempt: 1)
            }
        }
        guard let http = response as? HTTPURLResponse else { throw MetadataError.unreadable }
        switch http.statusCode {
        case 200: return data
        case 429:
            let wait = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 30
            blockedUntil = Date().addingTimeInterval(min(wait, 120))
            throw MetadataError.busy
        case 500...599 where attempt == 0:
            try await Task.sleep(nanoseconds: 1_200_000_000)
            return try await perform(url, attempt: 1)
        default: throw MetadataError.unavailable(http.statusCode)
        }
    }

    // MARK: Response shapes

    struct Reference: Decodable, Hashable {
        var id: String
        var type: String
    }

    struct Relationship: Decodable {
        /// One or many linked records; absent when they weren't requested.
        var items: [Reference]
        private enum Keys: String, CodingKey { case data }
        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: Keys.self)
            if let many = try? box.decode([Reference].self, forKey: .data) { items = many }
            else if let one = try? box.decode(Reference.self, forKey: .data) { items = [one] }
            else { items = [] }
        }
    }

    struct Picture: Decodable { var small, medium, large, original: String? }

    struct Attributes: Decodable {
        var synopsis: String?
        var titles: [String: String?]?
        var canonicalTitle: String?
        var abbreviatedTitles: [String?]?
        var averageRating: String?
        var startDate: String?
        var nextRelease: String?
        var ageRating: String?
        var subtype: String?
        var status: String?
        var posterImage: Picture?
        var coverImage: Picture?
        var episodeCount: Int?
        var episodeLength: Int?
        var nsfw: Bool?
        // Episodes.
        var number: Int?
        var airdate: String?
        var thumbnail: Picture?
        // Categories, mappings and relationships.
        var slug: String?
        var externalSite: String?
        var externalId: String?
        var role: String?
    }

    struct Resource: Decodable {
        var id: String
        var type: String
        var attributes: Attributes?
        var relationships: [String: Relationship]?
    }

    struct Document: Decodable {
        struct Links: Decodable { var next: String? }
        var data: [Resource]
        var included: [Resource]?
        var links: Links?
        private enum Keys: String, CodingKey { case data, included, links }

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: Keys.self)
            if let many = try? box.decode([Resource].self, forKey: .data) { data = many } else { data = [try box.decode(Resource.self, forKey: .data)] }
            included = try? box.decode([Resource].self, forKey: .included)
            links = try? box.decode(Links.self, forKey: .links)
        }

        func find(_ reference: Reference) -> Resource? { included?.first { $0.id == reference.id && $0.type == reference.type } }

        /// Nil for adult titles, which the app never shows.
        func title(_ resource: Resource) -> Title? {
            guard resource.type == "anime", let id = Int(resource.id), let facts = resource.attributes, facts.nsfw != true, facts.ageRating != "R18" else { return nil }
            let names = (facts.titles ?? [:]).compactMapValues { $0 }.filter { !$0.value.isEmpty }
            guard let name = names["en"] ?? names["en_us"] ?? facts.canonicalTitle ?? names["en_jp"] else { return nil }
            var others = names.filter { !["en", "en_jp", "ja_jp"].contains($0.key) }.map(\.value) + (facts.abbreviatedTitles ?? []).compactMap { $0 }
            if let canonical = facts.canonicalTitle { others.append(canonical) }
            let slugs = (resource.relationships?["categories"]?.items ?? []).compactMap { find($0)?.attributes?.slug }
            let mappings = (resource.relationships?["mappings"]?.items ?? []).compactMap { find($0)?.attributes }
            let subtype = facts.subtype?.uppercased()
            return Title(
                key: "kitsu:\(id)", catalogueId: id,
                malId: mappings.first { $0.externalSite == "myanimelist/anime" }?.externalId.flatMap(Int.init),
                name: name, romaji: names["en_jp"], native: names["ja_jp"], synonyms: Array(Set(others)).filter { $0 != name }.sorted(),
                summary: facts.synopsis?.trimmingCharacters(in: .whitespacesAndNewlines),
                poster: facts.posterImage?.large ?? facts.posterImage?.original ?? facts.posterImage?.medium,
                banner: facts.coverImage?.large ?? facts.coverImage?.original,
                genres: CatalogueClient.categories.filter { slugs.contains($0.slug) }.map(\.name),
                score: facts.averageRating.flatMap(Double.init).map { Int($0.rounded()) },
                year: facts.startDate.flatMap { Int($0.prefix(4)) }, format: subtype,
                status: Self.statuses[facts.status ?? ""], episodes: facts.episodeCount, minutes: facts.episodeLength,
                nextAirsAt: facts.nextRelease.flatMap(Self.date)
            )
        }

        func episode(_ resource: Resource) -> EpisodeInfo? {
            guard resource.type == "episodes", let facts = resource.attributes, let number = facts.number else { return nil }
            let names = (facts.titles ?? [:]).compactMapValues { $0 }
            let name = [names["en_us"], names["en"], facts.canonicalTitle, names["en_jp"]].lazy.compactMap(EpisodeInfo.realName).first
            let summary = facts.synopsis?.trimmingCharacters(in: .whitespacesAndNewlines)
            return EpisodeInfo(number: number, name: name, image: facts.thumbnail?.large ?? facts.thumbnail?.original,
                               summary: summary?.isEmpty == false ? summary : nil, airDate: facts.airdate)
        }

        private static let statuses = ["current": "RELEASING", "finished": "FINISHED", "upcoming": "NOT_YET_RELEASED", "unreleased": "NOT_YET_RELEASED", "tba": "NOT_YET_RELEASED"]

        static func date(_ text: String) -> Date? {
            let reader = ISO8601DateFormatter()
            if let date = reader.date(from: text) { return date }
            reader.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return reader.date(from: text)
        }
    }
}
