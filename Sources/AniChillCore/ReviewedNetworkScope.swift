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
