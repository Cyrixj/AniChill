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
    @State private var variantStream: ModuleStream?
    @State private var details: ModuleDetails?
    @State private var episodes: [ModuleEpisode] = []
    @State private var busy = false
    @State private var searched = false
    @State private var failure: String?

    var body: some View {
        List {
            Section(installed?.manifest.name ?? "Original network source") {
                TextField("Search catalogue", text: $query).onSubmit { Task { await search() } }
                Button("Search") { Task { await search() } }
                    .disabled(busy)
                if busy { ProgressView() }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            ForEach(sections) { section in
                Section(section.title) {
                    ForEach(section.items) { card in
                        Button(card.title) { Task { await select(card) } }.disabled(busy)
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
                Section(details.title) { Text(details.description) }
                Section("Episodes") {
                    ForEach(episodes) { episode in
                        HStack {
                            Text(episode.title)
                            Spacer()
                            if episode.subAvailable {
                                Button("Sub") { Task { await play(episode, language: "sub") } }.buttonStyle(.bordered).disabled(busy)
                            }
                            if episode.dubAvailable {
                                Button("Dub") { Task { await play(episode, language: "dub") } }.buttonStyle(.bordered).disabled(busy)
                            }
                            if !episode.subAvailable && !episode.dubAvailable {
                                Text("Unavailable").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(installed?.manifest.name ?? "Network source")
         .task {
            if !searched {
                if let initialCard {
                    do {
                        guard let installed, let grant, packages.sessionGrants[installed.id] == grant else { throw ModuleGrantError.invalid }
                        let engine = try IsolatedModulePreview(authorizedPackage: packages.load(installed), grant: grant)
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
        busy = true; failure = nil; details = nil; episodes = []; cards = []; sections = []; variants = []
        defer { busy = false; searched = true }
        runtime = nil
        do {
            let engine: IsolatedModulePreview
            if let installed {
                guard let grant else { throw ModuleGrantError.invalid }
                engine = try IsolatedModulePreview(authorizedPackage: packages.load(installed), grant: grant)
            } else {
                guard let zip = Bundle.main.url(forResource: "anichill-network-demo", withExtension: "zip") else { throw ModuleRuntimeError.unavailable }
                let package = try ModulePackageInspector.inspect(Data(contentsOf: zip))
                engine = try IsolatedModulePreview(reviewedFixture: package, pinnedDigest: NetworkDemo.packageDigest, broker: ModuleFetchBroker())
            }
            runtime = engine
            try await engine.prepare()
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && engine.supportsDiscovery {
                do { sections = try await engine.discoveryHome().sections }
                catch { cards = try await engine.search(query) }
            } else { cards = try await engine.search(query) }
            runtime = engine
        } catch { failure = SourceFailure.message(stage: "Search", error: error, transport: runtime?.transportIssue); runtime = nil }
    }

    private func select(_ card: ModuleCard) async {
        guard !busy, let runtime else { return }
        busy = true; failure = nil; details = nil; episodes = []; variants = []
        defer { busy = false }
        do {
            let resolved = try await runtime.details(card.href)
            episodes = try await runtime.episodes(card.href)
            details = resolved
        } catch { failure = SourceFailure.message(stage: "Details or episodes", error: error, transport: runtime.transportIssue) }
    }

    private func open(_ stream: ModuleStream, title: String) async throws {
        let url: URL
        if let grant { url = try await grant.preparePlayback(stream) }
        else {
            guard let approved = ModuleFetchBroker.approvedStream(stream) else { throw ModuleGrantError.unsupportedURL }
            url = approved
        }
        state.addMedia(url.absoluteString, title: title)
    }

    private func openVariant(_ choice: ModuleStreamChoice) async {
        guard !busy, let selected = variantStream?.selecting(choice) else { return }
        busy = true; failure = nil
        defer { busy = false }
        do { try await open(selected, title: variantTitle) }
        catch { failure = SourceFailure.message(stage: "Media validation", error: error) }
    }

    private func play(_ episode: ModuleEpisode, language: String) async {
        guard !busy, let runtime else { return }
        busy = true; failure = nil; variants = []
        defer { busy = false }
        do {
            let stream = try await runtime.stream(episode.href, language: language, fresh: true)
            let allowed = stream.choices.filter { choice in
                guard let selected = stream.selecting(choice) else { return false }
                return (grant == nil ? ModuleFetchBroker.approvedStream(selected) : grant?.approvedStream(selected)) != nil
            }
            guard !allowed.isEmpty else { throw ModuleRuntimeError.rejected("No authorized media variant was returned.") }
            if allowed.count == 1, let selected = stream.selecting(allowed[0]) {
                try await open(selected, title: episode.title)
            } else { variants = allowed; variantTitle = episode.title; variantStream = stream }
        } catch { failure = SourceFailure.message(stage: "Resolve stream", error: error, transport: runtime.transportIssue) }
    }
}
