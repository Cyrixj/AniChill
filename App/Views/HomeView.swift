import LibraryCore
import SwiftUI

struct HomeView: View {
    enum Deck: String, CaseIterable { case season = "This season", popular = "Popular", top = "Top rated" }

    @Environment(AppModel.self) var model
    @Environment(SourceManager.self) var sources
    @Environment(DownloadManager.self) var downloads
    @State var feed: HomeFeed?
    @State var deck = Deck.season
    @State var front: String?
    @State var aired: [AiringEpisode] = []
    @State var entries: [ContinueEntry] = []
    @State var saved: Set<String> = []
    @State var suggestions: (reason: String, titles: [Title])?
    @State var problem: String?
    @State var opening: String?
    // Premiere only.
    @State var header = HeaderState()
    @State var kind: HomeKind?
    @State var myList: [Title] = []

    var covers: [Title] {
        guard let feed else { return [] }
        let list: [Title]
        switch deck {
        case .season: list = feed.season.isEmpty ? feed.trending : feed.season
        case .popular: list = feed.popular
        case .top: list = feed.topRated
        }
        return list.filter { $0.poster != nil }
    }

    var current: Title? { covers.first { $0.id == front } ?? covers.first }
    var tint: Color { PosterColors.shared.tint(current?.poster) }

    var body: some View {
        Group { if Theme.isPremiere { premierePage } else if Theme.isCinema { cinemaPage } else { page } }
            .foregroundStyle(Theme.text)
            .toolbar(.hidden, for: .navigationBar)
            .task { if feed == nil { await load(force: false) } }
            .task(id: model.libraryVersion) { await loadLibrary() }
            .task(id: current?.poster) { await PosterColors.shared.learn(current?.poster) }
            .sensoryFeedback(.selection, trigger: Theme.isPremiere ? nil : front)
    }

    var page: some View {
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
                            Shimmer().frame(width: width, height: height).clipShape(Theme.box(32)).accessibilityLabel("Loading")
                        }
                        if let problem { InlineProblem(message: problem) { Task { await load(force: true) } }.padding(.horizontal, Theme.gutter) }
                        if model.isReady, sources.modules.isEmpty { addSourceCard } else { continueRow(page.size.width) }
                    }
                    shelves
                }
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .refreshable { await load(force: true) }
        }
        .background { Ambient(poster: current?.poster) }
        .overlay { StatusShade() }
    }

    @ViewBuilder var shelves: some View {
        if feed != nil {
            if aired.count > 2 { airedShelf }
            if let suggestions { PosterShelf(name: suggestions.reason, titles: suggestions.titles) }
            PosterShelf(name: "Coming soon", titles: feed?.upcoming ?? [], route: .browse(name: "Coming soon", BrowseFilter(status: "NOT_YET_RELEASED", sort: .popular)))
            genres
            PosterShelf(name: "Trending on Kitsu", titles: feed?.trending ?? [])
        } else if problem == nil { ShelfSkeleton() }
    }

    // MARK: Cinema

    /// One picture across the top, the show's name over it, and what else is
    /// waiting as plain rows underneath.
    var cinemaPage: some View {
        GeometryReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: 34) {
                    if let title = entries.first?.title ?? current { hero(title, entries.first, page.size).overlay(alignment: .topTrailing) { downloadsButton.padding(.top, page.safeAreaInsets.top).padding(.trailing, 10) } }
                    else if problem == nil { Shimmer().frame(height: page.size.height * 0.7).accessibilityLabel("Loading") }
                    if let problem { InlineProblem(message: problem) { Task { await load(force: true) } }.padding(.horizontal, Theme.gutter) }
                    if model.isReady, sources.modules.isEmpty { addSourceCard }
                    rows
                    if let feed {
                        PosterShelf(name: "This season", titles: feed.season)
                        PosterShelf(name: "Popular", titles: feed.popular)
                        PosterShelf(name: "Top rated", titles: feed.topRated)
                    }
                    shelves
                }
                .padding(.bottom, 40)
            }
            .ignoresSafeArea(edges: .top).scrollIndicators(.hidden)
            .refreshable { await load(force: true) }
        }
        .background(Color.black.ignoresSafeArea())
        .overlay { StatusShade() }
    }

    var downloadsButton: some View {
        Button { model.open(.downloads) } label: {
            Image(systemName: downloads.active.contains { $0.state.isActive } ? "arrow.down.circle.fill" : "arrow.down.to.line").font(.system(size: 19, weight: .medium))
                .shadow(color: .black.opacity(0.7), radius: 5).frame(width: 48, height: 48).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).accessibilityLabel("Downloads")
    }

    func hero(_ title: Title, _ entry: ContinueEntry?, _ page: CGSize) -> some View {
        let isWide = page.width > 700
        return VStack(alignment: .leading, spacing: 0) {
            Artwork(address: isWide ? title.banner ?? title.poster : title.poster ?? title.banner)
                .frame(width: page.width, height: page.height * (isWide ? 0.56 : 0.68))
                .overlay { LinearGradient(colors: [.black.opacity(0.4), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.25)) }
                .mask { LinearGradient(stops: [.init(color: .black, location: 0.42), .init(color: .black.opacity(0.35), location: 0.78), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
            VStack(alignment: .leading, spacing: 16) {
                CinemaTitle(name: title.name)
                Text(line(title, entry)).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(2)
                HStack(spacing: 12) {
                    Button { if let entry { resume(entry) } else { watch(title) } } label: {
                        HStack(spacing: 10) {
                            if opening == title.key { ProgressView().tint(Theme.onTint) } else { Image(systemName: "play.fill").font(.subheadline) }
                            Text(entry.map(continueLabel) ?? "Watch")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(MainButtonStyle(tint: Theme.accent)).disabled(opening != nil)
                    .accessibilityLabel(entry.map { "Continue \(title.name), \($0.detail)" } ?? "Watch")
                    RoundIconButton(symbol: "list.bullet", label: "View details") { model.open(.title(title)) }
                }
                .frame(maxWidth: 520)
            }
            .padding(.horizontal, 22).padding(.top, -page.height * 0.2)
        }
        .task(id: entry?.nextEpisode) { if let entry { await model.guide.load(entry.title, [entry.nextEpisode]) } }
    }

    func line(_ title: Title, _ entry: ContinueEntry?) -> String {
        guard let entry, title.format != "MOVIE" else {
            return [title.genres.first ?? title.formatLabel, title.year.map(String.init), title.score.map { "rated \($0)%" }].compactMap { $0 }.joined(separator: ", ")
        }
        return ["Episode \(entry.nextEpisode.formatted())", EpisodeInfo.realName(model.guide.info(title, entry.nextEpisode)?.name)].compactMap { $0 }.joined(separator: ", ")
    }

    func continueLabel(_ entry: ContinueEntry) -> String {
        guard !entry.progress.watched, entry.progress.duration > 0 else { return "Watch episode \(entry.nextEpisode.formatted())" }
        return "Continue, \(max(1, Int((entry.progress.duration - entry.progress.position) / 60))) min left"
    }

    /// The other shows being watched, or a few of the season's before there are any.
    @ViewBuilder var rows: some View {
        let waiting = Array(entries.dropFirst().prefix(6)), fresh = entries.isEmpty ? Array(covers.dropFirst().prefix(3)) : []
        if !waiting.isEmpty || !fresh.isEmpty {
            VStack(spacing: 0) {
                ForEach(waiting) { entry in
                    let isMovie = entry.title.format == "MOVIE", watched = entry.progress.watched
                    row(entry.title, model.guide.info(entry.title, entry.nextEpisode)?.image, isMovie ? "Movie" : "Episode \(entry.nextEpisode.formatted())",
                        watched ? "Next" : "\(max(1, Int((entry.progress.duration - entry.progress.position) / 60))) min left") { resume(entry) }
                        .accessibilityLabel("Continue \(entry.title.name), \(entry.detail)")
                        .contextMenu {
                            Button("Open show page", systemImage: "info.circle") { model.open(.title(entry.title)) }
                            Button("Remove from this row", systemImage: "xmark") { hide(entry) }
                        }
                        .task(id: entry.nextEpisode) { await model.guide.load(entry.title, [entry.nextEpisode]) }
                }
                ForEach(fresh) { title in
                    row(title, nil, line(title, nil), "") { model.open(.title(title)) }.accessibilityLabel(title.name)
                }
            }
            .padding(.horizontal, 22)
        }
    }

    func row(_ title: Title, _ picture: String?, _ detail: String, _ side: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Artwork(address: picture ?? title.banner ?? title.poster).frame(width: 104, height: 60).clipped()
                VStack(alignment: .leading, spacing: 3) {
                    Text(title.name).font(.custom(Font.serif, size: 20, relativeTo: .headline)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(detail).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                Group { if opening == title.key { ProgressView().tint(.white) } else { Text(side) } }.font(.footnote.weight(.medium)).foregroundStyle(Theme.text).fixedSize()
            }
            .padding(.vertical, 12).contentShape(Rectangle())
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
        .buttonStyle(PressStyle())
    }

    // MARK: Top of the page

    var topBar: some View {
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

    func details(_ title: Title) -> some View {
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
                        if opening == title.key { ProgressView().tint(Theme.onTint) } else { Image(systemName: "play.fill") }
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

    func watchLabel(_ title: Title) -> String {
        guard let entry = entries.first(where: { $0.title.key == title.key }) else { return "Watch" }
        return title.format == "MOVIE" ? "Continue" : "Continue episode \(entry.nextEpisode.formatted())"
    }

    func watch(_ title: Title) {
        opening = title.key
        Task {
            let started = await model.watch(title)
            opening = nil
            if !started { model.open(.title(title)) }
        }
    }

    @ViewBuilder func continueRow(_ width: CGFloat) -> some View {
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

    var addSourceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a source to start watching").font(.title3.weight(.bold))
            Text("Browse as much as you like. Episodes play once a source is installed.").font(.subheadline).foregroundStyle(Theme.muted)
            Button("Add a source") { model.open(.sources) }.buttonStyle(MainButtonStyle(tint: Theme.accent))
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.08), in: Theme.box(24)).padding(.horizontal, 16)
    }

    var airedShelf: some View {
        Shelf(name: "Next episodes", route: .schedule) {
            ForEach(aired.prefix(24)) { episode in
                PosterCard(title: episode.title, caption: episode.airsAt.formatted(.relative(presentation: .named)), width: 132)
            }
        }
    }

    var genres: some View {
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

    func resume(_ entry: ContinueEntry) {
        opening = entry.id
        Task {
            let started = await model.resume(entry)
            opening = nil
            if !started { model.open(.title(entry.title)) }
        }
    }

    func hide(_ entry: ContinueEntry) {
        Task {
            try? await model.store.hideFromContinue(entry.title.key)
            model.libraryChanged()
        }
    }

    func load(force: Bool) async {
        do {
            let loaded = try await model.metadata.home(force: force)
            withAnimation(.easeOut(duration: 0.35)) {
                feed = loaded
                problem = nil
            }
            if !model.homeIsReady {
                // The opening waits for the first covers, at their full size.
                await withTaskGroup(of: Void.self) { group in
                    for address in spotlights.prefix(3).compactMap(\.poster) { if let url = URL(string: address) { group.addTask { _ = await ImageLoader.shared.image(url, maxPixels: 1920) } } }
                }
                model.homeIsReady = true
            }
        } catch is CancellationError { return } catch { problem = error.localizedDescription; model.homeIsReady = true }
        if let recent = try? await model.metadata.upcomingEpisodes(force: force) { aired = recent.filter { $0.title.poster != nil } }
        await suggest()
    }

    func loadLibrary() async {
        let latest = (try? await model.store.continueWatching()) ?? []
        withAnimation { entries = latest }
        let kept = (try? await model.store.titles(in: .watchlist)) ?? []
        saved = Set(kept.map(\.key))
        if kept != myList { withAnimation { myList = kept } }
        if suggestions == nil { await suggest() }
    }

    /// Prefers titles similar to the last watched show, then
    /// falls back to the viewer's most common genre.
    func suggest() async {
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
                            Artwork(address: title.poster).frame(width: cover.width, height: cover.height).clipShape(Theme.box(32))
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
