import LibraryCore
import SwiftUI

/// Home can narrow itself to series or to films without leaving the page.
enum HomeKind: String, CaseIterable, Identifiable {
    case series = "Series", movies = "Movies"
    var id: String { rawValue }
    var format: String { self == .series ? "TV" : "movie" }
}

/// Where the page is, kept apart from Home so only the header redraws while it scrolls.
@MainActor @Observable
final class HeaderState {
    /// 0 at the top, 1 once the page has moved under the header.
    private(set) var cover = 0.0
    private(set) var isCompact = false
    @ObservationIgnored private(set) var offset: CGFloat = 0
    @ObservationIgnored private var turn: CGFloat = 0

    func moved(to offset: CGFloat) {
        let down = offset > self.offset
        if down != (self.offset > turn) { turn = self.offset }
        self.offset = offset
        let next = Double(min(1, max(0, (offset - 8) / 90)))
        if abs(next - cover) > 0.01 || (next != cover && (next == 0 || next == 1)) { cover = next }
        let compact = offset > 220 && (isCompact ? offset > turn - 60 : offset > turn + 40)
        if compact != isCompact { withAnimation(.spring(duration: 0.35, bounce: 0.1)) { isCompact = compact } }
    }
}

extension HomeView {
    /// The six shows on the big card.
    var spotlights: [Title] {
        guard let feed else { return [] }
        let season = feed.season.isEmpty ? feed.trending : feed.season
        return Array(season.filter { $0.poster != nil }.prefix(6))
    }

    var premierePage: some View {
        GeometryReader { page in
            let width = min(page.size.width - 40, 430), height = min(width * 1.38, page.size.height * 0.68), top = page.safeAreaInsets.top
            ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    if let kind { KindPage(kind: kind, width: width, height: height, header: header, saved: saved, opening: opening, play: watch, keep: keep).id(kind).transition(.opacity) } else {
                        LazyVStack(alignment: .leading, spacing: 30) { everything(width, height) }.transition(.opacity)
                    }
                }
                .padding(.top, 108).padding(.bottom, 26).id("top")
                .onGeometryChange(for: CGFloat.self) { top - $0.frame(in: .global).minY } action: { header.moved(to: $0) }
            }
            .scrollIndicators(.hidden)
            .refreshable { await load(force: true) }
            .onChange(of: kind) { _, _ in reader.scrollTo("top", anchor: .top) }
            .onChange(of: model.topRequests) { _, _ in if model.tab == .home { withAnimation(.smooth(duration: 0.5)) { reader.scrollTo("top", anchor: .top) } } }
            }
        }
        .background { if kind == nil { Ambient(poster: (spotlights.first { $0.id == front } ?? spotlights.first)?.poster, dim: 0.34, reach: 0.72) } else { Theme.ground.ignoresSafeArea() } }
        .overlay(alignment: .top) { HomeHeader(state: header, kind: $kind) }
    }

    @ViewBuilder func everything(_ width: CGFloat, _ height: CGFloat) -> some View {
        if !spotlights.isEmpty {
            Spotlight(titles: spotlights, front: $front, size: CGSize(width: width, height: height), header: header, saved: saved, opening: opening, label: watchLabel, play: watch, keep: keep)
        } else if problem == nil {
            Shimmer().frame(width: width, height: height).clipShape(.rect(cornerRadius: 18, style: .continuous)).frame(maxWidth: .infinity).accessibilityLabel("Loading")
        }
        if let problem { InlineProblem(message: problem) { Task { await load(force: true) } }.padding(.horizontal, Theme.gutter) }
        if model.isReady, sources.modules.isEmpty { addSourceCard }
        if !entries.isEmpty {
            FilmRow(name: "Continue watching", spacing: 12) {
                ForEach(entries) { entry in ResumeCard(entry: entry, isOpening: opening == entry.id) { resume(entry) } hide: { hide(entry) }.settlesIntoRow() }
            }
        }
        if let feed {
            RankShelf(name: "Top 10 this season", titles: (feed.season.isEmpty ? feed.trending : feed.season).filter { $0.poster != nil })
            FilmShelf(name: "My list", titles: myList)
            if aired.count > 2 { nextEpisodes }
            if let suggestions { FilmShelf(name: suggestions.reason, titles: suggestions.titles) }
            FilmShelf(name: "Popular right now", titles: feed.popular, width: 158)
            genreTiles
            FilmShelf(name: "Top rated", titles: feed.topRated)
            FilmShelf(name: "Coming soon", titles: feed.upcoming, route: .browse(name: "Coming soon", BrowseFilter(status: "NOT_YET_RELEASED", sort: .popular)))
            ForEach([("Edge of your seat", "Thriller"), ("Worlds of magic", "Fantasy"), ("Matters of the heart", "Romance"), ("Laugh out loud", "Comedy"), ("Beyond the stars", "Sci-Fi"), ("Quiet days", "Slice of Life")], id: \.1) { name, genre in
                LazyFilmShelf(name: name, filter: BrowseFilter(genres: [genre], sort: .popular))
            }
        } else if problem == nil {
            FilmRowSkeleton()
            FilmRowSkeleton()
        }
    }

    var nextEpisodes: some View {
        FilmRow(name: "New episodes this week", route: .schedule) {
            ForEach(aired.prefix(24)) { episode in
                FilmCard(title: episode.title, row: "New episodes", flag: Self.when(episode.airsAt)).settlesIntoRow()
            }
        }
    }

    /// "Today 17:30", "Tomorrow", "Friday"
    static func when(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today " + date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInTomorrow(date) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.wide))
    }

    var genreTiles: some View {
        FilmRow(name: "Find your mood") {
            ForEach(Array(CatalogueClient.genres.enumerated()), id: \.element) { index, genre in
                Button { model.open(.browse(name: genre, BrowseFilter(genres: [genre]))) } label: { GenreTile(genre: genre, index: index).frame(width: 150) }.buttonStyle(PressStyle()).settlesIntoRow()
            }
        }
    }

    func keep(_ title: Title) { Task { _ = await model.toggle(.watchlist, title) } }
}

/// The app's mark, what Home is showing, and the choices, over frosted glass
/// that thickens as the page moves under it.
private struct HomeHeader: View {
    let state: HeaderState
    @Binding var kind: HomeKind?
    @Environment(AppModel.self) private var model
    @Environment(DownloadManager.self) private var downloads
    @Namespace private var space

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SlicedMark().frame(width: 25, height: 25)
                Text(kind?.rawValue ?? "Home").font(.system(size: 23, weight: .bold)).contentTransition(.opacity).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.open(.downloads) } label: {
                    let isBusy = downloads.active.contains { $0.state.isActive }
                    Image(systemName: isBusy ? "arrow.down.circle.fill" : "arrow.down.to.line").font(.system(size: 19, weight: .semibold)).symbolEffect(.pulse, isActive: isBusy)
                        .frame(width: 44, height: 40).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle()).accessibilityLabel("Downloads")
            }
            if !state.isCompact {
                HStack(spacing: 8) {
                    if let kind {
                        Button { choose(nil) } label: { Image(systemName: "xmark").font(.footnote.weight(.bold)).frame(width: 34, height: 34).overlay { Circle().stroke(.white.opacity(0.4), lineWidth: 1) }.contentShape(Circle()) }
                            .accessibilityLabel("Show everything")
                        chip(kind.rawValue, isOn: true).matchedGeometryEffect(id: kind, in: space).accessibilityAddTraits(.isSelected)
                    } else {
                        ForEach(HomeKind.allCases) { item in
                            Button { choose(item) } label: { chip(item.rawValue, isOn: false) }.matchedGeometryEffect(id: item, in: space).accessibilityIdentifier("kind-\(item.rawValue)")
                        }
                    }
                    Menu {
                        ForEach(CatalogueClient.genres, id: \.self) { genre in
                            Button(genre) { model.open(.browse(name: genre, BrowseFilter(genres: [genre], format: kind?.format))) }
                        }
                    } label: {
                        HStack(spacing: 5) { Text("Genres"); Image(systemName: "chevron.down").font(.system(size: 10, weight: .heavy)) }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 14).frame(height: 34).overlay { Capsule().stroke(.white.opacity(0.4), lineWidth: 1) }.contentShape(Capsule())
                    }
                }
                .buttonStyle(PressStyle()).transition(.offset(y: -14).combined(with: .opacity))
            }
        }
        .foregroundStyle(.white).padding(.leading, 20).padding(.trailing, 12).padding(.top, 4).padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            Rectangle().fill(.ultraThinMaterial).overlay { Color.black.opacity(0.42) }
                // Ends softly instead of at an edge.
                .mask { LinearGradient(stops: [.init(color: .black, location: 0.8), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
                .padding(.bottom, -18).opacity(state.cover).ignoresSafeArea(edges: .top).allowsHitTesting(false)
        }
    }

    private func chip(_ text: String, isOn: Bool) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 34)
            .background { if isOn { Capsule().fill(.white.opacity(0.22)) } }
            .overlay { Capsule().stroke(.white.opacity(isOn ? 0 : 0.4), lineWidth: 1) }.contentShape(Capsule())
    }

    private func choose(_ next: HomeKind?) { withAnimation(.spring(duration: 0.42, bounce: 0.12)) { kind = next } }
}

/// Large cards to swipe through. The picture trails the card a little, which
/// gives it depth, and the card leans with the phone.
struct Spotlight: View {
    let titles: [Title]
    @Binding var front: String?
    let size: CGSize
    let header: HeaderState
    let saved: Set<String>
    let opening: String?
    let label: (Title) -> String
    let play: (Title) -> Void
    let keep: (Title) -> Void
    @State private var tilt = Tilt()
    @State private var filled = 0.0
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.scenePhase) private var scene

    private static let turn = 8.0
    private var current: String? { front ?? titles.first?.id }

    var body: some View {
        VStack(spacing: 14) {
            GeometryReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(titles) { title in
                            card(title)
                                .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                    content.scaleEffect(1 - min(1, abs(phase.value)) * 0.06).opacity(1 - min(1, abs(phase.value)) * 0.35)
                                }
                                .id(title.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, max(0, (proxy.size.width - size.width) / 2), for: .scrollContent)
                .scrollTargetBehavior(.viewAligned).scrollPosition(id: $front, anchor: .center).scrollIndicators(.hidden).scrollClipDisabled()
            }
            .frame(height: size.height)
            HStack(spacing: 5) {
                ForEach(titles) { title in
                    let isOn = title.id == current
                    SlantedBar().fill(.white.opacity(0.28)).frame(width: isOn ? 30 : 13, height: 4)
                        .overlay(alignment: .leading) { if isOn { SlantedBar().fill(.white).frame(width: max(5, 30 * filled)) } }
                }
            }
            .animation(.spring(duration: 0.4), value: current).accessibilityHidden(true)
        }
        .onAppear { if !still, !Self.isTesting { tilt.start() } }
        .onDisappear { tilt.stop() }
        .task(id: current) { await wait() }
        .sensoryFeedback(.selection, trigger: current)
    }

    private static let isTesting = ProcessInfo.processInfo.arguments.contains("-uitest")

    /// Moves on by itself, but only while the viewer is looking at it.
    private func wait() async {
        filled = 0
        guard !still, !Self.isTesting, titles.count > 1 else { filled = Self.isTesting ? 0.45 : 1; return }
        try? await Task.sleep(nanoseconds: 60_000_000)
        withAnimation(.linear(duration: Self.turn)) { filled = 1 }
        try? await Task.sleep(nanoseconds: UInt64(Self.turn * 1_000_000_000))
        while !Task.isCancelled, !isWatched { try? await Task.sleep(nanoseconds: 700_000_000) }
        guard !Task.isCancelled, let index = titles.firstIndex(where: { $0.id == current }) else { return }
        withAnimation(.smooth(duration: 0.85)) { front = titles[(index + 1) % titles.count].id }
    }

    private var isWatched: Bool {
        scene == .active && model.tab == .home && (model.paths[.home]?.isEmpty ?? true) && !model.player.isPresented && !model.isOpening && header.offset < 260
    }

    private func card(_ title: Title) -> some View {
        let isSaved = saved.contains(title.key), name = "spot|" + title.key
        return Leaning(tilt: tilt, corner: 18) {
            Button { model.open(.title(title), from: name) } label: { cover(title) }.buttonStyle(QuietPress()).accessibilityLabel(title.name)
                .overlay(alignment: .bottom) {
                    VStack(spacing: 13) {
                        VStack(spacing: 9) {
                            PosterTitle(name: title.name, scale: 0.92, alignment: .center)
                            SlashLine(parts: Array(title.genres.prefix(2)) + [title.format == "MOVIE" ? "Movie" : title.episodes.map { $0 == 1 ? "1 episode" : "\($0) episodes" } ?? title.formatLabel].compactMap { $0 })
                        }
                        .allowsHitTesting(false)
                        HStack(spacing: 10) {
                            Button { play(title) } label: {
                                HStack(spacing: 8) {
                                    if opening == title.key { ProgressView().tint(.black) } else { Image(systemName: "play.fill") }
                                    Text(label(title) == "Watch" ? "Play" : label(title))
                                }
                                .font(.system(size: 16, weight: .bold)).foregroundStyle(.black).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 8)
                                .frame(maxWidth: .infinity).frame(height: 46).background(.white, in: .rect(cornerRadius: 10, style: .continuous))
                            }
                            .disabled(opening != nil).accessibilityLabel(label(title))
                            Button { keep(title) } label: {
                                HStack(spacing: 8) { Image(systemName: isSaved ? "checkmark" : "plus").contentTransition(.symbolEffect(.replace)); Text("My list") }
                                    .font(.system(size: 16, weight: .bold)).foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 46)
                                    .background { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.ultraThinMaterial).overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.10)) } }
                            }
                            .accessibilityLabel(isSaved ? "Remove from watchlist" : "Add to watchlist")
                        }
                        .buttonStyle(PressStyle())
                    }
                    .foregroundStyle(.white).padding(16)
                }
        }
        .frame(width: size.width, height: size.height)
        .shadow(color: .black.opacity(0.45), radius: 24, y: 14)
    }

    private func cover(_ title: Title) -> some View {
        let shift = still ? 0 : 0.2
        return Artwork(address: title.poster)
            .visualEffect { content, proxy in
                let row = proxy.bounds(of: .scrollView(axis: .horizontal))?.width ?? proxy.size.width
                let away = proxy.frame(in: .scrollView(axis: .horizontal)).midX - row / 2
                return content.scaleEffect(1.05).offset(x: -away * shift)
            }
            .overlay { LinearGradient(stops: [.init(color: .clear, location: 0.36), .init(color: .black.opacity(0.66), location: 0.7), .init(color: .black.opacity(0.92), location: 1)], startPoint: .top, endPoint: .bottom) }
            .overlay(alignment: .topTrailing) { if let native = VerticalName.fitting(title.native) { VerticalName(text: native).padding(.top, 18).padding(.trailing, 14) } }
            .frame(width: size.width, height: size.height)
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(LinearGradient(colors: [.white.opacity(0.34), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1) }
            .modifier(CardOrigin(card: "spot|" + title.key, corner: 18))
    }
}

/// For large cards: only a hint of a press.
struct QuietPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.brightness(configuration.isPressed ? -0.06 : 0).animation(.easeOut(duration: 0.18), value: configuration.isPressed)
    }
}

/// Home for only series or only films.
private struct KindPage: View {
    let kind: HomeKind
    let width: CGFloat
    let height: CGFloat
    let header: HeaderState
    let saved: Set<String>
    let opening: String?
    let play: (Title) -> Void
    let keep: (Title) -> Void
    @State private var titles: [Title] = []
    @State private var front: String?
    @State private var problem: String?
    @Environment(AppModel.self) private var model

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 30) {
            if !titles.isEmpty {
                Spotlight(titles: Array(titles.prefix(5)), front: $front, size: CGSize(width: width, height: height), header: header, saved: saved, opening: opening, label: { _ in "Watch" }, play: play, keep: keep)
                RankShelf(name: "Top 10 \(kind.rawValue.lowercased())", titles: titles)
            } else if let problem { InlineProblem(message: problem) { Task { await load() } }.padding(.horizontal, Theme.gutter) } else {
                Shimmer().frame(width: width, height: height).clipShape(.rect(cornerRadius: 18, style: .continuous)).frame(maxWidth: .infinity)
            }
            LazyFilmShelf(name: "Best rated", filter: BrowseFilter(format: kind.format, sort: .score), width: 158)
            ForEach(["Action", "Fantasy", "Romance", "Comedy", "Drama", "Sci-Fi", "Mystery", "Sports"], id: \.self) { genre in
                LazyFilmShelf(name: "\(genre) \(kind.rawValue.lowercased())", filter: BrowseFilter(genres: [genre], format: kind.format, sort: .popular))
            }
        }
        .task { await load() }
    }

    private func load() async {
        do {
            let found = try await model.metadata.browse(BrowseFilter(format: kind.format, sort: .popular)).titles.filter { $0.poster != nil }
            withAnimation(.easeOut(duration: 0.3)) { titles = found; problem = nil }
        } catch is CancellationError {} catch { problem = error.localizedDescription }
    }
}
