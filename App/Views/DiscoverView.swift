import LibraryCore
import SwiftUI

struct DiscoverView: View {
    @State private var filter = BrowseFilter()
    @Environment(SourceManager.self) private var sources
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 12) {
                    NavigationLink(value: Route.schedule) { tile("Schedule", "What airs this week", "calendar") }.buttonStyle(PressStyle())
                    NavigationLink(value: Route.sources) {
                        tile("Sources", sources.enabled.isEmpty ? "Add one" : sources.enabled.count == 1 ? "1 active" : "\(sources.enabled.count) active", "square.stack.3d.up.fill")
                    }
                    .buttonStyle(PressStyle()).accessibilityIdentifier("open-sources")
                }
                .padding(.horizontal, Theme.gutter)
                let browsable = sources.enabled.filter { $0.manifest.supportsDiscovery || $0.manifest.supportsLive }
                if !browsable.isEmpty {
                    Shelf(name: "Browse a source") {
                        ForEach(browsable) { module in
                            NavigationLink(value: Route.source(module.id)) {
                                HStack(spacing: 12) {
                                    ModuleIcon(address: module.iconUrl, name: module.name, size: 40)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(module.name).font(.subheadline.weight(.semibold))
                                        Text(module.manifest.supportsLive ? "Live channels" : "Shelves").font(.caption).foregroundStyle(Theme.muted)
                                    }
                                }
                                .foregroundStyle(Theme.text).padding(12).padding(.trailing, 8).background(Theme.raised, in: RoundedRectangle(cornerRadius: 16))
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                }
                FilterBar(filter: $filter)
                BrowseResults(filter: filter)
            }
            .padding(.vertical, 12)
        }
        .page().navigationTitle("Discover")
    }

    private func tile(_ name: String, _ detail: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Theme.accent).frame(height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline).foregroundStyle(Theme.text)
                Text(detail).font(.caption).foregroundStyle(Theme.muted)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Theme.raised, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct FilterBar: View {
    @Binding var filter: BrowseFilter
    private static let formats = [("TV", "Series"), ("movie", "Movies"), ("OVA", "OVA"), ("ONA", "ONA"), ("special", "Specials")]
    private static let states = [("RELEASING", "Airing"), ("FINISHED", "Finished"), ("NOT_YET_RELEASED", "Upcoming")]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                menu(filter.sort.label, isOn: false, symbol: "arrow.up.arrow.down") {
                    Picker("Sort", selection: $filter.sort) { ForEach(BrowseSort.allCases) { Text($0.label).tag($0) } }
                }
                menu(filter.genres.isEmpty ? "Genre" : filter.genres.joined(separator: ", "), isOn: !filter.genres.isEmpty) {
                    ForEach(CatalogueClient.genres, id: \.self) { genre in
                        Button { toggle(genre) } label: { if filter.genres.contains(genre) { Label(genre, systemImage: "checkmark") } else { Text(genre) } }
                    }
                }
                menu(filter.year.map(String.init) ?? "Year", isOn: filter.year != nil) {
                    Button("Any year") { filter.year = nil }
                    ForEach(Array(stride(from: Calendar.current.component(.year, from: .now) + 1, through: 1970, by: -1)), id: \.self) { year in
                        Button(String(year)) { filter.year = year }
                    }
                }
                menu(Self.formats.first { $0.0 == filter.format }?.1 ?? "Format", isOn: filter.format != nil) {
                    Button("Any format") { filter.format = nil }
                    ForEach(Self.formats, id: \.0) { item in Button(item.1) { filter.format = item.0 } }
                }
                menu(Self.states.first { $0.0 == filter.status }?.1 ?? "Status", isOn: filter.status != nil) {
                    Button("Any status") { filter.status = nil }
                    ForEach(Self.states, id: \.0) { item in Button(item.1) { filter.status = item.0 } }
                }
                if filter.isNarrowed {
                    Button("Clear") { filter = BrowseFilter(query: filter.query, sort: filter.sort) }.font(.subheadline.weight(.bold)).padding(.horizontal, 8)
                }
            }
        }
        .contentMargins(.horizontal, Theme.gutter, for: .scrollContent).scrollIndicators(.hidden)
    }

    private func toggle(_ genre: String) {
        if let index = filter.genres.firstIndex(of: genre) { filter.genres.remove(at: index) } else { filter.genres.append(genre) }
    }

    private func menu(_ name: String, isOn: Bool, symbol: String = "chevron.down", @ViewBuilder content: () -> some View) -> some View {
        Menu(content: content) { Chip(text: name, isOn: isOn, symbol: symbol) }
    }
}

/// Endless grid for a filter; reloads when the filter changes.
struct BrowseResults: View {
    let filter: BrowseFilter
    @State private var titles: [Title] = []
    @State private var page = 0
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var problem: String?
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 20) {
            if titles.isEmpty, problem == nil, hasMore {
                PosterGrid(items: (0..<12).map { Placeholder(id: $0) }) { _ in Shimmer().aspectRatio(2 / 3, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: Theme.corner)) }
            }
            PosterGrid(items: titles) { title in
                PosterCard(title: title).onAppear { if title.id == titles.suffix(8).first?.id { Task { await more() } } }
            }
            if let problem { InlineProblem(message: problem) { Task { await more() } }.padding(.horizontal, Theme.gutter) }
            if titles.isEmpty, !hasMore { Notice(symbol: "binoculars", title: "Nothing matches", message: "Remove a filter or two and try again.") }
            if isLoading, !titles.isEmpty { ProgressView().padding() }
        }
        .task(id: filter) {
            titles = []
            page = 0
            hasMore = true
            isLoading = false
            await more()
        }
    }

    private struct Placeholder: Identifiable { let id: Int }

    private func more() async {
        guard hasMore, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let wanted = filter
        do {
            let next = try await model.metadata.browse(wanted, page: page + 1)
            guard wanted == filter, !Task.isCancelled else { return }
            let known = Set(titles.map(\.key))
            withAnimation(.easeOut(duration: 0.25)) { titles += next.titles.filter { !known.contains($0.key) } }
            page = next.page
            hasMore = next.hasMore
            problem = nil
        } catch is CancellationError {} catch { problem = error.localizedDescription }
    }
}

struct BrowseView: View {
    let name: String
    @State var filter: BrowseFilter
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                FilterBar(filter: $filter)
                BrowseResults(filter: filter)
            }
            .padding(.vertical, 12)
        }
        .page().navigationTitle(name).navigationBarTitleDisplayMode(.large)
    }
}

struct ShelfPage: View {
    let name: String
    let titles: [Title]
    var body: some View {
        ScrollView { PosterGrid(items: titles) { PosterCard(title: $0) }.padding(.vertical, 12) }.page().navigationTitle(name)
    }
}

struct ScheduleView: View {
    @State private var day = Calendar.current.startOfDay(for: .now)
    @State private var episodes: [AiringEpisode] = []
    @State private var isLoading = true
    @State private var problem: String?
    @Environment(AppModel.self) private var model

    private var days: [Date] { (0...6).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: Calendar.current.startOfDay(for: .now)) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(days, id: \.self) { date in
                                Button { day = date } label: {
                                    VStack(spacing: 3) {
                                        Text(date.formatted(.dateTime.weekday(.abbreviated))).font(.caption.weight(.semibold))
                                        Text(date.formatted(.dateTime.day())).font(.title3.weight(.bold))
                                    }
                                    .foregroundStyle(day == date ? Color.black : Theme.text).frame(width: 54, height: 62)
                                    .background(day == date ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 14))
                                }
                                .buttonStyle(PressStyle()).id(date)
                            }
                        }
                    }
                    .contentMargins(.horizontal, Theme.gutter, for: .scrollContent).scrollIndicators(.hidden)
                    .onAppear { proxy.scrollTo(day, anchor: .center) }
                }
                if let problem { InlineProblem(message: problem) { Task { await load() } }.padding(.horizontal, Theme.gutter) }
                if isLoading { ProgressView().frame(maxWidth: .infinity).padding(40) } else if episodes.isEmpty, problem == nil {
                    Notice(symbol: "moon.zzz", title: "A quiet day", message: "No broadcasts are listed for this day.")
                }
                LazyVStack(spacing: 4) {
                    ForEach(episodes) { episode in
                        NavigationLink(value: Route.title(episode.title)) {
                            HStack(spacing: 14) {
                                Text(episode.airsAt.formatted(date: .omitted, time: .shortened)).font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(episode.airsAt < .now ? Theme.accent : Theme.muted).frame(width: 74, alignment: .leading)
                                Artwork(address: episode.title.poster).frame(width: 46, height: 66).clipShape(RoundedRectangle(cornerRadius: 7))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(episode.title.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(2).multilineTextAlignment(.leading)
                                    Text(episode.title.genres.prefix(3).joined(separator: " · ")).font(.caption).foregroundStyle(Theme.muted)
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
            .padding(.vertical, 12)
        }
        .page().navigationTitle("Schedule")
        .task(id: day) { await load() }
    }

    private func load() async {
        isLoading = true
        episodes = []
        do {
            let found = try await model.metadata.upcomingEpisodes()
            guard !Task.isCancelled else { return }
            episodes = found.filter { Calendar.current.isDate($0.airsAt, inSameDayAs: day) }
            problem = nil
        } catch is CancellationError { return } catch { problem = error.localizedDescription }
        isLoading = false
    }
}
