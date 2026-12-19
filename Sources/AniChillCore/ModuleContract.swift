import Foundation

public struct ModuleManifest: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var contentType: String
    public var contractVersion: Int
    public var moduleVersion: String
    public var moduleFamilyId: String?
    public var moduleIdentity: String?
    public var moduleIdentityNumber: Int?
    public var config: Configuration
    public struct Configuration: Codable, Equatable, Sendable {
        public var baseUrl: String?
        public var runtime: Runtime
        public var caps: Limits?
    }
    public struct Runtime: Codable, Equatable, Sendable {
        public var mode: String
        public var entry: String
    }
    public struct Limits: Codable, Equatable, Sendable {
        public var homeMaxResults: Int?
        public var maxResponseBytes: Int?
        public var timeoutMs: Int?
        public var maxConcurrentRequests: Int?
    }
    public static let videoHandlers = ["searchResults", "extractDetails", "extractEpisodes", "extractStreamUrl"]
    public static func decode(_ data: Data) throws -> Self {
        let manifest = try JSONDecoder().decode(Self.self, from: data)
        let entry = manifest.config.runtime.entry
        guard manifest.contractVersion == 3, manifest.contentType == "video", manifest.config.runtime.mode == "local",
              !manifest.id.isEmpty, !manifest.name.isEmpty, !entry.isEmpty, entry.hasSuffix(".js"),
              !entry.hasPrefix("/"), !entry.contains("\\"), !entry.split(separator: "/").contains(".."), !entry.contains(":") else {
            throw RepositoryError.invalidModule(manifest.id)
        }
        if let timeout = manifest.config.caps?.timeoutMs, !(500...30000).contains(timeout) { throw RepositoryError.invalidModule(manifest.id) }
        return manifest
    }
}
