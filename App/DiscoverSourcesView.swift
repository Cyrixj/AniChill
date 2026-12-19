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
    private var active: [InstalledModule] { packages.modules.filter { packages.sessionGrants[$0.id] != nil } }

    var body: some View {
        List {
            Section {
                if active.isEmpty { Text("Enable installed sources to discover their catalogues.").foregroundStyle(.secondary) }
                if !packages.rememberedIDs.isEmpty { Button("Enable remembered sources") { packages.enableRemembered() }.disabled(busy) }
                Button("Refresh discovery") { refresh() }.disabled(busy || active.isEmpty)
                if busy { HStack { ProgressView(); Text(current); Spacer(); Button("Cancel") { task?.cancel() } } }
            }
            if let batch {
                ForEach(batch.reports, id: \.sourceID) { report in
                    if let item = active.first(where: { $0.id == report.sourceID }), let grant = packages.sessionGrants[item.id] {
                        Section(item.manifest.name) {
                            if let failure = report.failure { Text(failure).font(.caption).foregroundStyle(.orange) }
                            else if report.count == 0 { Text("No titles returned").foregroundStyle(.secondary) }
                            ForEach(batch.results.filter { $0.sourceID == item.id }, id: \.card.id) { result in
                                let saved = LocalWatchTitle(key: .init(sourceID: item.id, reference: result.card.href), title: result.card.title, sourceName: item.manifest.name, cardID: result.card.id)
                                HStack {
                                    NavigationLink(result.card.title) { NetworkDemoView(installed: item, grant: grant, initialCard: result.card) }
                                    Button { state.toggleWatchlist(saved) } label: {
                                        Image(systemName: state.watchlist.contains(where: { $0.key == saved.key }) ? "bookmark.fill" : "bookmark")
                                    }.buttonStyle(.borderless).accessibilityLabel("Toggle watchlist")
                                }
                            }
                            NavigationLink("Browse source") { NetworkDemoView(installed: item, grant: grant) }
                        }
                    }
                }
            }
        }.navigationTitle("Discover")
            .task { if batch == nil { refresh() } }
            .onDisappear { task?.cancel() }
    }
    private func refresh() {
        guard !busy, !active.isEmpty else { return }
        let items = active
        let grants = packages.sessionGrants
        busy = true
        task = Task { @MainActor in
            defer { busy = false; current = "" }
            let result = await UnifiedSourceSearch.run(query: "", sourceIDs: items.map(\.id), allowEmpty: true) { id, _ in
                guard let item = items.first(where: { $0.id == id }), let grant = grants[id], packages.sessionGrants[id] == grant else { throw ModuleGrantError.invalid }
                current = item.manifest.name
                let engine = try IsolatedModulePreview(authorizedPackage: packages.load(item), grant: grant)
                try await engine.prepare()
                if engine.supportsDiscovery { return try await engine.discoveryHome().sections.flatMap(\.items) }
                return try await engine.search("")
            }
            if !Task.isCancelled { batch = result }
        }
    }
}
