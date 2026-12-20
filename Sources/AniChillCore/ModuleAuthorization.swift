import Foundation

/// AniChill v1 authorization format, independent of external repository signatures.
/// A reviewed publisher signs exact payload bytes; the key must be obtained separately.
public struct ModuleGrantPayload: Codable, Equatable, Sendable {
    public let version: Int
    public let moduleId: String
    public let moduleVersion: String
    public let sha256: String
    public let metadataURLs: [String]
    public let mediaURLs: [String]
    public var metadataRoutes: [String]? = nil
    public var jsonPostURLs: [String]? = nil
    public var mediaRoutes: [String]? = nil
    public var mediaHeaders: [String:String]? = nil
}

public struct SignedModuleGrant: Codable, Sendable {
    public let payload: String
    public let signature: String
}

public enum ModuleGrantError: LocalizedError {
    case invalid, mismatch, unsupportedURL
    public var errorDescription: String? {
        switch self {
        case .invalid: return "Invalid authorization or publisher signature."
        case .mismatch: return "Authorization does not match this exact package and version."
        case .unsupportedURL: return "Unsupported request or media URL. Use exact approved HTTPS metadata URLs and supported public media files."
        }
    }
}

public struct VerifiedModuleGrant: Equatable, Sendable {
    public let payload: ModuleGrantPayload
    public let publisherFingerprint: String
    public let publisherVerified: Bool

    public static func verify(_ envelope: Data, trustedKey: Data, manifest: ModuleManifest, digest: String) throws -> Self {
        guard envelope.count <= 64 * 1024, trustedKey.count == 65,
              let signed = try? JSONDecoder().decode(SignedModuleGrant.self, from: envelope),
              let bytes = Data(base64Encoded: signed.payload), bytes.count <= 32 * 1024,
              let signature = Data(base64Encoded: signed.signature), signature.count == 64 else { throw ModuleGrantError.invalid }
        do {
            try PackageIntegrity.verifyP256(signedBytes: bytes, rawSignature: signature, pinnedX963Key: trustedKey)
        } catch { throw ModuleGrantError.invalid }
        let payload = try JSONDecoder().decode(ModuleGrantPayload.self, from: bytes)
        guard payload.version == 1, payload.moduleId == manifest.id,
              payload.moduleVersion == manifest.moduleVersion, payload.sha256 == digest,
              digest.count == 64, digest.allSatisfy({ "0123456789abcdef".contains($0) }) else { throw ModuleGrantError.mismatch }
        guard payload.mediaHeaders?.isEmpty != false, payload.metadataRoutes?.isEmpty != false, payload.jsonPostURLs?.isEmpty != false, payload.mediaRoutes?.isEmpty != false, payload.metadataURLs.count <= 16, payload.mediaURLs.count <= 32,
              Set(payload.metadataURLs).count == payload.metadataURLs.count,
              Set(payload.mediaURLs).count == payload.mediaURLs.count,
              payload.metadataURLs.allSatisfy(Self.supportsURL),
              payload.mediaURLs.allSatisfy({ Self.supportsURL($0) && URL(string: $0)?.pathExtension.lowercased() == "mp4" }) else { throw ModuleGrantError.unsupportedURL }
        return Self(payload: payload, publisherFingerprint: PackageIntegrity.sha256(trustedKey), publisherVerified: true)
    }

    /// Explicit local review is a separate trust path, not vendor signature verification.
    /// The package is still bound to its exact digest, version, and permitted URLs.
    public static func locallyReviewed(package: InspectedModulePackage, metadataURLs: [String], mediaURLs: [String], metadataRoutes: [String] = [], jsonPostURLs: [String] = [], mediaRoutes: [String] = [], mediaHeaders: [String:String] = [:]) throws -> Self {
        guard let normalizedHeaders = MediaHeaderPolicy.normalized(mediaHeaders), metadataURLs.count <= 32, mediaURLs.count <= 64, metadataRoutes.count <= 16, jsonPostURLs.count <= 8, mediaRoutes.count <= 16,
              Set(mediaRoutes).count == mediaRoutes.count, mediaRoutes.allSatisfy(ReviewedNetworkScope.supportsMediaRoute),
              Set(metadataRoutes).count == metadataRoutes.count, Set(jsonPostURLs).count == jsonPostURLs.count,
              metadataRoutes.allSatisfy(ReviewedNetworkScope.supportsRoute),
              jsonPostURLs.allSatisfy({ ReviewedNetworkScope.supportsRoute($0) && !$0.hasSuffix("/") }),
              Set(metadataURLs).count == metadataURLs.count, Set(mediaURLs).count == mediaURLs.count,
              metadataURLs.allSatisfy(ReviewedNetworkScope.supportsMetadata),
              mediaURLs.allSatisfy({ value in
                  ReviewedNetworkScope.directMedia(value) ||
                  ReviewedNetworkScope.immutableHLSResource(value)
              }) else { throw ModuleGrantError.unsupportedURL }
        let payload = ModuleGrantPayload(version: 1, moduleId: package.manifest.id, moduleVersion: package.manifest.moduleVersion,
            sha256: package.digest, metadataURLs: metadataURLs, mediaURLs: mediaURLs, metadataRoutes: metadataRoutes, jsonPostURLs: jsonPostURLs, mediaRoutes: mediaRoutes, mediaHeaders: normalizedHeaders.isEmpty ? nil : normalizedHeaders)
        return Self(payload: payload, publisherFingerprint: "Locally reviewed — publisher not verified", publisherVerified: false)
    }

    /// Deliberately narrow public file host in this milestone. No arbitrary DNS,
    /// credentials, query strings, fragments, encoded path escapes or ports.
    public static func supportsURL(_ value: String) -> Bool {
        guard value.utf8.count <= 2048, let url = URLComponents(string: value),
              url.scheme == "https", url.host == "raw.githubusercontent.com",
              url.port == nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, url.percentEncodedPath == url.path,
              url.path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().count >= 4,
              url.path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().allSatisfy({
                !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.allSatisfy {
                    (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
                }
              }), url.url?.absoluteString == value else { return false }
        return true
    }

    public func permits(url: String, method: String) -> Bool {
        if method == "POST" { return !publisherVerified && (payload.jsonPostURLs ?? []).contains(url) }
        guard method == "GET" || (!publisherVerified && method == "HEAD") else { return false }
        return payload.metadataURLs.contains(url) || (!publisherVerified && (payload.metadataRoutes ?? []).contains { ReviewedNetworkScope.route($0, permits: url) })
    }

    public func approvedStream(_ stream: ModuleStream) -> URL? {
        guard let request = approvedMediaRequest(stream), request.headers.isEmpty else { return nil }
        return request.url
    }

    public func approvedMediaRequest(_ stream: ModuleStream) -> ApprovedMediaRequest? {
        let rawHeaders = stream.headers ?? payload.mediaHeaders ?? [:]
        guard let headers = MediaHeaderPolicy.normalized(rawHeaders),
              headers.isEmpty || (!publisherVerified && payload.mediaURLs.contains(stream.url) &&
                  ReviewedNetworkScope.directMedia(stream.url) && headers == payload.mediaHeaders) else { return nil }
        guard (payload.mediaURLs.contains(stream.url) || (!publisherVerified && (payload.mediaRoutes ?? []).contains { ReviewedNetworkScope.mediaRoute($0, permits: stream.url) })),
              stream.isLive != true, let url = stream.validatedURL else { return nil }
        if url.pathExtension.lowercased() == "mp4", stream.streamType == nil || stream.streamType == "mp4" { return ApprovedMediaRequest(url: url, headers: headers) }
        if !publisherVerified, ["mov","m4v"].contains(url.pathExtension.lowercased()),
           stream.streamType == nil || stream.streamType == url.pathExtension.lowercased() { return ApprovedMediaRequest(url: url, headers: headers) }
        if !publisherVerified, ReviewedNetworkScope.immutableHLSResource(stream.url), url.pathExtension == "m3u8",
           stream.streamType == nil || stream.streamType == "hls" { return ApprovedMediaRequest(url: url, headers: headers) }
        return nil
    }

    public func preparePlayback(_ stream: ModuleStream) async throws -> URL {
        let request = try await prepareMediaRequest(stream)
        guard request.headers.isEmpty else { throw ModuleGrantError.unsupportedURL }
        return request.url
    }

    public func prepareMediaRequest(_ stream: ModuleStream) async throws -> ApprovedMediaRequest {
        guard let request = approvedMediaRequest(stream) else { throw ModuleGrantError.unsupportedURL }
        let url = request.url
        if url.pathExtension.lowercased() == "m3u8" {
            try await ModuleHLSPreflight.verify(url, grant: self)
        } else if !publisherVerified {
            guard let host = url.host, await PublicDNS.check(host) else {
                throw ModuleRuntimeError.rejected("Approved media host did not resolve to public addresses.")
            }
        }
        return request
    }

    public func matches(_ package: InspectedModulePackage) -> Bool {
        payload.moduleId == package.manifest.id && payload.moduleVersion == package.manifest.moduleVersion && payload.sha256 == package.digest
    }
}
