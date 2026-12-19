import SwiftUI
import AniChillCore

@MainActor
struct LocalWatchlistView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var packages: InstalledModuleStore
    var body: some View {
        List {
            if state.watchlist.isEmpty {
                ContentUnavailableView("No saved series", systemImage: "bookmark", description: Text("Open a title in a source and add it to your watchlist."))
            }
            ForEach(state.watchlist) { title in
                VStack(alignment: .leading, spacing: 8) {
                    Text(title.title).font(.headline)
                    let watched = Set(state.watchedEpisodes.filter { $0.title == title.key }.map(\.reference)).count
                    Text("\(title.sourceName) · \(watched) episodes watched").font(.caption).foregroundStyle(.secondary)
                    LocalSeriesNavigation(title: title)
                    Button("Remove from watchlist", role: .destructive) { state.toggleWatchlist(title) }.font(.caption)
                }
            }
        }.navigationTitle("Watchlist")
    }
}

@MainActor
struct LocalSeriesNavigation: View {
    let title: LocalWatchTitle
    @EnvironmentObject private var packages: InstalledModuleStore
    var body: some View {
        if let item = packages.modules.first(where: { $0.id == title.key.sourceID }) {
            if let grant = packages.sessionGrants[item.id] {
                NavigationLink("Open episodes") { NetworkDemoView(installed: item, grant: grant, initialCard: title.card) }
            } else {
                NavigationLink("Review source to open episodes") { ModuleAuthorizationView(item: item, initialCard: title.card) }
            }
        } else if title.key.sourceID == NetworkDemo.builtInSourceID {
            NavigationLink("Open episodes") { NetworkDemoView(initialCard: title.card) }
        } else { Text("Source not installed.").font(.caption).foregroundStyle(.orange) }
    }
}
