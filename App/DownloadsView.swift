import SwiftUI

@MainActor
struct DownloadsView: View {
    @EnvironmentObject private var state: AppState
    @State private var pendingRemoval: MediaItem?
    private var items: [MediaItem] {
        state.media.filter { state.offlineURL(for: $0) != nil || state.hls.records[$0.id] != nil || state.directDownloadID == $0.id || state.downloadQueue.contains($0.id) || state.downloadFailures[$0.id] != nil }
    }
    var body: some View {
        List {
            if !items.isEmpty {
                Section {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(items.filter { state.offlineURL(for: $0) != nil }.count)").font(.largeTitle.bold()).foregroundStyle(.teal)
                            Text("Ready offline").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text("\(state.downloadQueue.count)").font(.largeTitle.bold())
                            Text("In queue").font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 8)
                    if !state.downloadQueue.isEmpty { Button("Resume queued downloads") { state.resumeQueue() } }
                    if items.contains(where: { state.downloadFailures[$0.id] != nil || state.hls.records[$0.id]?.failure != nil }) {
                        Button("Retry failed downloads") {
                            for item in items where state.downloadFailures[item.id] != nil || state.hls.records[item.id]?.failure != nil { state.enqueue(item) }
                        }
                    }
                }
            }
            if items.isEmpty {
                ContentUnavailableView("No downloads", systemImage: "arrow.down.circle", description: Text("Save a supported video from the library to watch offline."))
            }
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.title).font(.headline)
                    if state.offlineURL(for: item) != nil {
                        Label("Available offline", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                        HStack {
                            Button("Play") { state.open(item) }
                            Spacer()
                            if item.url.scheme != "file" { Button("Remove offline copy", role: .destructive) { pendingRemoval = item } }
                        }.buttonStyle(.borderless)
                    } else if state.hls.isDownloading(item.id) {
                        ProgressView(value: state.hls.fractions[item.id] ?? 0)
                        Button("Cancel") { state.hls.cancelOrDelete(item.id) }
                    } else if state.directDownloadID == item.id {
                        ProgressView()
                        Text("Downloading direct video…").font(.caption)
                        Button("Cancel") { state.cancelDownload(item.id) }
                    } else if state.downloadQueue.contains(item.id) {
                        Label("Queued", systemImage: "clock").font(.caption)
                        Button("Cancel") { state.cancelDownload(item.id) }
                    } else if let failure = state.downloadFailures[item.id] {
                        Text(failure).font(.caption).foregroundStyle(.orange)
                        Button("Retry") { state.enqueue(item) }
                    } else if let failure = state.hls.records[item.id]?.failure {
                        Text(failure).foregroundStyle(.orange).font(.caption)
                        Button("Retry") { Task { await state.download(item) } }
                    } else {
                        Text("Offline copy unavailable.").font(.caption).foregroundStyle(.secondary)
                        Button("Download again") { Task { await state.download(item) } }
                    }
                }
            }
        }.navigationTitle("Downloads")
            .confirmationDialog("Remove offline copy?", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })) {
                Button("Remove download", role: .destructive) { if let item = pendingRemoval { state.removeOfflineCopy(item) }; pendingRemoval = nil }
                Button("Cancel", role: .cancel) { pendingRemoval = nil }
            } message: { Text("Your watch history and saved stream link remain.") }
    }
}
