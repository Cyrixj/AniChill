import LibraryCore
import MediaCore
import SourceEngine
import SwiftUI

/// Everything about one title: artwork, facts, sources and episodes.
struct TitleView: View {
    @State private var title: Title
    @State private var details: TitleDetails?
    @State private var problem: String?
    @State private var inWatchlist = false
    @State private var isFavorite = false
    @State private var progress: [Double: WatchProgress] = [:]
    @State private var showsSummary = false
    @State private var picker = EpisodePicker()
    @State private var matching: InstalledModule?
    @State private var selecting = false
    @State private var selected: Set<String> = []

    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(SourceManager.self) private var sources
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.ground) private var ground

    init(title: Title) { _title = State(initialValue: title) }

    private var tint: Color { Color(artwork: title.accent) ?? Theme.accent }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                VStack(alignment: .leading, spacing: 26) {
                    actions
                    if let summary = title.summary { story(summary) }
                    facts
                }
                .padding(.horizontal, Theme.gutter)
                EpisodeSection(title: title, picker: picker, progress: progress, tint: tint, selecting: $selecting, selected: $selected) { matching = $0 }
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
        .page()
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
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
        .task(id: title.poster) { await findAccent() }
        .task(id: model.libraryVersion) { await loadLibrary() }
        .task(id: sources.enabled.map(\.id)) {
            guard sources.loaded else { return }
            await picker.start(title: title, sources: sources, settings: settings, lastModule: progress.values.max { $0.updatedAt < $1.updatedAt }?.moduleId)
        }
    }

    // MARK: Header

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            Artwork(address: title.banner ?? title.poster)
                .containerRelativeFrame(.vertical) { height, _ in min(sizeClass == .regular ? 460 : 400, height * 0.5) }
                .overlay {
                    LinearGradient(stops: [.init(color: .black.opacity(0.4), location: 0), .init(color: .clear, location: 0.3),
                                           .init(color: ground.opacity(0.85), location: 0.82), .init(color: ground, location: 1)], startPoint: .top, endPoint: .bottom)
                }
                .overlay { tint.opacity(0.08).blendMode(.plusLighter) }
                .clipped()
            HStack(alignment: .bottom, spacing: 18) {
                Artwork(address: title.poster).frame(width: sizeClass == .regular ? 160 : 112, height: sizeClass == .regular ? 240 : 168)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.corner)).shadow(color: .black.opacity(0.5), radius: 18, y: 8)
                VStack(alignment: .leading, spacing: 8) {
                    Text(title.name).font(.display(sizeClass == .regular ? 38 : 25)).lineLimit(4).minimumScaleFactor(0.6)
                        .accessibilityAddTraits(.isHeader)
                    if let other = title.romaji ?? title.native, other != title.name { Text(other).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(2) }
                    HStack(spacing: 6) {
                        if let score = title.score { Tag(text: "★ \(score)%", tint: tint) }
                        if let status = title.statusLabel { Tag(text: status) }
                    }
                }
            }
            .padding(.horizontal, Theme.gutter)
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button(action: playMain) {
                Label(mainLabel, systemImage: "play.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(MainButtonStyle(tint: tint)).disabled(nextUp == nil).opacity(nextUp == nil ? 0.45 : 1)
            .accessibilityIdentifier("play-main")
            RoundIconButton(symbol: inWatchlist ? "checkmark" : "plus", label: inWatchlist ? "Remove from watchlist" : "Add to watchlist", isOn: inWatchlist) {
                Task { inWatchlist = await model.toggle(.watchlist, title) }
            }
            RoundIconButton(symbol: isFavorite ? "heart.fill" : "heart", label: isFavorite ? "Remove from favorites" : "Add to favorites", isOn: isFavorite) {
                Task { isFavorite = await model.toggle(.favorites, title) }
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
        .sensoryFeedback(.success, trigger: inWatchlist)
    }

    /// The unfinished episode, or the first one not seen yet.
    private var nextUp: SourceEpisode? {
        let episodes = picker.episodes
        if let latest = progress.values.max(by: { $0.updatedAt < $1.updatedAt }) {
            if !latest.watched, let same = episodes.first(where: { $0.number == latest.episode }) { return same }
            if let following = episodes.first(where: { $0.number > latest.episode && progress[$0.number]?.watched != true }) { return following }
        }
        return episodes.first { progress[$0.number]?.watched != true } ?? episodes.first
    }

    private var mainLabel: String {
        guard let next = nextUp else { return picker.isBusy ? "Finding episodes" : "Not available yet" }
        let started = (progress[next.number]?.fraction ?? 0) > 0.01
        if title.format == "MOVIE" || picker.episodes.count == 1 { return started ? "Continue" : "Watch" }
        return (started ? "Continue episode " : "Watch episode ") + next.label
    }

    private func playMain() {
        guard let next = nextUp else { return }
        picker.play(next, title: title, model: model)
    }

    private func story(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(summary).font(.body).foregroundStyle(Theme.text.opacity(0.88)).lineSpacing(3).lineLimit(showsSummary ? nil : 4)
            if summary.count > 180 {
                Button(showsSummary ? "Less" : "More") { withAnimation { showsSummary.toggle() } }.font(.subheadline.weight(.bold)).foregroundStyle(tint)
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 14) {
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
            Text(factLine).font(.subheadline).foregroundStyle(Theme.muted)
            if let at = title.nextAirsAt, at > .now {
                Label("Next episode airs \(at.formatted(.relative(presentation: .named)))", systemImage: "calendar").font(.subheadline.weight(.semibold)).foregroundStyle(tint)
            }
        }
    }

    private var factLine: String {
        [title.formatLabel, title.year.map(String.init), title.episodes.map { $0 == 1 ? "1 episode" : "\($0) episodes" }, title.minutes.map { "\($0) min" }]
            .compactMap { $0 }.joined(separator: "  ·  ")
    }

    private func related(_ relations: [RelatedTitle]) -> some View {
        Shelf(name: "Related") {
            ForEach(relations) { entry in
                PosterCard(title: entry.title, caption: entry.relation.replacingOccurrences(of: "_", with: " ").capitalized, width: 132)
            }
        }
    }

    private var selectionBar: some View {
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

    private var chosen: [SourceEpisode] { picker.episodes.filter { selected.contains($0.ref) } }

    private func mark(_ watched: Bool) {
        let numbers = chosen.map(\.number)
        Task { await model.setWatched(watched, title: title, episodes: numbers) }
        withAnimation { selecting = false }
        selected = []
    }

    private func download() {
        if let module = picker.module, let ref = picker.itemRef { model.download(title, chosen, module: module, itemRef: ref, audio: picker.audio) }
        withAnimation { selecting = false }
        selected = []
    }

    // MARK: Loading

    private func loadDetails() async {
        guard details == nil else { return }
        if let id = title.catalogueId {
            do {
                let loaded = try await model.metadata.details(id)
                withAnimation(.easeOut(duration: 0.3)) {
                    details = loaded
                    let accent = title.accent
                    title = loaded.title
                    title.accent = accent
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

    /// Borrows the page's colour from the poster.
    private func findAccent() async {
        guard title.accent == nil, let poster = title.poster.flatMap(URL.init(string:)), let accent = await ImageLoader.shared.accent(poster) else { return }
        withAnimation(.easeOut(duration: 0.4)) { title.accent = accent }
    }

    private func loadLibrary() async {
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
            let episodes = try await sources.episodes(ref, in: id)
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

private struct EpisodeSection: View {
    let title: Title
    let picker: EpisodePicker
    let progress: [Double: WatchProgress]
    let tint: Color
    @Binding var selecting: Bool
    @Binding var selected: Set<String>
    let findByHand: (InstalledModule) -> Void

    @State private var newestFirst = false
    @State private var range = 0
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(SourceManager.self) private var sources
    private let span = 50

    private var ordered: [SourceEpisode] { newestFirst ? picker.episodes.reversed() : picker.episodes }
    private var visible: [SourceEpisode] {
        guard ordered.count > span else { return ordered }
        return Array(ordered.dropFirst(range * span).prefix(span))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(title.format == "MOVIE" ? "Watch" : "Episodes").font(.sectionTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                if picker.episodes.count > 1 {
                    Button { newestFirst.toggle(); range = 0 } label: { Image(systemName: "arrow.up.arrow.down").frame(width: 40, height: 40) }
                        .accessibilityLabel(newestFirst ? "Show oldest first" : "Show newest first")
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
    }

    private var sourceBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if title.sourceReference == nil {
                    ForEach(sources.enabled.filter { !$0.manifest.supportsLive }) { module in
                        Button { Task { range = 0; await picker.select(module.id, title: title, sources: sources, settings: settings) } } label: { sourceChip(module) }
                            .buttonStyle(PressStyle())
                            .contextMenu { Button("Find by hand", systemImage: "magnifyingglass") { findByHand(module) } }
                    }
                }
                if picker.episodes.contains(where: \.hasDub), picker.episodes.contains(where: \.hasSub) {
                    Picker("Audio", selection: Binding { picker.audio } set: { picker.audio = $0; settings.preferredAudio = $0 }) {
                        ForEach(AudioTrack.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented).frame(width: 130)
                }
            }
        }
        .contentMargins(.horizontal, Theme.gutter, for: .scrollContent).scrollIndicators(.hidden)
    }

    private func sourceChip(_ module: InstalledModule) -> some View {
        let isOn = picker.module == module.id
        return HStack(spacing: 7) {
            switch picker.availability[module.id] {
            case .checking: ProgressView().controlSize(.mini).tint(isOn ? .black : Theme.muted)
            case .found(_, _, let count) where count > 0: Circle().fill(isOn ? Color.black : Theme.accent).frame(width: 7, height: 7)
            case .failed: Image(systemName: "exclamationmark").font(.caption2.weight(.black)).foregroundStyle(isOn ? .black : Theme.warning)
            default: Circle().stroke(isOn ? Color.black : Theme.faint, lineWidth: 1.5).frame(width: 7, height: 7)
            }
            Text(module.name).font(.subheadline.weight(.semibold))
            if case .found(let sub, let dub, let count) = picker.availability[module.id], count > 0 {
                Text([sub ? "Sub" : nil, dub ? "Dub" : nil].compactMap { $0 }.joined(separator: "/")).font(.caption2.weight(.semibold)).opacity(0.65)
            }
        }
        .foregroundStyle(isOn ? .black : Theme.text).padding(.horizontal, 14).frame(minHeight: 38)
        .background(isOn ? tint : Theme.lifted, in: Capsule())
        .accessibilityElement(children: .combine).accessibilityAddTraits(isOn ? .isSelected : [])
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
                if let id = picker.module, let module = sources[id], title.sourceReference == nil {
                    Button("Find it by hand on \(module.name)") { findByHand(module) }.font(.subheadline.weight(.bold))
                }
            }
            .padding(.horizontal, Theme.gutter)
        } else {
            if ordered.count > span {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(0..<((ordered.count + span - 1) / span), id: \.self) { index in
                            let slice = ordered.dropFirst(index * span).prefix(span)
                            Button { range = index } label: { Chip(text: "\(slice.first?.label ?? "")–\(slice.last?.label ?? "")", isOn: range == index) }.buttonStyle(PressStyle())
                        }
                    }
                }
                .contentMargins(.horizontal, Theme.gutter, for: .scrollContent).scrollIndicators(.hidden)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 330), spacing: 14)], spacing: 4) {
                ForEach(visible) { episode in
                    EpisodeRow(title: title, episode: episode, audio: picker.audio, progress: progress[episode.number], tint: tint, selecting: selecting,
                               isSelected: selected.contains(episode.ref)) {
                        if selecting { if selected.remove(episode.ref) == nil { selected.insert(episode.ref) } } else { picker.play(episode, title: title, model: model) }
                    } download: {
                        if let module = picker.module, let ref = picker.itemRef { model.download(title, [episode], module: module, itemRef: ref, audio: picker.audio) }
                    }
                }
            }
            .padding(.horizontal, Theme.gutter)
        }
    }
}

private struct EpisodeRow: View {
    let title: Title
    let episode: SourceEpisode
    let audio: AudioTrack
    let progress: WatchProgress?
    let tint: Color
    let selecting: Bool
    let isSelected: Bool
    let open: () -> Void
    let download: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(DownloadManager.self) private var downloads

    private var name: String {
        if let name = episode.title, !name.isEmpty, name.lowercased() != "episode \(episode.label)" { return name }
        return title.format == "MOVIE" ? title.name : "Episode \(episode.label)"
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 14) {
                    ZStack {
                        if let image = episode.image { Artwork(address: image) } else {
                            LinearGradient(colors: [tint.opacity(0.28), Theme.raised], startPoint: .topLeading, endPoint: .bottomTrailing)
                            Text(episode.label).font(.system(size: 27, weight: .black).width(.compressed)).foregroundStyle(Theme.text.opacity(0.85))
                        }
                    }
                    .frame(width: 116, height: 66)
                    .overlay(alignment: .bottom) {
                        if let progress, !progress.watched, progress.fraction > 0.01 { ProgressLine(value: progress.fraction, tint: tint).padding(6) }
                    }
                    .overlay {
                        if progress?.watched == true {
                            Color.black.opacity(0.5)
                            Image(systemName: "checkmark").font(.headline.weight(.bold)).foregroundStyle(.white)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(progress?.watched == true ? Theme.muted : Theme.text).lineLimit(2).multilineTextAlignment(.leading)
                        Text(status).font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier("episode-\(episode.label)")
            if selecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(isSelected ? tint : Theme.faint).accessibilityHidden(true)
            } else {
                DownloadBadge(record: downloads.record(titleKey: title.key, episode: episode.number), tint: tint, start: download)
            }
        }
        .padding(.vertical, 8)
        .contextMenu {
            Button(progress?.watched == true ? "Mark as not watched" : "Mark as watched", systemImage: progress?.watched == true ? "eye.slash" : "eye") {
                Task { await model.setWatched(progress?.watched != true, title: title, episodes: [episode.number]) }
            }
            Button("Download", systemImage: "arrow.down.circle", action: download)
        }
    }

    private var status: String {
        var parts: [String] = []
        if title.format != "MOVIE", name != "Episode \(episode.label)" { parts.append("Episode \(episode.label)") }
        if let progress, !progress.watched, progress.duration > 0, progress.fraction > 0.01 {
            parts.append("\(max(1, Int((progress.duration - progress.position) / 60))) min left")
        } else {
            parts.append([episode.hasSub ? "Sub" : nil, episode.hasDub ? "Dub" : nil].compactMap { $0 }.joined(separator: " & "))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct DownloadBadge: View {
    let record: DownloadRecord?
    var tint = Theme.accent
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
                Button(action: start) { Image(systemName: "arrow.down.circle").font(.title3).foregroundStyle(Theme.muted).frame(width: 44, height: 44) }
                    .accessibilityLabel("Download")
            }
        }
    }

    @ViewBuilder private func icon(_ record: DownloadRecord) -> some View {
        switch record.state {
        case .finished: Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(tint)
        case .failed: Image(systemName: "exclamationmark.circle.fill").font(.title3).foregroundStyle(Theme.warning)
        case .paused: Image(systemName: "pause.circle").font(.title3).foregroundStyle(Theme.muted)
        default:
            ZStack {
                Circle().stroke(Theme.lifted, lineWidth: 3)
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
                            Artwork(address: item.image).frame(width: 46, height: 68).clipShape(RoundedRectangle(cornerRadius: 7))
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
