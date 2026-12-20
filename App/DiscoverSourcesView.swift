import SwiftUI
import AniChillCore

@MainActor
struct DiscoverSourcesView: View {
    @EnvironmentObject private var packages: InstalledModuleStore
    @EnvironmentObject private var state: AppState
    @State private var batch: SourceSearchBatch?
    @State private var busy = false
    @State private var task: Task<Void, Never>?
    @State private var current = ""
    private var active: [InstalledModule] { packages.orderedModules.filter { packages.sessionGrants[$0.id] != nil } }

    @State private var selectedSource: String?
    private let columns = [GridItem(.adaptive(minimum: 145), spacing: 12)]
    var body: some View {
        ZStack {
            CinemaBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if active.isEmpty {
                        ContentUnavailableView("No enabled sources", systemImage: "rectangle.stack", description: Text("Install and enable a compatible source in the Sources tab."))
                    }
                    HStack {
                        if !packages.rememberedIDs.isEmpty {
                            Button("Enable sources") { packages.enableRemembered() }.buttonStyle(.bordered).disabled(busy)
                        }
                        Button { refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }.buttonStyle(.borderedProminent).disabled(busy || active.isEmpty)
                        Spacer()
                        if busy { Button("Cancel") { task?.cancel() } }
                    }
                    if busy { HStack { ProgressView(); Text(current).font(.caption).foregroundStyle(.secondary) } }
                    if active.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                Button("All") { selectedSource = nil }.buttonStyle(.bordered).tint(selectedSource == nil ? .cyan : .gray)
                                ForEach(active) { item in
                                    Button(item.manifest.name) { selectedSource = item.id }.buttonStyle(.bordered).tint(selectedSource == item.id ? .cyan : .gray)
                                }
                            }
                        }
                    }
                    if let batch {
                        ForEach(batch.reports.filter { selectedSource == nil || $0.sourceID == selectedSource }, id: \.sourceID) { report in
                            if let item = active.first(where: { $0.id == report.sourceID }), let grant = packages.sessionGrants[item.id] {
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack {
                                        Text(item.manifest.name).font(.title2.bold())
                                        Spacer()
                                        NavigationLink("Browse") { NetworkDemoView(installed: item, grant: grant) }.font(.subheadline)
                                    }
                                    if let failure = report.failure {
                                        Text(failure).font(.caption).foregroundStyle(.orange)
                                        if !grant.publisherVerified, report.diagnostic?.reason == .endpoint {
                                            NavigationLink("Review source permissions") {
                                                LocalModuleReviewView(item: item, initialScope: grant.payload, suggestedRoute: report.diagnostic?.suggestedRoute)
                                            }.font(.subheadline)
                                        }
                                    }
                                    else if report.count == 0 { Text("No titles returned").foregroundStyle(.secondary) }
                                    LazyVGrid(columns: columns, spacing: 12) {
                                        ForEach(batch.results.filter { $0.sourceID == item.id }, id: \.card.id) { result in
                                            let saved = LocalWatchTitle(key: .init(sourceID: item.id, reference: result.card.href), title: result.card.title, sourceName: item.manifest.name, cardID: result.card.id)
                                            VStack(alignment: .leading, spacing: 6) {
                                                NavigationLink {
                                                    NetworkDemoView(installed: item, grant: grant, initialCard: result.card)
                                                } label: { VStack(spacing: 5) { SourceArtworkView(address: result.card.image, grant: grant); CinemaTitleTile(title: result.card.title, subtitle: item.manifest.name, symbol: "film") } }.buttonStyle(.plain)
                                                Button { state.toggleWatchlist(saved) } label: {
                                                    Label(state.watchlist.contains(where: { $0.key == saved.key }) ? "Saved" : "Save", systemImage: state.watchlist.contains(where: { $0.key == saved.key }) ? "bookmark.fill" : "bookmark")
                                                        .font(.caption)
                                                }.buttonStyle(.bordered)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }.padding(20).frame(maxWidth: 820)
            }.refreshable { refresh() }
        }.navigationTitle("Discover")
            .task { if batch == nil { refresh(useCache: true) } }
            .onChange(of: active.map(\.id)) { _, _ in
                selectedSource = nil; batch = nil
                if busy { task?.cancel() } else { refresh() }
            }
            .onDisappear { task?.cancel() }
    }
    private func refresh(useCache: Bool = false) {
        guard !busy, !active.isEmpty else { return }
        let items = active
        let grants = packages.sessionGrants
        busy = true
        task = Task { @MainActor in
            defer { busy = false; current = "" }
            let result = await UnifiedSourceSearch.runReported(query: "", sourceIDs: items.map(\.id), allowEmpty: true) { id, _ in
                guard let item = items.first(where: { $0.id == id }), let grant = grants[id], packages.sessionGrants[id] == grant else { throw ModuleGrantError.invalid }
                current = item.manifest.name
                if useCache, let cached = packages.cachedCards("", grant: grant), !cached.isEmpty { return SourceSearchObservation(cards: cached) }
                let engine = try IsolatedModulePreview(authorizedPackage: packages.load(item), grant: grant)
                try await engine.prepare()
                let observation = await engine.catalogueObservation("", preferDiscovery: true)
                if observation.issue == nil && !observation.cards.isEmpty {
                    packages.cacheCards(observation.cards, query: "", grant: grant)
                }
                return observation
            }
            if !Task.isCancelled { batch = result }
        }
    }
}
