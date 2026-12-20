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
    public var releaseTrack: String?
    public var config: Configuration
    public struct Configuration: Codable, Equatable, Sendable {
        public var baseUrl: String?
        public var runtime: Runtime
        public var caps: Limits?
        public var capabilities: Capabilities?
        public var streamHeaders: [String:String]? = nil
        public var requestedPermissions: RequestedPermissions? = nil
    }
    /// A portable declaration; never constitutes a grant until explicitly reviewed.
    public struct RequestedPermissions: Codable, Equatable, Sendable {
        public var metadataURLs: [String]?
        public var metadataRoutes: [String]?
        public var jsonPostURLs: [String]?
        public var mediaURLs: [String]?
        public var mediaRoutes: [String]?
    }
    public struct Capabilities: Codable, Equatable, Sendable {
        public var discovery_v1: Bool?
    }
    public var supportsDiscovery: Bool { contractVersion >= 3 && config.capabilities?.discovery_v1 == true }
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
        guard [2, 3, 4].contains(manifest.contractVersion), manifest.contentType == "video", manifest.config.runtime.mode == "local",
              !manifest.id.isEmpty, !manifest.name.isEmpty, !entry.isEmpty, entry.hasSuffix(".js"),
              !entry.hasPrefix("/"), !entry.contains("\\"), !entry.split(separator: "/").contains(".."), !entry.contains(":") else {
            throw RepositoryError.invalidModule(manifest.id)
        }
        if let timeout = manifest.config.caps?.timeoutMs, !(500...30000).contains(timeout) { throw RepositoryError.invalidModule(manifest.id) }
        if manifest.contractVersion == 4 {
            guard let family = manifest.moduleFamilyId, !family.isEmpty,
                  let identity = manifest.moduleIdentity, !identity.isEmpty,
                  let number = manifest.moduleIdentityNumber, number > 0,
                  let track = manifest.releaseTrack, ["stable", "beta", "nightly"].contains(track),
                  let caps = manifest.config.caps, let home = caps.homeMaxResults, (1...120).contains(home),
                  let bytes = caps.maxResponseBytes, (16384...5242880).contains(bytes),
                  caps.timeoutMs != nil, let parallel = caps.maxConcurrentRequests, (1...8).contains(parallel)
            else { throw RepositoryError.invalidModule(manifest.id) }
        }
        return manifest
    }
}
