import Foundation
import LibraryCore
import Observation
import SourceEngine

/// Episode names, pictures and air dates from the catalogue, for sources that
/// only send numbers. What a source does say about its own episode comes first.
@MainActor @Observable
final class EpisodeGuide {
    private var known: [String: [Int: EpisodeInfo]] = [:]
    @ObservationIgnored private var pages: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let client: CatalogueClient

    private var kinds: [String: EpisodeKinds] = [:]
    @ObservationIgnored private var readings: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let fillers: FillerClient

    init(client: CatalogueClient, fillers: FillerClient) {
        self.client = client
        self.fillers = fillers
    }

    // MARK: Filler

    func isFiller(_ title: Title, _ number: Double) -> Bool { number == number.rounded() && kinds[title.key]?.filler.contains(Int(number)) == true }
    func isRecap(_ title: Title, _ number: Double) -> Bool { number == number.rounded() && kinds[title.key]?.recap.contains(Int(number)) == true }
    func fillerCount(_ title: Title, among episodes: [SourceEpisode]) -> Int {
        guard let filler = kinds[title.key]?.filler, !filler.isEmpty else { return 0 }
        return episodes.reduce(0) { $0 + (filler.contains(Int($1.number)) && $1.number == $1.number.rounded() ? 1 : 0) }
    }

    /// Finds out which episodes are filler. Shows without a MyAnimeList number have no marks.
    func loadKinds(_ title: Title) async {
        #if DEBUG
        // Interface tests use a made-up long show, so its marks are made up too.
        if ProcessInfo.processInfo.arguments.contains("-longshow") {
            kinds[title.key] = EpisodeKinds(filler: Set([26, 97] + Array(101...106) + Array(290...295) + Array(349...352)), recap: [27])
            return
        }
        #endif
        guard title.format != "MOVIE", let id = title.malId else { return }
        if let running = readings[title.key] { await running.value; return }
        let key = title.key, isFinished = title.status == "FINISHED"
        let task = Task {
            let isComplete = await fillers.kinds(malId: id, isFinished: isFinished) { found in await self.keep(found, for: key) }
            // Another visit tries again.
            if !isComplete { readings[key] = nil }
        }
        readings[key] = task
        await task.value
    }

    private func keep(_ found: EpisodeKinds, for key: String) { kinds[key] = found }

    // MARK: Names and pictures

    func info(_ title: Title, _ number: Double) -> EpisodeInfo? {
        guard title.format != "MOVIE", number == number.rounded() else { return nil }
        return known[title.key]?[Int(number)]
    }

    /// The source's episode with the catalogue's name and picture filled in.
    func described(_ title: Title, _ episode: SourceEpisode) -> SourceEpisode {
        guard let info = info(title, episode.number) else { return episode }
        var result = episode
        let own = EpisodeInfo.realName(episode.title).flatMap { $0.lowercased() == title.name.lowercased() ? nil : $0 }
        result.title = own ?? info.name ?? episode.title
        // Sources that don't name an episode tend to repeat the poster for each one.
        result.image = own == nil ? info.image ?? episode.image : episode.image ?? info.image
        return result
    }

    /// Fetches what is missing for these episodes, twenty at a time. The work
    /// outlives the view that asked, so scrolling past doesn't waste it.
    func load(_ title: Title, _ numbers: [Double]) async {
        guard title.format != "MOVIE", let id = title.catalogueId ?? Self.id(title.key) else { return }
        let wanted = Set(numbers.filter { $0 >= 1 && $0 == $0.rounded() }.map { CatalogueClient.episodePage(for: Int($0)) }).sorted()
        for start in stride(from: 0, to: wanted.count, by: 3) {
            let group = wanted[start..<min(start + 3, wanted.count)].map { task(title, id, page: $0) }
            for task in group { await task.value }
            if Task.isCancelled { return }
        }
    }

    private func task(_ title: Title, _ id: Int, page: Int) -> Task<Void, Never> {
        let slot = "\(title.key)#\(page)"
        if let running = pages[slot] { return running }
        let task = Task {
            do {
                let found = try await client.episodes(id, page: page, isFinished: title.status == "FINISHED")
                if !found.isEmpty { known[title.key, default: [:]].merge(found.map { ($0.number, $0) }) { $1 } }
            } catch { pages[slot] = nil }
        }
        pages[slot] = task
        return task
    }

    private static func id(_ key: String) -> Int? { key.hasPrefix("kitsu:") ? Int(key.dropFirst(6)) : nil }
}
