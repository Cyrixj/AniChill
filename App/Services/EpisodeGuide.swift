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

    init(client: CatalogueClient) { self.client = client }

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
