import LibraryCore
import SourceEngine
import SwiftUI

enum ShowSection: Hashable { case episodes, similar, about }

extension TitleView {
    var premierePage: some View {
        GeometryReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    hero(page.size, top: page.safeAreaInsets.top)
                    VStack(alignment: .leading, spacing: 16) {
                        mainButtons
                        if let summary = title.summary { story(summary) }
                        quickRow
                    }
                    .padding(.horizontal, Theme.gutter).frame(maxWidth: 760)
                    sectionBar
                    Group {
                        switch section {
                        case .episodes:
                            EpisodeSection(title: title, picker: picker, progress: progress, next: nextUp, tint: tint, selecting: $selecting, selected: $selected) { matching = $0 }
                        case .similar: similar
                        case .about: premiereAbout
                        }
                    }
                    .transition(.opacity)
                    if let problem { InlineProblem(message: problem) { Task { await loadDetails() } }.padding(.horizontal, Theme.gutter) }
                }
                .padding(.bottom, selecting ? 110 : 40)
                .frame(maxWidth: .infinity)
            }
            .ignoresSafeArea(edges: .top).scrollIndicators(.hidden)
        }
        .background { Ambient(poster: title.poster, dim: 0.5, reach: 0.8) }
    }

    /// The cover fills the top, stays behind while the page moves over it, and
    /// grows when it is pulled.
    private func hero(_ page: CGSize, top: CGFloat) -> some View {
        let height = isWide ? page.height * 0.55 : min(page.width * 1.22, (page.height + top) * 0.6)
        // A banner is a long strip: only a page that is wide itself shows enough of it.
        let takesBanner = isWide && page.width > page.height
        return ZStack(alignment: .bottomLeading) {
            Artwork(address: takesBanner ? (title.banner ?? title.poster) : (title.poster ?? title.banner)).frame(width: page.width, height: height)
                .overlay { LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.28)) }
                .mask { LinearGradient(stops: [.init(color: .black, location: 0.46), .init(color: .black.opacity(0.42), location: 0.74), .init(color: .clear, location: 0.98)], startPoint: .top, endPoint: .bottom) }
                .visualEffect { content, proxy in
                    let y = proxy.frame(in: .scrollView(axis: .vertical)).minY
                    return content.scaleEffect(1 + max(0, y) / max(1, proxy.size.height), anchor: .bottom).offset(y: y < 0 ? -y * 0.38 : 0)
                }
                .overlay(alignment: .topTrailing) { if let native = VerticalName.fitting(title.native) { VerticalName(text: native, size: 19).padding(.top, top + 10).padding(.trailing, 19) } }
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 12) {
                PosterTitle(name: title.name, scale: isWide ? 1.25 : 1)
                HStack(spacing: 10) {
                    if let score = title.score { Text("\(score)% rated").foregroundStyle(Theme.mark) }
                    ForEach([title.year.map(String.init), title.format == "MOVIE" ? title.minutes.map { "\($0) min" } : title.episodes.map { $0 == 1 ? "1 episode" : "\($0) episodes" }].compactMap { $0 }, id: \.self) { Text($0).foregroundStyle(Theme.muted) }
                    if let status = title.statusLabel, title.format != "MOVIE" {
                        Text(status).font(.caption2.weight(.bold)).foregroundStyle(Theme.muted).padding(.horizontal, 6).padding(.vertical, 2.5).overlay { RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.3), lineWidth: 1) }
                    }
                }
                .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                if let at = title.nextAirsAt, at > .now {
                    Text("Next episode airs \(at.formatted(.relative(presentation: .named)))").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                }
            }
            .padding(.horizontal, Theme.gutter).padding(.bottom, 2).frame(maxWidth: 760, alignment: .leading)
        }
    }

    // MARK: Buttons

    private var mainButtons: some View {
        VStack(spacing: 9) {
            if needsSource {
                Button { model.open(.sources) } label: { Label("Add a source", systemImage: "plus").frame(maxWidth: .infinity) }.buttonStyle(MainButtonStyle())
            } else {
                let started = nextUp.flatMap { progress[$0.number] }.map { !$0.watched && $0.fraction > 0.01 } ?? false
                Button(action: playMain) {
                    HStack(spacing: 9) {
                        if picker.isBusy, nextUp == nil { ProgressView().tint(.black) } else { Image(systemName: nextUp == nil ? "magnifyingglass" : "play.fill") }
                        Text(mainLabel).contentTransition(.numericText())
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(MainButtonStyle()).disabled(nextUp == nil).opacity(nextUp == nil ? 0.55 : 1).accessibilityIdentifier("play-main")
                if started, let next = nextUp, let state = progress[next.number] {
                    HStack(spacing: 12) {
                        ProgressLine(value: state.fraction, tint: Theme.accent)
                        Text("\(max(1, Int((state.duration - state.position) / 60))) min left").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                    }
                    .padding(.vertical, 3)
                }
                if let next = nextUp { saveButton(next) }
            }
        }
        .animation(.easeOut(duration: 0.25), value: nextUp?.ref)
    }

    private func saveButton(_ next: SourceEpisode) -> some View {
        let record = downloads.record(titleKey: title.key, episode: next.number), isMovie = title.format == "MOVIE"
        let what = isMovie || picker.episodes.count == 1 ? "" : " episode \(next.label)"
        let text: String, symbol: String
        switch record?.state {
        case nil: (text, symbol) = ("Download\(what)", "arrow.down.to.line")
        case .finished: (text, symbol) = ("Downloaded", "checkmark")
        case .failed: (text, symbol) = ("Download failed", "exclamationmark.triangle")
        case .paused: (text, symbol) = ("Download paused", "pause")
        default: (text, symbol) = ("Downloading \(Int((record?.progress ?? 0) * 100))%", "arrow.down.circle")
        }
        return Button {
            if record == nil, let module = picker.module, let ref = picker.itemRef { model.download(title, [next], module: module, itemRef: ref, audio: picker.audio) } else { model.open(.downloads) }
        } label: {
            HStack(spacing: 9) { Image(systemName: symbol).contentTransition(.symbolEffect(.replace)); Text(text).contentTransition(.numericText()) }
                .font(.headline).foregroundStyle(Theme.text).frame(maxWidth: .infinity).frame(height: 49)
                .background(alignment: .leading) {
                    GeometryReader { proxy in
                        Rectangle().fill(.white.opacity(0.12))
                        if let record, record.state == .downloading { Rectangle().fill(.white.opacity(0.14)).frame(width: proxy.size.width * record.progress) }
                    }
                }
                .clipShape(.rect(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressStyle()).sensoryFeedback(.success, trigger: record?.state == .finished)
    }

    private var quickRow: some View {
        HStack(spacing: 0) {
            quick(inWatchlist ? "checkmark" : "plus", "My list", inWatchlist ? "Remove from watchlist" : "Add to watchlist", isOn: inWatchlist) { Task { inWatchlist = await model.toggle(.watchlist, title) } }
            quick(isFavorite ? "heart.fill" : "heart", "Favorite", isFavorite ? "Remove from favorites" : "Add to favorites", isOn: isFavorite) { Task { isFavorite = await model.toggle(.favorites, title) } }
            if let id = title.catalogueId, let link = URL(string: "https://kitsu.app/anime/\(id)") {
                ShareLink(item: link, subject: Text(title.name), message: Text(title.name)) { quickLabel("square.and.arrow.up", "Share", isOn: false) }.accessibilityLabel("Share")
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(PressStyle()).sensoryFeedback(.success, trigger: inWatchlist).sensoryFeedback(.success, trigger: isFavorite)
    }

    private func quick(_ symbol: String, _ name: String, _ label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { quickLabel(symbol, name, isOn: isOn) }.accessibilityLabel(label).accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func quickLabel(_ symbol: String, _ name: String, isOn: Bool) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 22, weight: .medium)).foregroundStyle(isOn ? Theme.mark : Theme.text).contentTransition(.symbolEffect(.replace)).symbolEffect(.bounce, value: isOn).frame(height: 26)
            Text(name).font(.caption.weight(.medium)).foregroundStyle(Theme.muted)
        }
        .frame(width: 86, height: 54).contentShape(Rectangle())
    }

    // MARK: Sections

    private var sections: [(ShowSection, String)] {
        [(.episodes, title.format == "MOVIE" ? "Watch" : "Episodes"), (.similar, "More like this"), (.about, "About")]
    }

    private var sectionBar: some View {
        SectionBar(sections: sections, selection: section) { next in withAnimation(.easeInOut(duration: 0.25)) { section = next; selecting = false; selected = [] } }
    }

    @ViewBuilder private var similar: some View {
        if let details, !(details.relations.isEmpty && details.recommendations.isEmpty) {
            VStack(alignment: .leading, spacing: 24) {
                if !details.relations.isEmpty {
                    FilmRow(name: "In the same story") {
                        ForEach(details.relations) { entry in
                            FilmCard(title: entry.title, row: "related", caption: entry.relation.replacingOccurrences(of: "_", with: " ").capitalized).settlesIntoRow()
                        }
                    }
                }
                if !details.recommendations.isEmpty {
                    VStack(alignment: .leading, spacing: 11) {
                    RowHeader(name: "You may also like")
                    PosterGrid(items: details.recommendations) { FilmCard(title: $0, row: "similar", width: nil) }
                    }
                }
            }
        } else if details == nil, problem == nil, title.catalogueId != nil { FilmRowSkeleton() } else {
            Notice(symbol: "sparkles.tv", title: "Nothing alike yet", message: "The catalogue doesn't list related shows for this one.")
        }
    }

    private var premiereAbout: some View {
        let names = [("Japanese", title.native), ("Romaji", title.romaji)].compactMap { pair in pair.1.map { (pair.0, $0) } }.filter { $0.1 != title.name }
        let facts: [(String, String)] = [("Format", title.formatLabel), ("Status", title.statusLabel), ("Year", title.year.map(String.init)), ("Episodes", title.episodes.map(String.init)), ("Length", title.minutes.map { "\($0) min" })]
            .compactMap { pair in pair.1.map { (pair.0, $0) } }
        return VStack(alignment: .leading, spacing: 18) {
            if !title.genres.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(title.genres, id: \.self) { genre in
                            Button { model.open(.browse(name: genre, BrowseFilter(genres: [genre]))) } label: { Chip(text: genre) }.buttonStyle(PressStyle())
                        }
                    }
                }
                .contentMargins(.horizontal, Theme.gutter, for: .scrollContent).scrollIndicators(.hidden)
            }
            VStack(spacing: 0) {
                ForEach(names + facts, id: \.0) { name, value in
                    HStack(alignment: .firstTextBaseline) {
                        Text(name).foregroundStyle(Theme.muted)
                        Spacer(minLength: 24)
                        Text(value).fontWeight(.semibold).multilineTextAlignment(.trailing)
                    }
                    .font(.subheadline).padding(.vertical, 12).overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
                }
            }
            .padding(.horizontal, Theme.gutter)
        }
        .frame(maxWidth: 760, alignment: .leading)
    }
}

/// Names in a row under a line; a red cut slides to the open one.
struct SectionBar<Value: Hashable>: View {
    let sections: [(Value, String)]
    let selection: Value
    let choose: (Value) -> Void
    @Namespace private var space

    var body: some View {
        HStack(spacing: 24) {
            ForEach(sections, id: \.0) { value, name in
                let isOn = value == selection
                Button { choose(value) } label: {
                    Text(name).font(.system(size: 16, weight: .bold)).foregroundStyle(isOn ? Theme.text : Theme.muted).frame(height: 46).contentShape(Rectangle())
                        .overlay(alignment: .top) { if isOn { SlantedBar().fill(Theme.accent).frame(height: 5).offset(y: -2.5).matchedGeometryEffect(id: "cut", in: space) } }
                }
                .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1).allowsHitTesting(false) }
        .padding(.horizontal, Theme.gutter).sensoryFeedback(.selection, trigger: selection)
    }
}
