import Foundation
import LibraryCore
import MediaCore
import Observation
import SourceEngine
import SwiftUI

enum AppTab: String, Hashable, CaseIterable { case home, discover, search, library, settings }

/// Screens that can be pushed from any tab.
enum Route: Hashable {
    case title(Title)
    case browse(name: String, BrowseFilter)
    case shelf(name: String, [Title])
    case downloads
    case sources
    case repository(String)
    case source(String)
    case sourceSettings(String)
    case schedule
}

/// Owns the services and connects them to each other.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    let settings: AppSettings
    let store: LibraryStore
    let metadata: CatalogueClient
    let guide: EpisodeGuide
    let sources: SourceManager
    let player: PlayerController
    let downloads: DownloadManager
    @ObservationIgnored let skipTimes = AniSkipClient()

    var tab = AppTab.home
    var paths: [AppTab: NavigationPath] = [:]
    /// The card a page was opened from, so the page can grow out of it.
    @ObservationIgnored private(set) var origin: (route: Route, card: String)?
    /// True while the opening plays; nothing may cover it.
    var isOpening = false
    /// Home has its shows and the first covers.
    var homeIsReady = false
    /// Rises when the open tab is tapped again on its first page.
    private(set) var topRequests = 0
    /// Rises whenever saved lists or progress change, so screens reload.
    private(set) var libraryVersion = 0
    private(set) var isReady = false
    /// Set when the library file couldn't be opened and a temporary one is in use.
    private(set) var storageProblem: String?

    init() {
        let testing = ProcessInfo.processInfo.arguments.contains("-uitest")
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(testing ? "UITest" : "AniChill")
        if testing, !ProcessInfo.processInfo.arguments.contains("-keep") {
            try? FileManager.default.removeItem(at: support)
            if let domain = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: domain) }
        }
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        settings = AppSettings()
        do { store = try LibraryStore(url: support.appendingPathComponent("Library.sqlite")) } catch {
            storageProblem = error.localizedDescription
            store = try! LibraryStore(url: nil)
        }
        metadata = CatalogueClient(store: store)
        guide = EpisodeGuide(client: metadata, fillers: FillerClient(store: store))
        sources = SourceManager(store: store, folder: support.appendingPathComponent("Modules"))
        player = PlayerController(settings: settings)
        downloads = DownloadManager(store: store, settings: settings, folder: support.appendingPathComponent("Downloads"),
                                    identifier: (Bundle.main.bundleIdentifier ?? "anichill") + (testing ? ".uitest" : ""))
        connect()
    }

    func start() async {
        guard !isReady else { return }
        await sources.load()
        isReady = true
        await downloads.restore()
        if ProcessInfo.processInfo.arguments.contains("-opencinema"), sources.modules.isEmpty {
            try? await sources.installBuiltIn("open-cinema")
            settings.finishedWelcome = true
        }
        _ = await sources.refreshRepositories(olderThan: 12 * 3600)
    }

    // MARK: Navigation

    func path(for tab: AppTab) -> Binding<NavigationPath> {
        Binding { self.paths[tab] ?? NavigationPath() } set: { self.paths[tab] = $0 }
    }

    /// Back to the first page of a tab, or to its top when it is already there.
    func returnToStart(of tab: AppTab) {
        if paths[tab]?.isEmpty ?? true { topRequests += 1 } else { paths[tab] = NavigationPath() }
    }

    func open(_ route: Route, in tab: AppTab? = nil, from card: String? = nil) {
        origin = card.map { (route, $0) }
        let target = tab ?? self.tab
        self.tab = target
        paths[target, default: NavigationPath()].append(route)
    }

    // MARK: Library

    func libraryChanged() { libraryVersion += 1 }

    func toggle(_ list: LibraryList, _ title: Title) async -> Bool {
        let included = !((try? await store.contains(list, title.key)) ?? false)
        try? await store.set(list, title, included: included)
        libraryChanged()
        return included
    }

    func setWatched(_ watched: Bool, title: Title, episodes: [Double]) async {
        try? await store.save(title)
        try? await store.setWatched(watched, titleKey: title.key, episodes: episodes)
        libraryChanged()
    }

    // MARK: Playing

    private func connect() {
        player.resolve = { [unowned self] item, refresh in try await self.resolve(item, refresh: refresh) }
        player.neighbour = { [unowned self] item, offset in await self.neighbour(of: item, offset) }
        player.alternative = { [unowned self] item, tried in await self.alternative(to: item, tried: tried) }
        player.savedPosition = { [unowned self] item in
            guard let saved = try? await self.store.progress(for: item.title.key).first(where: { $0.episode == item.episode.number }),
                  !WatchProgress.isComplete(position: saved.position, duration: saved.duration) else { return nil }
            return saved.position > 5 ? max(0, saved.position - 2) : nil
        }
        player.saveProgress = { [unowned self] item, position, duration, finished in
            let progress = WatchProgress(titleKey: item.title.key, episode: item.episode.number, position: position, duration: duration, watched: finished, moduleId: item.moduleId)
            Task {
                try? await self.store.save(item.title)
                try? await self.store.record(progress)
                self.libraryChanged()
            }
        }
        player.describe = { [unowned self] item in self.line(item) }
        player.skipMarks = { [unowned self] item, duration in
            guard let mal = item.title.malId else { return [] }
            return await self.skipTimes.marks(malId: mal, episode: item.episode.number, duration: duration)
                .map { SkipRange(kind: $0.isRecap ? .recap : $0.isOpening ? .intro : .outro, start: $0.start, end: $0.end) }
        }
        downloads.resolve = { [unowned self] record, refresh in
            try await self.stream(record.moduleId, record.episodeRef, AudioTrack(rawValue: record.audio) ?? .sub, refresh: refresh)
        }
    }

    private func resolve(_ item: PlaybackItem, refresh: Bool) async throws -> ResolvedEpisode {
        if let saved = downloads.records.first(where: { $0.state == .finished && $0.titleKey == item.title.key && $0.episodeNumber == item.episode.number && $0.audio == item.audio.rawValue }),
           let local = downloads.localEpisode(saved) { return local }
        return try await stream(item.moduleId, item.episode.ref, item.audio, refresh: refresh)
    }

    private func stream(_ module: String, _ ref: String, _ audio: AudioTrack, refresh: Bool) async throws -> ResolvedEpisode {
        let name = sources[module]?.name ?? "Source"
        let stream = try await sources.run(module) { try await $0.stream(ref, audio: audio, refresh: refresh) }
        let candidates = stream.options.map { option in
            // An address with no clear type is treated as HLS only when it says so.
            StreamCandidate(url: option.url, headers: option.headers, isHLS: option.container == .hls, height: option.height,
                            label: option.label ?? (option.container == .hls ? "Auto" : "Video"), sourceName: name)
        }
        var skips: [SkipRange] = []
        if let intro = stream.intro { skips.append(SkipRange(kind: .intro, start: intro.start, end: intro.end)) }
        if let outro = stream.outro { skips.append(SkipRange(kind: .outro, start: outro.start, end: outro.end)) }
        return ResolvedEpisode(
            candidates: candidates,
            subtitles: stream.subtitles.map { ExternalSubtitle(url: $0.url, label: $0.label, language: $0.language, headers: $0.headers) },
            skips: skips, isLive: stream.isLive
        )
    }

    private func neighbour(of item: PlaybackItem, _ offset: Int) async -> PlaybackItem? {
        var next = item
        if let episodes = try? await sources.episodes(item.itemRef, in: item.moduleId), !episodes.isEmpty {
            guard let index = episodes.firstIndex(where: { $0.ref == item.episode.ref }) ?? episodes.firstIndex(where: { $0.number == item.episode.number }),
                  episodes.indices.contains(index + offset) else { return nil }
            next.episode = episodes[index + offset]
            if !next.episode.offers(item.audio) { next.audio = next.episode.hasSub ? .sub : .dub }
            return next
        }
        // Offline: move between saved episodes.
        let saved = downloads.finished.filter { $0.titleKey == item.title.key && $0.audio == item.audio.rawValue }.sorted { $0.episodeNumber < $1.episodeNumber }
        let record = offset > 0 ? saved.first { $0.episodeNumber > item.episode.number } : saved.last { $0.episodeNumber < item.episode.number }
        return record.map { playbackItem(for: $0, title: item.title) }
    }

    private func alternative(to item: PlaybackItem, tried: Set<String>) async -> PlaybackItem? {
        guard !item.title.key.hasPrefix("source:") else { return nil }
        for module in sources.enabled where !tried.contains(module.id) {
            if let found = await locate(item.title, episode: item.episode.number, audio: item.audio, in: module.id) { return found }
            if Task.isCancelled { return nil }
        }
        return nil
    }

    /// "Episode 285 · The Hundred-Year Grudge", as far as the name is known.
    func line(_ item: PlaybackItem) -> String {
        var item = item
        item.episode = guide.described(item.title, item.episode)
        return item.subheading
    }

    /// The same episode number of a title in a given source.
    func locate(_ title: Title, episode: Double, audio: AudioTrack, in module: String) async -> PlaybackItem? {
        guard let binding = try? await sources.match(title, in: module),
              let episodes = try? await sources.episodes(binding.ref, in: module),
              let match = episodes.first(where: { $0.number == episode && $0.offers(audio) }) ?? episodes.first(where: { $0.number == episode }) else { return nil }
        return PlaybackItem(title: title, episode: match, moduleId: module, sourceName: sources[module]?.name ?? "Source", itemRef: binding.ref,
                            audio: match.offers(audio) ? audio : (match.hasSub ? .sub : .dub))
    }

    func play(_ title: Title, _ episode: SourceEpisode, module: String, itemRef: String, audio: AudioTrack, at start: Double? = nil) {
        player.open(PlaybackItem(title: title, episode: episode, moduleId: module, sourceName: sources[module]?.name ?? "Source", itemRef: itemRef, audio: audio), at: start)
    }

    /// Picks up a title where the viewer left it, or returns false so the
    /// caller can open its page instead.
    func resume(_ entry: ContinueEntry) async -> Bool {
        let audio = settings.preferredAudio
        if let record = downloads.finished.first(where: { $0.titleKey == entry.title.key && $0.episodeNumber == entry.nextEpisode }) {
            player.open(playbackItem(for: record, title: entry.title))
            return true
        }
        var order = sources.enabled.map(\.id)
        if let last = entry.progress.moduleId, let index = order.firstIndex(of: last) { order.insert(order.remove(at: index), at: 0) }
        if let reference = entry.title.sourceReference {
            guard let episodes = try? await sources.episodes(reference.ref, in: reference.module), let episode = episodes.first(where: { $0.number == entry.nextEpisode }) else { return false }
            play(entry.title, episode, module: reference.module, itemRef: reference.ref, audio: episode.offers(audio) ? audio : .sub)
            return true
        }
        for module in order {
            if let item = await locate(entry.title, episode: entry.nextEpisode, audio: audio, in: module) {
                player.open(item)
                return true
            }
        }
        return false
    }

    /// Starts a show from Home: the saved place, or its first episode.
    /// Returns false when no source has it, so the caller can open its page.
    func watch(_ title: Title) async -> Bool {
        let latest = (try? await store.progress(for: title.key))?.max { $0.updatedAt < $1.updatedAt }
        return await resume(ContinueEntry(title: title, progress: latest ?? WatchProgress(titleKey: title.key, episode: 0, position: 0, duration: 0, watched: true)))
    }

    func playbackItem(for record: DownloadRecord, title: Title? = nil) -> PlaybackItem {
        let audio = AudioTrack(rawValue: record.audio) ?? .sub
        return PlaybackItem(
            title: title ?? Title(key: record.titleKey, name: record.titleName, poster: record.poster),
            episode: SourceEpisode(ref: record.episodeRef, number: record.episodeNumber, title: record.episodeName, hasSub: audio == .sub, hasDub: audio == .dub),
            moduleId: record.moduleId, sourceName: record.sourceName, itemRef: record.itemRef, audio: audio
        )
    }

    func play(_ record: DownloadRecord) {
        Task {
            let title = try? await store.title(record.titleKey)
            player.open(playbackItem(for: record, title: title))
        }
    }

    func download(_ title: Title, _ episodes: [SourceEpisode], module: String, itemRef: String, audio: AudioTrack) {
        Task { try? await store.save(title) }
        let records = episodes.map { episode -> DownloadRecord in
            let episode = guide.described(title, episode)
            return DownloadRecord(titleKey: title.key, titleName: title.name, poster: title.poster, episodeNumber: episode.number, episodeName: episode.title,
                           moduleId: module, sourceName: sources[module]?.name ?? "Source", itemRef: itemRef, episodeRef: episode.ref,
                           audio: (episode.offers(audio) ? audio : (episode.hasSub ? .sub : .dub)).rawValue, quality: settings.downloadQuality,
                                  episodeImage: episode.image == title.poster ? nil : episode.image)
        }
        downloads.add(records)
        // Saving starts at once; names that aren't known yet follow.
        Task {
            await guide.load(title, episodes.map(\.number))
            for record in records {
                let info = guide.info(title, record.episodeNumber)
                downloads.describe(record.id, name: info?.name, image: info?.image)
            }
        }
    }
}
