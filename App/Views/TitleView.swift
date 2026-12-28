import LibraryCore
import MediaCore
import SourceEngine
import SwiftUI

/// Everything about one title: artwork, facts, sources and episodes.
struct TitleView: View {
    @State var title: Title
    @State var details: TitleDetails?
    @State var problem: String?
    @State var inWatchlist = false
    @State var isFavorite = false
    @State var progress: [Double: WatchProgress] = [:]
    @State var showsSummary = false
    @State var picker = EpisodePicker()
    @State var matching: InstalledModule?
    @State var selecting = false
    @State var selected: Set<String> = []
    // Premiere only.
    @State var section = ShowSection.episodes
    @Environment(DownloadManager.self) var downloads

    @Environment(AppModel.self) var model
    @Environment(AppSettings.self) var settings
    @Environment(SourceManager.self) var sources
    @Environment(\.horizontalSizeClass) var sizeClass
    @Environment(\.ground) var ground

    init(title: Title) { _title = State(initialValue: title) }

    var tint: Color { PosterColors.shared.tint(title.poster) }

    var body: some View {
        Group { if Theme.isPremiere { premierePage } else { page } }
        .foregroundStyle(Theme.text)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            // Premiere keeps this in the row under the buttons.
            if !Theme.isPremiere { ToolbarItem(placement: .topBarTrailing) {
                Button { Task { isFavorite = await model.toggle(.favorites, title) } } label: {
                    Image(systemName: isFavorite ? "heart.fill" : "heart").contentTransition(.symbolEffect(.replace)).foregroundStyle(isFavorite ? Theme.link(tint) : Theme.text)
                }
                .accessibilityLabel(isFavorite ? "Remove from favorites" : "Add to favorites")
            } }
        }
        .overlay(alignment: .bottom) { if selecting { selectionBar } }
        .sheet(item: $matching) { module in
            MatchPicker(title: title, module: module) { item in
                Task {
                    await sources.bind(title, to: item)
                    await picker.select(module.id, title: title, sources: sources, settings: settings)
                }
            }
        }
        .task { await loadDetails() }
        .task(id: title.poster) { await PosterColors.shared.learn(title.poster) }
        .task(id: model.libraryVersion) { await loadLibrary() }
        .task(id: title.malId) { await model.guide.loadKinds(title) }
        .task(id: sources.enabled.map(\.id)) {
            guard sources.loaded else { return }
            await picker.start(title: title, sources: sources, settings: settings, lastModule: progress.values.max { $0.updatedAt < $1.updatedAt }?.moduleId)
        }

    }

    var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                VStack(alignment: .leading, spacing: 20) {
                    actions
                    if let summary = title.summary { story(summary) }
                }
                .padding(.horizontal, Theme.gutter).frame(maxWidth: 760).frame(maxWidth: .infinity)
                EpisodeSection(title: title, picker: picker, progress: progress, next: nextUp, tint: tint, selecting: $selecting, selected: $selected) { matching = $0 }
                about
                if let details {
                    if !details.relations.isEmpty { related(details.relations) }
                    PosterShelf(name: "More like this", titles: details.recommendations)
                }
                if let problem { InlineProblem(message: problem) { Task { await loadDetails() } }.padding(.horizontal, Theme.gutter) }
            }
            .padding(.bottom, selecting ? 110 : 40)
        }
        .ignoresSafeArea(edges: .top)
        .scrollIndicators(.hidden)
        .background { Ambient(poster: title.poster) }
    }

    // MARK: Header

    var isWide: Bool { sizeClass == .regular }

    /// The cover melts into the page instead of ending at an edge.
    var header: some View {
        VStack(alignment: Theme.isCinema ? .leading : .center, spacing: 8) {
            Artwork(address: isWide ? (title.banner ?? title.poster) : (title.poster ?? title.banner))
                .containerRelativeFrame(.vertical) { height, _ in isWide ? min(520, height * 0.5) : min(430, height * 0.46) }
                .overlay { LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.35)) }
                .mask { LinearGradient(stops: [.init(color: .black, location: 0.5), .init(color: .black.opacity(0.55), location: 0.74), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
            VStack(alignment: Theme.isCinema ? .leading : .center, spacing: 8) {
                Text(title.name).font(.display(isWide ? 44 : 32)).lineLimit(4).minimumScaleFactor(0.6).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Text(factLine).font(.subheadline).foregroundStyle(Theme.muted)
                if let at = title.nextAirsAt, at > .now {
                    Text("Next episode airs \(at.formatted(.relative(presentation: .named)))").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.link(tint))
                }
            }
            .multilineTextAlignment(Theme.isCinema ? .leading : .center).shadow(color: .black.opacity(0.35), radius: 10).padding(.horizontal, Theme.gutter).padding(.top, -104)
        }
        .frame(maxWidth: .infinity)
    }

    var factLine: String {
        [title.genres.first ?? title.formatLabel, title.year.map(String.init), title.format == "MOVIE" ? "Movie" : title.episodes.map { $0 == 1 ? "1 episode" : "\($0) episodes" },
         title.score.map { "rated \($0)%" }].compactMap { $0 }.joined(separator: ", ")
    }

    var actions: some View {
        HStack(spacing: 12) {
            if needsSource {
                Button { model.open(.sources) } label: { Label("Add a source", systemImage: "plus").frame(maxWidth: .infinity) }.buttonStyle(MainButtonStyle(tint: tint))
            } else {
                Button(action: playMain) { Label(mainLabel, systemImage: nextUp == nil ? "magnifyingglass" : "play.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(MainButtonStyle(tint: tint)).disabled(nextUp == nil).opacity(nextUp == nil ? 0.5 : 1).accessibilityIdentifier("play-main")
            }
            RoundIconButton(symbol: inWatchlist ? "checkmark" : "plus", label: inWatchlist ? "Remove from watchlist" : "Add to watchlist", isOn: inWatchlist, tint: tint) {
                Task { inWatchlist = await model.toggle(.watchlist, title) }
            }
        }
        .frame(maxWidth: 520).frame(maxWidth: .infinity)
        .sensoryFeedback(.success, trigger: inWatchlist)
    }

    var needsSource: Bool { sources.loaded && title.sourceReference == nil && sources.enabled.allSatisfy(\.manifest.supportsLive) }

    /// The unfinished episode, or the first one not seen yet.
    var nextUp: SourceEpisode? {
        let episodes = picker.episodes
        if let latest = progress.values.max(by: { $0.updatedAt < $1.updatedAt }) {
            if !latest.watched, let same = episodes.first(where: { $0.number == latest.episode }) { return same }
            if let following = episodes.first(where: { $0.number > latest.episode && progress[$0.number]?.watched != true }) { return following }
        }
        return episodes.first { progress[$0.number]?.watched != true } ?? episodes.first
    }

    var mainLabel: String {
        guard let next = nextUp else {
            if picker.isBusy { return "Finding episodes" }
            return title.status == "NOT_YET_RELEASED" ? "Not out yet" : "Not on this source"
        }
        let started = (progress[next.number]?.fraction ?? 0) > 0.01
        if title.format == "MOVIE" || picker.episodes.count == 1 { return started ? "Continue" : "Watch" }
        return (started ? "Continue episode " : "Watch episode ") + next.label
    }

    func playMain() {
        guard let next = nextUp else { return }
        picker.play(next, title: title, model: model)
    }

    func story(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(summary).font(.subheadline).foregroundStyle(Theme.text.opacity(0.85)).lineSpacing(4).lineLimit(showsSummary ? nil : 3)
            if summary.count > 140 {
                Button(showsSummary ? "Less" : "More") { withAnimation { showsSummary.toggle() } }.font(.subheadline.weight(.bold)).foregroundStyle(Theme.link(tint)).frame(minHeight: 32)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder var about: some View {
        let other = [title.romaji, title.native].compactMap { $0 }.filter { $0 != title.name }
        let facts = [title.formatLabel, title.statusLabel, title.minutes.map { "\($0) min" }].compactMap { $0 }
        if !title.genres.isEmpty || !other.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text("About").font(.sectionTitle).accessibilityAddTraits(.isHeader)
                if !title.genres.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(title.genres, id: \.self) { genre in
                                NavigationLink(value: Route.browse(name: genre, BrowseFilter(genres: [genre]))) { Chip(text: genre) }.buttonStyle(PressStyle())
                            }
                        }
                    }
                    .scrollIndicators(.hidden).scrollClipDisabled()
                }
                VStack(alignment: .leading, spacing: 4) {
                    if !facts.isEmpty { Text(facts.joined(separator: ", ")) }
                    ForEach(other, id: \.self) { Text($0) }
                }
                .font(.subheadline).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, Theme.gutter)
        }
    }

    func related(_ relations: [RelatedTitle]) -> some View {
        Shelf(name: "Related") {
            ForEach(relations) { entry in
                PosterCard(title: entry.title, caption: entry.relation.replacingOccurrences(of: "_", with: " ").capitalized, width: 132)
            }
        }
    }

    var selectionBar: some View {
        HStack(spacing: 14) {
            Button("Cancel") { selecting = false; selected = [] }.foregroundStyle(Theme.muted)
            Spacer()
            Button(selected.count == picker.episodes.count ? "Clear" : "All") {
                selected = selected.count == picker.episodes.count ? [] : Set(picker.episodes.map(\.ref))
            }
            Menu {
                Button("Mark as watched", systemImage: "eye") { mark(true) }
                Button("Mark as not watched", systemImage: "eye.slash") { mark(false) }
            } label: { Image(systemName: "eye").frame(width: 44, height: 44) }
            .disabled(selected.isEmpty).accessibilityLabel("Watched state")
            Button { download() } label: { Label("Download \(selected.count)", systemImage: "arrow.down") }
                .buttonStyle(MainButtonStyle(tint: tint)).disabled(selected.isEmpty)
        }
        .font(.headline).padding(.leading, 20).padding(6).glass().padding(.horizontal, 14).padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    var chosen: [SourceEpisode] { picker.episodes.filter { selected.contains($0.ref) } }

    func mark(_ watched: Bool) {
        let numbers = chosen.map(\.number)
        Task { await model.setWatched(watched, title: title, episodes: numbers) }
        withAnimation { selecting = false }
        selected = []
    }

    func download() {
        if let module = picker.module, let ref = picker.itemRef { model.download(title, chosen, module: module, itemRef: ref, audio: picker.audio) }
        withAnimation { selecting = false }
        selected = []
    }

    // MARK: Loading

    func loadDetails() async {
        guard details == nil else { return }
        if let id = title.catalogueId {
            do {
                let loaded = try await model.metadata.details(id)
                withAnimation(.easeOut(duration: 0.3)) {
                    details = loaded
                    title = loaded.title
                    problem = nil
                }
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        } else if let reference = title.sourceReference,
                  let loaded = try? await sources.run(reference.module, { try await $0.details(reference.ref) }) {
            title.summary = title.summary ?? loaded.item.summary
            title.poster = title.poster ?? loaded.item.image
            title.banner = title.banner ?? loaded.banner
            if title.genres.isEmpty { title.genres = loaded.item.genres }
            title.year = title.year ?? loaded.item.year
        }
    }

    func loadLibrary() async {
        inWatchlist = (try? await model.store.contains(.watchlist, title.key)) ?? false
        isFavorite = (try? await model.store.contains(.favorites, title.key)) ?? false
        let saved = (try? await model.store.progress(for: title.key)) ?? []
        progress = Dictionary(saved.map { ($0.episode, $0) }) { $1 }
    }
}

/// Which source is showing and what it offers. Switching sources keeps the
/// viewer's place, because progress belongs to the title, not the source.
@MainActor @Observable
final class EpisodePicker {
    enum Availability: Equatable { case checking, found(sub: Bool, dub: Bool, count: Int), missing, failed(String) }

    private(set) var module: String?
    private(set) var itemRef: String?
    private(set) var episodes: [SourceEpisode] = []
    private(set) var isBusy = false
    private(set) var availability: [String: Availability] = [:]
    var audio = AudioTrack.sub
    @ObservationIgnored private var started: [String] = []

    var message: String? {
        guard let module, !isBusy else { return nil }
        switch availability[module] {
        case .missing: return "This source doesn't seem to have it. Try another source, or find it by hand."
        case .failed(let reason): return reason
        case .found(_, _, let count) where count == 0: return "This source lists the title but has no episodes yet."
        default: return nil
        }
    }

    /// Checks every enabled source and shows the best one as soon as it answers.
    func start(title: Title, sources: SourceManager, settings: AppSettings, lastModule: String?) async {
        let ids = sources.enabled.map(\.id)
        guard ids != started else { return }
        started = ids
        audio = settings.preferredAudio
        if let reference = title.sourceReference {
            await select(reference.module, title: title, sources: sources, settings: settings)
            return
        }
        var order = ids.filter { sources[$0]?.manifest.supportsLive != true }
        if let lastModule, let index = order.firstIndex(of: lastModule) { order.insert(order.remove(at: index), at: 0) }
        guard !order.isEmpty else {
            module = nil
            episodes = []
            return
        }
        isBusy = module == nil
        for id in order { availability[id] = .checking }
        await withTaskGroup(of: (String, String?, [SourceEpisode], Availability).self) { group in
            var next = 0
            func enqueue() {
                guard next < order.count, !Task.isCancelled else { return }
                let id = order[next]
                next += 1
                group.addTask { @MainActor in await Self.check(id, title, sources) }
            }
            for _ in 0..<3 { enqueue() }
            for await (id, ref, found, state) in group {
                availability[id] = state
                // Show the first source with episodes; a better-ranked one that
                // answers later only replaces it before the viewer has chosen.
                if !found.isEmpty, module == nil || (!userChose && rank(id, order) < rank(module!, order)) {
                    module = id
                    itemRef = ref
                    episodes = found
                    isBusy = false
                    fixAudio(settings)
                }
                enqueue()
            }
        }
        if module == nil { module = order.first }
        isBusy = false
    }

    @ObservationIgnored private var userChose = false
    private func rank(_ id: String, _ order: [String]) -> Int { order.firstIndex(of: id) ?? .max }

    private static func check(_ id: String, _ title: Title, _ sources: SourceManager) async -> (String, String?, [SourceEpisode], Availability) {
        do {
            let ref: String
            if let own = title.sourceReference, own.module == id { ref = own.ref } else {
                guard let binding = try await sources.match(title, in: id) else { return (id, nil, [], .missing) }
                ref = binding.ref
            }
            var episodes = try await sources.episodes(ref, in: id)
            #if DEBUG
            // Interface tests need a long show; the open films stand in for it.
            if ProcessInfo.processInfo.arguments.contains("-longshow"), let first = episodes.first {
                episodes = (1...366).map { SourceEpisode(ref: first.ref + "/\($0)", number: Double($0)) }
            }
            #endif
            return (id, ref, episodes, .found(sub: episodes.contains(where: \.hasSub), dub: episodes.contains(where: \.hasDub), count: episodes.count))
        } catch { return (id, nil, [], .failed(error.localizedDescription)) }
    }

    func select(_ id: String, title: Title, sources: SourceManager, settings: AppSettings) async {
        userChose = true
        module = id
        isBusy = true
        availability[id] = .checking
        let (_, ref, found, state) = await Self.check(id, title, sources)
        guard module == id else { return }
        availability[id] = state
        itemRef = ref
        episodes = found
        isBusy = false
        fixAudio(settings)
    }

    private func fixAudio(_ settings: AppSettings) {
        audio = settings.preferredAudio
        if !episodes.contains(where: { $0.offers(audio) }) { audio = episodes.contains(where: \.hasSub) ? .sub : .dub }
    }

    func play(_ episode: SourceEpisode, title: Title, model: AppModel) {
        guard let module, let itemRef else { return }
        model.play(title, episode, module: module, itemRef: itemRef, audio: episode.offers(audio) ? audio : (episode.hasSub ? .sub : .dub))
    }
}

struct EpisodeSection: View {
    let title: Title
    let picker: EpisodePicker
    let progress: [Double: WatchProgress]
    let next: SourceEpisode?
    let tint: Color
    @Binding var selecting: Bool
    @Binding var selected: Set<String>
    let findByHand: (InstalledModule) -> Void

    @State private var newestFirst = false
    @State private var range = 0
    @State private var hasBrowsed = false
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(SourceManager.self) private var sources
    private let span = 50

    private var canMap: Bool { picker.episodes.count > 14 }
    /// Long shows open as a map until the viewer chooses otherwise.
    private var showsMap: Bool { canMap && (settings.episodeLayout.map { $0 == "map" } ?? (picker.episodes.count > span)) }

    private var ordered: [SourceEpisode] { newestFirst ? picker.episodes.reversed() : picker.episodes }
    private var visible: [SourceEpisode] {
        guard ordered.count > span else { return ordered }
        return Array(ordered.dropFirst(range * span).prefix(span))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(title.format == "MOVIE" ? "Watch" : !Theme.isPremiere ? "Episodes" : picker.episodes.isEmpty ? "" : picker.episodes.count == 1 ? "1 episode" : "\(picker.episodes.count) episodes").font(.sectionTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                if picker.episodes.count > 1 {
                    if !showsMap {
                        Button { newestFirst.toggle(); hasBrowsed = true; range = 0 } label: { Image(systemName: "arrow.up.arrow.down").frame(width: 40, height: 40) }
                            .accessibilityLabel(newestFirst ? "Show oldest first" : "Show newest first")
                    }
                    if canMap {
                        Button { withAnimation(.easeOut(duration: 0.2)) { settings.episodeLayout = showsMap ? "list" : "map" } } label: {
                            Image(systemName: showsMap ? "list.bullet" : "square.grid.3x3.fill").frame(width: 40, height: 40)
                        }
                        .accessibilityLabel(showsMap ? "Show as a list" : "Show as a map").accessibilityIdentifier("episode-layout")
                    }
                    Button(selecting ? "Done" : "Select") { withAnimation { selecting.toggle() }; selected = [] }.font(.subheadline.weight(.bold))
                }
            }
            .foregroundStyle(Theme.text).padding(.horizontal, Theme.gutter)

            if sources.modules.isEmpty, sources.loaded, title.sourceReference == nil {
                Notice(symbol: "square.stack.3d.up", title: "No sources yet", message: "Add a source and its episodes appear here.", action: "Add a source") { model.open(.sources) }
            } else {
                sourceBar
                content
            }
        }
        .frame(maxWidth: 900).frame(maxWidth: .infinity, alignment: Theme.isPremiere ? .leading : .center)
        // Long shows open at the part the viewer has reached.
        .onChange(of: next?.ref, initial: true) { _, _ in if !hasBrowsed { showCurrentRange() } }
    }

    private func showCurrentRange() {
        guard let next, let index = ordered.firstIndex(where: { $0.ref == next.ref }) else { return }
        range = index / span
    }

    private var sourceBar: some View {
        HStack(spacing: 10) {
            if title.sourceReference == nil {
                Menu {
                    Section("Watch from") {
                        ForEach(sources.enabled.filter { !$0.manifest.supportsLive }) { module in
                            Button {
                                hasBrowsed = false
                                Task { await picker.select(module.id, title: title, sources: sources, settings: settings) }
                            } label: {
                                if picker.module == module.id { Label(module.name, systemImage: "checkmark") } else { Text(module.name) }
                                Text(standing(module))
                            }
                        }
                    }
                    if let current { Button("Find it by hand on \(current.name)", systemImage: "magnifyingglass") { findByHand(current) } }
                } label: { sourceLabel(current?.name ?? "Choose a source", opens: true) }
                .accessibilityLabel("Source: \(current?.name ?? "none"). Change source").accessibilityIdentifier("source-menu")
            } else { sourceLabel(current?.name ?? "Source", opens: false) }
            if picker.episodes.contains(where: \.hasDub), picker.episodes.contains(where: \.hasSub) {
                PillPicker(name: "Audio", options: AudioTrack.allCases.map { ($0, $0.label) }, selection: picker.audio) { picker.audio = $0; settings.preferredAudio = $0 }
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, Theme.gutter)
    }

    private var current: InstalledModule? { (picker.module ?? title.sourceReference?.module).flatMap { sources[$0] } }

    private func sourceLabel(_ name: String, opens: Bool) -> some View {
        HStack(spacing: 10) {
            if picker.isBusy { ProgressView().controlSize(.small).tint(tint) } else { Image(systemName: "square.stack.3d.up").foregroundStyle(Theme.link(tint)) }
            Text(name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if opens { Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(Theme.muted) }
        }
        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).padding(.horizontal, 16).frame(height: 46)
        .background(.white.opacity(0.1), in: Pill()).overlay { Pill().stroke(.white.opacity(0.12), lineWidth: 1) }.contentShape(Pill())
    }

    private func standing(_ module: InstalledModule) -> String {
        switch picker.availability[module.id] {
        case .checking: return "Checking"
        case .found(let sub, let dub, let count):
            return [count == 1 ? "1 episode" : "\(count) episodes", sub ? "Sub" : nil, dub ? "Dub" : nil].compactMap { $0 }.joined(separator: ", ")
        case .missing: return "Not found here"
        case .failed: return "Didn't answer"
        case nil: return "Not checked yet"
        }
    }

    @ViewBuilder private var content: some View {
        if picker.isBusy, picker.episodes.isEmpty {
            VStack(spacing: 12) { ForEach(0..<4, id: \.self) { _ in Shimmer().frame(height: 78).clipShape(RoundedRectangle(cornerRadius: Theme.corner)) } }
                .padding(.horizontal, Theme.gutter)
        } else if let message = picker.message {
            VStack(alignment: .leading, spacing: 12) {
                InlineProblem(message: message) {
                    if let id = picker.module { Task { await picker.select(id, title: title, sources: sources, settings: settings) } }
                }
                if let id = picker.module, let module = sources[id], !module.manifest.supportsLive, title.sourceReference == nil {
                    Button("Find it by hand on \(module.name)") { findByHand(module) }.font(.subheadline.weight(.bold))
                }
            }
            .padding(.horizontal, Theme.gutter)
        } else if showsMap {
            EpisodeMap(title: title, episodes: picker.episodes, audio: picker.audio, progress: progress, next: next, tint: tint, selecting: selecting, selected: $selected) {
                picker.play($0, title: title, model: model)
            } download: { episode in
                if let module = picker.module, let ref = picker.itemRef { model.download(title, [episode], module: module, itemRef: ref, audio: picker.audio) }
            }
            .id(picker.module)
        } else {
            if ordered.count > span {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(0..<((ordered.count + span - 1) / span), id: \.self) { index in
                            let slice = ordered.dropFirst(index * span).prefix(span)
                            Button { hasBrowsed = true; range = index } label: { Chip(text: "\(slice.first?.label ?? "")–\(slice.last?.label ?? "")", isOn: range == index) }.buttonStyle(PressStyle())
                        }
                    }
                }
                .contentMargins(.horizontal, Theme.gutter, for: .scrollContent).scrollIndicators(.hidden)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 330), spacing: 14)], spacing: 4) {
                ForEach(visible.map { model.guide.described(title, $0) }) { episode in
                    EpisodeRow(title: title, episode: episode, info: model.guide.info(title, episode.number), audio: picker.audio, progress: progress[episode.number], tint: tint, isNext: episode.ref == next?.ref, selecting: selecting,
                               isSelected: selected.contains(episode.ref)) {
                        if selecting { if selected.remove(episode.ref) == nil { selected.insert(episode.ref) } } else { picker.play(episode, title: title, model: model) }
                    } download: {
                        if let module = picker.module, let ref = picker.itemRef { model.download(title, [episode], module: module, itemRef: ref, audio: picker.audio) }
                    }
                }
            }
            .padding(.horizontal, 12)
            .task(id: visible.map(\.number)) { await model.guide.load(title, visible.map(\.number)) }
        }
    }
}

struct EpisodeRow: View {
    let title: Title
    let episode: SourceEpisode
    let info: EpisodeInfo?
    let audio: AudioTrack
    let progress: WatchProgress?
    let tint: Color
    let isNext: Bool
    let selecting: Bool
    let isSelected: Bool
    let open: () -> Void
    let download: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(DownloadManager.self) private var downloads

    private var isFiller: Bool { model.guide.isFiller(title, episode.number) }
    private var name: String {
        if title.format == "MOVIE" { return EpisodeInfo.realName(episode.title) ?? title.name }
        return EpisodeInfo.realName(episode.title) ?? "Episode \(episode.label)"
    }

    var body: some View {
        Group { if Theme.isPremiere { film } else { row } }
        .contextMenu {
            if !selecting {
                EpisodeActions(isStarted: !(progress?.watched ?? false) && (progress?.fraction ?? 0) > 0.01, record: downloads.record(titleKey: title.key, episode: episode.number),
                               play: open, download: download, delete: { downloads.remove($0) })
                Button(progress?.watched == true ? "Mark as not watched" : "Mark as watched", systemImage: progress?.watched == true ? "eye.slash" : "eye") {
                    Task { await model.setWatched(progress?.watched != true, title: title, episodes: [episode.number]) }
                }
            }
        } preview: { EpisodePreview(title: title, episode: episode, info: info, tint: tint) }

    }

    private var row: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 14) {
                    EpisodePicture(title: title, episode: episode, tint: tint)
                    .frame(width: 112, height: 66)
                    .overlay {
                        if progress?.watched == true {
                            Color.black.opacity(0.4)
                            Image(systemName: "checkmark").font(.caption2.weight(.heavy)).foregroundStyle(Theme.ink).frame(width: 20, height: 20).background(Theme.text, in: Circle())
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(6)
                        }
                    }
                    .clipShape(Theme.box(15))
                    .overlay { if isFiller { Theme.box(15).strokeBorder(Theme.filler, lineWidth: 2) } }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(progress?.watched == true ? Theme.muted : Theme.text).lineLimit(2).multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            if isFiller { Tag(text: "Filler", tint: Theme.filler) } else if model.guide.isRecap(title, episode.number) { Tag(text: "Recap") }
                            Text(status).font(.caption).foregroundStyle(Theme.muted)
                        }
                        if let progress, !progress.watched, progress.fraction > 0.01 { ProgressLine(value: progress.fraction, tint: tint).padding(.top, 3) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier("episode-\(episode.label)")
            if selecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(isSelected ? Theme.link(tint) : Theme.faint).accessibilityHidden(true)
            } else {
                DownloadBadge(record: downloads.record(titleKey: title.key, episode: episode.number), tint: tint, start: download)
            }
        }
        .padding(.vertical, 8).padding(.leading, 8)
        .background(.white.opacity(isNext && !selecting ? 0.1 : 0), in: Theme.box(23))
        .overlay(alignment: .bottom) { if Theme.isCinema, !isNext { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 8) } }
    }

    /// Premiere: a larger picture, the name with its number, and what happens below.
    private var film: some View {
        let isWatched = progress?.watched == true, isStarted = !isWatched && (progress?.fraction ?? 0) > 0.01
        let summary = info?.summary ?? episode.summary
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 13) {
                Button(action: open) {
                    HStack(spacing: 13) {
                        EpisodePicture(title: title, episode: episode, tint: tint).frame(width: 142, height: 80)
                            .overlay { if isWatched { Color.black.opacity(0.45) } }
                            .overlay {
                                Image(systemName: isWatched ? "checkmark" : "play.fill").font(.system(size: 12, weight: .heavy)).foregroundStyle(.white).offset(x: isWatched ? 0 : 1)
                                    .frame(width: 32, height: 32).background(.black.opacity(0.5), in: Circle()).overlay { Circle().stroke(.white, lineWidth: 1.3) }
                            }
                            .overlay(alignment: .bottom) { if isStarted { ProgressLine(value: progress?.fraction ?? 0, tint: tint).padding(.horizontal, 6).padding(.bottom, 5) } }
                            .clipShape(.rect(cornerRadius: 7, style: .continuous))
                            .overlay { if isFiller { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.filler, lineWidth: 2) } }
                        VStack(alignment: .leading, spacing: 5) {
                            Text(name).font(.system(size: 15, weight: .semibold)).foregroundStyle(isWatched ? Theme.muted : Theme.text).lineLimit(2).multilineTextAlignment(.leading)
                            HStack(spacing: 6) {
                                if isFiller { Tag(text: "Filler", tint: Theme.filler) } else if model.guide.isRecap(title, episode.number) { Tag(text: "Recap") }
                                Text(status).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle()).accessibilityIdentifier("episode-\(episode.label)")
                if selecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(isSelected ? Theme.link(tint) : Theme.faint).contentTransition(.symbolEffect(.replace)).frame(width: 40).accessibilityHidden(true)
                } else { DownloadBadge(record: downloads.record(titleKey: title.key, episode: episode.number), tint: tint, start: download) }
            }
            if let summary, !selecting { Text(summary).font(.footnote).foregroundStyle(Theme.muted).lineSpacing(1.5).lineLimit(3).multilineTextAlignment(.leading).padding(.trailing, 8) }
        }
        .padding(.leading, 8).padding(.vertical, 9)
        .background { if isNext, !selecting { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.07)) } }
    }

    private var status: String {
        var parts: [String] = []
        if title.format != "MOVIE", name != "Episode \(episode.label)" { parts.append("Episode \(episode.label)") }
        if let progress, !progress.watched, progress.duration > 0, progress.fraction > 0.01 {
            parts.append("\(max(1, Int((progress.duration - progress.position) / 60))) min left")
        } else {
            parts.append([episode.hasSub ? "Sub" : nil, episode.hasDub ? "Dub" : nil].compactMap { $0 }.joined(separator: " and "))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Play and Download, for the menu that opens when an episode is held. It gets
/// everything handed in, because a menu lives outside the page's environment.
struct EpisodeActions: View {
    let isStarted: Bool
    let record: DownloadRecord?
    let play: () -> Void
    let download: () -> Void
    let delete: (String) -> Void

    var body: some View {
        Button(isStarted ? "Continue" : "Play", systemImage: "play.fill", action: play)
        if let record {
            Button(record.state == .finished ? "Delete download" : "Cancel download", systemImage: record.state == .finished ? "trash" : "xmark.circle", role: .destructive) { delete(record.id) }
        } else { Button("Download", systemImage: "arrow.down.circle", action: download) }
    }
}

/// Holding an episode shows what it is about.
struct EpisodePreview: View {
    let title: Title
    let episode: SourceEpisode
    let info: EpisodeInfo?
    let tint: Color

    private var name: String { EpisodeInfo.realName(episode.title) ?? (title.format == "MOVIE" ? title.name : "Episode \(episode.label)") }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            EpisodePicture(title: title, episode: episode, tint: tint, numberSize: 60).frame(width: 330, height: 186)
            VStack(alignment: .leading, spacing: 6) {
                Text(name).font(.headline).foregroundStyle(Theme.text)
                let facts = [name == "Episode \(episode.label)" ? nil : "Episode \(episode.label)", aired].compactMap { $0 }.joined(separator: ", ")
                if !facts.isEmpty { Text(facts).font(.footnote).foregroundStyle(Theme.muted) }
                if let summary = info?.summary ?? episode.summary { Text(summary).font(.footnote).foregroundStyle(Theme.text.opacity(0.85)).lineLimit(8) }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .frame(width: 330, alignment: .leading).background(Theme.raised)
    }

    private var aired: String? {
        guard let text = info?.airDate, let date = try? Date(text, strategy: .iso8601.year().month().day()) else { return nil }
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.timeZone = .gmt
        return (date > .now ? "airs " : "aired ") + date.formatted(style)
    }
}

/// The episode's own picture, or the show's cover with the number on it.
struct EpisodePicture: View {
    let title: Title?
    let episode: SourceEpisode
    let tint: Color
    var numberSize: CGFloat = 27

    var body: some View {
        if let image = episode.image { Artwork(address: image) } else {
            ZStack {
                if let cover = title?.banner ?? title?.poster { Artwork(address: cover) } else { Theme.raised }
                LinearGradient(colors: [tint.opacity(0.35), .black.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Color.black.opacity(0.25)
                Text(episode.label).font(.system(size: numberSize, weight: .black).width(.compressed)).foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 5)
            }
        }
    }
}

struct DownloadBadge: View {
    let record: DownloadRecord?
    var tint = Theme.accent
    var idle = Theme.muted
    let start: () -> Void
    @Environment(DownloadManager.self) private var downloads

    var body: some View {
        Group {
            if let record {
                Menu {
                    switch record.state {
                    case .finished: Button("Delete download", systemImage: "trash", role: .destructive) { downloads.remove(record.id) }
                    case .paused, .failed:
                        Button(record.state == .failed ? "Try again" : "Resume", systemImage: "arrow.clockwise") { downloads.resume(record.id) }
                        Button("Cancel download", systemImage: "xmark", role: .destructive) { downloads.remove(record.id) }
                    default:
                        Button("Pause", systemImage: "pause") { downloads.pause(record.id) }
                        Button("Cancel download", systemImage: "xmark", role: .destructive) { downloads.remove(record.id) }
                    }
                } label: { icon(record).frame(width: 44, height: 44) }
                .accessibilityLabel(label(record))
            } else {
                Button(action: start) { Image(systemName: "arrow.down.to.line").font(.body.weight(.semibold)).foregroundStyle(idle).frame(width: 44, height: 44) }
                    .accessibilityLabel("Download")
            }
        }
    }

    @ViewBuilder private func icon(_ record: DownloadRecord) -> some View {
        switch record.state {
        case .finished: Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(Theme.link(tint))
        case .failed: Image(systemName: "exclamationmark.circle.fill").font(.title3).foregroundStyle(Theme.warning)
        case .paused: Image(systemName: "pause.circle").font(.title3).foregroundStyle(Theme.muted)
        default:
            ZStack {
                Circle().stroke(.white.opacity(0.24), lineWidth: 3)
                Circle().trim(from: 0, to: max(0.04, record.progress)).stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
            }
            .frame(width: 22, height: 22)
        }
    }

    private func label(_ record: DownloadRecord) -> String {
        switch record.state {
        case .finished: return "Downloaded"
        case .failed: return "Download failed"
        case .paused: return "Download paused"
        case .queued, .preparing: return "Waiting to download"
        case .downloading: return "Downloading, \(Int(record.progress * 100)) percent"
        }
    }
}

/// Lets the viewer point a source at the right entry when names differ.
struct MatchPicker: View {
    let title: Title
    let module: InstalledModule
    let choose: (SourceItem) -> Void
    @State private var query = ""
    @State private var items: [SourceItem] = []
    @State private var state = "Searching"
    @Environment(SourceManager.self) private var sources
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if items.isEmpty { Text(state).foregroundStyle(Theme.muted).listRowBackground(Color.clear) }
                ForEach(items) { item in
                    Button { choose(item); dismiss() } label: {
                        HStack(spacing: 14) {
                            Artwork(address: item.image).frame(width: 46, height: 68).clipShape(Theme.box(7))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title).font(.headline).foregroundStyle(Theme.text)
                                if let year = item.year { Text(String(year)).font(.caption).foregroundStyle(Theme.muted) }
                            }
                        }
                    }
                    .listRowBackground(Theme.raised)
                }
            }
            .page().navigationTitle("Find on \(module.name)").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Title on \(module.name)")
            .onSubmit(of: .search) { Task { await search() } }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task {
                query = title.name
                await search()
            }
        }
    }

    private func search() async {
        state = "Searching"
        items = []
        do {
            items = try await sources.search(query, in: module.id)
            state = "Nothing found. Try a shorter or alternative name."
        } catch { state = error.localizedDescription }
    }
}
