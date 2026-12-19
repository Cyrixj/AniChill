import SwiftUI
import AVKit
import UniformTypeIdentifiers
import AniChillCore
import Security
import Combine

@main
struct AniChillApp: App {
    @StateObject private var state = AppState()
    @StateObject private var packages = InstalledModuleStore()
    @UIApplicationDelegateAdaptor(AniChillDelegate.self) private var appDelegate
    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(state).environmentObject(packages).preferredColorScheme(.dark)
                .task { await state.restoreDownloads() }
        }
    }
}

struct SavedRepository: Codable, Identifiable {
    var url: String
    var index: RepositoryIndex
    var id: String { url }
}

struct MediaItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var url: URL
    var localFilename: String?
    var position: Double?
    var duration: Double?
    var favorite: Bool?
    var manuallyCompleted: Bool?
    var episode: LocalEpisodeInfo?
    var lastOpened: Date?

    var watchedFraction: Double? {
        if manuallyCompleted == true { return 1 }
        return LocalWatch.fraction(position: position, duration: duration)
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var repositories: [SavedRepository] = []
    @Published var media: [MediaItem] = []
    @Published var watchlist: [LocalWatchTitle] = []
    @Published var watchedEpisodes: Set<LocalEpisodeKey> = []
    @Published var error: String?
    @Published var importing = false
    @Published var downloading = false
    @Published var directDownloadID: UUID?
    @Published var active: MediaItem?
    private let defaults = UserDefaults.standard
    private let fm = FileManager.default
    let hls = OfflineHLSStore.shared
    private var downloadObservation: AnyCancellable?

    init() {
        // Remove any token previously stored by the optional AniList integration.
        SecItemDelete([kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.anichill.player.anilist",kSecAttrAccount as String:"access-token"] as CFDictionary)
        defaults.removeObject(forKey: "anilistClientID")
        downloadObservation = hls.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        if let data = defaults.data(forKey: "localWatchlist"), let saved = try? JSONDecoder().decode([LocalWatchTitle].self, from: data) { watchlist = saved }
        if let data = defaults.data(forKey: "watchedEpisodes"), let saved = try? JSONDecoder().decode(Set<LocalEpisodeKey>.self, from: data) { watchedEpisodes = saved }
        if let data = defaults.data(forKey: "repositories"), let saved = try? JSONDecoder().decode([SavedRepository].self, from: data) { repositories = saved }
        if let data = defaults.data(forKey: "media"), let saved = try? JSONDecoder().decode([MediaItem].self, from: data) { media = saved }
    }
    func restoreDownloads() async { await hls.restore() }
    private func persist() {
        if let data = try? JSONEncoder().encode(watchlist) { defaults.set(data, forKey: "localWatchlist") }
        if let data = try? JSONEncoder().encode(watchedEpisodes) { defaults.set(data, forKey: "watchedEpisodes") }
        if let data = try? JSONEncoder().encode(repositories) { defaults.set(data, forKey: "repositories") }
        if let data = try? JSONEncoder().encode(media) { defaults.set(data, forKey: "media") }
    }
    func importRepository(_ input: String) async {
        guard !importing else { return }
        importing = true; defer { importing = false }
        do {
            let url = try RepositoryParser.indexURL(input).absoluteString
            let index = try await RepositoryParser.fetch(url)
            repositories.removeAll { $0.url == url }
            repositories.append(.init(url: url, index: index))
            persist()
        } catch { self.error = error.localizedDescription }
    }
    func refreshRepositories() async {
        guard !importing else { return }
        importing = true; defer { importing = false }
        let urls = repositories.map(\.url)
        var failures = 0
        for url in urls {
            if Task.isCancelled { break }
            do {
                let index = try await RepositoryParser.fetch(url)
                if let i = repositories.firstIndex(where: { $0.url == url }) { repositories[i].index = index }
            } catch { failures += 1 }
        }
        persist()
        if failures > 0 { error = "\(failures) repository refresh(es) failed. Existing catalogues were kept." }
    }
    func removeRepository(_ repo: SavedRepository) {
        repositories.removeAll { $0.id == repo.id }; persist()
    }
    func addMedia(_ input: String, title: String, episode: LocalEpisodeInfo? = nil) {
        guard let url = RepositoryParser.httpsURL(input.trimmingCharacters(in: .whitespacesAndNewlines)) else { error = "Enter an HTTPS media URL."; return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = media.firstIndex { item in
            if let episode { return item.episode?.key == episode.key }
            return item.episode == nil && item.url == url
        }
        if let existing {
            var item = media.remove(at: existing)
            item.url = url; item.lastOpened = Date()
            if let episode { item.episode = episode; item.title = name }
            media.insert(item, at: 0); persist(); active = item; return
        }
        let item = MediaItem(title: name.isEmpty ? (url.deletingPathExtension().lastPathComponent.isEmpty ? "Media" : url.deletingPathExtension().lastPathComponent) : name, url: url, episode: episode, lastOpened: Date())
        media.insert(item, at: 0); persist(); active = item
    }
    func open(_ item: MediaItem) {
        guard let index = media.firstIndex(where: { $0.id == item.id }) else { return }
        var current = media.remove(at: index); current.lastOpened = Date(); media.insert(current, at: 0); persist(); active = current
    }
    func toggleWatchlist(_ item: LocalWatchTitle) {
        if watchlist.contains(where: { $0.key == item.key }) { watchlist.removeAll { $0.key == item.key } }
        else { watchlist.insert(item, at: 0) }
        persist()
    }
    func isWatched(_ key: LocalEpisodeKey) -> Bool { watchedEpisodes.contains(key) || media.contains { $0.episode?.key == key && ($0.watchedFraction ?? 0) >= 0.95 } }
    func markEpisode(_ key: LocalEpisodeKey, watched: Bool) {
        if watched { watchedEpisodes.insert(key) } else { watchedEpisodes.remove(key) }
        for index in media.indices where media[index].episode?.key == key {
            media[index].manuallyCompleted = watched
            if watched { if let duration = media[index].duration { media[index].position = duration } }
            else { media[index].position = 0 }
        }
        persist()
    }
    func saveProgress(_ id: UUID, position: Double, duration: Double) {
        guard position.isFinite, duration.isFinite, position >= 0, duration > 0,
              let index = media.firstIndex(where: { $0.id == id }) else { return }
        media[index].position = min(position, duration)
        media[index].duration = duration
        if position / duration >= 0.95, let key = media[index].episode?.key { watchedEpisodes.insert(key) }
        persist()
    }
    func toggleFavorite(_ item: MediaItem) {
        guard let index = media.firstIndex(where: { $0.id == item.id }) else { return }
        media[index].favorite = media[index].favorite != true; persist()
    }
    func setWatched(_ item: MediaItem, watched: Bool) {
        guard let index = media.firstIndex(where: { $0.id == item.id }) else { return }
        if let key = item.episode?.key { markEpisode(key, watched: watched); return }
        media[index].manuallyCompleted = watched
        if watched { if let duration = media[index].duration { media[index].position = duration } }
        else { media[index].position = 0 }
        persist()
    }
    func offlineURL(for item: MediaItem) -> URL? {
        if let downloaded = hls.offlineURL(item.id) { return downloaded }
        guard let filename = item.localFilename, let folder = try? offlineFolder() else { return nil }
        let url = folder.appendingPathComponent(filename)
        return fm.fileExists(atPath: url.path) ? url : nil
    }
    private func offlineFolder() throws -> URL {
        let root = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = root.appendingPathComponent("OfflineMedia", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
    func importLocal(_ input: URL) {
        do {
            let accessed = input.startAccessingSecurityScopedResource()
            defer { if accessed { input.stopAccessingSecurityScopedResource() } }
            let ext = input.pathExtension.lowercased()
            guard ["mp4","mov","m4v"].contains(ext) else { error = "Choose an MP4, MOV or M4V file."; return }
            let filename = UUID().uuidString + "." + ext
            let destination = try offlineFolder().appendingPathComponent(filename)
            try fm.copyItem(at: input, to: destination)
            let item = MediaItem(title: input.deletingPathExtension().lastPathComponent, url: destination, localFilename: filename)
            media.insert(item, at: 0); persist(); active = item
        } catch { self.error = error.localizedDescription }
    }
    func download(_ item: MediaItem) async {
        guard offlineURL(for: item) == nil, item.url.scheme == "https" else { return }
        if item.url.pathExtension.lowercased() == "m3u8" { hls.start(item); return }
        guard !downloading else { return }
        let ext = item.url.pathExtension.lowercased()
        guard ["mp4","mov","m4v"].contains(ext) else { error = "Offline saving supports direct MP4, MOV, M4V and downloadable HLS VOD."; return }
        downloading = true; directDownloadID = item.id; defer { downloading = false; directDownloadID = nil }
        do {
            let (temp, response) = try await URLSession.shared.download(from: item.url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), http.url?.scheme == "https", let mime = http.mimeType, mime.hasPrefix("video/") || mime == "application/octet-stream" else { throw RepositoryError.invalidResponse }
            let filename = UUID().uuidString + "." + ext
            let destination = try offlineFolder().appendingPathComponent(filename)
            try fm.moveItem(at: temp, to: destination)
            if let index = media.firstIndex(where: { $0.id == item.id }) { media[index].localFilename = filename; persist() }
            else { try? fm.removeItem(at: destination) }
        } catch { self.error = error.localizedDescription }
    }
    func removeOfflineCopy(_ item: MediaItem) {
        guard item.url.scheme != "file" else { error = "This is an imported local file. Remove the media item instead."; return }
        hls.cancelOrDelete(item.id)
        if let filename = item.localFilename, let folder = try? offlineFolder() {
            do { let url = folder.appendingPathComponent(filename); if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) } }
            catch { self.error = error.localizedDescription; return }
        }
        if let index = media.firstIndex(where: { $0.id == item.id }) { media[index].localFilename = nil; persist() }
    }
    func delete(_ item: MediaItem) {
        hls.cancelOrDelete(item.id)
        if let local = offlineURL(for: item) { try? fm.removeItem(at: local) }
        media.removeAll { $0.id == item.id }; persist()
    }
}

private struct GlassPanel<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        content.padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.10)))
    }
}

private struct CinemaBackground: View {
    var body: some View {
        ZStack {
            Color(red: 0.035, green: 0.043, blue: 0.075)
            LinearGradient(colors: [Color.indigo.opacity(0.45), .clear, Color.cyan.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }.ignoresSafeArea()
    }
}

struct RootView: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        TabView {
            HomeView().tabItem { Label("Home", systemImage: "house.fill") }
            UnifiedSearchView().tabItem { Label("Search", systemImage: "magnifyingglass") }
            SourcesView().tabItem { Label("Sources", systemImage: "square.stack.3d.up") }
            LibraryView().tabItem { Label("Library", systemImage: "rectangle.stack") }
            SettingsView().tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .tint(.cyan)
        .sheet(item: $state.active) { item in
            PlaybackView(item: item, playbackURL: state.offlineURL(for: item) ?? item.url).environmentObject(state)
        }
        .alert("AniChill", isPresented: Binding(get: { state.error != nil }, set: { if !$0 { state.error = nil } })) {
            Button("OK", role: .cancel) { state.error = nil }
        } message: { Text(state.error ?? "") }
    }
}

struct HomeView: View {
    @EnvironmentObject private var state: AppState
    @State private var address = ""
    @State private var title = ""
    @State private var showingFiles = false
    var body: some View {
        NavigationStack {
            ZStack {
                CinemaBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        HStack {
                            Image(systemName: "play.circle.fill").font(.system(size: 34)).foregroundStyle(.cyan)
                            Text("AniChill").font(.system(size: 34, weight: .bold, design: .rounded))
                        }
                        if let recent = state.media.first(where: { ($0.watchedFraction ?? 0) > 0.01 && ($0.watchedFraction ?? 1) < 0.95 }) {
                            Button { state.open(recent) } label: {
                                GlassPanel {
                                    VStack(alignment: .leading, spacing: 12) {
                                        Label("Continue watching", systemImage: "play.circle.fill").font(.headline).foregroundStyle(.cyan)
                                        Text(recent.title).font(.title2.bold()).foregroundStyle(.primary)
                                        ProgressView(value: recent.watchedFraction ?? 0).tint(.cyan)
                                    }
                                }
                            }.buttonStyle(.plain)
                        }
                        GlassPanel {
                            VStack(alignment: .leading, spacing: 14) {
                                NavigationLink { DiscoverSourcesView() } label: { Label("Discover installed sources", systemImage: "sparkle.magnifyingglass").font(.headline) }
                                NavigationLink { LocalWatchlistView() } label: { Label("Watchlist", systemImage: "bookmark").font(.headline) }
                                NavigationLink { DownloadsView() } label: { Label("Downloads", systemImage: "arrow.down.circle").font(.headline) }
                            }
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Discover AniChill").font(.title2.bold())
                            NavigationLink { DemoModuleView() } label: {
                                ZStack(alignment: .bottomLeading) {
                                    Image("anichill-motion").resizable().scaledToFill()
                                        .frame(height: 190).clipped()
                                    LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .center, endPoint: .bottom)
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("Motion demo").font(.title2.bold())
                                        Label("Play original preview", systemImage: "play.circle.fill").font(.subheadline.bold())
                                    }.padding(18).foregroundStyle(.white)
                                }.clipShape(RoundedRectangle(cornerRadius: 24))
                            }.buttonStyle(.plain)
                            Button {
                                state.addMedia(HLSFixture.previewURL, title: "HLS motion preview")
                            } label: {
                                GlassPanel { Label("Play HLS test stream", systemImage: "waveform.path").font(.headline) }
                            }.buttonStyle(.plain)
                        }
                        GlassPanel {
                            VStack(alignment: .leading, spacing: 14) {
                                Label("Open media", systemImage: "play.rectangle").font(.title2.bold())
                                TextField("Title (optional)", text: $title).textFieldStyle(.roundedBorder)
                                TextField("https://…", text: $address).textFieldStyle(.roundedBorder).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                                Button { state.addMedia(address, title: title) } label: {
                                    Label("Play link", systemImage: "play.fill").frame(maxWidth: .infinity)
                                }.buttonStyle(.borderedProminent).disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                Button { showingFiles = true } label: { Label("Open local video", systemImage: "folder") }.buttonStyle(.bordered)
                            }
                        }
                        if !state.media.isEmpty {
                            Text("Recent media").font(.title2.bold())
                            ForEach(state.media.prefix(5)) { item in
                                Button { state.open(item) } label: {
                                    GlassPanel {
                                        HStack {
                                            Image(systemName: "play.circle").font(.title2).foregroundStyle(.cyan)
                                            Text(item.title).foregroundStyle(.primary).lineLimit(2)
                                            Spacer()
                                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                        }
                                    }
                                }.buttonStyle(.plain)
                            }
                        }
                    }.padding(22).frame(maxWidth: 760)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .fileImporter(isPresented: $showingFiles, allowedContentTypes: [.movie]) { result in
                switch result { case .success(let url): state.importLocal(url); case .failure(let error): state.error = error.localizedDescription }
            }
        }
    }
}

struct SourcesView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var packages: InstalledModuleStore
    @State private var showingZIP = false
    @State private var address = ""
    @State private var query = ""
    @AppStorage("autoCheckSources") private var autoCheckSources = false
    var body: some View {
        NavigationStack {
            ZStack {
                CinemaBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        GlassPanel {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Add a repository").font(.headline)
                                NavigationLink("Test async module runtime") { AsyncPreviewView() }
                                NavigationLink("Browse network test source") { NetworkDemoView() }
                                Menu("Install original test source") {
                                    Button("Network Demo") { Task { await packages.inspectBundled("anichill-network-demo") } }
                                    Button("Discovery Demo") { Task { await packages.inspectBundled("anichill-discovery-demo") } }
                                    Button("Dynamic Demo") { Task { await packages.inspectBundled("anichill-dynamic-demo") } }
                                    Button("HLS Demo") { Task { await packages.inspectBundled("anichill-hls-demo") } }
                                }.disabled(packages.busy)
                                TextField("Repository JSON or GitHub URL", text: $address).textFieldStyle(.roundedBorder).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                                Button {
                                    Task { await state.importRepository(address) }
                                } label: {
                                    HStack { if state.importing { ProgressView() }; Text("Import catalogue") }.frame(maxWidth: .infinity)
                                }.buttonStyle(.borderedProminent).disabled(state.importing || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                Text("Inspect and save video modules. Open a saved module to review code and permissions or a signed publisher authorization.").font(.footnote).foregroundStyle(.secondary)
                                Button { showingZIP = true } label: { Label("Import module ZIP", systemImage: "doc.zipper") }.buttonStyle(.bordered).disabled(packages.busy)
                            }
                        }
                        if !packages.modules.isEmpty {
                            Text("Installed modules").font(.title2.bold())
                            if !packages.rememberedIDs.isEmpty {
                                Button("Enable remembered sources (\(packages.rememberedIDs.count))") { packages.enableRemembered() }.buttonStyle(.borderedProminent)
                            }
                            ForEach(packages.modules) { item in
                                GlassPanel {
                                    HStack {
                                        Image(systemName: "lock.doc").foregroundStyle(.cyan)
                                        VStack(alignment: .leading) {
                                            Text(item.manifest.name).font(.headline)
                                            Text(item.manifest.moduleVersion + (packages.sessionGrants[item.id] == nil ? " · Saved, inactive" : " · Search enabled")).font(.caption).foregroundStyle(.secondary)
                                            if packages.rememberedIDs.contains(item.id) { Text("Permissions remembered").font(.caption2).foregroundStyle(.secondary) }
                                            NavigationLink("Review authorization") { ModuleAuthorizationView(item: item) }.font(.caption)
                                            if packages.sessionGrants[item.id] != nil {
                                                Button("Disable combined search") { packages.deactivate(item) }.font(.caption)
                                            }
                                        }
                                        Spacer()
                                        Button(role: .destructive) { packages.remove(item) } label: { Image(systemName: "trash") }.accessibilityLabel("Remove module")
                                    }
                                }
                            }
                        }
                        if !state.repositories.isEmpty {
                            HStack {
                                TextField("Search video modules", text: $query).textFieldStyle(.roundedBorder)
                                Button { Task { await state.refreshRepositories() } } label: { Image(systemName: "arrow.clockwise") }.disabled(state.importing)
                            }
                            Toggle("Automatically check for module changes", isOn: $autoCheckSources)
                            ForEach(state.repositories) { repo in
                                GlassPanel {
                                    VStack(alignment: .leading, spacing: 12) {
                                        HStack {
                                            Text(repo.index.name).font(.title3.bold())
                                            Spacer()
                                            Button(role: .destructive) { state.removeRepository(repo) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                                        }
                                        Text("\(repo.index.modules.filter(\.isVideo).count) video modules").font(.caption).foregroundStyle(.secondary)
                                        Button("Refresh") { Task { await state.importRepository(repo.url) } }.disabled(state.importing)
                                        ForEach(repo.index.modules.filter { $0.isVideo && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.category.localizedCaseInsensitiveContains(query)) }) { module in
                                            Divider()
                                            NavigationLink {
                                                ModuleDetail(module: module, repositoryURL: repo.url)
                                            } label: {
                                                HStack(spacing: 12) {
                                                    Image(systemName: "film.stack").font(.title2).foregroundStyle(.cyan).frame(width: 38)
                                                    VStack(alignment: .leading, spacing: 4) {
                                                        Text(module.title).font(.headline).foregroundStyle(.primary)
                                                        if let status = packages.updateStatus(module, repositoryURL: repo.url), status == .versionChanged || status == .republished {
                                                            Text(status == .republished ? "Digest changed" : "Version changed").font(.caption.bold()).foregroundStyle(.orange)
                                                        }
                                                        Text([module.category, module.version, module.presentation?.language].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                                                    }
                                                    Spacer()
                                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                                }
                                            }.buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        } else {
                            ContentUnavailableView("No repositories", systemImage: "square.stack.3d.up", description: Text("Import a repository to browse its video modules."))
                        }
                    }.padding(20).frame(maxWidth: 800)
                }
            }.navigationTitle("Sources")
            .task { if autoCheckSources { await state.refreshRepositories() } }
            .fileImporter(isPresented: $showingZIP, allowedContentTypes: [.zip]) { result in
                switch result {
                case .success(let url): Task { await packages.inspectLocal(url) }
                case .failure(let error): packages.error = error.localizedDescription
                }
            }
            .sheet(item: Binding(get: { packages.pending }, set: { if $0 == nil { packages.cancelPending() } })) { item in
                InstallReviewView(item: item)
            }
            .alert("Module package", isPresented: Binding(get: { packages.error != nil }, set: { if !$0 { packages.error = nil } })) {
                Button("OK", role: .cancel) { packages.error = nil }
            } message: { Text(packages.error ?? "") }
        }
    }
}

struct ModuleDetail: View {
    let module: ModuleInfo
    let repositoryURL: String
    @EnvironmentObject private var packages: InstalledModuleStore
    var body: some View {
        List {
            Section("Module") {
                LabeledContent("Name", value: module.title)
                LabeledContent("Version", value: module.version ?? "Unknown")
                LabeledContent("Category", value: module.category)
                LabeledContent("Language", value: module.presentation?.language ?? "Unknown")
                LabeledContent("Signature metadata", value: module.signature == nil ? "Not provided" : "Present · unverified")
                LabeledContent("Runtime", value: "Inactive")
                if SourceCompatibility.evaluate(module).readyForInspection {
                    Button {
                        Task { await packages.inspectRemote(module, repositoryURL: repositoryURL) }
                    } label: {
                        HStack { if packages.busy { ProgressView() }; Text(packages.updateStatus(module, repositoryURL: repositoryURL) == .versionChanged ? "Review changed version" : "Download and inspect") }
                    }.disabled(packages.busy)
                }
            }
            Section("Compatibility check") {
                ForEach(SourceCompatibility.evaluate(module).notes, id: \.self) { Text($0).font(.caption) }
            }
            if let changes = module.changelog, !changes.isEmpty {
                Section("Release notes") { ForEach(changes.indices, id: \.self) { index in Text(changes[index]) } }
            }
        }.navigationTitle(module.title)
    }
}

struct LibraryView: View {
    @EnvironmentObject private var state: AppState
    @State private var filter = "All"
    @State private var query = ""
    @State private var pendingDelete: MediaItem?
    private var shown: [MediaItem] {
        state.media.filter { item in
            guard query.isEmpty || item.title.localizedCaseInsensitiveContains(query) else { return false }
            switch filter {
            case "Offline": return state.offlineURL(for: item) != nil || state.hls.isDownloading(item.id) || state.hls.records[item.id]?.failure != nil
            case "Favorites": return item.favorite == true
            case "Watching": return (item.watchedFraction ?? 0) > 0 && (item.watchedFraction ?? 0) < 0.95
            case "Watched": return (item.watchedFraction ?? 0) >= 0.95
            default: return true
            }
        }
    }
    var body: some View {
        NavigationStack {
            ZStack {
                CinemaBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(["All","Watching","Watched","Favorites","Offline"], id: \.self) { name in
                                    Button(name) { filter = name }
                                        .buttonStyle(.bordered).tint(filter == name ? .cyan : .gray)
                                }
                            }
                        }
                        NavigationLink { DownloadsView() } label: { Label("Manage downloads", systemImage: "arrow.down.circle").padding(12) }
                        NavigationLink { LocalWatchlistView() } label: {
                            HStack { Label("Series watchlist", systemImage: "bookmark.fill"); Spacer(); Text("\(state.watchlist.count)").foregroundStyle(.secondary); Image(systemName: "chevron.right") }
                                .padding(16).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
                        }
                        if shown.isEmpty {
                            ContentUnavailableView("No matching media", systemImage: "rectangle.stack", description: Text("Open a link, local file or change your filter."))
                        }
                        ForEach(shown) { item in
                            GlassPanel {
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack {
                                        Button { state.open(item) } label: {
                                            HStack {
                                                Image(systemName: "play.circle.fill").font(.title).foregroundStyle(.cyan)
                                                VStack(alignment: .leading) {
                                                    Text(item.title).foregroundStyle(.primary)
                                                    Text(state.offlineURL(for: item) == nil ? "Streaming link" : "Available offline").font(.caption).foregroundStyle(.secondary)
                                                }
                                            }
                                        }.buttonStyle(.plain)
                                        Spacer()
                                        Button { state.toggleFavorite(item) } label: { Image(systemName: item.favorite == true ? "heart.fill" : "heart") }.accessibilityLabel("Toggle favorite")
                                        Menu {
                                            Button((item.watchedFraction ?? 0) >= 0.95 ? "Reset watch progress" : "Mark watched") {
                                                state.setWatched(item, watched: (item.watchedFraction ?? 0) < 0.95)
                                            }
                                            if state.offlineURL(for: item) == nil && !state.hls.isDownloading(item.id) {
                                                Button("Save offline") { Task { await state.download(item) } }.disabled(state.downloading)
                                            }
                                            Button("Remove media", role: .destructive) { pendingDelete = item }
                                        } label: { Image(systemName: "ellipsis.circle") }
                                    }
                                    if let fraction = item.watchedFraction {
                                        ProgressView(value: fraction).tint(.cyan)
                                        Text(fraction >= 0.95 ? "Watched" : "\(Int(fraction * 100))% watched").font(.caption).foregroundStyle(.secondary)
                                    }
                                    if let episode = item.episode {
                                        Text(episode.seriesTitle + " · " + episode.key.language.uppercased()).font(.caption).foregroundStyle(.secondary)
                                        LocalSeriesNavigation(title: LocalWatchTitle(key: episode.key.title, title: episode.seriesTitle, sourceName: episode.key.title.sourceID, cardID: episode.key.title.reference))

                                    }
                                    if state.hls.isDownloading(item.id) {
                                        ProgressView(value: state.hls.fractions[item.id] ?? 0).tint(.cyan)
                                        Button("Cancel HLS download") { state.hls.cancelOrDelete(item.id) }.font(.caption)
                                    }
                                    if let failure = state.hls.records[item.id]?.failure { Text(failure).font(.caption).foregroundStyle(.orange) }
                                }
                            }
                        }
                    }.padding(20).frame(maxWidth: 800)
                }
            }.navigationTitle("Library")
                .searchable(text: $query, prompt: "Find saved media")
                .alert("Remove media?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
                    Button("Remove", role: .destructive) { if let item = pendingDelete { state.delete(item) }; pendingDelete = nil }
                    Button("Cancel", role: .cancel) { pendingDelete = nil }
                } message: { Text("This also removes its offline copy, if saved.") }
        }
    }
}

struct SettingsView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("Playback") {
                    LabeledContent("Engine", value: "AVPlayer")
                    LabeledContent("MPV integration", value: "Planned")
                }
                Section("Privacy") { Text("Watch progress, favorites and watchlists stay on this device. No account required.").font(.footnote) }
                Section("About") {
                    LabeledContent("AniChill", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.12.0")
                    Text("Use media you have permission to access or save.").font(.footnote).foregroundStyle(.secondary)
                }
            }.navigationTitle("Settings")
        }
    }
}
