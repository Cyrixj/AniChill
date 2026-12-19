import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum RepositoryError: LocalizedError {
    case invalidURL, invalidResponse, oversized, unsupportedSchema(Int), invalidModule(String), duplicateModule(String)
    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "Enter a valid HTTPS repository URL."
        case .invalidResponse: return "The repository did not return a successful response."
        case .oversized: return "The repository index exceeds the size limit."
        case .unsupportedSchema(let version): return "Unsupported repository schema: \(version)."
        case .invalidModule(let name): return "Invalid module metadata: \(name)."
        case .duplicateModule(let name): return "Duplicate module identifier: \(name)."
        }
    }
}

public struct RepositoryIndex: Codable, Equatable, Sendable {
    public var schemaVersion: Int?
    public var repositoryId: String?
    public var name: String
    public var enabled: Bool?
    public var publishedAtMs: Int64?
    public var publicKeyJwk: PublicKey?
    public var bundle: BundleInfo?
    public var modules: [ModuleInfo]
    public struct PublicKey: Codable, Equatable, Sendable {
        public var kty: String
        public var crv: String
        public var x: String
        public var y: String
    }
    public struct BundleInfo: Codable, Equatable, Sendable {
        public var version: Int
        public var minAppVersion: String?
        public var packageUrl: String
        public var packagePath: String?
        public var sha256: String?
        public var signature: String?
    }
}

public struct ModuleInfo: Codable, Equatable, Identifiable, Sendable {
    public var moduleId: String?
    public var legacyId: String?
    public var name: String?
    public var moduleFamilyId: String?
    public var moduleIdentity: String?
    public var moduleIdentityNumber: Int?
    public var contentType: String?
    public var version: String?
    public var minAppVersion: String?
    public var packageUrl: String?
    public var packagePath: String?
    public var file: String?
    public var sha256: String?
    public var signature: String?
    public var publishedAtMs: Int64?
    public var changelog: [String]?
    public var presentation: Presentation?
    public var compatibility: [String: Int]?
    enum CodingKeys: String, CodingKey {
        case moduleId, legacyId = "id", name, moduleFamilyId, moduleIdentity, moduleIdentityNumber, contentType, version, minAppVersion, packageUrl, packagePath, file, sha256, signature, publishedAtMs, changelog, presentation, compatibility
    }
    public var id: String { moduleId ?? legacyId ?? file ?? packageUrl ?? "" }
    public var title: String { name ?? file?.components(separatedBy: "/").last ?? id }
    public var category: String { presentation?.category ?? contentType ?? "Other" }
    public var isVideo: Bool {
        if let type = contentType { return type.lowercased() == "video" }
        let cat = category.lowercased()
        return ["anime", "movies & tv", "cartoons", "video", "specialist"].contains(cat)
    }
    public struct Presentation: Codable, Equatable, Sendable {
        public var category: String?
        public var purpose: String?
        public var recommended: Bool?
        public var language: String?
        public var languages: [String]?
        public var iconUrl: String?
    }
}

public enum RepositoryParser {
    public static let maxBytes = 8 * 1024 * 1024
    public static func httpsURL(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }
    public static func indexURL(_ text: String) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = httpsURL(trimmed) else { throw RepositoryError.invalidURL }
        if url.host?.lowercased() == "github.com" {
            let parts = url.path.split(separator: "/")
            if parts.count == 2 {
                let owner = parts[0], repo = parts[1]
                guard let raw = httpsURL("https://raw.githubusercontent.com/\(owner)/\(repo)/main/repository.json") else { throw RepositoryError.invalidURL }
                return raw
            }
        }
        return url
    }
    public static func decode(_ data: Data) throws -> RepositoryIndex {
        guard data.count <= maxBytes else { throw RepositoryError.oversized }
        let index = try JSONDecoder().decode(RepositoryIndex.self, from: data)
        if let schema = index.schemaVersion, schema != 1 { throw RepositoryError.unsupportedSchema(schema) }
        guard !index.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw RepositoryError.invalidModule("Missing repository name") }
        var ids = Set<String>()
        for module in index.modules {
            guard !module.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw RepositoryError.invalidModule("Missing ID") }
            guard ids.insert(module.id).inserted else { throw RepositoryError.duplicateModule(module.id) }
            if let packageURL = module.packageUrl, httpsURL(packageURL) == nil { throw RepositoryError.invalidModule(module.id) }
            if let file = module.file {
                guard !file.hasPrefix("/"), !file.contains("\\"), !file.split(separator: "/", omittingEmptySubsequences: false).contains(".."), !file.contains(":") else { throw RepositoryError.invalidModule(module.id) }
            }
            if let hash = module.sha256 {
                guard hash.utf8.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { throw RepositoryError.invalidModule(module.id) }
            }
        }
        return index
    }
    public static func fetch(_ input: String) async throws -> RepositoryIndex {
        let url = try indexURL(input)
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), http.url?.scheme?.lowercased() == "https" else { throw RepositoryError.invalidResponse }
        return try decode(data)
    }
}
