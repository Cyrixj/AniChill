import LibraryCore
import MediaCore
import SourceEngine
import SwiftUI

/// Every episode of a long show as a numbered square, one block at a time.
/// Tapping a square shows that episode above the map, ready to play.
struct EpisodeMap: View {
    let title: Title
    let episodes: [SourceEpisode]
    let audio: AudioTrack
    let progress: [Double: WatchProgress]
    let next: SourceEpisode?
    let tint: Color
    let selecting: Bool
    @Binding var selected: Set<String>
    let play: (SourceEpisode) -> Void
    let download: (SourceEpisode) -> Void

    @State private var block = 0
    @State private var focus: String?
    @State private var gridHeight: CGFloat = 340
    @State private var asksNumber = false
    @State private var number = ""
    @State private var missing = false
    @Environment(AppModel.self) private var model
    @Environment(DownloadManager.self) private var downloads
    private static let span = 49

    private var blocks: Int { (episodes.count + Self.span - 1) / Self.span }
    private func slice(_ index: Int) -> ArraySlice<SourceEpisode> { episodes.dropFirst(index * Self.span).prefix(Self.span) }
    private var shown: SourceEpisode? { episodes.first { $0.ref == focus } ?? next ?? episodes.first }

    var body: some View {
        let saved = Set(downloads.finished.filter { $0.titleKey == title.key }.map(\.episodeNumber))
        VStack(alignment: .leading, spacing: 14) {
            if !selecting, let shown {
                let episode = model.guide.described(title, shown)
                EpisodeRow(title: title, episode: episode, info: model.guide.info(title, episode.number), audio: audio, progress: progress[episode.number], tint: tint,
                           isNext: true, selecting: false, isSelected: false) { play(shown) } download: { download(shown) }
                    .padding(.horizontal, -8)
                    .task(id: shown.ref) { await model.guide.load(title, [shown.number]) }
            }
            heading
            HStack(alignment: .top, spacing: 8) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
                    ForEach(slice(block)) { episode in cell(episode, isSaved: saved.contains(episode.number)) }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { gridHeight = max($0, 230) }
                .frame(maxWidth: .infinity)
                if blocks > 1 { index.frame(width: 44) }
            }
            HStack(spacing: 8) {
                Button { number = ""; asksNumber = true } label: { Chip(text: "Go to episode", symbol: "magnifyingglass") }
                    .buttonStyle(PressStyle()).accessibilityIdentifier("go-to-episode")
                Spacer(minLength: 0)
                let fillers = model.guide.fillerCount(title, among: episodes)
                if fillers > 0 {
                    HStack(spacing: 7) {
                        Theme.box(4).strokeBorder(Theme.filler, lineWidth: 2).frame(width: 14, height: 14)
                        Text("Filler, \(fillers) episode\(fillers == 1 ? "" : "s")").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                    }
                    .accessibilityElement(children: .combine).accessibilityIdentifier("filler-count")
                }
            }
        }
        .frame(maxWidth: 560).frame(maxWidth: .infinity).padding(.horizontal, Theme.gutter)
        // Names and pictures for the menu that opens when a square is held.
        .task(id: block) { await model.guide.load(title, slice(block).map(\.number)) }
        .onChange(of: next?.ref, initial: true) { _, ref in if focus == nil { showBlock(of: ref) } }
        .alert("Go to episode", isPresented: $asksNumber) {
            TextField("Number", text: $number).keyboardType(.decimalPad)
            Button("Go") { jump() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("From \(episodes.first?.label ?? "1") to \(episodes.last?.label ?? "")") }
        .alert("This source doesn't have episode \(number)", isPresented: $missing) { Button("OK", role: .cancel) {} }
    }

    private var heading: some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) {
                Text("\(slice(block).first?.label ?? "") to \(slice(block).last?.label ?? "")").font(.headline).foregroundStyle(Theme.text)
                Text("of \(episodes.last?.label ?? "")").font(.headline.weight(.medium)).foregroundStyle(Theme.muted)
            }
            .accessibilityElement(children: .combine).accessibilityIdentifier("map-range")
            Spacer(minLength: 0)
            if selecting {
                let refs = Set(slice(block).map(\.ref)), all = refs.isSubset(of: selected)
                Button(all ? "Clear these" : "Select these") { if all { selected.subtract(refs) } else { selected.formUnion(refs) } }
                    .font(.subheadline.weight(.bold)).foregroundStyle(Theme.link(tint))
            } else {
                HStack(spacing: 6) { Theme.box(4).fill(tint.opacity(0.4)).frame(width: 12, height: 12); Text("Watched") }
                HStack(spacing: 6) { Circle().fill(Theme.text).frame(width: 6, height: 6); Text("Saved") }
            }
        }
        .font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).lineLimit(1)
    }

    private func cell(_ episode: SourceEpisode, isSaved: Bool) -> some View {
        let state = progress[episode.number], isWatched = state?.watched == true
        let isPicked = selected.contains(episode.ref), isNext = episode.ref == next?.ref
        let isFull = selecting ? isPicked : isNext
        let started = !isWatched && (state?.fraction ?? 0) > 0.01
        let shape = Theme.box(12), isFiller = model.guide.isFiller(title, episode.number)
        return Button {
            if selecting { if selected.remove(episode.ref) == nil { selected.insert(episode.ref) } }
            else if shown?.ref == episode.ref { play(episode) }
            else { withAnimation(.easeOut(duration: 0.2)) { focus = episode.ref } }
        } label: {
            shape.fill(isFull ? AnyShapeStyle(tint) : isWatched ? AnyShapeStyle(Theme.isCinema ? Color(hex: 0x3A0F14) : tint.opacity(0.2)) : AnyShapeStyle(Color.white.opacity(0.03)))
                .overlay { if isFiller { shape.strokeBorder(Theme.filler, lineWidth: 2) } else if !isFull, !isWatched { shape.strokeBorder(.white.opacity(0.28), lineWidth: Theme.isCinema ? 1 : 1.5) } }
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    Text(episode.label).font(.system(size: 14, weight: isFull ? .heavy : .semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 3)
                        .foregroundStyle(isFull ? Theme.onTint : isWatched ? (Theme.isCinema ? Color(hex: 0xF3CFCF) : Theme.text.opacity(0.75)) : Theme.text)
                }
                .overlay(alignment: .bottom) {
                    if isSaved { Circle().fill(isFull ? Theme.onTint : Theme.text).frame(width: 5, height: 5).padding(.bottom, 5) }
                    else if started, !isFull { ProgressLine(value: state?.fraction ?? 0, tint: tint).padding(.horizontal, 9).padding(.bottom, 6) }
                }
                .overlay { if !selecting, shown?.ref == episode.ref {
                        // Around the square, so a filler's orange outline stays in view.
                        if Theme.isCinema || isFiller { shape.stroke(isFull ? tint : .white, lineWidth: 1.5).padding(-2.5) } else { shape.strokeBorder(.white, lineWidth: 2.5) }
                    } }
                .contentShape(shape)
        }
        .buttonStyle(PressStyle())
        .contextMenu {
            if !selecting {
                EpisodeActions(isStarted: started, record: downloads.record(titleKey: title.key, episode: episode.number), play: { play(episode) }, download: { download(episode) }, delete: { downloads.remove($0) })
                Button(isWatched ? "Mark as not watched" : "Mark as watched", systemImage: isWatched ? "eye.slash" : "eye") {
                    Task { await model.setWatched(!isWatched, title: title, episodes: [episode.number]) }
                }
            }
        } preview: { EpisodePreview(title: title, episode: model.guide.described(title, episode), info: model.guide.info(title, episode.number), tint: tint) }
        .accessibilityIdentifier("cell-\(episode.label)")
        .accessibilityLabel(["Episode \(episode.label)", isFiller ? "filler" : nil, isWatched ? "watched" : started ? "started" : nil, isSaved ? "saved" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isPicked || (!selecting && shown?.ref == episode.ref) ? .isSelected : [])
    }

    /// First number of every block, with how much of it has been watched.
    private var index: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(0..<blocks, id: \.self) { item in
                        let part = slice(item), done = Double(part.filter { progress[$0.number]?.watched == true }.count) / Double(max(1, part.count))
                        Button { withAnimation(.easeOut(duration: 0.2)) { block = item } } label: {
                            HStack(spacing: 4) {
                                Pill().fill(.white.opacity(0.18)).frame(width: 4, height: 32)
                                    .overlay(alignment: .top) { Pill().fill(tint).frame(width: 4, height: 32 * done) }
                                Text(part.first?.label ?? "").font(.system(size: 12.5, weight: item == block ? .bold : .semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                                    .foregroundStyle(item == block ? Theme.text : Theme.muted).frame(maxWidth: .infinity, alignment: .trailing)
                            }
                            .padding(.horizontal, 4).frame(width: 44, height: 44)
                            .background(.white.opacity(item == block ? 0.14 : 0), in: Theme.box(11)).contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle()).id(item)
                        .accessibilityLabel("Episodes \(part.first?.label ?? "") to \(part.last?.label ?? "")").accessibilityIdentifier("block-\(item)")
                        .accessibilityAddTraits(item == block ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
            .frame(width: 44, height: min(gridHeight, CGFloat(blocks) * 44))
            .onChange(of: block, initial: true) { _, item in reader.scrollTo(item, anchor: .center) }
        }
    }

    private func showBlock(of ref: String?) {
        guard let ref, let place = episodes.firstIndex(where: { $0.ref == ref }) else { return }
        block = place / Self.span
    }

    private func jump() {
        let text = number.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let wanted = Double(text) else { return }
        guard let found = episodes.first(where: { $0.number == wanted }) else {
            // The first alert has to finish closing before another can open.
            Task { try? await Task.sleep(nanoseconds: 400_000_000); missing = true }
            return
        }
        withAnimation(.easeOut(duration: 0.2)) { focus = found.ref; showBlock(of: found.ref) }
    }
}
