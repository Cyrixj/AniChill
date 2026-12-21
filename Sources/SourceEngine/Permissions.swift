import Foundation

/// What a module asks for, gathered from its manifest and from the web
/// addresses written in its code. Shown once, on the Quick Review sheet.
public struct ModulePermissions: Codable, Hashable, Sendable {
    /// Hosts named in the manifest.
    public var declaredHosts: [String]
    /// Further hosts that appear in the script itself.
    public var referencedHosts: [String]
    public var providesDiscovery: Bool
    public var providesLive: Bool
    public var maxResponseBytes: Int
    public var maxConcurrentRequests: Int

    public init(declaredHosts: [String], referencedHosts: [String], providesDiscovery: Bool, providesLive: Bool,
                maxResponseBytes: Int, maxConcurrentRequests: Int) {
        self.declaredHosts = declaredHosts
        self.referencedHosts = referencedHosts
        self.providesDiscovery = providesDiscovery
        self.providesLive = providesLive
        self.maxResponseBytes = maxResponseBytes
        self.maxConcurrentRequests = maxConcurrentRequests
    }

    public init(package: ModulePackage) {
        let manifest = package.manifest
        let declared = Set([manifest.baseUrl, manifest.apiBaseUrl].compactMap { $0.flatMap(URL.init(string:))?.host?.lowercased() })
        let referenced = Self.hosts(in: package.script).subtracting(declared)
        self.init(
            declaredHosts: declared.sorted(),
            referencedHosts: referenced.sorted(),
            providesDiscovery: manifest.supportsDiscovery,
            providesLive: manifest.supportsLive,
            maxResponseBytes: manifest.caps.maxResponseBytes,
            maxConcurrentRequests: manifest.caps.maxConcurrentRequests
        )
    }

    public var allHosts: [String] { declaredHosts + referencedHosts }

    static func hosts(in script: String) -> Set<String> {
        guard let pattern = try? NSRegularExpression(pattern: #"https?:(?:\\?/){2}([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+)"#) else { return [] }
        let range = NSRange(script.startIndex..., in: script)
        var found = Set<String>()
        pattern.enumerateMatches(in: script, range: range) { match, _, stop in
            guard let match, let host = Range(match.range(at: 1), in: script) else { return }
            found.insert(script[host].lowercased())
            if found.count >= 200 { stop.pointee = true }
        }
        return found.subtracting(["www.w3.org"])
    }

    /// Plain-language list of what `self` adds compared with an earlier approval.
    public func additions(since old: ModulePermissions) -> [String] {
        var changes: [String] = []
        let known = Set(old.allHosts)
        let added = allHosts.filter { !known.contains($0) }
        if !added.isEmpty { changes.append("Connects to " + added.joined(separator: ", ")) }
        if providesDiscovery && !old.providesDiscovery { changes.append("Adds its own browse shelves") }
        if providesLive && !old.providesLive { changes.append("Adds live channels") }
        if maxResponseBytes > old.maxResponseBytes { changes.append("Downloads larger responses") }
        if maxConcurrentRequests > old.maxConcurrentRequests { changes.append("Makes more requests at once") }
        return changes
    }
}

public struct ModuleApproval: Codable, Hashable, Sendable {
    public var moduleId: String
    public var sha256: String
    public var permissions: ModulePermissions
    /// When set, requests to hosts outside the reviewed list are refused.
    public var limitToListedHosts: Bool
    public var approvedAt: Date

    public init(moduleId: String, sha256: String, permissions: ModulePermissions, limitToListedHosts: Bool = false, approvedAt: Date = Date()) {
        self.moduleId = moduleId
        self.sha256 = sha256
        self.permissions = permissions
        self.limitToListedHosts = limitToListedHosts
        self.approvedAt = approvedAt
    }
}

public enum ReviewNeed: Equatable, Sendable {
    /// This exact package is already approved.
    case none
    /// An update that asks for nothing new; the earlier approval carries over.
    case carryOver
    /// Never approved.
    case firstTime
    /// An update that asks for more than was approved.
    case changed([String])

    public static func evaluate(sha256: String, permissions: ModulePermissions, approval: ModuleApproval?, updateIsVerified: Bool) -> ReviewNeed {
        guard let approval else { return .firstTime }
        if approval.sha256 == sha256 { return .none }
        let additions = permissions.additions(since: approval.permissions)
        if !additions.isEmpty { return .changed(additions) }
        return updateIsVerified ? .carryOver : .changed(["New code from an unsigned repository"])
    }
}
