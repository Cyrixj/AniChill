import LibraryCore
import SourceEngine
import SwiftUI

struct SearchView: View {
    @State private var query = ""
    @State private var filter = BrowseFilter(sort: .popular)
    @State private var recent: [String] = []
    @State private var session = SearchSession()
    @State private var favorites: [Title] = []
    @Environment(AppModel.self) private var model
    @Environment(SourceManager.self) private var sources

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if trimmed.isEmpty { start } else { results }
            }
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.immediately)
        .page().navigationTitle("Search")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Anime, movies, series")
        .searchSuggestions {
            if trimmed.count >= 2, !session.isSettled {
                ForEach(session.suggestions, id: \.self) { Text($0).searchCompletion($0) }
            }
        }
        .onSubmit(of: .search) { remember() }
        .task(id: SearchKey(text: trimmed, filter: filter, sources: sources.enabled.map(\.id))) {
            // Waits for a pause in typing, and drops requests for older text.
            guard trimmed.count >= 2 else { session.reset(); return }
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            var wanted = filter
            wanted.query = trimmed
            await session.run(wanted, model: model)
        }
        .task { if Theme.isPremiere, favorites.isEmpty { favorites = (try? await model.metadata.home())?.popular ?? [] } }
        .task(id: model.libraryVersion) { recent = (try? await model.store.recentSearches()) ?? [] }
    }

    private struct SearchKey: Hashable { var text: String; var filter: BrowseFilter; var sources: [String] }

    @ViewBuilder private var start: some View {
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Recent").font(.sectionTitle)
                    Spacer()
                    Button("Clear") { forget(nil) }.font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
                }
                ForEach(recent, id: \.self) { item in
                    HStack {
                        Button { query = item } label: {
                            Label(item, systemImage: "clock.arrow.circlepath").foregroundStyle(Theme.text).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }
                        Button { forget(item) } label: { Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(Theme.faint).frame(width: 44, height: 44) }
                            .accessibilityLabel("Remove \(item)")
                    }
                }
            }
            .padding(.horizontal, Theme.gutter)
        }
        if Theme.isPremiere, !favorites.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Loved by many").font(.sectionTitle).padding(.horizontal, Theme.gutter).accessibilityAddTraits(.isHeader)
                VStack(spacing: 3) { ForEach(favorites.prefix(6)) { WideRow(title: $0, row: "search") } }
            }
        }
        VStack(alignment: .leading, spacing: 14) {
            Text("Browse by genre").font(.sectionTitle)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                ForEach(Array(CatalogueClient.genres.enumerated()), id: \.element) { index, genre in
                    NavigationLink(value: Route.browse(name: genre, BrowseFilter(genres: [genre]))) {
                        if Theme.isPremiere { GenreTile(genre: genre, index: index) } else { Text(genre).font(.heading(.headline)).foregroundStyle(Theme.text)
                            .frame(maxWidth: .infinity, minHeight: 74, alignment: .bottomLeading).padding(14)
                            .background(LinearGradient(colors: [Color(hue: Double(index) / 17, saturation: 0.42, brightness: 0.42), Theme.raised], startPoint: .topTrailing, endPoint: .bottomLeading),
                                        in: Theme.box(14)) }
                    }
                    .buttonStyle(PressStyle())
                }
            }
        }
        .padding(.horizontal, Theme.gutter)
    }

    @ViewBuilder private var results: some View {
        FilterBar(filter: $filter)
        if let problem = session.problem { InlineProblem(message: problem).padding(.horizontal, Theme.gutter) }
        if session.isSearching, session.groups.isEmpty { ShelfSkeleton() }
        if !session.groups.isEmpty {
            PosterGrid(items: session.groups) { group in
                PosterCard(title: group.title, caption: group.caption)
                    .simultaneousGesture(TapGesture().onEnded { remember() })
            }
        } else if session.isSettled {
            Notice(symbol: "magnifyingglass", title: "No results for “\(trimmed)”", message: "Check the spelling, or try the Japanese or English name.")
        }
        if !session.failures.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Sources that didn't answer").font(.subheadline.weight(.bold)).foregroundStyle(Theme.muted)
                ForEach(session.failures, id: \.name) { failure in
                    HStack(alignment: .top) {
                        Text(failure.name).font(.caption.weight(.semibold))
                        Text(failure.message).font(.caption).foregroundStyle(Theme.muted)
                    }
                }
            }
            .padding(.horizontal, Theme.gutter)
        }
        if session.isSearching, !session.groups.isEmpty {
            HStack(spacing: 10) { ProgressView(); Text("Still checking sources").font(.caption).foregroundStyle(Theme.muted) }.frame(maxWidth: .infinity)
        }
    }

    private func remember() {
        let text = trimmed
        Task {
            try? await model.store.remember(search: text)
            recent = (try? await model.store.recentSearches()) ?? []
        }
    }

    private func forget(_ item: String?) {
        Task {
            try? await model.store.removeSearch(item)
            recent = (try? await model.store.recentSearches()) ?? []
        }
    }
}

struct SearchGroup: Identifiable {
    var title: Title
    /// Source name per module, in the user's order.
    var sources: [(module: String, name: String)] = []
    var id: String { title.key }
    var caption: String {
        if sources.isEmpty { return [title.year.map(String.init), title.formatLabel].compactMap { $0 }.joined(separator: " · ") }
        return sources.count == 1 ? sources[0].name : "\(sources.count) sources"
    }
}

/// Merges the catalogue with every enabled source into one list without duplicates.
@MainActor @Observable
final class SearchSession {
    private(set) var groups: [SearchGroup] = []
    private(set) var suggestions: [String] = []
    private(set) var failures: [(name: String, message: String)] = []
    private(set) var problem: String?
    private(set) var isSearching = false
    private(set) var isSettled = false

    func reset() {
        groups = []
        suggestions = []
        failures = []
        problem = nil
        isSearching = false
        isSettled = false
    }

    func run(_ filter: BrowseFilter, model: AppModel) async {
        isSearching = true
        isSettled = false
        failures = []
        problem = nil
        var catalogue: [Title] = []
        do { catalogue = try await model.metadata.browse(filter).titles } catch is CancellationError { return } catch { problem = error.localizedDescription }
        guard !Task.isCancelled else { return }
        groups = catalogue.map { SearchGroup(title: $0) }
        suggestions = Array(catalogue.prefix(5).map(\.name))
        // Sources don't know these filters, so narrowed searches use the catalogue only.
        if !filter.isNarrowed, let query = filter.query {
            for await result in model.sources.searchEverywhere(query) {
                guard !Task.isCancelled else { return }
                if let error = result.error { failures.append((result.module.name, error)) }
                merge(result.items, from: result.module, model: model)
            }
        }
        guard !Task.isCancelled else { return }
        isSearching = false
        isSettled = true
    }

    private func merge(_ items: [SourceItem], from module: InstalledModule, model: AppModel) {
        for item in items.prefix(30) {
            let names = [item.title] + item.alternativeTitles
            var best: (index: Int, score: Double)?
            for (index, group) in groups.enumerated() {
                let score = TitleMatcher.score(group.title, names: names, year: item.year, format: item.format, malId: item.malId)
                if score > best?.score ?? 0 { best = (index, score) }
            }
            if let best, best.score >= TitleMatcher.confident {
                let title = groups[best.index].title
                if !groups[best.index].sources.contains(where: { $0.module == module.id }) {
                    groups[best.index].sources.append((module.id, module.name))
                    if title.sourceReference == nil {
                        Task { try? await model.store.bind(SourceBinding(titleKey: title.key, moduleId: module.id, ref: item.ref, name: item.title)) }
                    }
                }
            } else {
                groups.append(SearchGroup(title: Title(item), sources: [(module.id, module.name)]))
            }
        }
    }
}
