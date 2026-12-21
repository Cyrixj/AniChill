import LibraryCore
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(SourceManager.self) private var sources
    @Environment(DownloadManager.self) private var downloads
    @State private var feed: HomeFeed?
    @State private var aired: [AiringEpisode] = []
    @State private var entries: [ContinueEntry] = []
    @State private var suggestions: (reason: String, titles: [Title])?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                if let feed { HeroCarousel(titles: Array(feed.trending.prefix(6))) } else if problem == nil { HeroSkeleton() } else { Color.clear.frame(height: 70) }
                if model.isReady, sources.modules.isEmpty { addSourceCard }
                if !entries.isEmpty {
                    Shelf(name: "Continue watching") {
                        ForEach(entries) { entry in
                            WideCard(entry: entry) { resume(entry) }
                                .contextMenu {
                                    Button("Open title page", systemImage: "info.circle") { model.open(.title(entry.title)) }
                                    Button("Remove from this row", systemImage: "xmark") { hide(entry) }
                                }
                        }
                    }
                }
                if let problem {
                    InlineProblem(message: problem) { Task { await load(force: true) } }.padding(.horizontal, Theme.gutter)
                }
                if let feed {
                    if !aired.isEmpty { airedShelf }
                    PosterShelf(name: "Trending now", titles: feed.trending, ranked: true, route: .browse(name: "Trending now", BrowseFilter(sort: .trending)))
                    if let suggestions { PosterShelf(name: suggestions.reason, titles: suggestions.titles) }
                    PosterShelf(name: "Airing this season", titles: feed.season, route: .browse(name: "Airing now", BrowseFilter(status: "RELEASING", sort: .popular)))
                    genres
                    PosterShelf(name: "Most popular", titles: feed.popular, route: .browse(name: "Most popular", BrowseFilter(sort: .popular)))
                    PosterShelf(name: "Highest rated", titles: feed.topRated, route: .browse(name: "Highest rated", BrowseFilter(sort: .score)))
                    PosterShelf(name: "Coming soon", titles: feed.upcoming, route: .browse(name: "Coming soon", BrowseFilter(status: "NOT_YET_RELEASED", sort: .popular)))
                } else if problem == nil {
                    ShelfSkeleton()
                    ShelfSkeleton()
                }
            }
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
        .scrollIndicators(.hidden)
        .page()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Text("AniChill").font(.system(size: 19, weight: .heavy).width(.expanded)).fixedSize() }
            ToolbarItem(placement: .topBarTrailing) {
                Button { model.open(.downloads) } label: {
                    Image(systemName: downloads.active.contains { $0.state.isActive } ? "arrow.down.circle.fill" : "arrow.down.circle")
                }
                .accessibilityLabel("Downloads")
            }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load(force: true) }
        .task { if feed == nil { await load(force: false) } }
        .task(id: model.libraryVersion) { await loadLibrary() }
    }

    private var addSourceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a source to start watching").font(.title3.weight(.bold))
            Text("Browse as much as you like. Episodes play once a source is installed.").font(.subheadline).foregroundStyle(Theme.muted)
            Button("Add a source") { model.open(.sources) }.buttonStyle(MainButtonStyle(tint: Theme.accent))
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 18)).padding(.horizontal, Theme.gutter)
    }

    private var airedShelf: some View {
        Shelf(name: "New episodes", route: .schedule) {
            ForEach(aired.prefix(24)) { episode in
                PosterCard(title: episode.title, caption: "Ep \(episode.episode) · \(episode.airsAt.formatted(.relative(presentation: .named)))", width: 132)
            }
        }
    }

    private var genres: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Genres").font(.sectionTitle).padding(.horizontal, Theme.gutter).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHGrid(rows: [GridItem(.fixed(38), spacing: 10), GridItem(.fixed(38))], spacing: 10) {
                    ForEach(AniListClient.genres, id: \.self) { genre in
                        NavigationLink(value: Route.browse(name: genre, BrowseFilter(genres: [genre]))) { Chip(text: genre) }.buttonStyle(PressStyle())
                    }
                }
                .frame(height: 88)
            }
            .contentMargins(.horizontal, Theme.gutter, for: .scrollContent).scrollIndicators(.hidden)
        }
    }

    private func resume(_ entry: ContinueEntry) {
        Task { if await !model.resume(entry) { model.open(.title(entry.title)) } }
    }

    private func hide(_ entry: ContinueEntry) {
        Task {
            try? await model.store.hideFromContinue(entry.title.key)
            model.libraryChanged()
        }
    }

    private func load(force: Bool) async {
        do {
            let loaded = try await model.metadata.home(force: force)
            withAnimation(.easeOut(duration: 0.35)) {
                feed = loaded
                problem = nil
            }
        } catch is CancellationError { return } catch { problem = error.localizedDescription }
        if let recent = try? await model.metadata.recentlyAired(force: force) { aired = recent.filter { $0.title.poster != nil } }
        await suggest()
    }

    private func loadLibrary() async {
        let latest = (try? await model.store.continueWatching()) ?? []
        withAnimation { entries = latest }
        if suggestions == nil { await suggest() }
    }

    /// Prefers AniList's recommendations for the last watched show, then
    /// falls back to the viewer's most common genre.
    private func suggest() async {
        guard feed != nil else { return }
        let seen = Set(((try? await model.store.history()) ?? []).map(\.title.key))
        if let latest = entries.first?.title, let id = latest.anilistId, let details = try? await model.metadata.details(id) {
            let fresh = details.recommendations.filter { !seen.contains($0.key) }
            if fresh.count >= 4 {
                suggestions = ("Because you watched \(latest.name)", fresh)
                return
            }
        }
        if let genre = try? await model.store.favoriteGenres(limit: 1).first, let page = try? await model.metadata.browse(BrowseFilter(genres: [genre], sort: .score)) {
            suggestions = ("More \(genre)", page.titles.filter { !seen.contains($0.key) })
        }
    }
}

private struct HeroSkeleton: View {
    var body: some View {
        Shimmer().containerRelativeFrame(.vertical) { height, _ in min(620, height * 0.68) }
    }
}

struct HeroCarousel: View {
    let titles: [Title]
    @State private var current: String?
    @Environment(\.ground) private var ground
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(PlayerController.self) private var player

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(titles) { title in
                    HeroPage(title: title).containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.hidden)
        .containerRelativeFrame(.vertical) { height, _ in min(620, height * 0.68) }
        .overlay(alignment: .bottom) {
            HStack(spacing: 6) {
                ForEach(titles) { title in
                    Capsule().fill(isCurrent(title) ? Color.white : Color.white.opacity(0.28)).frame(width: isCurrent(title) ? 26 : 12, height: 3)
                }
            }
            .animation(.spring(duration: 0.4), value: current).padding(.bottom, 2).accessibilityHidden(true)
        }
        .task(id: current) {
            guard !still, titles.count > 1 else { return }
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, !player.isPresented else { return }
            let index = titles.firstIndex { isCurrent($0) } ?? 0
            withAnimation(.easeInOut(duration: 0.7)) { current = titles[(index + 1) % titles.count].id }
        }
    }

    private func isCurrent(_ title: Title) -> Bool { title.id == (current ?? titles.first?.id) }
}

private struct HeroPage: View {
    let title: Title
    @Environment(\.ground) private var ground
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // Phones are tall, so the poster fills them better than the banner.
            Artwork(address: sizeClass == .regular ? (title.banner ?? title.poster) : (title.poster ?? title.banner))
                .scrollTransition(axis: .horizontal) { content, phase in content.offset(x: phase.value * -90) }
                .clipped()
            LinearGradient(stops: [.init(color: .black.opacity(0.45), location: 0), .init(color: .clear, location: 0.25),
                                   .init(color: ground.opacity(0.35), location: 0.5), .init(color: ground.opacity(0.92), location: 0.82), .init(color: ground, location: 1)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 12) {
                Text(title.genres.prefix(3).joined(separator: "  /  ")).font(.caption.weight(.semibold)).foregroundStyle(Color(artwork: title.accent) ?? Theme.accent)
                Text(title.name).font(.display(sizeClass == .regular ? 44 : 30)).lineLimit(3).minimumScaleFactor(0.7).fixedSize(horizontal: false, vertical: true)
                if let summary = title.summary { Text(summary).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(2) }
                NavigationLink(value: Route.title(title)) { Label("View details", systemImage: "info.circle") }.buttonStyle(MainButtonStyle()).padding(.top, 4)
            }
            .frame(maxWidth: 560, alignment: .leading).padding(.horizontal, Theme.gutter).padding(.bottom, 26)
        }
    }
}
