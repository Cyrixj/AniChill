import LibraryCore
import MediaCore
import SwiftUI

struct LibraryView: View {
    private enum Section: String, CaseIterable { case watchlist = "Watchlist", favorites = "Favorites", history = "History" }
    @State private var section = Section.watchlist
    @State private var titles: [Title] = []
    @State private var history: [ContinueEntry] = []
    @State private var sort = "added"
    @State private var confirmsClear = false
    // Premiere shows everything at once.
    @State private var watchlist: [Title] = []
    @State private var favorites: [Title] = []
    @Environment(AppModel.self) private var model
    @Environment(DownloadManager.self) private var downloads

    private var sorted: [Title] {
        switch sort {
        case "name": return titles.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case "score": return titles.sorted { ($0.score ?? 0) > ($1.score ?? 0) }
        default: return titles
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                NavigationLink(value: Route.downloads) { DownloadsCard() }.buttonStyle(PressStyle()).padding(.horizontal, Theme.gutter).accessibilityIdentifier("open-downloads")
                if Theme.isPremiere { shelves } else {
                if Theme.isRed {
                    PillPicker(name: "Library section", options: Section.allCases.map { ($0, $0.rawValue) }, selection: section) { section = $0 }.padding(.horizontal, Theme.gutter)
                } else {
                    Picker("Library section", selection: $section) { ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).padding(.horizontal, Theme.gutter)
                }
                switch section {
                case .watchlist, .favorites:
                    if titles.isEmpty {
                        Notice(symbol: section == .watchlist ? "bookmark" : "heart", title: section == .watchlist ? "Your watchlist is empty" : "No favorites yet",
                               message: section == .watchlist ? "Tap + on any title to keep it here." : "Tap the heart on titles you love.", action: "Discover anime") { model.tab = .discover }
                    } else { PosterGrid(items: sorted) { PosterCard(title: $0) } }
                case .history: historyList
                }
                }
            }
            .padding(.vertical, 12)
        }
        .page().navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if section == .history || Theme.isPremiere { Button("Clear history", systemImage: "trash", role: .destructive) { confirmsClear = true } } else {
                        Picker("Sort", selection: $sort) { Text("Recently added").tag("added"); Text("Name").tag("name"); Text("Rating").tag("score") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("More")
            }
        }
        .confirmationDialog("Clear your whole watch history?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) {
                Task {
                    try? await model.store.clearHistory()
                    model.libraryChanged()
                }
            }
        } message: { Text("Watched marks and saved positions are removed too.") }
        .task(id: "\(section)\(model.libraryVersion)") { await load() }
    }

    @ViewBuilder private var shelves: some View {
        if watchlist.isEmpty, favorites.isEmpty, history.isEmpty {
            Notice(symbol: "sparkles.tv", title: "Your shelf is empty", message: "Shows you save, love or watch gather here.", action: "Discover anime") { model.tab = .discover }
        }
        FilmShelf(name: "My list", titles: watchlist)
        FilmShelf(name: "Favorites", titles: favorites)
        if !history.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Watched lately").font(.sectionTitle).padding(.horizontal, Theme.gutter).accessibilityAddTraits(.isHeader)
                historyList
            }
        }
    }

    @ViewBuilder private var historyList: some View {
        if history.isEmpty { Notice(symbol: "clock", title: "Nothing watched yet", message: "Episodes you play show up here.") } else {
            LazyVStack(spacing: 4) {
                ForEach(history, id: \.progress.id) { entry in
                    NavigationLink(value: Route.title(entry.title)) {
                        HStack(spacing: 14) {
                            Artwork(address: entry.title.poster).frame(width: 46, height: 66).clipShape(Theme.box(7))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.title.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                                Text("Episode \(entry.progress.episode.formatted()) · \(entry.progress.updatedAt.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(Theme.muted)
                                ProgressLine(value: entry.progress.watched ? 1 : entry.progress.fraction).frame(maxWidth: 160)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 6).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(.horizontal, Theme.gutter)
        }
    }

    private func load() async {
        if Theme.isPremiere {
            watchlist = (try? await model.store.titles(in: .watchlist)) ?? []
            favorites = (try? await model.store.titles(in: .favorites)) ?? []
            history = Array(((try? await model.store.history()) ?? []).prefix(30))
            return
        }
        switch section {
        case .watchlist: titles = (try? await model.store.titles(in: .watchlist)) ?? []
        case .favorites: titles = (try? await model.store.titles(in: .favorites)) ?? []
        case .history: history = (try? await model.store.history()) ?? []
        }
    }
}

