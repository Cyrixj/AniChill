import LibraryCore
import SwiftUI

struct PosterCard: View {
    let title: Title
    var caption: String?
    var rank: Int?
    var width: CGFloat?

    var body: some View {
        if Theme.isPremiere { FilmCard(title: title, row: "wall", width: width, caption: caption.map { "\(title.name), \($0)" }) } else { classic }
    }

    private var classic: some View {
        NavigationLink(value: Route.title(title)) {
            VStack(alignment: .leading, spacing: 8) {
                Artwork(address: title.poster)
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.corner))
                    .overlay(alignment: .bottomLeading) {
                        if let rank {
                            Text("\(rank)").font(.system(size: 60, weight: .black).width(.compressed)).foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.7), radius: 8, y: 2).padding(.leading, 8).padding(.bottom, -4)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if let score = title.score, rank == nil {
                            Text("\(score)%").font(.caption2.weight(.bold)).foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 3).background(.black.opacity(0.62), in: Pill()).padding(7)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(2).multilineTextAlignment(.leading)
                    Text(caption ?? [title.year.map(String.init), title.formatLabel].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            .frame(width: width)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title.name, caption, title.score.map { "rated \($0) percent" }].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }
}

struct Shelf<Content: View>: View {
    let name: String
    var route: Route?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.isPremiere ? 11 : 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.sectionTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                if let route {
                    NavigationLink(value: route) {
                        HStack(spacing: 3) { Text("All"); Image(systemName: "chevron.right").font(.caption.weight(.bold)) }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted).padding(.vertical, 6)
                    }
                    .accessibilityLabel("See all, \(name)")
                }
            }
            .padding(.horizontal, Theme.gutter)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) { content }.scrollTargetLayout()
            }
            .contentMargins(.horizontal, Theme.gutter, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
        }
    }
}

struct PosterShelf: View {
    let name: String
    let titles: [Title]
    var ranked = false
    var route: Route?
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if !titles.isEmpty {
            Shelf(name: name, route: route ?? .shelf(name: name, titles)) {
                ForEach(Array(titles.enumerated()), id: \.element.id) { index, title in
                    PosterCard(title: title, rank: ranked && index < 10 ? index + 1 : nil, width: sizeClass == .regular ? 164 : 132)
                }
            }
        }
    }
}

struct ShelfSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Theme.box(5).fill(Theme.raised).frame(width: 150, height: 20).padding(.horizontal, Theme.gutter)
            HStack(spacing: 14) {
                ForEach(0..<8, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 8) {
                        Shimmer().frame(width: 132, height: 198).clipShape(RoundedRectangle(cornerRadius: Theme.corner))
                        Theme.box(4).fill(Theme.raised).frame(width: 96, height: 13)
                    }
                }
            }
            .padding(.horizontal, Theme.gutter).frame(maxWidth: .infinity, alignment: .leading).clipped()
        }
        .accessibilityLabel("Loading")
    }
}

/// Adaptive poster wall used by every full-page list.
struct PosterGrid<Item: Identifiable, Cell: View>: View {
    let items: [Item]
    @ViewBuilder let cell: (Item) -> Cell
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: sizeClass == .regular ? 150 : 104), spacing: 14, alignment: .top)], alignment: .leading, spacing: 22) {
            ForEach(items) { cell($0) }
        }
        .padding(.horizontal, Theme.gutter)
    }
}

extension ContinueEntry {
    /// "Episode 8, 14 min left"
    var detail: String {
        let left = !progress.watched && progress.duration > 0 ? "\(max(1, Int((progress.duration - progress.position) / 60))) min left" : nil
        if title.format == "MOVIE" { return left ?? "Continue" }
        return "Episode \(nextEpisode.formatted())" + (left.map { ", " + $0 } ?? (progress.watched ? " is next" : ""))
    }
}

/// The slim bar on Home that picks up where the viewer stopped.
struct ContinueBar: View {
    let entry: ContinueEntry
    var isOpening = false
    let play: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        Button(action: play) {
            HStack(spacing: 14) {
                Artwork(address: model.guide.info(entry.title, entry.nextEpisode)?.image ?? entry.title.banner ?? entry.title.poster).frame(width: 92, height: 58).clipShape(Theme.box(16))
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title.name).font(.subheadline.weight(.bold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(entry.detail).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1)
                    if !entry.progress.watched { ProgressLine(value: entry.progress.fraction, tint: PosterColors.shared.tint(entry.title.poster)).padding(.top, 3) }
                }
                Spacer(minLength: 0)
                Group { if isOpening { ProgressView().tint(.white) } else { Image(systemName: "play.fill").font(.title3) } }.foregroundStyle(Theme.text).frame(width: 34)
            }
            .padding(9).padding(.trailing, 6).background(.white.opacity(0.09), in: Theme.box(25))
            .overlay { Theme.box(25).stroke(.white.opacity(0.1), lineWidth: 1) }.contentShape(Theme.box(25))
        }
        .buttonStyle(PressStyle()).accessibilityLabel("Continue \(entry.title.name), \(entry.detail)")
        .task { await PosterColors.shared.learn(entry.title.poster) }
        .task(id: entry.nextEpisode) { await model.guide.load(entry.title, [entry.nextEpisode]) }
    }
}

/// A show's name the way a film poster would set it: large, with the last part
/// in italics on its own line when the name is short enough for that.
struct CinemaTitle: View {
    let name: String

    /// "Mirror Lake" gives ("Mirror", "Lake"); "Frieren: Beyond Journey's End" breaks at the colon.
    static func parts(_ name: String) -> (first: String, second: String?) {
        if let colon = name.firstIndex(of: ":"), name.distance(from: name.startIndex, to: colon) >= 3 {
            let rest = name[name.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return (String(name[..<colon]), rest) }
        }
        let words = name.split(separator: " ")
        guard (2...3).contains(words.count), name.count <= 20, words.last!.count > 2 else { return (name, nil) }
        return (words.dropLast().joined(separator: " "), String(words.last!))
    }

    var body: some View {
        let (first, second) = Self.parts(name)
        let isPair = second.map { $0.count <= 14 } ?? false
        VStack(alignment: .leading, spacing: isPair ? 0 : 6) {
            Text(first).font(.custom(Font.serif, fixedSize: size(first))).tracking(-1).lineLimit(3).minimumScaleFactor(0.55)
            if let second {
                Text(second).font(.custom(Font.serifItalic, fixedSize: isPair ? size(first) : 30)).tracking(isPair ? -1 : 0).lineLimit(2).minimumScaleFactor(0.55)
                    .padding(.leading, isPair && first.count > 3 ? 40 : 0)
            }
        }
        .foregroundStyle(Theme.text).shadow(color: .black.opacity(0.45), radius: 14)
        .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityAddTraits(.isHeader)
    }

    private func size(_ text: String) -> CGFloat { text.count <= 10 ? 66 : text.count <= 18 ? 50 : 40 }
}
