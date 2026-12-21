import CryptoKit
import Foundation
import ZIPFoundation

public enum PackageError: LocalizedError, Equatable {
    case unreadable
    case tooLarge
    case unsafePath
    case missingManifest
    case missingScript
    case digestMismatch
    case identityMismatch
    case unsupportedType(String)
    case unsupportedContract(Int)
    case remoteCode

    public var errorDescription: String? {
        switch self {
        case .unreadable: return "The module file is damaged or isn't a ZIP archive."
        case .tooLarge: return "The module is larger than AniChill accepts."
        case .unsafePath: return "The module contains unsafe file paths, so it wasn't installed."
        case .missingManifest: return "The module has no manifest, so AniChill can't tell what it is."
        case .missingScript: return "The module has no script to run."
        case .digestMismatch: return "The download doesn't match the repository's checksum, so it wasn't installed."
        case .identityMismatch: return "The download is a different module from the one listed."
        case .unsupportedType(let type): return "This is a \(type) module. AniChill plays video modules."
        case .unsupportedContract(let version): return "This module needs contract version \(version), which AniChill doesn't support yet."
        case .remoteCode: return "This module loads code from the internet, which AniChill doesn't allow."
        }
    }
}

public struct ModuleManifest: Codable, Hashable, Sendable {
    public struct Caps: Codable, Hashable, Sendable {
        public var homeMaxResults: Int
        public var maxResponseBytes: Int
        public var timeoutMs: Int
        public var maxConcurrentRequests: Int
    }

    public var id: String
    public var name: String
    public var version: String
    public var contentType: String
    public var contractVersion: Int
    public var summary: String?
    public var releaseTrack: String?
    public var category: String?
    public var language: String?
    public var iconUrl: String?
    public var baseUrl: String?
    public var apiBaseUrl: String?
    public var entry: String?
    public var capabilities: [String]
    public var liveCategories: [String]
    public var caps: Caps

    public static let supportedContracts = 2...4

    init(_ json: JSONValue) throws {
        guard let id = json.text("id", "moduleId") else { throw PackageError.missingManifest }
        let config = json["config"]
        self.id = id
        name = json.text("name") ?? id
        version = json.text("moduleVersion", "version") ?? config?.text("moduleVersion") ?? "0"
        contentType = (json.text("contentType") ?? "video").lowercased()
        contractVersion = Int(json["contractVersion"]?.number ?? config?["contractVersion"]?.number ?? 2)
        summary = json.text("description")
        releaseTrack = json.text("releaseTrack") ?? config?.text("releaseTrack")
        let presentation = json["presentation"]
        category = presentation?.text("category")
        language = presentation?.text("language") ?? json.text("language")
        iconUrl = presentation?.text("iconUrl") ?? json.text("iconUrl")
        baseUrl = config?.text("baseUrl") ?? json.text("baseUrl")
        apiBaseUrl = config?.text("apiBaseUrl")
        let runtime = config?["runtime"]
        if let mode = runtime?.text("mode"), mode != "local" { throw PackageError.remoteCode }
        entry = runtime?.text("entry")
        capabilities = (config?["capabilities"]?.object ?? [:]).filter { $0.value.bool == true }.keys.sorted()
        liveCategories = config?["liveCategories"]?.array?.compactMap(\.text) ?? []
        let caps = config?["caps"]
        func bounded(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
            let value = caps?[key]?.number.map(Int.init) ?? fallback
            return min(max(value, range.lowerBound), range.upperBound)
        }
        self.caps = Caps(
            homeMaxResults: bounded("homeMaxResults", 60, 1...120),
            maxResponseBytes: bounded("maxResponseBytes", 5_242_880, 16_384...5_242_880),
            timeoutMs: bounded("timeoutMs", 20_000, 500...30_000),
            maxConcurrentRequests: bounded("maxConcurrentRequests", 6, 1...8)
        )
        guard contentType == "video" else { throw PackageError.unsupportedType(contentType) }
        guard Self.supportedContracts.contains(contractVersion) else { throw PackageError.unsupportedContract(contractVersion) }
    }

    public var supportsDiscovery: Bool { capabilities.contains("discovery_v1") }
    public var supportsLive: Bool { capabilities.contains("live_discovery_v1") }
}

/// A validated module archive, read entirely in memory.
public struct ModulePackage: Sendable {
    public let manifest: ModuleManifest
    public let script: String
    public let sha256: String
    public let archive: Data

    public static let maxArchiveBytes = 15 * 1024 * 1024
    static let maxExpandedBytes = 40 * 1024 * 1024
    static let maxEntries = 400

    public init(data: Data, listing: ModuleListing? = nil) throws {
        guard data.count <= Self.maxArchiveBytes else { throw PackageError.tooLarge }
        let digest = Self.digest(data)
        if let expected = listing?.sha256, expected != digest { throw PackageError.digestMismatch }
        guard let zip = try? Archive(data: data, accessMode: .read, pathEncoding: nil) else { throw PackageError.unreadable }

        var files: [String: Data] = [:]
        var expanded: UInt64 = 0
        var count = 0
        for entry in zip {
            count += 1
            guard count <= Self.maxEntries else { throw PackageError.tooLarge }
            let path = entry.path
            let parts = path.split(separator: "/", omittingEmptySubsequences: true)
            guard !path.hasPrefix("/"), !path.contains("\\"), !parts.contains(".."), entry.type != .symlink else {
                throw PackageError.unsafePath
            }
            guard entry.type == .file, parts.first != "__MACOSX", let leaf = parts.last, !leaf.hasPrefix(".") else { continue }
            expanded += entry.uncompressedSize
            guard expanded <= Self.maxExpandedBytes else { throw PackageError.tooLarge }
            let suffix = leaf.lowercased()
            guard suffix.hasSuffix(".json") || suffix.hasSuffix(".js") else { continue }
            var body = Data()
            do {
                _ = try zip.extract(entry) { chunk in
                    body.append(chunk)
                    if body.count > Self.maxExpandedBytes { throw PackageError.tooLarge }
                }
            } catch let error as PackageError {
                throw error
            } catch {
                throw PackageError.unreadable
            }
            files[parts.joined(separator: "/")] = body
        }

        // The manifest is the shallowest JSON file that names a module.
        let manifests = files.keys.filter { $0.lowercased().hasSuffix(".json") }
            .sorted { ($0.split(separator: "/").count, $0) < ($1.split(separator: "/").count, $1) }
        var found: (path: String, json: JSONValue)?
        for path in manifests {
            guard let body = files[path], let json = try? JSONDecoder().decode(JSONValue.self, from: body),
                  json.text("id", "moduleId") != nil else { continue }
            found = (path, json)
            break
        }
        guard let found else { throw PackageError.missingManifest }
        let manifest = try ModuleManifest(found.json)
        if let listing, listing.moduleId != manifest.id { throw PackageError.identityMismatch }

        let folder = found.path.split(separator: "/").dropLast().joined(separator: "/")
        let scripts = files.keys.filter { $0.lowercased().hasSuffix(".js") }.sorted()
        func inFolder(_ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }
        let chosen: String?
        if let entry = manifest.entry {
            if entry.contains("://") { throw PackageError.remoteCode }
            let clean = entry.hasPrefix("./") ? String(entry.dropFirst(2)) : entry
            chosen = [inFolder(clean), clean].first { files[$0] != nil }
        } else {
            chosen = files[inFolder("index.js")] != nil ? inFolder("index.js") : (scripts.count == 1 ? scripts[0] : nil)
        }
        guard let chosen, let body = files[chosen], let script = String(data: body, encoding: .utf8) else {
            throw PackageError.missingScript
        }
        self.manifest = manifest
        self.script = script
        self.sha256 = digest
        self.archive = data
    }

    public static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
