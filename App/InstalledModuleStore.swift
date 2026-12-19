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
    @Published private(set) var sessionGrants: [String: VerifiedModuleGrant] = [:]
    @Published private(set) var busy = false
    @Published var error: String?
    @Published var pending: InstalledModule?
    private var pendingData: Data?
    private let fm = FileManager.default
    private let defaults = UserDefaults.standard
    private struct SavedApproval: Codable { let key: String; let envelope: String }

    init() {
        do {
            let index = try directory().appendingPathComponent("index.json")
            if fm.fileExists(atPath: index.path) {
                modules = try JSONDecoder().decode([InstalledModule].self, from: Data(contentsOf: index))
            }
        } catch { self.error = error.localizedDescription }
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

    private func prepare(_ package: InspectedModulePackage, data: Data, origin: String, hashMatched: Bool, repositoryURL: String? = nil) {
        pendingData = data
        pending = InstalledModule(manifest: package.manifest, sha256: package.digest, origin: origin, catalogueHashMatched: hashMatched, installedAt: Date(), repositoryURL: repositoryURL)
    }

    func cancelPending() { pending = nil; pendingData = nil }

    func confirmPending() {
        guard let item = pending, let bytes = pendingData else { return }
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
                revokeApproval(previous)
                sessionGrants.removeValue(forKey: previous.id)
            }
            cancelPending()
        } catch { self.error = error.localizedDescription }
    }

    func saveApproval(_ item: InstalledModule, key: String, envelope: String) throws {
        guard let bytes = Data(base64Encoded: key.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw ModuleGrantError.invalid }
        let package = try load(item)
        _ = try VerifiedModuleGrant.verify(Data(envelope.utf8), trustedKey: bytes, manifest: package.manifest, digest: package.digest)
        defaults.set(try JSONEncoder().encode(SavedApproval(key: key, envelope: envelope)), forKey: "moduleApproval." + item.sha256)
    }

    func savedApproval(_ item: InstalledModule) -> (String, String)? {
        guard let data = defaults.data(forKey: "moduleApproval." + item.sha256),
              let approval = try? JSONDecoder().decode(SavedApproval.self, from: data) else { return nil }
        return (approval.key, approval.envelope)
    }

    func revokeApproval(_ item: InstalledModule) { defaults.removeObject(forKey: "moduleApproval." + item.sha256); deactivate(item) }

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

    func deactivate(_ item: InstalledModule) { sessionGrants.removeValue(forKey: item.id) }

    func remove(_ item: InstalledModule) {
        do {
            try persist(modules.filter { $0.id != item.id })
            revokeApproval(item)
            deactivate(item)
            if !modules.contains(where: { $0.sha256 == item.sha256 }) {
                try? fm.removeItem(at: directory().appendingPathComponent(item.sha256 + ".zip"))
            }
        } catch { self.error = error.localizedDescription }
    }
}
