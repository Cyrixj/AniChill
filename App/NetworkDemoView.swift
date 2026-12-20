import SwiftUI
import AniChillCore

@MainActor
struct NetworkDemoView: View {
    let installed: InstalledModule?
    let grant: VerifiedModuleGrant?
    let initialCard: ModuleCard?
    @EnvironmentObject private var packages: InstalledModuleStore
    @EnvironmentObject private var state: AppState

    init(installed: InstalledModule? = nil, grant: VerifiedModuleGrant? = nil, initialCard: ModuleCard? = nil) {
        self.installed = installed; self.grant = grant; self.initialCard = initialCard
    }
    @State private var runtime: IsolatedModulePreview?
    @State private var query = "motion"
    @State private var cards: [ModuleCard] = []
    @State private var sections: [ModuleSection] = []
    @State private var variants: [ModuleStreamChoice] = []
    @State private var variantTitle = ""
    @State private var variantEpisode: LocalEpisodeInfo?
    @State private var selectedCard: ModuleCard?
    @State private var reverseEpisodes = false
    @AppStorage("preferredEpisodeLanguage") private var preferredLanguage = "sub"
    @State private var episodeFilter = ""
    @State private var feedPages: [String: Int] = [:]
    @State private var completedFeeds: Set<String> = []
    @State private var variantStream: ModuleStream?
    @State private var details: ModuleDetails?
    @State private var episodes: [ModuleEpisode] = []
    @State private var busy = false
    @State private var searched = false
    @State private var failure: String?
    @State private var batchMessage: String?
    @State private var deniedRequest: SourceRequestDiagnostic?
    @State private var episodeFailure: String?

    private var sourceID: String { installed?.id ?? NetworkDemo.builtInSourceID }
    private var titleKey: LocalTitleKey? { selectedCard.map { LocalTitleKey(sourceID: sourceID, reference: $0.href) } }
    private var watchTitle: LocalWatchTitle? {
        guard let selectedCard, let titleKey else { return nil }
        return LocalWatchTitle(key: titleKey, title: details?.title ?? selectedCard.title, sourceName: installed?.manifest.name ?? "AniChill demo", cardID: selectedCard.id)
    }
    private func key(_ episode: ModuleEpisode, _ language: String) -> LocalEpisodeKey? {
        titleKey.map { LocalEpisodeKey(title: $0, reference: episode.href, language: language) }
    }
    private func watched(_ episode: ModuleEpisode) -> Bool {
        ["sub","dub"].contains { language in key(episode, language).map { state.isWatched($0) } ?? false }
    }
    var body: some View {
        List {
            Section(installed?.manifest.name ?? "Original network source") {
                TextField("Search catalogue", text: $query).onSubmit { Task { await search() } }
                Button("Search") { Task { await search() } }
                    .disabled(busy)
                if busy { ProgressView() }
                if let failure { Text(failure).foregroundStyle(.red) }
                if let installed, let grant, !grant.publisherVerified, failure != nil || episodeFailure != nil {
                    NavigationLink("Review source permissions") {
                        LocalModuleReviewView(item: installed, initialCard: selectedCard, initialScope: grant.payload, suggestedRoute: deniedRequest?.suggestedRoute)
                    }
                }
                if let selectedCard, failure != nil || episodeFailure != nil {
                    Button("Retry title") { Task { await select(selectedCard) } }.disabled(busy || runtime == nil)
                }
            }
            ForEach(sections) { section in
                Section(section.title) {
                    ForEach(section.items) { card in
                        Button(card.title) { Task { await select(card) } }.disabled(busy)
                    }
                    if !completedFeeds.contains(section.id) {
                        Button("Load more") { Task { await loadMore(section.id) } }.disabled(busy)
                    }
                }
            }
            Section("Results") {
                ForEach(cards) { card in
                    Button(card.title) { Task { await select(card) } }.disabled(busy)
                }
                if searched && cards.isEmpty && sections.isEmpty { Text("No results").foregroundStyle(.secondary) }
            }
            if !variants.isEmpty {
                Section("Select quality") {
                    ForEach(variants) { variant in
                        Button(variant.label) {
                            Task { await openVariant(variant) }
                        }.disabled(busy)
                    }
                }
            }
            if let details {
                Section(details.title) {
                    SourceArtworkView(address: details.banner ?? details.image ?? selectedCard?.image, grant: grant)
                    Text(details.description)
                    if let genres = details.genres, !genres.isEmpty { Text(genres.prefix(8).joined(separator: " · ")).font(.caption).foregroundStyle(.cyan) }
                    if let year = details.year { LabeledContent("Year", value: String(year)) }
                    if let status = details.status { LabeledContent("Status", value: status) }
                    if let watchTitle {
                        Button { state.toggleWatchlist(watchTitle) } label: {
                            Label(state.watchlist.contains(where: { $0.key == watchTitle.key }) ? "Remove from watchlist" : "Add to watchlist", systemImage: "bookmark")
                        }
                        let watchedRefs = Set(episodes.filter { watched($0) }.map(\.href))
                        if let next = LocalWatch.next(episodes, watched: watchedRefs) {
                            Button { Task { await play(next, language: preferredLanguage == "dub" && next.dubAvailable ? "dub" : (next.subAvailable ? "sub" : "dub")) } } label: {
                                Label("Continue · Episode \(next.number, specifier: "%g")", systemImage: "play.fill")
                            }.disabled(busy)
                        }
                    }
                }
            }
            if selectedCard != nil {
                Section("Episodes") {
                    if let episodeFailure { Text(episodeFailure).foregroundStyle(.red) }
                    if !busy && episodes.isEmpty && episodeFailure == nil { Text("No episodes returned").foregroundStyle(.secondary) }
                    TextField("Find episode", text: $episodeFilter)
                    Toggle("Newest first", isOn: $reverseEpisodes)
                    Button("Queue next 3 unwatched episodes") { Task { await queueBatch() } }.disabled(busy || episodes.isEmpty)
                    if let batchMessage { Text(batchMessage).font(.caption).foregroundStyle(.secondary) }
                    ForEach(LocalWatch.sorted(episodes, descending: reverseEpisodes).filter { episodeFilter.isEmpty || $0.title.localizedCaseInsensitiveContains(episodeFilter) || String(format: "%g", $0.number).contains(episodeFilter) }) { episode in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(episode.title)
                                if watched(episode) { Label("Watched", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
                            }
                            Spacer()
                            if episode.subAvailable {
                                Button("Sub") { Task { await play(episode, language: "sub") } }.buttonStyle(.bordered).disabled(busy)
                            }
                            if episode.dubAvailable {
                                Button("Dub") { Task { await play(episode, language: "dub") } }.buttonStyle(.bordered).disabled(busy)
                            }
                            Menu {
                                if episode.subAvailable { Button("Download Sub") { Task { await queueBatch(only: episode, language: "sub") } } }
                                if episode.dubAvailable { Button("Download Dub") { Task { await queueBatch(only: episode, language: "dub") } } }
                                if let k = key(episode, episode.subAvailable ? "sub" : "dub") {
                                    Button(watched(episode) ? "Reset watched" : "Mark watched") {
                                        if watched(episode) { for lang in ["sub","dub"] { if let k = key(episode, lang) { state.markEpisode(k, watched: false) } } }
                                        else { state.markEpisode(k, watched: true) }
                                    }
                                }
                            } label: { Image(systemName: "ellipsis.circle") }.buttonStyle(.borderless)
                            if !episode.subAvailable && !episode.dubAvailable {
                                Text("Unavailable").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden).background { CinemaBackground() }
        .navigationTitle(installed?.manifest.name ?? "Network source")
         .task {
            if !searched {
                if let initialCard {
                    do {
                        let engine = try makeEngine()
                        try await engine.prepare()
                        runtime = engine; cards = [initialCard]; query = initialCard.title; searched = true
                        await select(initialCard)
                    } catch { failure = SourceFailure.message(stage: "Open source", error: error) }
                } else { if installed != nil { query = "" }; await search() }
            }
        }
    }

    private func search() async {
        guard !busy else { return }
        busy = true; failure = nil; episodeFailure = nil; deniedRequest = nil; details = nil; selectedCard = nil; episodes = []; cards = []; sections = []; variants = []; feedPages = [:]; completedFeeds = []
        defer { busy = false; searched = true }
        runtime = nil
        do {
            let engine = try makeEngine()
            runtime = engine
            try await engine.prepare()
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && engine.supportsDiscovery {
                do { sections = try await engine.discoveryHome().sections }
                catch { cards = try await engine.search(query) }
            } else { cards = try await engine.search(query) }
            runtime = engine
        } catch { failure = SourceFailure.message(stage: "Search", error: error, transport: runtime?.transportIssue); deniedRequest = runtime?.deniedRequest; runtime = nil }
    }

    private func select(_ card: ModuleCard) async {
        guard !busy, let runtime else { return }
        busy = true; failure = nil; episodeFailure = nil; deniedRequest = nil; details = nil; selectedCard = card; episodes = []; variants = []; episodeFilter = ""
        defer { busy = false }
        do {
            details = try await runtime.details(card.href)
        } catch {
            failure = SourceFailure.message(stage: "Details", error: error, transport: runtime.transportIssue)
            deniedRequest = runtime.deniedRequest
        }
        do {
            episodes = try await runtime.episodes(card.href)
        } catch {
            episodeFailure = SourceFailure.message(stage: "Episodes", error: error, transport: runtime.transportIssue)
            deniedRequest = runtime.deniedRequest ?? deniedRequest
        }
    }

    private func makeEngine() throws -> IsolatedModulePreview {
        if let installed {
            guard let grant else { throw ModuleGrantError.invalid }
            return try IsolatedModulePreview(authorizedPackage: packages.load(installed), grant: grant)
        }
        guard let zip = Bundle.main.url(forResource: "anichill-network-demo", withExtension: "zip") else { throw ModuleRuntimeError.unavailable }
        let package = try ModulePackageInspector.inspect(Data(contentsOf: zip))
        return try IsolatedModulePreview(reviewedFixture: package, pinnedDigest: NetworkDemo.packageDigest, broker: ModuleFetchBroker())
    }

    private func loadMore(_ id: String) async {
        guard !busy, let runtime, let sectionIndex = sections.firstIndex(where: { $0.id == id }) else { return }
        busy = true; failure = nil
        defer { busy = false }
        let page = (feedPages[id] ?? 1) + 1
        do {
            let feed = try await runtime.discoveryFeed(id, page: page)
            var seen = Set(sections[sectionIndex].items.map(\.id))
            let added = feed.items.filter { seen.insert($0.id).inserted }
            let old = sections[sectionIndex]
            sections[sectionIndex] = ModuleSection(id: old.id, title: old.title, style: old.style, items: old.items + added)
            feedPages[id] = page
            if !feed.hasMore || page >= 20 || added.isEmpty { completedFeeds.insert(id) }
        } catch { failure = SourceFailure.message(stage: "Load more", error: error, transport: runtime.transportIssue); deniedRequest = runtime.deniedRequest }
    }

    private func open(_ stream: ModuleStream, title: String, episode: LocalEpisodeInfo?, quality: String) async throws {
        let request: ApprovedMediaRequest
        if let grant { request = try await grant.prepareMediaRequest(stream) }
        else {
            guard let approved = ModuleFetchBroker.approvedStream(stream) else { throw ModuleGrantError.unsupportedURL }
            request = ApprovedMediaRequest(url: approved)
        }
        try await state.openPreparedMedia(request, title: title, episode: episode, quality: quality)
    }

    private func openVariant(_ choice: ModuleStreamChoice) async {
        guard !busy, let selected = variantStream?.selecting(choice) else { return }
        busy = true; failure = nil
        defer { busy = false }
        do { try await open(selected, title: variantTitle, episode: variantEpisode, quality: choice.label) }
        catch { failure = SourceFailure.message(stage: "Media validation", error: error) }
    }

    private func queueBatch(only: ModuleEpisode? = nil, language: String? = nil) async {
        guard !busy, let runtime else { return }
        busy = true; batchMessage = nil
        defer { busy = false }
        let selected = only.map { [$0] } ?? Array(LocalWatch.sorted(episodes).filter { !watched($0) && ($0.subAvailable || $0.dubAvailable) }.prefix(3))
        var saved = 0, failed = 0
        for episode in selected {
            if Task.isCancelled { break }
            let lang = language ?? (preferredLanguage == "dub" && episode.dubAvailable ? "dub" : (episode.subAvailable ? "sub" : "dub"))
            guard let key = key(episode, lang) else { failed += 1; continue }
            do {
                let stream = try await runtime.stream(episode.href, language: lang, fresh: true)
                let allowed = stream.choices.filter { choice in
                    guard let value = stream.selecting(choice) else { return false }
                    return grant.map { $0.approvedMediaRequest(value) != nil } ?? (ModuleFetchBroker.approvedStream(value) != nil)
                }
                let info = LocalEpisodeInfo(key: key, seriesTitle: details?.title ?? selectedCard?.title ?? "Series", episodeTitle: episode.title, number: episode.number)
                var prepared = false
                for choice in allowed {
                    try Task.checkCancellation()
                    guard let value = stream.selecting(choice) else { continue }
                    do {
                        let request: ApprovedMediaRequest
                        if let grant {
                            if !grant.publisherVerified, let installed, packages.sessionGrants[installed.id] != grant { throw ModuleGrantError.invalid }
                            request = try await grant.prepareMediaRequest(value)
                            if !grant.publisherVerified, let installed, packages.sessionGrants[installed.id] != grant { throw ModuleGrantError.invalid }
                        } else {
                            guard let approved = ModuleFetchBroker.approvedStream(value) else { continue }
                            request = ApprovedMediaRequest(url: approved)
                        }
                        try await state.savePreparedEpisode(request, title: info.seriesTitle + " · " + episode.title, info: info, quality: choice.label)
                        prepared = true; break
                    } catch { try Task.checkCancellation() }
                }
                if prepared { saved += 1 } else { failed += 1 }
            } catch { failed += 1 }
        }
        batchMessage = "\(saved) prepared for offline saving · \(failed) unavailable. See Downloads."
    }

    private func play(_ episode: ModuleEpisode, language: String) async {
        guard !busy, let runtime else { return }
        busy = true; failure = nil; variants = []; preferredLanguage = language
        defer { busy = false }
        do {
            let info = key(episode, language).map { LocalEpisodeInfo(key: $0, seriesTitle: details?.title ?? selectedCard?.title ?? "Series", episodeTitle: episode.title, number: episode.number) }
            let title = info.map { $0.seriesTitle + " · " + episode.title } ?? episode.title
            let stream = try await runtime.stream(episode.href, language: language, fresh: true)
            let allowed = stream.choices.filter { choice in
                guard let selected = stream.selecting(choice) else { return false }
                return grant.map { $0.approvedMediaRequest(selected) != nil } ?? (ModuleFetchBroker.approvedStream(selected) != nil)
            }
            guard !allowed.isEmpty else { throw ModuleRuntimeError.rejected("No authorized media variant was returned.") }
            if allowed.count == 1, let selected = stream.selecting(allowed[0]) {
                try await open(selected, title: title, episode: info, quality: allowed[0].label)
            } else { variants = allowed; variantTitle = title; variantStream = stream; variantEpisode = info }
        } catch { failure = SourceFailure.message(stage: "Resolve stream", error: error, transport: runtime.transportIssue); deniedRequest = runtime.deniedRequest }
    }
}
