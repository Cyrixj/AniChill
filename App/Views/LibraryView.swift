import LibraryCore
import MediaCore
import SwiftUI

struct LibraryView: View {
    private enum Section: String, CaseIterable { case watchlist = "Watchlist", favorites = "Favorites", history = "History" }
    @State private var section = Section.watchlist
    @State private var titles: [Title] = []
    @State private var history: [ContinueEntry] = []
    @State private var entries: [ContinueEntry] = []
    @State private var sort = "added"
    @State private var confirmsClear = false
    @Environment(AppModel.self) private var model
    @Environment(DownloadManager.self) private var downloads

    private var sorted: [Title] {
        switch sort {
        case "name": return titles.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case "score": return titles.sorted { ($0.score ?? 0) > ($1.score ?? 0) }
        default: return titles
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                NavigationLink(value: Route.downloads) { downloadsRow }.buttonStyle(PressStyle()).padding(.horizontal, Theme.gutter).accessibilityIdentifier("open-downloads")
                if !entries.isEmpty {
                    Shelf(name: "Continue watching") {
                        ForEach(entries) { entry in
                            WideCard(entry: entry) { Task { if await !model.resume(entry) { model.open(.title(entry.title)) } } }
                        }
                    }
                }
                Picker("Library section", selection: $section) { ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).padding(.horizontal, Theme.gutter)
                switch section {
                case .watchlist, .favorites:
                    if titles.isEmpty {
                        Notice(symbol: section == .watchlist ? "bookmark" : "heart", title: section == .watchlist ? "Your watchlist is empty" : "No favorites yet",
                               message: section == .watchlist ? "Tap + on any title to keep it here." : "Tap the heart on titles you love.", action: "Discover anime") { model.tab = .discover }
                    } else { PosterGrid(items: sorted) { PosterCard(title: $0) } }
                case .history: historyList
                }
            }
            .padding(.vertical, 12)
        }
        .page().navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if section == .history { Button("Clear history", systemImage: "trash", role: .destructive) { confirmsClear = true } } else {
                        Picker("Sort", selection: $sort) { Text("Recently added").tag("added"); Text("Name").tag("name"); Text("Rating").tag("score") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("More")
            }
        }
        .confirmationDialog("Clear your whole watch history?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) {
                Task {
                    try? await model.store.clearHistory()
                    model.libraryChanged()
                }
            }
        } message: { Text("Watched marks and saved positions are removed too.") }
        .task(id: "\(section)\(model.libraryVersion)") { await load() }
    }

    private var downloadsRow: some View {
        HStack(spacing: 14) {
            Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Downloads").font(.headline)
                Text(downloads.records.isEmpty ? "Save episodes to watch offline" : summary).font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Theme.faint)
        }
        .foregroundStyle(Theme.text).padding(16).background(Theme.raised, in: RoundedRectangle(cornerRadius: 16))
    }

    private var summary: String {
        let waiting = downloads.active.count
        let saved = "\(downloads.finished.count) saved · \(downloads.usedBytes.formatted(.byteCount(style: .file)))"
        return waiting > 0 ? saved + " · \(waiting) in progress" : saved
    }

    @ViewBuilder private var historyList: some View {
        if history.isEmpty { Notice(symbol: "clock", title: "Nothing watched yet", message: "Episodes you play show up here.") } else {
            LazyVStack(spacing: 4) {
                ForEach(history, id: \.progress.id) { entry in
                    NavigationLink(value: Route.title(entry.title)) {
                        HStack(spacing: 14) {
                            Artwork(address: entry.title.poster).frame(width: 46, height: 66).clipShape(RoundedRectangle(cornerRadius: 7))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.title.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                                Text("Episode \(entry.progress.episode.formatted()) · \(entry.progress.updatedAt.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(Theme.muted)
                                ProgressLine(value: entry.progress.watched ? 1 : entry.progress.fraction).frame(maxWidth: 160)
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
    }

    private func load() async {
        entries = (try? await model.store.continueWatching()) ?? []
        switch section {
        case .watchlist: titles = (try? await model.store.titles(in: .watchlist)) ?? []
        case .favorites: titles = (try? await model.store.titles(in: .favorites)) ?? []
        case .history: history = (try? await model.store.history()) ?? []
        }
    }
}

struct DownloadsView: View {
    @Environment(AppModel.self) private var model
    @Environment(DownloadManager.self) private var downloads
    @State private var confirmsDelete = false

    private var groups: [(key: String, name: String, records: [DownloadRecord])] {
        Dictionary(grouping: downloads.finished, by: \.titleKey)
            .map { ($0.key, $0.value[0].titleName, $0.value.sorted { $0.episodeNumber < $1.episodeNumber }) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if downloads.records.isEmpty {
                    Notice(symbol: "arrow.down.circle", title: "Nothing saved yet", message: "Tap the arrow beside an episode to watch it later without a connection.")
                } else {
                    storage
                    if !downloads.active.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("In progress").font(.sectionTitle)
                                Spacer()
                                let running = downloads.active.contains { $0.state.isPending }
                                Button(running ? "Pause all" : "Resume all") { running ? downloads.pauseAll() : downloads.resumeAll() }.font(.subheadline.weight(.bold))
                            }
                            ForEach(downloads.active) { ActiveRow(record: $0) }
                        }
                    }
                    ForEach(groups, id: \.key) { group in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(group.name).font(.headline)
                                Spacer()
                                Menu {
                                    Button("Delete these downloads", systemImage: "trash", role: .destructive) { group.records.forEach { downloads.remove($0.id) } }
                                } label: { Image(systemName: "ellipsis").frame(width: 44, height: 32) }.accessibilityLabel("Options for \(group.name)")
                            }
                            ForEach(group.records) { SavedRow(record: $0) }
                        }
                    }
                }
            }
            .padding(Theme.gutter)
        }
        .page().navigationTitle("Downloads")
        .toolbar {
            if !downloads.finished.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { Button("Delete all", systemImage: "trash") { confirmsDelete = true } }
            }
        }
        .confirmationDialog("Delete every download?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) { downloads.removeAll() }
        } message: { Text("This frees \(downloads.usedBytes.formatted(.byteCount(style: .file))).") }
    }

    private var storage: some View {
        let used = Double(downloads.usedBytes), free = Double(DownloadManager.freeBytes)
        return VStack(alignment: .leading, spacing: 10) {
            ProgressLine(value: used + free > 0 ? used / (used + free) : 0)
            HStack {
                Text("\(downloads.usedBytes.formatted(.byteCount(style: .file))) used").font(.caption.weight(.semibold))
                Spacer()
                Text("\(DownloadManager.freeBytes.formatted(.byteCount(style: .file))) free").font(.caption).foregroundStyle(Theme.muted)
            }
        }
        .padding(16).background(Theme.raised, in: RoundedRectangle(cornerRadius: 16))
    }

    private struct ActiveRow: View {
        let record: DownloadRecord
        @Environment(DownloadManager.self) private var downloads

        var body: some View {
            HStack(spacing: 14) {
                Artwork(address: record.poster).frame(width: 46, height: 66).clipShape(RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 5) {
                    Text(record.titleName).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(record.state == .failed ? Theme.warning : Theme.muted).lineLimit(3)
                    if record.state != .failed { ProgressLine(value: record.progress) }
                }
                Button {
                    record.state.isPending ? downloads.pause(record.id) : downloads.resume(record.id)
                } label: { Image(systemName: record.state.isPending ? "pause.fill" : record.state == .failed ? "arrow.clockwise" : "play.fill").frame(width: 44, height: 44) }
                    .accessibilityLabel(record.state.isPending ? "Pause" : record.state == .failed ? "Try again" : "Resume")
                Button { downloads.remove(record.id) } label: { Image(systemName: "xmark").frame(width: 36, height: 44).foregroundStyle(Theme.muted) }.accessibilityLabel("Cancel download")
            }
            .padding(.vertical, 4)
        }

        private var detail: String {
            let episode = "Episode \(record.episodeNumber.formatted())"
            switch record.state {
            case .queued: return episode + (record.error == nil ? " · Waiting" : " · Trying again soon")
            case .preparing: return episode + " · Preparing"
            case .paused: return episode + " · Paused"
            case .failed: return record.error ?? "Stopped"
            default:
                guard let total = record.expectedBytes, total > 0 else { return episode + " · \(record.receivedBytes.formatted(.byteCount(style: .file)))" }
                return episode + " · \(max(0, total - record.receivedBytes).formatted(.byteCount(style: .file))) left"
            }
        }
    }

    private struct SavedRow: View {
        let record: DownloadRecord
        @Environment(AppModel.self) private var model
        @Environment(DownloadManager.self) private var downloads

        var body: some View {
            HStack(spacing: 14) {
                Button { model.play(record) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "play.fill").font(.subheadline).frame(width: 44, height: 44).background(Theme.lifted, in: Circle())
                        VStack(alignment: .leading, spacing: 3) {
                            Text(EpisodeInfo.realName(record.episodeName) ?? "Episode \(record.episodeNumber.formatted())").font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text("Episode \(record.episodeNumber.formatted()) · \(record.audio == "dub" ? "Dub" : "Sub") · \(record.receivedBytes.formatted(.byteCount(style: .file)))").font(.caption).foregroundStyle(Theme.muted)
                        }
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Theme.text).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle()).accessibilityIdentifier("saved-\(record.episodeNumber.formatted())")
                Button { downloads.remove(record.id) } label: { Image(systemName: "trash").foregroundStyle(Theme.muted).frame(width: 44, height: 44) }.accessibilityLabel("Delete download")
            }
        }
    }
}
