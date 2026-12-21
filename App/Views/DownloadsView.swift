import LibraryCore
import MediaCore
import SourceEngine
import SwiftUI

/// The Library's way into downloads: covers of what is saved, and progress.
struct DownloadsCard: View {
    @Environment(DownloadManager.self) private var downloads

    private var posters: [String] {
        var seen = Set<String>()
        return downloads.records.sorted { $0.createdAt > $1.createdAt }.compactMap(\.poster).filter { seen.insert($0).inserted }.prefix(3).map { $0 }
    }

    private var tint: Color { PosterColors.shared.tint(posters.first) }

    var body: some View {
        HStack(spacing: 16) {
            if posters.isEmpty {
                Image(systemName: "arrow.down.to.line").font(.title2.weight(.semibold)).foregroundStyle(Theme.accent)
                    .frame(width: 62, height: 62).background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 18))
            } else { PosterFan(posters: posters).frame(width: 82, height: 74) }
            VStack(alignment: .leading, spacing: 4) {
                Text("Downloads").font(.system(.headline, weight: .bold).width(.expanded))
                Text(line).font(.footnote).foregroundStyle(Theme.muted).lineLimit(2)
                if let progress = downloads.overallProgress { ProgressLine(value: progress, tint: tint).padding(.top, 5) }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Theme.faint)
        }
        .foregroundStyle(Theme.text).padding(14).padding(.trailing, 6)
        .background {
            RoundedRectangle(cornerRadius: 26).fill(LinearGradient(colors: [tint.opacity(posters.isEmpty ? 0 : 0.2), .white.opacity(0.06)], startPoint: .leading, endPoint: .trailing))
        }
        .overlay { RoundedRectangle(cornerRadius: 26).stroke(.white.opacity(0.1), lineWidth: 1) }
        .contentShape(RoundedRectangle(cornerRadius: 26))
        .task(id: posters.first) { await PosterColors.shared.learn(posters.first) }
    }

    private var line: String {
        if downloads.records.isEmpty { return "Save episodes to watch without a connection" }
        let saved = downloads.finished.count, active = downloads.active
        var parts: [String] = []
        if saved > 0 { parts.append("\(saved == 1 ? "1 episode" : "\(saved) episodes") · \(downloads.usedBytes.formatted(.byteCount(style: .file)))") }
        if active.contains(where: { $0.state.isPending }) { parts.append("Downloading \(active.filter { $0.state.isPending }.count)") }
        else if active.contains(where: { $0.state == .failed }) { parts.append("\(active.filter { $0.state == .failed }.count) stopped") }
        else if !active.isEmpty { parts.append("\(active.count) paused") }
        return parts.joined(separator: " · ")
    }
}

/// Up to three covers fanned out like cards in a hand.
private struct PosterFan: View {
    let posters: [String]
    var body: some View {
        ZStack {
            ForEach(Array(posters.enumerated().reversed()), id: \.offset) { index, poster in
                Artwork(address: poster).frame(width: 50, height: 72).clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).stroke(.black.opacity(0.35), lineWidth: 1) }
                    .shadow(color: .black.opacity(0.4), radius: 5, x: 2)
                    .rotationEffect(.degrees(Double(index) * 7)).offset(x: CGFloat(index) * 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DownloadsView: View {
    @Environment(AppModel.self) private var model
    @Environment(DownloadManager.self) private var downloads
    @State private var confirmsDelete = false

    private var shows: [(key: String, records: [DownloadRecord])] {
        Dictionary(grouping: downloads.finished, by: \.titleKey)
            .map { ($0.key, $0.value.sorted { $0.episodeNumber < $1.episodeNumber }) }
            .sorted { ($0.records.compactMap(\.finishedAt).max() ?? .distantPast) > ($1.records.compactMap(\.finishedAt).max() ?? .distantPast) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if downloads.records.isEmpty {
                    Notice(symbol: "arrow.down.to.line", title: "Nothing saved yet", message: "Tap the arrow beside an episode, or in the player, to watch it later without a connection.")
                } else {
                    storage
                    if !downloads.active.isEmpty { downloading }
                    if !shows.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Ready to watch").font(.sectionTitle)
                            ForEach(shows, id: \.key) { ShowCard(records: $0.records) }
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.gutter).padding(.vertical, 12).frame(maxWidth: 760).frame(maxWidth: .infinity)
        }
        .page().navigationTitle("Downloads")
        .toolbar {
            if !downloads.finished.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Delete all downloads", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                    } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("More")
                }
            }
        }
        .confirmationDialog("Delete every download?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) { downloads.removeAll() }
        } message: { Text("This frees \(downloads.usedBytes.formatted(.byteCount(style: .file))).") }
    }

    private var storage: some View {
        let used = Double(downloads.usedBytes), free = Double(DownloadManager.freeBytes)
        let share = used + free > 0 ? used / (used + free) : 0
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(downloads.usedBytes.formatted(.byteCount(style: .file))).font(.display(30))
                Text("saved").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
                Spacer()
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.1))
                    Capsule().fill(Theme.accent).frame(width: max(8, proxy.size.width * min(1, share)))
                }
            }
            .frame(height: 8)
            HStack {
                Label("AniChill", systemImage: "circle.fill").labelStyle(Dot(color: Theme.accent))
                Spacer()
                Text("\(DownloadManager.freeBytes.formatted(.byteCount(style: .file))) free on this device")
            }
            .font(.caption.weight(.medium)).foregroundStyle(Theme.muted)
        }
        .padding(20).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 26))
        .overlay { RoundedRectangle(cornerRadius: 26).stroke(.white.opacity(0.1), lineWidth: 1) }
        .accessibilityElement(children: .combine)
    }

    private var downloading: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Downloading").font(.sectionTitle)
                Spacer()
                let running = downloads.active.contains { $0.state.isPending }
                Button(running ? "Pause all" : "Resume all") { running ? downloads.pauseAll() : downloads.resumeAll() }
                    .font(.subheadline.weight(.bold)).padding(.horizontal, 14).frame(height: 36).background(.white.opacity(0.1), in: Capsule())
            }
            VStack(spacing: 0) {
                ForEach(downloads.active) { record in
                    ActiveRow(record: record)
                    if record.id != downloads.active.last?.id { Rectangle().fill(.white.opacity(0.07)).frame(height: 1).padding(.leading, 120) }
                }
            }
            .padding(.vertical, 4).padding(.horizontal, 12)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 26))
        }
    }
}

private struct Dot: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) { Circle().fill(color).frame(width: 7, height: 7); configuration.title }
    }
}

extension DownloadRecord {
    var shownName: String { EpisodeInfo.realName(episodeName) ?? "Episode \(episodeNumber.formatted())" }
    var asEpisode: SourceEpisode { SourceEpisode(ref: episodeRef, number: episodeNumber, title: episodeName, image: episodeImage) }
    var asTitle: Title { Title(key: titleKey, name: titleName, poster: poster) }
}

/// An episode's picture with how far its download has got.
private struct ActiveRow: View {
    let record: DownloadRecord
    @Environment(DownloadManager.self) private var downloads
    private var tint: Color { PosterColors.shared.tint(record.poster) }

    var body: some View {
        HStack(spacing: 14) {
            EpisodePicture(title: record.asTitle, episode: record.asEpisode, tint: tint, numberSize: 22)
                .frame(width: 96, height: 56).clipShape(RoundedRectangle(cornerRadius: 13))
                .overlay { if record.state != .downloading { RoundedRectangle(cornerRadius: 13).fill(.black.opacity(0.35)) } }
            VStack(alignment: .leading, spacing: 4) {
                Text(record.titleName).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(record.state == .failed ? Theme.warning : Theme.muted).lineLimit(2)
                if record.state != .failed { ProgressLine(value: record.progress, tint: tint).padding(.top, 2) }
            }
            Spacer(minLength: 0)
            DownloadBadge(record: record, tint: tint) {}
        }
        .padding(.vertical, 10)
        .task(id: record.poster) { await PosterColors.shared.learn(record.poster) }
    }

    private var detail: String {
        let episode = "Episode \(record.episodeNumber.formatted())" + (EpisodeInfo.realName(record.episodeName).map { " · " + $0 } ?? "")
        switch record.state {
        case .queued: return record.error == nil ? "Waiting · " + episode : "Trying again soon · " + episode
        case .preparing: return "Preparing · " + episode
        case .paused: return "Paused · " + episode
        case .failed: return record.error ?? "Stopped"
        default:
            guard let total = record.expectedBytes, total > 0 else { return "\(record.receivedBytes.formatted(.byteCount(style: .file))) · " + episode }
            return "\(Int(record.progress * 100))% · \(max(0, total - record.receivedBytes).formatted(.byteCount(style: .file))) left · " + episode
        }
    }
}

/// One show's saved episodes, under its cover.
private struct ShowCard: View {
    let records: [DownloadRecord]
    @Environment(DownloadManager.self) private var downloads
    @State private var confirmsDelete = false
    private var first: DownloadRecord { records[0] }
    private var tint: Color { PosterColors.shared.tint(first.poster) }
    private var size: Int64 { records.reduce(0) { $0 + $1.receivedBytes } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Artwork(address: first.poster).frame(width: 52, height: 74).clipShape(RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 3) {
                    Text(first.titleName).font(.system(.headline, weight: .bold).width(.expanded)).lineLimit(2)
                    Text("\(records.count == 1 ? "1 episode" : "\(records.count) episodes") · \(size.formatted(.byteCount(style: .file)))").font(.footnote).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
                Menu {
                    Button(records.count == 1 ? "Delete download" : "Delete these \(records.count) downloads", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                } label: { Image(systemName: "ellipsis").font(.headline).frame(width: 44, height: 44) }.accessibilityLabel("Options for \(first.titleName)")
            }
            .padding(14)
            ForEach(records) { record in
                SavedRow(record: record, tint: tint)
            }
            .padding(.horizontal, 8)
        }
        .padding(.bottom, 8)
        .background {
            RoundedRectangle(cornerRadius: 28).fill(LinearGradient(colors: [tint.opacity(0.22), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom))
        }
        .overlay { RoundedRectangle(cornerRadius: 28).stroke(.white.opacity(0.1), lineWidth: 1) }
        .task(id: first.poster) { await PosterColors.shared.learn(first.poster) }
        .confirmationDialog("Delete \(first.titleName) from this device?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { records.forEach { downloads.remove($0.id) } }
        } message: { Text("This frees \(size.formatted(.byteCount(style: .file))).") }
    }
}

private struct SavedRow: View {
    let record: DownloadRecord
    let tint: Color
    @Environment(AppModel.self) private var model
    @Environment(DownloadManager.self) private var downloads

    var body: some View {
        Button { model.play(record) } label: {
            HStack(spacing: 14) {
                EpisodePicture(title: record.asTitle, episode: record.asEpisode, tint: tint, numberSize: 22)
                    .frame(width: 104, height: 60).clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay { Image(systemName: "play.fill").font(.footnote.weight(.bold)).foregroundStyle(.white).frame(width: 30, height: 30).glass(in: Circle()) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(record.shownName).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(2).multilineTextAlignment(.leading)
                    Text(details).font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(6).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).accessibilityIdentifier("saved-\(record.episodeNumber.formatted())")
        .contextMenu {
            Button("Play", systemImage: "play") { model.play(record) }
            Button("Delete download", systemImage: "trash", role: .destructive) { downloads.remove(record.id) }
        }
    }

    private var details: String {
        var parts = [record.audio == "dub" ? "Dub" : "Sub", record.receivedBytes.formatted(.byteCount(style: .file))]
        if EpisodeInfo.realName(record.episodeName) != nil { parts.insert("Episode \(record.episodeNumber.formatted())", at: 0) }
        return parts.joined(separator: " · ")
    }
}
