import Foundation
import LibraryCore
import Observation
import SourceEngine

struct InstalledModule: Codable, Hashable, Identifiable, Sendable {
    var manifest: ModuleManifest
    var sha256: String
    var permissions: ModulePermissions
    /// The repository it came from; nil for built-in and imported files.
    var repositoryURL: URL?
    var isSigned: Bool
    var iconUrl: String?
    var category: String?
    var enabled: Bool
    var order: Int
    var installedAt: Date
    var id: String { manifest.id }
    var name: String { manifest.name }
}

/// A downloaded, checked package waiting for the Quick Review sheet.
struct PendingModule: Identifiable, Hashable, Sendable {
    let package: ModulePackage
    let permissions: ModulePermissions
    let need: ReviewNeed
    let repositoryURL: URL?
    let isSigned: Bool
    let iconUrl: String?
    let category: String?
    let replacing: String?
    var id: String { package.manifest.id }
    static func == (a: PendingModule, b: PendingModule) -> Bool { a.package.sha256 == b.package.sha256 && a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(package.sha256) }
}

struct PrepareResult: Sendable {
    var pending: [PendingModule] = []
    var failures: [(name: String, message: String)] = []
}

struct SourceHealth: Hashable, Sendable {
    var lastError: String?
    var failuresInRow = 0
    var lastSuccess: Date?
}

struct SourceSearchResult: Identifiable, Sendable {
    var module: InstalledModule
    var items: [SourceItem]
    var error: String?
    var id: String { module.id }
}

@MainActor @Observable
final class SourceManager {
    private(set) var repositories: [ModuleRepository] = []
    private(set) var modules: [InstalledModule] = []
    private(set) var health: [String: SourceHealth] = [:]
    private(set) var isRefreshing = false
    private(set) var loaded = false

    @ObservationIgnored private var approvals: [String: ModuleApproval] = [:]
    @ObservationIgnored private var clients: [(id: String, sha: String, task: Task<SourceClient, Error>)] = []
    @ObservationIgnored private var searchCache: [String: (items: [SourceItem], at: Date)] = [:]
    @ObservationIgnored private var episodeCache: [String: (episodes: [SourceEpisode], at: Date)] = [:]
    @ObservationIgnored private let store: LibraryStore
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let session: URLSession

    init(store: LibraryStore, folder: URL) {
        self.store = store
        self.folder = folder
        let configuration = URLSessionConfiguration.default
        configuration.requestCachePolicy = .reloadRevalidatingCacheData
        configuration.timeoutIntervalForRequest = 25
        session = URLSession(configuration: configuration)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    var enabled: [InstalledModule] { modules.filter(\.enabled) }
    subscript(_ id: String) -> InstalledModule? { modules.first { $0.id == id } }

    func load() async {
        repositories = (try? await store.all("repository", as: ModuleRepository.self)) ?? []
        modules = ((try? await store.all("module", as: InstalledModule.self)) ?? []).sorted { $0.order < $1.order }
        for approval in (try? await store.all("approval", as: ModuleApproval.self)) ?? [] { approvals[approval.moduleId] = approval }
        loaded = true
    }

    // MARK: Repositories

    @discardableResult
    func addRepository(_ input: String) async throws -> ModuleRepository {
        var lastError: Error = RepositoryError.notFound
        for url in try ModuleRepository.candidates(for: input) {
            do {
                let repository = try await fetchRepository(url)
                await keep(repository)
                return repository
            } catch let error as RepositoryError where error == .notFound || error == .notARepository {
                lastError = error
            }
        }
        throw lastError
    }

    private func fetchRepository(_ url: URL) async throws -> ModuleRepository {
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw status == 404 ? RepositoryError.notFound : RepositoryError.http(status) }
        let pinned = repositories.first { $0.url == url }?.publisher
        return try await Task.detached(priority: .userInitiated) { try ModuleRepository.decode(data, url: url, pinned: pinned) }.value
    }

    private func keep(_ repository: ModuleRepository) async {
        if let index = repositories.firstIndex(where: { $0.id == repository.id }) { repositories[index] = repository } else { repositories.append(repository) }
        try? await store.put("repository", id: repository.id, repository)
    }

    func removeRepository(_ repository: ModuleRepository) async {
        repositories.removeAll { $0.id == repository.id }
        try? await store.delete("repository", id: repository.id)
    }

    /// Refreshes every repository. One failing doesn't stop the others.
    func refreshRepositories(olderThan age: TimeInterval = 0) async -> [String] {
        guard !isRefreshing else { return [] }
        isRefreshing = true
        defer { isRefreshing = false }
        var problems: [String] = []
        for repository in repositories where Date().timeIntervalSince(repository.fetchedAt) >= age {
            do { await keep(try await fetchRepository(repository.url)) } catch { problems.append("\(repository.name): \(error.localizedDescription)") }
        }
        return problems
    }

    func listing(for module: InstalledModule) -> ModuleListing? {
        repositories.first { $0.url == module.repositoryURL }?.modules.first { $0.moduleId == module.id }
    }

    var updates: [(module: InstalledModule, listing: ModuleListing, repository: ModuleRepository)] {
        modules.compactMap { module in
            guard let repository = repositories.first(where: { $0.url == module.repositoryURL }),
                  let listing = repository.modules.first(where: { $0.moduleId == module.id }),
                  VersionOrder.isNewer(listing.version, than: module.manifest.version) else { return nil }
            return (module, listing, repository)
        }
    }

    // MARK: Installing

    /// Downloads and checks packages. Nothing runs until `install` is called
    /// with the user's approval.
    func prepare(_ listings: [ModuleListing], from repository: ModuleRepository) async -> PrepareResult {
        await withTaskGroup(of: (Int, Result<PendingModule, Error>).self) { group in
            var result = PrepareResult(), ordered: [Int: PendingModule] = [:]
            var next = 0
            func enqueue() {
                guard next < listings.count else { return }
                let index = next, listing = listings[index]
                next += 1
                group.addTask { [self] in
                    do { return (index, .success(try await self.download(listing, repository))) } catch { return (index, .failure(error)) }
                }
            }
            for _ in 0..<4 { enqueue() }
            for await (index, outcome) in group {
                switch outcome {
                case .success(let pending): ordered[index] = pending
                case .failure(let error): result.failures.append((listings[index].name, error.localizedDescription))
                }
                enqueue()
            }
            result.pending = ordered.sorted { $0.key < $1.key }.map(\.value)
            return result
        }
    }

    private func download(_ listing: ModuleListing, _ repository: ModuleRepository) async throws -> PendingModule {
        guard let url = URL(string: listing.packageUrl) else { throw PackageError.unreadable }
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw RepositoryError.http(status) }
        return try await inspect(data, listing: listing, repository: repository)
    }

    func inspect(_ data: Data, listing: ModuleListing? = nil, repository: ModuleRepository? = nil) async throws -> PendingModule {
        let (package, permissions) = try await Task.detached(priority: .userInitiated) {
            let package = try ModulePackage(data: data, listing: listing)
            return (package, ModulePermissions(package: package))
        }.value
        let signed = repository?.trust == .signed
        let installed = self[package.manifest.id]
        return PendingModule(
            package: package, permissions: permissions,
            need: .evaluate(sha256: package.sha256, permissions: permissions, approval: approvals[package.manifest.id],
                            updateIsVerified: signed && installed?.repositoryURL == repository?.url),
            repositoryURL: repository?.url, isSigned: signed,
            iconUrl: listing?.iconUrl ?? package.manifest.iconUrl, category: listing?.category ?? package.manifest.category,
            replacing: installed?.manifest.version
        )
    }

    /// Records the approval, saves the packages and switches them on.
    func install(_ pending: [PendingModule], limitToListedHosts: Set<String> = []) async throws {
        for item in pending {
            let manifest = item.package.manifest
            try item.package.archive.write(to: folder.appendingPathComponent(item.package.sha256 + ".zip"), options: .atomic)
            let limit = limitToListedHosts.contains(manifest.id) || (item.need == .carryOver && approvals[manifest.id]?.limitToListedHosts == true)
            let approval = ModuleApproval(moduleId: manifest.id, sha256: item.package.sha256, permissions: item.permissions, limitToListedHosts: limit)
            let old = self[manifest.id]
            let module = InstalledModule(
                manifest: manifest, sha256: item.package.sha256, permissions: item.permissions, repositoryURL: item.repositoryURL,
                isSigned: item.isSigned, iconUrl: item.iconUrl, category: item.category,
                enabled: old?.enabled ?? true, order: old?.order ?? (modules.map(\.order).max() ?? -1) + 1, installedAt: Date()
            )
            try await store.put("approval", id: manifest.id, approval)
            try await store.put("module", id: manifest.id, module)
            approvals[manifest.id] = approval
            if let index = modules.firstIndex(where: { $0.id == manifest.id }) { modules[index] = module } else { modules.append(module) }
            health[manifest.id] = nil
            forget(manifest.id)
            if let old, old.sha256 != module.sha256 { try? FileManager.default.removeItem(at: folder.appendingPathComponent(old.sha256 + ".zip")) }
        }
    }

    func installBuiltIn(_ name: String) async throws {
        guard let url = Bundle.main.url(forResource: name, withExtension: "zip") else { throw PackageError.unreadable }
        try await install([inspect(Data(contentsOf: url))])
    }

    func remove(_ module: InstalledModule) async {
        modules.removeAll { $0.id == module.id }
        approvals[module.id] = nil
        forget(module.id)
        try? await store.delete("module", id: module.id)
        try? await store.delete("approval", id: module.id)
        try? await store.removeBindings(module: module.id)
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(module.sha256 + ".zip"))
    }

    func setEnabled(_ module: InstalledModule, _ enabled: Bool) async {
        guard let index = modules.firstIndex(where: { $0.id == module.id }) else { return }
        modules[index].enabled = enabled
        if !enabled { forget(module.id) }
        try? await store.put("module", id: module.id, modules[index])
    }

    func move(from offsets: IndexSet, to destination: Int) async {
        modules.move(fromOffsets: offsets, toOffset: destination)
        for index in modules.indices { modules[index].order = index }
        for module in modules { try? await store.put("module", id: module.id, module) }
    }

    func approval(for id: String) -> ModuleApproval? { approvals[id] }

    // MARK: Running

    /// Returns a running client, starting the module if needed. The five most
    /// recently used stay loaded.
    func client(_ id: String) async throws -> SourceClient {
        guard let module = self[id], let approval = approvals[id] else { throw ModuleError.stopped }
        if let index = clients.firstIndex(where: { $0.id == id && $0.sha == module.sha256 }) {
            let entry = clients.remove(at: index)
            clients.append(entry)
            return try await entry.task.value
        }
        let file = folder.appendingPathComponent(module.sha256 + ".zip")
        let task = Task.detached(priority: .userInitiated) {
            let package = try ModulePackage(data: Data(contentsOf: file))
            return try SourceClient(package: package, approval: approval, transport: URLSessionTransport())
        }
        clients.append((id, module.sha256, task))
        while clients.count > 5 { Self.close(clients.removeFirst().task) }
        do { return try await task.value } catch {
            clients.removeAll { $0.id == id }
            throw error
        }
    }

    private static func close(_ task: Task<SourceClient, Error>) {
        // Leaves time for a call that is still finishing.
        Task.detached {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            (try? await task.value)?.runtime.close()
        }
    }

    private func forget(_ id: String) {
        clients.filter { $0.id == id }.forEach { Self.close($0.task) }
        clients.removeAll { $0.id == id }
        searchCache = searchCache.filter { !$0.key.hasPrefix(id + "|") }
        episodeCache = episodeCache.filter { !$0.key.hasPrefix(id + "|") }
    }

    /// Runs one operation and keeps the source's health record current.
    func run<T: Sendable>(_ id: String, _ work: @Sendable (SourceClient) async throws -> T) async throws -> T {
        do {
            let value = try await work(try await client(id))
            health[id] = SourceHealth(lastError: nil, failuresInRow: 0, lastSuccess: Date())
            return value
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            var record = health[id] ?? SourceHealth()
            record.lastError = error.localizedDescription
            record.failuresInRow += 1
            health[id] = record
            // A source stuck in a loop never answers again, so start it afresh.
            if error as? ModuleError == .timedOut { forget(id) }
            throw error
        }
    }

    func search(_ query: String, in id: String) async throws -> [SourceItem] {
        let key = id + "|" + query.lowercased()
        if let hit = searchCache[key], Date().timeIntervalSince(hit.at) < 600 { return hit.items }
        let items = try await run(id) { try await $0.search(query) }
        if searchCache.count > 200 { searchCache.removeAll() }
        searchCache[key] = (items, Date())
        return items
    }

    func episodes(_ ref: String, in id: String, refresh: Bool = false) async throws -> [SourceEpisode] {
        let key = id + "|" + ref
        if !refresh, let hit = episodeCache[key], Date().timeIntervalSince(hit.at) < 900 { return hit.episodes }
        let episodes = try await run(id) { try await $0.episodes(ref) }
        if !episodes.isEmpty { episodeCache[key] = (episodes, Date()) }
        return episodes
    }

    /// Searches every enabled source, four at a time, reporting each as it
    /// answers. A failing source reports its own error.
    func searchEverywhere(_ query: String) -> AsyncStream<SourceSearchResult> {
        let targets = enabled
        return AsyncStream { continuation in
            let task = Task { @MainActor in
                await withTaskGroup(of: Void.self) { group in
                    var next = 0
                    func enqueue() {
                        guard next < targets.count, !Task.isCancelled else { return }
                        let module = targets[next]
                        next += 1
                        group.addTask { @MainActor [self] in
                            do {
                                let items = try await self.search(query, in: module.id)
                                continuation.yield(SourceSearchResult(module: module, items: items))
                            } catch is CancellationError {
                            } catch {
                                continuation.yield(SourceSearchResult(module: module, items: [], error: error.localizedDescription))
                            }
                        }
                    }
                    for _ in 0..<4 { enqueue() }
                    for await _ in group { enqueue() }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Matching

    /// Finds a title in one source: the saved match first, then a search.
    /// Returns nil when nothing is close enough to accept without asking.
    func match(_ title: Title, in id: String) async throws -> SourceBinding? {
        if let saved = try? await store.binding(title.key, id) { return saved }
        var best: (score: Double, item: SourceItem)?
        // Sources differ in which name they list, so try the main ones.
        var queries: [String] = []
        for name in [title.name, title.romaji].compactMap({ $0 }) + title.synonyms.prefix(1) where !queries.contains(name) { queries.append(name) }
        for query in queries.prefix(3) {
            for item in try await search(query, in: id) {
                let score = TitleMatcher.score(title, names: [item.title] + item.alternativeTitles, year: item.year, format: item.format, anilistId: item.anilistId)
                if score > best?.score ?? 0 { best = (score, item) }
            }
            if let best, best.score >= 0.97 { break }
        }
        guard let best, best.score >= TitleMatcher.confident else { return nil }
        let binding = SourceBinding(titleKey: title.key, moduleId: id, ref: best.item.ref, name: best.item.title)
        try? await store.bind(binding)
        return binding
    }

    func bind(_ title: Title, to item: SourceItem) async {
        try? await store.bind(SourceBinding(titleKey: title.key, moduleId: item.moduleId, ref: item.ref, name: item.title, manual: true))
    }
}

extension Title {
    /// A title that exists only in a source, not on AniList.
    init(_ item: SourceItem) {
        self.init(key: "source:" + item.id, name: item.title, synonyms: item.alternativeTitles, summary: item.summary, poster: item.image,
                  genres: item.genres, year: item.year, format: item.format?.uppercased() == "MOVIE" ? "MOVIE" : item.format)
    }

    var sourceReference: (module: String, ref: String)? {
        guard key.hasPrefix("source:") else { return nil }
        let parts = key.dropFirst(7).split(separator: "|", maxSplits: 1).map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }
}
