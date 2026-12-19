import Foundation

/// Explicitly approved exact URLs. No wildcard host, credentials, ports or
/// fragments. Public DNS preflight is defense in depth, not DNS pinning.
public enum ReviewedNetworkScope {
    public static func supportsMetadata(_ value: String) -> Bool {
        guard value.utf8.count <= 2048, let parts = URLComponents(string: value),
              parts.scheme == "https", let host = parts.host, host == host.lowercased(),
              host.contains("."), parts.user == nil, parts.password == nil,
              parts.port == nil, parts.fragment == nil, parts.url?.absoluteString == value,
              !host.hasSuffix(".local"), !host.hasSuffix(".localhost"), !host.hasSuffix(".internal"),
              !host.hasSuffix(".home"), !host.hasSuffix(".lan"), !host.hasSuffix(".onion"),
              host.split(separator: ".").last?.contains(where: { $0.isLetter }) == true,
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-") &&
                label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }) else { return false }
        return true
    }

    /// A reviewed endpoint may allow varying query parameters; a trailing slash
    /// additionally permits safe path segments underneath that directory.
    public static func supportsRoute(_ value: String) -> Bool {
        guard supportsMetadata(value), let parts = URLComponents(string: value),
              parts.query == nil, parts.percentEncodedPath == parts.path, parts.path != "/",
              parts.path.first == "/", safeRoutePath(parts.path) else { return false }
        return true
    }
    private static func safeRoutePath(_ path: String) -> Bool {
        guard !path.contains("//"), !path.contains(".."), !path.contains("\\"),
              path.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,46,47,95,126].contains($0) }) else { return false }
        return !path.split(separator: "/").contains(".")
    }
    public static func route(_ approved: String, permits request: String) -> Bool {
        guard supportsRoute(approved), supportsMetadata(request),
              let scope = URLComponents(string: approved), let target = URLComponents(string: request),
              scope.host == target.host, target.percentEncodedPath == target.path, safeRoutePath(target.path) else { return false }
        return scope.path.hasSuffix("/") ? target.path.hasPrefix(scope.path) : target.path == scope.path
    }

    /// Opt-in direct file path or directory, never a whole host, HLS manifest or embedded player.
    public static func supportsMediaRoute(_ value: String) -> Bool {
        guard supportsRoute(value), let url = URL(string: value) else { return false }
        return value.hasSuffix("/") || ["mp4","m4v","mov"].contains(url.pathExtension.lowercased())
    }
    public static func mediaRoute(_ scope: String, permits value: String) -> Bool {
        guard supportsMediaRoute(scope), route(scope, permits: value), let url = URL(string: value) else { return false }
        return ["mp4","m4v","mov"].contains(url.pathExtension.lowercased())
    }

    public static func directMedia(_ value: String) -> Bool {
        guard supportsMetadata(value), let url = URL(string: value), url.query == nil else { return false }
        return ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased())
    }

    public static func immutableHLSResource(_ value: String) -> Bool {
        guard VerifiedModuleGrant.supportsURL(value), let url = URL(string: value) else { return false }
        let components = url.path.split(separator: "/")
        guard components.count >= 4, components[2].count == 40,
              components[2].allSatisfy({ "0123456789abcdef".contains($0) }) else { return false }
        return ["m3u8", "ts", "vtt", "m4s", "mp4"].contains(url.pathExtension.lowercased())
    }
}
