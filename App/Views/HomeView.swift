import LibraryCore
import SwiftUI

struct HomeView: View {
    private enum Deck: String, CaseIterable { case season = "This season", popular = "Popular", top = "Top rated" }

    @Environment(AppModel.self) private var model
    @Environment(SourceManager.self) private var sources
    @Environment(DownloadManager.self) private var downloads
    @State private var feed: HomeFeed?
    @State private var deck = Deck.season
    @State private var front: String?
    @State private var aired: [AiringEpisode] = []
    @State private var entries: [ContinueEntry] = []
    @State private var saved: Set<String> = []
    @State private var suggestions: (reason: String, titles: [Title])?
    @State private var problem: String?
    @State private var opening: String?

    private var covers: [Title] {
        guard let feed else { return [] }
        let list: [Title]
        switch deck {
        case .season: list = feed.season.isEmpty ? feed.trending : feed.season
        case .popular: list = feed.popular
        case .top: list = feed.topRated
        }
        return list.filter { $0.poster != nil }
    }

    private var current: Title? { covers.first { $0.id == front } ?? covers.first }
    private var tint: Color { PosterColors.shared.tint(current?.poster) }

    var body: some View {
        GeometryReader { page in
            let height = min(480, page.size.height * 0.505), width = height / 1.5
            ScrollView {
                VStack(alignment: .leading, spacing: 34) {
                    VStack(spacing: 20) {
                        topBar
                        if let current {
                            CoverDeck(titles: covers, front: $front, cover: CGSize(width: width, height: height)).id(deck)
                            details(current)
                        } else if problem == nil {
                            Shimmer().frame(width: width, height: height).clipShape(RoundedRectangle(cornerRadius: 32)).accessibilityLabel("Loading")
                        }
                        if let problem { InlineProblem(message: problem) { Task { await load(force: true) } }.padding(.horizontal, Theme.gutter) }
                        if model.isReady, sources.modules.isEmpty { addSourceCard } else { continueRow(page.size.width) }
                    }
                    if feed != nil {
                        if aired.count > 2 { airedShelf }
                        if let suggestions { PosterShelf(name: suggestions.reason, titles: suggestions.titles) }
                        PosterShelf(name: "Coming soon", titles: feed?.upcoming ?? [], route: .browse(name: "Coming soon", BrowseFilter(status: "NOT_YET_RELEASED", sort: .popular)))
                        genres
                        PosterShelf(name: "Trending on Kitsu", titles: feed?.trending ?? [])
                    } else if problem == nil { ShelfSkeleton() }
                }
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .refreshable { await load(force: true) }
        }
        .background { Ambient(poster: current?.poster) }
        .overlay { StatusShade() }
        .foregroundStyle(Theme.text)
        .toolbar(.hidden, for: .navigationBar)
        .task { if feed == nil { await load(force: false) } }
        .task(id: model.libraryVersion) { await loadLibrary() }
        .task(id: current?.poster) { await PosterColors.shared.learn(current?.poster) }
        .sensoryFeedback(.selection, trigger: front)
    }

    // MARK: Top of the page

    private var topBar: some View {
        HStack(spacing: 20) {
            ForEach(Deck.allCases, id: \.self) { choice in
                Button {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        deck = choice
                        front = nil
                    }
                } label: {
                    Text(choice.rawValue).font(.callout.weight(.bold)).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(deck == choice ? Color.white : Theme.muted).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(deck == choice ? .isSelected : [])
            }
            Spacer(minLength: 0)
            RoundIconButton(symbol: downloads.active.contains { $0.state.isActive } ? "arrow.down.circle.fill" : "arrow.down.to.line", label: "Downloads", size: 44) { model.open(.downloads) }
        }
        .padding(.horizontal, 22).padding(.top, 4)
    }

    private func details(_ title: Title) -> some View {
        VStack(spacing: 8) {
            Text(title.name).font(.display(28)).lineLimit(2).minimumScaleFactor(0.65).multilineTextAlignment(.center).frame(minHeight: 68)
                .accessibilityAddTraits(.isHeader)
            Text([title.genres.first ?? title.formatLabel, title.format == "MOVIE" ? "Movie" : title.episodes.map { $0 == 1 ? "1 episode" : "\($0) episodes" }, title.score.map { "rated \($0)%" }]
                .compactMap { $0 }.joined(separator: ", ")).font(.subheadline).foregroundStyle(Theme.muted)
            HStack(spacing: 12) {
                let isSaved = saved.contains(title.key)
                RoundIconButton(symbol: isSaved ? "checkmark" : "plus", label: isSaved ? "Remove from watchlist" : "Add to watchlist", isOn: isSaved, tint: tint) {
                    Task { _ = await model.toggle(.watchlist, title) }
                }
                Button { watch(title) } label: {
                    HStack(spacing: 10) {
                        if opening == title.key { ProgressView().tint(Theme.ink) } else { Image(systemName: "play.fill") }
                        Text(watchLabel(title))
                    }
                }
                .buttonStyle(MainButtonStyle(tint: tint)).disabled(opening != nil)
                RoundIconButton(symbol: "info", label: "View details") { model.open(.title(title)) }
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, Theme.gutter).id(title.key).transition(.opacity)
        .animation(.easeInOut(duration: 0.25), value: title.key)
    }

    private func watchLabel(_ title: Title) -> String {
        guard let entry = entries.first(where: { $0.title.key == title.key }) else { return "Watch" }
        return title.format == "MOVIE" ? "Continue" : "Continue episode \(entry.nextEpisode.formatted())"
    }

    private func watch(_ title: Title) {
        opening = title.key
        Task {
            let started = await model.watch(title)
            opening = nil
            if !started { model.open(.title(title)) }
        }
    }

    @ViewBuilder private func continueRow(_ width: CGFloat) -> some View {
        if !entries.isEmpty {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(entries) { entry in
                        ContinueBar(entry: entry, isOpening: opening == entry.id) { resume(entry) }
                            .frame(width: min(430, entries.count > 1 ? width - 58 : width - 32))
                            .contextMenu {
                                Button("Open show page", systemImage: "info.circle") { model.open(.title(entry.title)) }
                                Button("Remove from this row", systemImage: "xmark") { hide(entry) }
                            }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 16, for: .scrollContent).scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).padding(.top, 6)
        }
    }

    private var addSourceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a source to start watching").font(.title3.weight(.bold))
            Text("Browse as much as you like. Episodes play once a source is installed.").font(.subheadline).foregroundStyle(Theme.muted)
            Button("Add a source") { model.open(.sources) }.buttonStyle(MainButtonStyle(tint: Theme.accent))
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24)).padding(.horizontal, 16)
    }

    private var airedShelf: some View {
        Shelf(name: "Next episodes", route: .schedule) {
            ForEach(aired.prefix(24)) { episode in
                PosterCard(title: episode.title, caption: episode.airsAt.formatted(.relative(presentation: .named)), width: 132)
            }
        }
    }

    private var genres: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Genres").font(.sectionTitle).padding(.horizontal, Theme.gutter).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 10) {
                    // Every other genre, so both rows read left to right.
                    ForEach(0..<2, id: \.self) { row in
                        HStack(spacing: 10) {
                            ForEach(Array(CatalogueClient.genres.enumerated()).filter { $0.offset % 2 == row }.map(\.element), id: \.self) { genre in
                                NavigationLink(value: Route.browse(name: genre, BrowseFilter(genres: [genre]))) { Chip(text: genre) }.buttonStyle(PressStyle())
                            }
                        }
                    }
                }
            }
            .contentMargins(.horizontal, Theme.gutter, for: .scrollContent).scrollIndicators(.hidden)
        }
    }

    private func resume(_ entry: ContinueEntry) {
        opening = entry.id
        Task {
            let started = await model.resume(entry)
            opening = nil
            if !started { model.open(.title(entry.title)) }
        }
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
        if let recent = try? await model.metadata.upcomingEpisodes(force: force) { aired = recent.filter { $0.title.poster != nil } }
        await suggest()
    }

    private func loadLibrary() async {
        let latest = (try? await model.store.continueWatching()) ?? []
        withAnimation { entries = latest }
        saved = Set(((try? await model.store.titles(in: .watchlist)) ?? []).map(\.key))
        if suggestions == nil { await suggest() }
    }

    /// Prefers titles similar to the last watched show, then
    /// falls back to the viewer's most common genre.
    private func suggest() async {
        guard feed != nil else { return }
        let seen = Set(((try? await model.store.history()) ?? []).map(\.title.key))
        if let latest = entries.first?.title, let id = latest.catalogueId, let details = try? await model.metadata.details(id) {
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

/// Large covers to swipe through, with the neighbours waiting at the sides.
struct CoverDeck: View {
    let titles: [Title]
    @Binding var front: String?
    let cover: CGSize
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(titles) { title in
                        Button { tap(title) } label: {
                            Artwork(address: title.poster).frame(width: cover.width, height: cover.height).clipShape(RoundedRectangle(cornerRadius: 32))
                        }
                        .buttonStyle(PressStyle()).accessibilityLabel(title.name)
                        .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                            content.scaleEffect(still ? 1 : 1 - min(1, abs(phase.value)) * 0.17).brightness(-min(1, abs(phase.value)) * 0.3)
                        }
                        .id(title.id)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, max(0, (proxy.size.width - cover.width) / 2), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned).scrollPosition(id: $front, anchor: .center)
            .scrollIndicators(.hidden).scrollClipDisabled()
        }
        .frame(height: cover.height)
    }

    /// The front cover opens its page; one at the side comes forward first.
    private func tap(_ title: Title) {
        if title.id == front ?? titles.first?.id { model.open(.title(title)) } else { withAnimation(.spring(duration: 0.45)) { front = title.id } }
    }
}
