import CoreMotion
import LibraryCore
import SwiftUI

// MARK: Growing from a card into a page

private struct ZoomSpaceKey: EnvironmentKey { static let defaultValue: Namespace.ID? = nil }
extension EnvironmentValues {
    var zoomSpace: Namespace.ID? {
        get { self[ZoomSpaceKey.self] }
        set { self[ZoomSpaceKey.self] = newValue }
    }
}

/// Marks a card its page can grow out of (iOS 18 and later).
struct CardOrigin: ViewModifier {
    let card: String
    var corner: CGFloat = 8
    @Environment(\.zoomSpace) private var space
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let space {
            content.matchedTransitionSource(id: card, in: space) { $0.clipShape(.rect(cornerRadius: corner, style: .continuous)) }
        } else { content }
    }
}

struct GrowsFromCard: ViewModifier {
    let card: String?
    @Environment(\.zoomSpace) private var space
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let space, let card { content.navigationTransition(.zoom(sourceID: card, in: space)) } else { content }
    }
}

// MARK: Lettering

/// A show's name as its own title card: tall capitals, as large as the length allows.
struct PosterTitle: View {
    let name: String
    var scale: CGFloat = 1
    var alignment = TextAlignment.leading

    private var size: CGFloat {
        let longest = name.split(separator: " ").map(\.count).max() ?? name.count
        let base: CGFloat
        switch name.count {
        case ...8: base = 84
        case ...15: base = 72
        case ...26: base = 58
        case ...42: base = 45
        default: base = 36
        }
        // One long word must still fit across the screen.
        return min(base, 660 / CGFloat(max(1, longest))) * scale
    }

    var body: some View {
        Text(name).font(.poster(size)).textCase(.uppercase).multilineTextAlignment(alignment).lineLimit(4).minimumScaleFactor(0.5)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 12, y: 2)
            .accessibilityLabel(name).accessibilityAddTraits(.isHeader)
    }
}

/// The Japanese name, set from top to bottom like on a cinema poster.
struct VerticalName: View {
    let text: String
    var size: CGFloat = 17

    /// Only real Japanese names that fit; anything with Latin letters is left out.
    static func fitting(_ name: String?) -> String? {
        // A closing full stop would hang alone at the bottom.
        guard let name = name?.trimmingCharacters(in: CharacterSet(charactersIn: "。 ")), (2...13).contains(name.count) else { return nil }
        let isJapanese = name.unicodeScalars.allSatisfy { (0x3000...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) || $0.value == 0xFF01 || $0.value == 0xFF1F }
        return isJapanese ? name : nil
    }

    var body: some View {
        VStack(spacing: size * 0.1) {
            ForEach(Array(text.enumerated()), id: \.offset) { _, letter in
                Text(String(letter)).font(.custom("HiraginoSans-W7", fixedSize: size))
                    // Dashes and long vowels stand upright in vertical text.
                    .rotationEffect(.degrees("ー〜～―－".contains(letter) ? 90 : 0))
                    .frame(width: size * 1.1, height: size * (letter == "　" ? 0.5 : 1.06))
            }
        }
        .foregroundStyle(.white).shadow(color: .black.opacity(0.75), radius: 6).accessibilityHidden(true)
    }
}

/// "Action / Fantasy / 24 episodes", split by small red cuts.
struct SlashLine: View {
    let parts: [String]
    var font = Font.footnote.weight(.semibold)
    var body: some View {
        HStack(spacing: 9) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 { Rectangle().fill(Theme.accent).frame(width: 2, height: 12).rotationEffect(.degrees(24)) }
                Text(part).lineLimit(1)
            }
        }
        .font(font).minimumScaleFactor(0.8).accessibilityElement(children: .combine)
    }
}

// MARK: Motion

/// Follows how the phone is held, so covers lean a little with the hand.
@MainActor @Observable
final class Tilt {
    private(set) var x = 0.0
    private(set) var y = 0.0
    @ObservationIgnored private let manager = CMMotionManager()
    @ObservationIgnored private var rest: (x: Double, y: Double)?

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        manager.deviceMotionUpdateInterval = 1 / 60
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let gravity = motion?.gravity else { return }
            MainActor.assumeIsolated { self?.follow(gravity.x, gravity.y) }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        rest = nil
    }

    private func follow(_ nowX: Double, _ nowY: Double) {
        // The way the phone is usually held counts as level, and follows slowly.
        let level = rest ?? (nowX, nowY)
        rest = (level.x + (nowX - level.x) * 0.015, level.y + (nowY - level.y) * 0.015)
        let goalX = max(-1, min(1, (nowX - level.x) * 2.4)), goalY = max(-1, min(1, (nowY - level.y) * 2.4))
        let nextX = x + (goalX - x) * 0.14, nextY = y + (goalY - y) * 0.14
        // Nothing redraws while the phone lies still.
        guard abs(nextX - x) > 0.002 || abs(nextY - y) > 0.002 else { return }
        x = nextX
        y = nextY
    }
}

/// Leans its content with the phone and lets light slide over it.
struct Leaning<Content: View>: View {
    let tilt: Tilt
    let corner: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        content
            .overlay {
                GeometryReader { proxy in
                    LinearGradient(colors: [.clear, .white.opacity(0.13), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: proxy.size.width * 0.8, height: proxy.size.height * 1.8).rotationEffect(.degrees(24))
                        .position(x: proxy.size.width * (0.5 + tilt.x * 1.15), y: proxy.size.height / 2)
                        .opacity(min(1, abs(tilt.x) * 3))
                }
                .clipShape(.rect(cornerRadius: corner, style: .continuous)).allowsHitTesting(false)
            }
            .rotation3DEffect(.degrees(still ? 0 : tilt.x * 7), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
            .rotation3DEffect(.degrees(still ? 0 : tilt.y * 5), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
    }
}

// MARK: Cards

extension View {
    /// Cards at the edge of a row sit back a little until they come in.
    func settlesIntoRow() -> some View {
        scrollTransition(.interactive(timingCurve: .easeOut), axis: .horizontal) { content, phase in
            content.scaleEffect(phase.isIdentity ? 1 : 0.93).opacity(phase.isIdentity ? 1 : 0.5)
        }
    }
}

/// A poster that opens its show, growing out of the card.
struct FilmCard: View {
    let title: Title
    let row: String
    var width: CGFloat? = 118
    var caption: String?
    /// A second line, such as the sources that have the show.
    var note: String?
    var flag: String?
    @Environment(AppModel.self) private var model

    private var card: String { row + "|" + title.key }

    var body: some View {
        Button { model.open(.title(title), from: card) } label: {
            VStack(alignment: .leading, spacing: 7) {
                Artwork(address: title.poster).aspectRatio(2 / 3, contentMode: .fit)
                    .overlay(alignment: .bottom) {
                        if let flag {
                            Text(flag).font(.system(size: 11, weight: .bold)).foregroundStyle(.white).lineLimit(1).padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Theme.accent, in: UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                        }
                    }
                    .clipShape(.rect(cornerRadius: 8, style: .continuous))
                    .modifier(CardOrigin(card: card))
                VStack(alignment: .leading, spacing: 1) {
                    Text(caption ?? title.name).font(.caption.weight(note == nil ? .medium : .semibold)).foregroundStyle(note == nil ? Theme.muted : Theme.text)
                    if let note { Text(note).font(.caption2.weight(.medium)).foregroundStyle(Theme.muted) }
                }
                .lineLimit(1)
            }
            .frame(width: width)
        }
        .buttonStyle(PressStyle())
        .contextMenu {
            Button("Play", systemImage: "play.fill") { Task { if await !model.watch(title) { model.open(.title(title)) } } }
            Button("Add to or remove from my list", systemImage: "plus") { Task { _ = await model.toggle(.watchlist, title) } }
            Button("Open show page", systemImage: "info.circle") { model.open(.title(title)) }
        } preview: { FilmPreview(title: title) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title.name, flag, title.score.map { "rated \($0) percent" }].compactMap { $0 }.joined(separator: ", ")).accessibilityAddTraits(.isButton)
    }
}

/// Holding a card shows the cover large, with what the show is about.
struct FilmPreview: View {
    let title: Title
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Artwork(address: title.poster ?? title.banner).frame(width: 300, height: 330)
                .overlay(alignment: .bottomLeading) {
                    LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                    PosterTitle(name: title.name, scale: 0.6).padding(16)
                }
            VStack(alignment: .leading, spacing: 8) {
                Text(title.facts.joined(separator: ", ")).font(.footnote.weight(.semibold)).foregroundStyle(Color(hex: 0xB4B4BD))
                if let summary = title.summary { Text(summary).font(.footnote).foregroundStyle(.white.opacity(0.88)).lineLimit(6) }
            }
            .padding(16)
        }
        .frame(width: 300).background(Color(hex: 0x17171B))
    }
}

extension Title {
    /// Genre, year, length and rating, as far as they are known.
    var facts: [String] {
        [genres.first ?? formatLabel, year.map(String.init), format == "MOVIE" ? "Movie" : episodes.map { $0 == 1 ? "1 episode" : "\($0) episodes" }, score.map { "\($0)% rated" }].compactMap { $0 }
    }
}

struct RowHeader: View {
    let name: String
    var route: Route?
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).font(.system(size: 20, weight: .bold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            if let route {
                Button { model.open(route) } label: {
                    HStack(spacing: 3) { Text("All"); Image(systemName: "chevron.right").font(.caption2.weight(.heavy)) }
                        .font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted).padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle()).accessibilityLabel("See all, \(name)")
            }
        }
        .padding(.horizontal, Theme.gutter)
    }
}

/// A row that glides from card to card.
struct FilmRow<Content: View>: View {
    let name: String
    var route: Route?
    var spacing: CGFloat = 9
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            RowHeader(name: name, route: route)
            ScrollView(.horizontal) { LazyHStack(alignment: .top, spacing: spacing) { content }.scrollTargetLayout() }
                .contentMargins(.horizontal, Theme.gutter, for: .scrollContent).scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).scrollClipDisabled()
        }
    }
}

struct FilmShelf: View {
    let name: String
    let titles: [Title]
    var width: CGFloat = 118
    var route: Route?

    var body: some View {
        if !titles.isEmpty {
            FilmRow(name: name, route: route ?? .shelf(name: name, titles)) {
                ForEach(titles) { FilmCard(title: $0, row: name, width: width).settlesIntoRow() }
            }
        }
    }
}

/// A row that asks the catalogue for its shows once it is about to be seen.
struct LazyFilmShelf: View {
    let name: String
    let filter: BrowseFilter
    var width: CGFloat = 118
    @State private var titles: [Title]?
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let titles { FilmShelf(name: name, titles: titles, width: width, route: .browse(name: name, filter)) } else { FilmRowSkeleton(width: width) }
        }
        .task(id: filter) {
            guard titles == nil else { return }
            let found = (try? await model.metadata.browse(filter))?.titles.filter { $0.poster != nil } ?? []
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { titles = found }
        }
    }
}

struct FilmRowSkeleton: View {
    var width: CGFloat = 118
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            RoundedRectangle(cornerRadius: 4).fill(Theme.raised).frame(width: 150, height: 20)
            HStack(spacing: 9) { ForEach(0..<5, id: \.self) { _ in Shimmer().frame(width: width, height: width * 1.5 + 22).clipShape(.rect(cornerRadius: 8)) } }
        }
        .padding(.horizontal, Theme.gutter).frame(maxWidth: .infinity, alignment: .leading).clipped().accessibilityLabel("Loading")
    }
}

/// The ten most watched, each with a number the blade went through.
struct RankShelf: View {
    let name: String
    let titles: [Title]

    var body: some View {
        if titles.count >= 5 {
            FilmRow(name: name, spacing: 2) {
                ForEach(Array(titles.prefix(10).enumerated()), id: \.element.id) { index, title in
                    HStack(alignment: .bottom, spacing: 0) {
                        SlicedNumber(number: index + 1, color: PosterColors.shared.own(title.poster) ?? .white).padding(.trailing, index == 9 ? -20 : index == 0 ? -4 : -16).padding(.bottom, 16).zIndex(0)
                        FilmCard(title: title, row: name, width: 122).zIndex(1)
                    }
                    .settlesIntoRow()
                    .task { await PosterColors.shared.learn(title.poster) }
                }
            }
        }
    }
}

private struct SlicedNumber: View {
    let number: Int
    let color: Color
    var body: some View {
        Text("\(number)").font(.poster(172)).tracking(number == 10 ? -12 : 0)
            .foregroundStyle(LinearGradient(colors: [color, color.opacity(0.35)], startPoint: .top, endPoint: .bottom))
            .overlay {
                Rectangle().frame(width: 420, height: 9).rotationEffect(Blade.angle).offset(y: 26).blendMode(.destinationOut)
                Rectangle().frame(width: 420, height: 4).rotationEffect(Blade.angle).offset(y: 41).blendMode(.destinationOut)
            }
            .compositingGroup().fixedSize().accessibilityHidden(true)
    }
}

/// Wide cards that pick up where the viewer stopped.
struct ResumeCard: View {
    let entry: ContinueEntry
    var isOpening = false
    let play: () -> Void
    let hide: () -> Void
    @Environment(AppModel.self) private var model
    static let width: CGFloat = 244

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: play) {
                Artwork(address: model.guide.info(entry.title, entry.nextEpisode)?.image ?? entry.title.banner ?? entry.title.poster).frame(width: Self.width, height: 137)
                    .overlay { LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom) }
                    .overlay {
                        Group { if isOpening { ProgressView().tint(.white) } else { Image(systemName: "play.fill").font(.system(size: 17)).offset(x: 1.5) } }
                            .foregroundStyle(.white).frame(width: 44, height: 44).background(.black.opacity(0.5), in: Circle()).overlay { Circle().stroke(.white, lineWidth: 1.5) }
                    }
                    .overlay(alignment: .bottom) { if !entry.progress.watched { ProgressLine(value: entry.progress.fraction).padding(.horizontal, 9).padding(.bottom, 8) } }
                    .clipShape(.rect(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(PressStyle()).accessibilityLabel("Continue \(entry.title.name), \(entry.detail)")
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(entry.detail).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                Menu {
                    Button("Open show page", systemImage: "info.circle") { model.open(.title(entry.title)) }
                    Button("Remove from this row", systemImage: "xmark", action: hide)
                } label: { Image(systemName: "ellipsis").rotationEffect(.degrees(90)).font(.body.weight(.bold)).foregroundStyle(Theme.muted).frame(width: 36, height: 38).contentShape(Rectangle()) }
                    .accessibilityLabel("Options for \(entry.title.name)")
            }
        }
        .frame(width: Self.width)
        .task(id: entry.nextEpisode) { await model.guide.load(entry.title, [entry.nextEpisode]) }
    }
}

/// Genres as slanted plates of colour.
struct GenreTile: View {
    let genre: String
    let index: Int
    var body: some View {
        let hue = Double(index * 5 % 17) / 17
        LinearGradient(colors: [Color(hue: hue, saturation: 0.62, brightness: 0.62), Color(hue: hue + 0.05, saturation: 0.75, brightness: 0.24)], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                Rectangle().fill(.white.opacity(0.10)).frame(width: 320, height: 26).rotationEffect(Blade.angle).offset(x: 34, y: -10)
                Rectangle().fill(.white.opacity(0.16)).frame(width: 320, height: 6).rotationEffect(Blade.angle).offset(x: 34, y: 16)
            }
            .overlay(alignment: .bottomLeading) { Text(genre).font(.poster(27)).textCase(.uppercase).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6).padding(12) }
            .frame(height: 84).clipShape(.rect(cornerRadius: 10, style: .continuous)).accessibilityElement(children: .ignore).accessibilityLabel(genre)
    }
}

/// A show as a wide strip: picture, name, and a hint that it can be opened.
struct WideRow: View {
    let title: Title
    let row: String
    @Environment(AppModel.self) private var model
    private var card: String { row + "|" + title.key }

    var body: some View {
        Button { model.open(.title(title), from: card) } label: {
            HStack(spacing: 14) {
                Artwork(address: title.banner ?? title.poster).frame(width: 142, height: 80).clipShape(.rect(cornerRadius: 7, style: .continuous)).modifier(CardOrigin(card: card, corner: 7))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(2).multilineTextAlignment(.leading)
                    Text(title.facts.prefix(2).joined(separator: ", ")).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, Theme.gutter).padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).accessibilityElement(children: .ignore).accessibilityLabel(title.name).accessibilityAddTraits(.isButton)
    }
}
