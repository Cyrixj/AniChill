import Foundation
import SwiftUI
import AniChillCore

struct InstalledModule: Codable, Identifiable, Equatable {
    let manifest: ModuleManifest
    let sha256: String
    let origin: String
    let catalogueHashMatched: Bool
    let installedAt: Date
    var repositoryURL: String? = nil
    var id: String { manifest.id }
}

/// Local storage contains only inspected archives and metadata. No module is activated
/// by saving it. Same-ID updates are explicit and preserve the previous archive until
/// replacement metadata has been persisted.
@MainActor
final class InstalledModuleStore: ObservableObject {
    @Published private(set) var modules: [InstalledModule] = []
    @Published private(set) var priorityID: String?
    private struct CachedCards {
        let grant: VerifiedModuleGrant
        let date: Date
        let cards: [ModuleCard]
    }
    private var catalogueCache: [String:CachedCards] = [:]
    var orderedModules: [InstalledModule] {
        guard let priorityID, let first = modules.first(where: { $0.id == priorityID }) else { return modules }
        return [first] + modules.filter { $0.id != priorityID }
    }
    func prioritize(_ item: InstalledModule) {
        priorityID = priorityID == item.id ? nil : item.id
        defaults.set(priorityID, forKey: "prioritySource")
    }
    func cachedCards(_ query: String, grant: VerifiedModuleGrant) -> [ModuleCard]? {
        let key = grant.payload.moduleId + "\n" + query
        guard let entry = catalogueCache[key], entry.grant == grant, Date().timeIntervalSince(entry.date) < 120 else { return nil }
        return entry.cards
    }
    func cacheCards(_ cards: [ModuleCard], query: String, grant: VerifiedModuleGrant) {
        catalogueCache = catalogueCache.filter { Date().timeIntervalSince($0.value.date) < 120 }
        if catalogueCache.count >= 32, let oldest = catalogueCache.min(by: { $0.value.date < $1.value.date })?.key { catalogueCache.removeValue(forKey: oldest) }
        catalogueCache[grant.payload.moduleId + "\n" + query] = CachedCards(grant: grant, date: Date(), cards: Array(cards.prefix(100)))
    }
    @Published private(set) var rememberedIDs: Set<String> = []
    @Published private(set) var sessionGrants: [String: VerifiedModuleGrant] = [:]
    @Published private(set) var busy = false
    @Published var error: String?
    @Published var pending: InstalledModule?
    private var pendingData: Data?
    private let fm = FileManager.default
    private let defaults = UserDefaults.standard
    private struct SavedApproval: Codable { let key: String; let envelope: String }
    private func updateRemembered() {
        rememberedIDs = Set(modules.filter { defaults.data(forKey: "reviewedScope." + $0.sha256) != nil || savedApproval($0) != nil }.map(\.id))
    }

    init() {
        priorityID = defaults.string(forKey: "prioritySource")
        do {
            let index = try directory().appendingPathComponent("index.json")
            if fm.fileExists(atPath: index.path) {
                modules = try JSONDecoder().decode([InstalledModule].self, from: Data(contentsOf: index))
            }
        } catch { self.error = error.localizedDescription }
        updateRemembered()
    }

    private func directory() throws -> URL {
        let appSupport = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let root = appSupport.appendingPathComponent("InspectedModules", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func persist(_ updated: [InstalledModule]) throws {
        let index = try directory().appendingPathComponent("index.json")
        try JSONEncoder().encode(updated).write(to: index, options: .atomic)
        modules = updated
        updateRemembered()
    }

    func inspectBundled(_ resource: String) async {
        guard !busy, ["anichill-network-demo","anichill-discovery-demo","anichill-hls-demo","anichill-dynamic-demo"].contains(resource) else { return }
        busy = true; defer { busy = false }
        do {
            guard let url = Bundle.main.url(forResource: resource, withExtension: "zip") else { throw ModuleRuntimeError.unavailable }
            let data = try Data(contentsOf: url)
            let package = try ModulePackageInspector.inspect(data)
            let expected = ["anichill-network-demo":NetworkDemo.packageDigest,"anichill-discovery-demo":NetworkDemo.discoveryDigest,"anichill-hls-demo":HLSFixture.moduleDigest,"anichill-dynamic-demo":NetworkDemo.dynamicDigest]
            guard package.digest == expected[resource] else { throw ModuleGrantError.mismatch }
            prepare(package, data: data, origin: "Bundled original source", hashMatched: true)
        } catch { self.error = error.localizedDescription }
    }

    func inspectLocal(_ url: URL) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let length = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard length <= ModulePackageInspector.maxArchiveBytes else { throw ModulePackageError.tooLarge }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let package = try await Task.detached { try ModulePackageInspector.inspect(data) }.value
            prepare(package, data: data, origin: "Local ZIP", hashMatched: false)
        } catch { self.error = error.localizedDescription }
    }

    func inspectRemote(_ module: ModuleInfo, repositoryURL: String) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            let data = try await ModulePackageDownload.fetch(module)
            let inspected = try await Task.detached { try ModulePackageInspector.inspect(data, expected: module) }.value
            prepare(inspected, data: data, origin: "Repository", hashMatched: true, repositoryURL: repositoryURL)
        } catch { self.error = error.localizedDescription }
    }

    struct BatchOutcome: Identifiable {
        let id: String
        let title: String
        let message: String
        let succeeded: Bool
    }
    @Published private(set) var batchOutcomes: [BatchOutcome] = []
    @Published private(set) var batchCurrent = ""
    func installBatch(_ selected: [ModuleInfo], repositoryURL: String) async {
        guard !busy, !selected.isEmpty else { return }
        busy = true; batchOutcomes = []; defer { busy = false; batchCurrent = "" }
        for candidate in selected.prefix(8) {
            if Task.isCancelled { break }
            batchCurrent = candidate.title
            if modules.contains(where: { $0.id == candidate.id }) {
                batchOutcomes.append(.init(id: candidate.id,title: candidate.title,message: "Already installed. Use individual update review.",succeeded: false))
                continue
            }
            do {
                let bytes = try await ModulePackageDownload.fetch(candidate)
                let package = try await Task.detached { try ModulePackageInspector.inspect(bytes, expected: candidate) }.value
                try Task.checkCancellation()
                let target = try directory().appendingPathComponent(package.digest + ".zip")
                let item = InstalledModule(manifest: package.manifest, sha256: package.digest, origin: "Repository batch", catalogueHashMatched: true, installedAt: Date(), repositoryURL: repositoryURL)
                try bytes.write(to: target, options: .atomic)
                try persist((modules + [item]).sorted { $0.manifest.name.localizedCaseInsensitiveCompare($1.manifest.name) == .orderedAscending })
                batchOutcomes.append(.init(id: candidate.id,title: candidate.title,message: "Verified and saved inactive",succeeded: true))
            } catch {
                if Task.isCancelled { break }
                batchOutcomes.append(.init(id: candidate.id,title: candidate.title,message: SourceFailure.message(stage: "Inspect package", error: error),succeeded: false))
            }
        }
    }

    private func prepare(_ package: InspectedModulePackage, data: Data, origin: String, hashMatched: Bool, repositoryURL: String? = nil) {
        pendingData = data
        pending = InstalledModule(manifest: package.manifest, sha256: package.digest, origin: origin, catalogueHashMatched: hashMatched, installedAt: Date(), repositoryURL: repositoryURL)
    }

    func cancelPending() { pending = nil; pendingData = nil }

    @discardableResult func confirmPending(keepReviewOpen: Bool = false) -> Bool {
        guard let item = pending, let bytes = pendingData else { return false }
        do {
            let folder = try directory()
            let destination = folder.appendingPathComponent(item.sha256 + ".zip")
            try bytes.write(to: destination, options: .atomic)
            var updated = modules.filter { $0.id != item.id }
            let previous = modules.first { $0.id == item.id }
            updated.append(item)
            try persist(updated.sorted { $0.manifest.name.localizedCaseInsensitiveCompare($1.manifest.name) == .orderedAscending })
            if let previous, previous.sha256 != item.sha256, !modules.contains(where: { $0.sha256 == previous.sha256 }) {
                try? fm.removeItem(at: folder.appendingPathComponent(previous.sha256 + ".zip"))
                if let prior = sessionGrants[previous.id]?.payload ?? rememberedScope(previous),
                   let encoded = try? JSONEncoder().encode(prior) {
                    defaults.set(encoded, forKey: "previousReviewedScope." + previous.id)
                }
                revokeApproval(previous)
                sessionGrants.removeValue(forKey: previous.id)
            }
            if !keepReviewOpen { cancelPending() }
            return true
        } catch { self.error = error.localizedDescription; return false }
    }

    /// The single-tap demo is pinned to our own bundled ZIP and signed grant.
    func enableOriginalDemo() async {
        guard !busy, pending == nil else { return }
        await inspectBundled("anichill-network-demo")
        guard let item = pending, item.sha256 == NetworkDemo.packageDigest, confirmPending() else { return }
        do {
            guard let keyURL = Bundle.main.url(forResource: "anichill-demo-publisher", withExtension: "txt"),
                  let grantURL = Bundle.main.url(forResource: "anichill-demo-grant", withExtension: "json") else { throw ModuleRuntimeError.unavailable }
            let key = try String(contentsOf: keyURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            let envelope = try String(contentsOf: grantURL, encoding: .utf8)
            guard let keyData = Data(base64Encoded: key) else { throw ModuleGrantError.invalid }
            let grant = try VerifiedModuleGrant.verify(Data(envelope.utf8), trustedKey: keyData, manifest: item.manifest, digest: item.sha256)
            try activate(item, grant: grant)
            try saveApproval(item, key: key, envelope: envelope)
        } catch { self.error = error.localizedDescription }
    }

    func saveApproval(_ item: InstalledModule, key: String, envelope: String) throws {
        guard let bytes = Data(base64Encoded: key.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw ModuleGrantError.invalid }
        let package = try load(item)
        _ = try VerifiedModuleGrant.verify(Data(envelope.utf8), trustedKey: bytes, manifest: package.manifest, digest: package.digest)
        defaults.set(try JSONEncoder().encode(SavedApproval(key: key, envelope: envelope)), forKey: "moduleApproval." + item.sha256)
        updateRemembered()
    }

    func savedApproval(_ item: InstalledModule) -> (String, String)? {
        guard let data = defaults.data(forKey: "moduleApproval." + item.sha256),
              let approval = try? JSONDecoder().decode(SavedApproval.self, from: data) else { return nil }
        return (approval.key, approval.envelope)
    }

    /// Retain the prior scope only as a comparison baseline, never as authority.
    func previousReviewedScope(_ item: InstalledModule) -> ModuleGrantPayload? {
        guard let bytes = defaults.data(forKey: "previousReviewedScope." + item.id),
              let scope = try? JSONDecoder().decode(ModuleGrantPayload.self, from: bytes),
              scope.moduleId == item.id, scope.sha256 != item.sha256 else { return nil }
        return scope
    }

    func approveAndRemember(_ item: InstalledModule, grant: VerifiedModuleGrant) throws {
        // rememberReviewed re-inspects the installed archive and validates
        // the exact grant; on the main actor no update can interleave here.
        try rememberReviewed(item, grant: grant)
        sessionGrants[item.id] = grant
    }

    func rememberReviewed(_ item: InstalledModule, grant: VerifiedModuleGrant) throws {
        guard !grant.publisherVerified, grant.matches(try load(item)) else { throw ModuleGrantError.mismatch }
        defaults.set(try JSONEncoder().encode(grant.payload), forKey: "reviewedScope." + item.sha256)
        defaults.removeObject(forKey: "previousReviewedScope." + item.id)
        updateRemembered()
    }
    func rememberedScope(_ item: InstalledModule) -> ModuleGrantPayload? {
        guard let bytes = defaults.data(forKey: "reviewedScope." + item.sha256),
              let scope = try? JSONDecoder().decode(ModuleGrantPayload.self, from: bytes), scope.sha256 == item.sha256,
              scope.moduleId == item.id, scope.moduleVersion == item.manifest.moduleVersion else { return nil }
        return scope
    }
    func enableRemembered() {
        var failures = 0
        for item in modules where rememberedIDs.contains(item.id) {
            do {
                let package = try load(item)
                let grant: VerifiedModuleGrant
                if let scope = rememberedScope(item) {
                    guard package.script.utf8.count <= ModulePackageInspector.maxReviewBytes else { throw ModuleGrantError.invalid }
                    grant = try VerifiedModuleGrant.locallyReviewed(package: package, metadataURLs: scope.metadataURLs, mediaURLs: scope.mediaURLs, metadataRoutes: scope.metadataRoutes ?? [], jsonPostURLs: scope.jsonPostURLs ?? [], mediaRoutes: scope.mediaRoutes ?? [], mediaHeaders: scope.mediaHeaders ?? [:])
                } else if let (key, envelope) = savedApproval(item), let bytes = Data(base64Encoded: key.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    grant = try VerifiedModuleGrant.verify(Data(envelope.utf8), trustedKey: bytes, manifest: package.manifest, digest: package.digest)
                } else { throw ModuleGrantError.invalid }
                try activate(item, grant: grant)
            } catch { failures += 1 }
        }
        if failures > 0 { error = "\(failures) remembered source(s) could not be verified. Review them again." }
    }
    func forgetReviewed(_ item: InstalledModule) {
        defaults.removeObject(forKey: "reviewedScope." + item.sha256); deactivate(item); updateRemembered()
    }
    func revokeApproval(_ item: InstalledModule) { defaults.removeObject(forKey: "moduleApproval." + item.sha256); forgetReviewed(item) }

    func updateStatus(_ candidate: ModuleInfo, repositoryURL: String) -> ModuleUpdateStatus? {
        guard let item = modules.first(where: { $0.id == candidate.id }) else { return nil }
        return ModuleUpdateStatus.compare(id: item.id, version: item.manifest.moduleVersion, digest: item.sha256, repositoryURL: item.repositoryURL, candidate: candidate, candidateRepository: repositoryURL)
    }

    func load(_ item: InstalledModule) throws -> InspectedModulePackage {
        guard modules.contains(where: { $0 == item }),
              item.sha256.count == 64, item.sha256.allSatisfy({ "0123456789abcdef".contains($0) }) else { throw ModuleGrantError.mismatch }
        let url = try directory().appendingPathComponent(item.sha256 + ".zip")
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= ModulePackageInspector.maxArchiveBytes else { throw ModulePackageError.tooLarge }
        let package = try ModulePackageInspector.inspect(Data(contentsOf: url, options: .mappedIfSafe))
        guard package.digest == item.sha256, package.manifest == item.manifest else { throw ModuleGrantError.mismatch }
        return package
    }

    func activate(_ item: InstalledModule, grant: VerifiedModuleGrant) throws {
        guard grant.matches(try load(item)) else { throw ModuleGrantError.mismatch }
        sessionGrants[item.id] = grant
    }

    func deactivate(_ item: InstalledModule) {
        sessionGrants.removeValue(forKey: item.id)
        catalogueCache = catalogueCache.filter { $0.value.grant.payload.moduleId != item.id }
    }

    func remove(_ item: InstalledModule) {
        do {
            try persist(modules.filter { $0.id != item.id })
            revokeApproval(item)
            defaults.removeObject(forKey: "previousReviewedScope." + item.id)
            deactivate(item)
            if !modules.contains(where: { $0.sha256 == item.sha256 }) {
                try? fm.removeItem(at: directory().appendingPathComponent(item.sha256 + ".zip"))
            }
        } catch { self.error = error.localizedDescription }
    }
}
