import SwiftUI
import AniChillCore

@MainActor
struct AniListView: View {
    @EnvironmentObject private var account: AniListAccount
    @Environment(\.openURL) private var openURL
    @AppStorage("anilistClientID") private var clientID = ""
    @State private var token = ""
    @State private var term: String
    @State private var results: [AniListTitle] = []
    @State private var selected: AniListTitle?
    @State private var entry: AniListEntry?
    @State private var didLoadEntry = false
    @State private var progress = ""
    @State private var busy = false
    @State private var failure: String?
    @State private var success: String?
    @State private var confirming = false

    init(initialTitle: String = "") { _term = State(initialValue: initialTitle) }

    var body: some View {
        List {
            Section("Account") {
                if account.connected {
                    LabeledContent("Connected", value: account.viewer?.name ?? "Token saved")
                    Button("Verify account") { run { try await account.refresh() } }.disabled(busy)
                    Button("Disconnect", role: .destructive) {
                        do { try account.disconnect(); selected = nil; entry = nil; didLoadEntry = false; success = nil }
                        catch { failure = error.localizedDescription }
                    }.disabled(busy)
                } else {
                    Text("Create your own AniList API application with the PIN redirect, then enter its client ID.").font(.caption)
                    Link("AniList developer settings", destination: URL(string: "https://anilist.co/settings/developer")!)
                    Text("Redirect URL").font(.caption).foregroundStyle(.secondary)
                    Text("https://anilist.co/api/v2/oauth/pin").font(.caption.monospaced()).textSelection(.enabled)
                    TextField("Client ID", text: $clientID).keyboardType(.numberPad)
                    Button("Authorize on AniList") {
                        if let url = AniListClient.authorizationURL(clientID: clientID) { openURL(url) }
                    }.disabled(AniListClient.authorizationURL(clientID: clientID) == nil)
                    SecureField("Paste access token", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Connect account") { run { try await account.connect(token); token = ""; success = "Connected to AniList." } }
                        .disabled(busy || !AniListClient.validToken(token.trimmingCharacters(in: .whitespacesAndNewlines)))
                    Text("Only enter the token shown by AniList here. It is saved in your device Keychain, not shared with source modules.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Find anime on AniList") {
                TextField("Anime title", text: $term).submitLabel(.search).onSubmit { search() }
                Button("Search") { search() }.disabled(busy || term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                ForEach(results) { result in
                    Button {
                        selected = result; entry = nil; didLoadEntry = false; progress = ""
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(result.displayTitle).foregroundStyle(.primary)
                            Text([result.seasonYear.map(String.init), result.format, result.episodes.map { "\($0) episodes" }].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }.disabled(busy)
                }
            }
            if let selected {
                Section("Sync progress") {
                    Text(selected.displayTitle).font(.headline)
                    if !account.connected { Text("Connect your account to read or update progress.").foregroundStyle(.secondary) }
                    else {
                        Button("Read current progress") { run {
                            entry = try await account.entry(selected.id)
                            didLoadEntry = true
                            progress = String(entry?.progress ?? 0)
                        } }.disabled(busy)
                        if didLoadEntry {
                            LabeledContent("AniList progress", value: entry.map { "\($0.progress) · \($0.status)" } ?? "Not in list")
                            TextField("Episodes watched", text: $progress).keyboardType(.numberPad)
                            Button("Review progress update") { confirming = true }
                                .disabled(busy || !canUpdate(selected))
                            Text("Progress is never reduced; existing list status and score are left unchanged. A new entry is added as Watching.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if busy { ProgressView() }
            if let failure { Text(failure).foregroundStyle(.orange) }
            if let success { Text(success).foregroundStyle(.green) }
        }.navigationTitle("AniList sync")
            .confirmationDialog("Update your AniList progress?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Update to \(progress) episodes") {
                    guard let selected, let count = Int(progress), canUpdate(selected) else { return }
                    let previous = entry
                    run {
                        entry = try await account.update(selected, previous: previous, progress: count)
                        progress = String(entry?.progress ?? count)
                        success = "AniList progress updated."
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text(selected?.displayTitle ?? "") }
            .onDisappear { token = "" }
    }

    private func canUpdate(_ selected: AniListTitle) -> Bool {
        guard account.connected, didLoadEntry, let count = Int(progress), count > (entry?.progress ?? 0) else { return false }
        return (try? AniListClient.validateProgress(count, previous: entry, episodes: selected.episodes)) != nil
    }
    private func search() {
        guard !busy, !term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let query = term
        run {
            results = try await AniListClient.shared.search(query)
            selected = nil; entry = nil; didLoadEntry = false
            if results.isEmpty { success = "No matching anime." }
        }
    }
    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; failure = nil; success = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await work() }
            catch { failure = error is AniListError ? error.localizedDescription : "AniList request failed. Check your connection and try again." }
        }
    }
}
