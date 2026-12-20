import SwiftUI
import AniChillCore

@MainActor
struct UnifiedSearchView: View {
    @EnvironmentObject private var packages: InstalledModuleStore
    @State private var query = ""
    @State private var batch: SourceSearchBatch?
    @State private var busy = false
    @State private var task: Task<Void, Never>?
    @State private var currentSource = ""
    @State private var selectedSource: String?
    @AppStorage("recentSourceSearches") private var recentJSON = Data()
    private var recent: [String] { (try? JSONDecoder().decode([String].self, from: recentJSON)) ?? [] }
    private var active: [InstalledModule] {
        packages.orderedModules.filter { packages.sessionGrants[$0.id] != nil }
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Search anime, movies and series", text: $query)
                        .submitLabel(.search).onSubmit { start() }
                    HStack {
                        Button("Search enabled sources") { start() }
                            .disabled(busy || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || active.isEmpty)
                        if busy { Spacer(); ProgressView(); Button("Cancel") { task?.cancel() } }
                    }
                    if active.count > 1 {
                        Picker("Search in", selection: $selectedSource) {
                            Text("All enabled sources").tag(String?.none)
                            ForEach(active) { item in Text(item.manifest.name).tag(Optional(item.id)) }
                        }.disabled(busy)
                    }
                    if busy { Text("Searching \(currentSource)").font(.caption).foregroundStyle(.secondary) }
                }
                if !recent.isEmpty && !busy && batch == nil {
                    Section("Recent searches") {
                        ForEach(recent, id: \.self) { term in Button(term) { query = term; start() }.disabled(active.isEmpty) }
                        Button("Clear recent searches", role: .destructive) { recentJSON = Data() }
                    }
                }
                Section("Sources · \(active.count) enabled") {
                    if packages.modules.isEmpty { Text("Install sources in the Sources tab first.").foregroundStyle(.secondary) }
                    ForEach(packages.modules) { item in
                        HStack {
                            NavigationLink(item.manifest.name) { ModuleAuthorizationView(item: item) }
                            if packages.sessionGrants[item.id] != nil {
                                Button("Disable") { packages.deactivate(item); batch = nil; task?.cancel() }.buttonStyle(.borderless)
                            }
                        }
                    }
                    if !packages.rememberedIDs.isEmpty { Button("Enable remembered sources") { packages.enableRemembered() } }
                    if active.count > 24 { Text("Only the first 24 enabled sources are searched.").font(.caption) }
                }
                if let batch {
                    ForEach(batch.reports, id: \.sourceID) { report in
                        if let item = active.first(where: { $0.id == report.sourceID }), let grant = packages.sessionGrants[item.id] {
                            Section(item.manifest.name) {
                                if let failure = report.failure {
                                    Text(failure).foregroundStyle(.orange).font(.caption)
                                    if !grant.publisherVerified, report.diagnostic?.reason == .endpoint {
                                        NavigationLink("Review source permissions") {
                                            LocalModuleReviewView(item: item, initialScope: grant.payload, suggestedRoute: report.diagnostic?.suggestedRoute)
                                        }
                                    }
                                }
                                else if report.count == 0 { Text("No matches").foregroundStyle(.secondary) }
                                ForEach(batch.results.filter { $0.sourceID == item.id }, id: \.card.id) { result in
                                    NavigationLink {
                                        NetworkDemoView(installed: item, grant: grant, initialCard: result.card)
                                    } label: {
                                        HStack(alignment: .center, spacing: 12) {
                                            if let image = result.card.image, ApprovedArtwork.allowed(image, grant: grant) {
                                                SourceArtworkView(address: image, grant: grant).frame(width: 70, height: 92)
                                            } else {
                                                Image(systemName: "film").font(.title2).foregroundStyle(.cyan).frame(width: 60, height: 78)
                                                    .background(.cyan.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                                            }
                                            VStack(alignment: .leading, spacing: 5) {
                                                Text(result.card.title).font(.headline)
                                                Text(item.manifest.name).font(.caption).foregroundStyle(.secondary)
                                            }
                                        }.padding(.vertical, 4)
                                    }
                                }
                            }
                        }
                    }
                }
            }.scrollContentBackground(.hidden).background { CinemaBackground() }.navigationTitle("Search")
                .onChange(of: active.map(\.id)) { _, ids in if let selectedSource, !ids.contains(selectedSource) { self.selectedSource = nil } }
                .onDisappear { task?.cancel() }
        }
    }
    private func start() {
        guard !busy, !active.isEmpty, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let items = active.filter { selectedSource == nil || $0.id == selectedSource }
        let grants = packages.sessionGrants
        let term = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        recentJSON = (try? JSONEncoder().encode([term] + Array(recent.filter { $0.caseInsensitiveCompare(term) != .orderedSame }.prefix(9)))) ?? Data()
        busy = true; batch = nil
        task = Task { @MainActor in
            defer { busy = false; currentSource = "" }
            let result = await UnifiedSourceSearch.runReported(query: term, sourceIDs: items.map(\.id)) { id, term in
                guard let item = items.first(where: { $0.id == id }), let grant = grants[id],
                      packages.sessionGrants[id] == grant else { throw ModuleGrantError.invalid }
                currentSource = item.manifest.name
                if let cached = packages.cachedCards(term, grant: grant), !cached.isEmpty { return SourceSearchObservation(cards: cached) }
                let engine = try IsolatedModulePreview(authorizedPackage: packages.load(item), grant: grant)
                try await engine.prepare()
                let observation = await engine.catalogueObservation(term)
                if observation.issue == nil && !observation.cards.isEmpty {
                    packages.cacheCards(observation.cards, query: term, grant: grant)
                }
                return observation
            }
            if !Task.isCancelled { batch = result }
        }
    }
}
