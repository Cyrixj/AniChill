import LibraryCore
import SwiftUI

struct PosterCard: View {
    let title: Title
    var caption: String?
    var rank: Int?
    var width: CGFloat?

    var body: some View {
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
                                .padding(.horizontal, 6).padding(.vertical, 3).background(.black.opacity(0.62), in: Capsule()).padding(7)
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
        VStack(alignment: .leading, spacing: 14) {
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
            RoundedRectangle(cornerRadius: 5).fill(Theme.raised).frame(width: 150, height: 20).padding(.horizontal, Theme.gutter)
            HStack(spacing: 14) {
                ForEach(0..<8, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 8) {
                        Shimmer().frame(width: 132, height: 198).clipShape(RoundedRectangle(cornerRadius: Theme.corner))
                        RoundedRectangle(cornerRadius: 4).fill(Theme.raised).frame(width: 96, height: 13)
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

struct WideCard: View {
    let entry: ContinueEntry
    let play: () -> Void

    @Environment(AppModel.self) private var model
    private var detail: String { entry.detail }

    var body: some View {
        Button(action: play) {
            VStack(alignment: .leading, spacing: 9) {
                Artwork(address: model.guide.info(entry.title, entry.nextEpisode)?.image ?? entry.title.banner ?? entry.title.poster).frame(width: 252, height: 142)
                    .overlay { LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom) }
                    .overlay {
                        Image(systemName: "play.fill").font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 46, height: 46).glass(in: Circle())
                    }
                    .overlay(alignment: .bottom) {
                        if !entry.progress.watched { ProgressLine(value: entry.progress.fraction).padding(10) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.corner))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(Theme.muted)
                }
            }
            .frame(width: 252)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Continue \(entry.title.name), \(detail)")
        .task(id: entry.nextEpisode) { await model.guide.load(entry.title, [entry.nextEpisode]) }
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
                Artwork(address: model.guide.info(entry.title, entry.nextEpisode)?.image ?? entry.title.banner ?? entry.title.poster).frame(width: 92, height: 58).clipShape(RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title.name).font(.subheadline.weight(.bold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(entry.detail).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1)
                    if !entry.progress.watched { ProgressLine(value: entry.progress.fraction, tint: PosterColors.shared.tint(entry.title.poster)).padding(.top, 3) }
                }
                Spacer(minLength: 0)
                Group { if isOpening { ProgressView().tint(.white) } else { Image(systemName: "play.fill").font(.title3) } }.foregroundStyle(Theme.text).frame(width: 34)
            }
            .padding(9).padding(.trailing, 6).background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 25))
            .overlay { RoundedRectangle(cornerRadius: 25).stroke(.white.opacity(0.1), lineWidth: 1) }.contentShape(RoundedRectangle(cornerRadius: 25))
        }
        .buttonStyle(PressStyle()).accessibilityLabel("Continue \(entry.title.name), \(entry.detail)")
        .task { await PosterColors.shared.learn(entry.title.poster) }
        .task(id: entry.nextEpisode) { await model.guide.load(entry.title, [entry.nextEpisode]) }
    }
}
