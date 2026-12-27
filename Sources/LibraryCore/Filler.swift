import Foundation

/// Which episodes of a show are filler (not from the original story) or recaps.
public struct EpisodeKinds: Codable, Hashable, Sendable {
    public var filler: Set<Int>
    public var recap: Set<Int>
    public init(filler: Set<Int> = [], recap: Set<Int> = []) {
        self.filler = filler
        self.recap = recap
    }
}

/// MyAnimeList's filler marks, read through Tenrai, a free public service that
/// took over from Jikan. A show is read once and then kept on the phone.
public actor FillerClient {
    private let session: URLSession
    private let store: LibraryStore?
    private var blockedUntil = Date.distantPast

    public init(store: LibraryStore? = nil, session: URLSession = .shared) {
        self.store = store
        self.session = session
    }

    /// Calls `found` with what is known so far, a hundred episodes at a time.
    /// Returns false when the marks couldn't be read to the end.
    @discardableResult
    public func kinds(malId: Int, isFinished: Bool, found: @Sendable (EpisodeKinds) async -> Void) async -> Bool {
        let key = "filler:\(malId)"
        func saved(_ days: Double) async -> EpisodeKinds? {
            guard let data = try? await store?.cached(key, maxAge: days * 86_400) else { return nil }
            return try? JSONDecoder().decode(EpisodeKinds.self, from: data)
        }
        if let known = await saved(isFinished ? 14 : 2) { await found(known); return true }
        // Old marks are still right for old episodes, so they show while new ones load.
        var kinds = await saved(14) ?? EpisodeKinds()
        if !kinds.filler.isEmpty || !kinds.recap.isEmpty { await found(kinds) }
        for number in 1...30 {
            guard let part = await self.page(malId, number) else { return false }
            kinds.filler.formUnion(part.kinds.filler)
            kinds.recap.formUnion(part.kinds.recap)
            await found(kinds)
            if !part.hasMore { break }
            try? await Task.sleep(nanoseconds: 700_000_000)
            if Task.isCancelled { return false }
        }
        if let data = try? JSONEncoder().encode(kinds) { try? await store?.cache(key, data) }
        return true
    }

    private func page(_ malId: Int, _ number: Int) async -> (kinds: EpisodeKinds, hasMore: Bool)? {
        guard let url = URL(string: "https://api.tenrai.org/v1/anime/\(malId)/episodes?page=\(number)") else { return nil }
        for attempt in 0..<3 {
            if blockedUntil > Date() { return nil }
            if attempt > 0 { try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000) }
            guard !Task.isCancelled else { return nil }
            guard let (data, response) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 20)), let http = response as? HTTPURLResponse else { continue }
            switch http.statusCode {
            case 200: return Self.decode(data)
            case 429 where attempt == 2: blockedUntil = Date().addingTimeInterval(60)
            case 429, 500...599: continue
            default: return nil
            }
        }
        return nil
    }

    static func decode(_ data: Data) -> (kinds: EpisodeKinds, hasMore: Bool)? {
        struct Episode: Decodable { var mal_id: Int; var filler, recap: Bool? }
        struct Pagination: Decodable { var has_next_page: Bool? }
        struct Reply: Decodable { var data: [Episode]; var pagination: Pagination? }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
        return (EpisodeKinds(filler: Set(reply.data.filter { $0.filler == true }.map(\.mal_id)), recap: Set(reply.data.filter { $0.recap == true }.map(\.mal_id))),
                reply.pagination?.has_next_page == true)
    }
}
