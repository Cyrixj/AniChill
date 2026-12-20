import Foundation

/// A proposed grant, not an approval. The same validators used by detailed
/// review run before this proposal can be displayed or accepted.
public enum QuickReview {
    public static func proposal(for package: InspectedModulePackage, existing: ModuleGrantPayload? = nil, suggestedRoute: String? = nil) throws -> VerifiedModuleGrant {
        guard package.script.utf8.count <= ModulePackageInspector.maxReviewBytes else { throw ModuleGrantError.invalid }
        let config = package.manifest.config
        let declared = config.requestedPermissions
        // Never synthesize host-wide routes. A legacy base URL is an exact
        // GET/HEAD candidate only when the module declares no permission block.
        let metadata = declared?.metadataURLs ?? (declared == nil ? config.baseUrl.map { [$0] } ?? [] : [])
        // An existing approval can be consolidated only for the same exact
        // bytes and identity. Older scopes are shown as a diff, not inherited.
        if let existing {
            guard existing.sha256 == package.digest, existing.moduleId == package.manifest.id,
                  existing.moduleVersion == package.manifest.moduleVersion else { throw ModuleGrantError.mismatch }
        }
        func merged(_ current: [String], _ requested: [String]) -> [String] {
            Array(Set(current + requested)).sorted()
        }
        return try VerifiedModuleGrant.locallyReviewed(package: package,
            metadataURLs: merged(existing?.metadataURLs ?? [], metadata),
            mediaURLs: merged(existing?.mediaURLs ?? [], declared?.mediaURLs ?? []),
            metadataRoutes: merged(existing?.metadataRoutes ?? [], (declared?.metadataRoutes ?? []) + (suggestedRoute.map { [$0] } ?? [])),
            jsonPostURLs: merged(existing?.jsonPostURLs ?? [], declared?.jsonPostURLs ?? []),
            mediaRoutes: merged(existing?.mediaRoutes ?? [], declared?.mediaRoutes ?? []),
            mediaHeaders: config.streamHeaders ?? existing?.mediaHeaders ?? [:])
    }

    public static func entries(_ scope: ModuleGrantPayload) -> [String] {
        let groups: [(String, [String])] = [
            ("GET / HEAD", scope.metadataURLs), ("Metadata route", scope.metadataRoutes ?? []),
            ("JSON POST", scope.jsonPostURLs ?? []), ("Media file", scope.mediaURLs),
            ("Media route", scope.mediaRoutes ?? [])
        ]
        return groups.flatMap { label, values in values.map { label + ": " + $0 } }.sorted()
            + (scope.mediaHeaders ?? [:]).sorted { $0.key < $1.key }.map { "Media header: " + $0.key + ": " + $0.value }
    }

    public static func changes(from previous: ModuleGrantPayload, to next: ModuleGrantPayload) -> (added: [String], removed: [String]) {
        let old = Set(entries(previous)), new = Set(entries(next))
        return (new.subtracting(old).sorted(), old.subtracting(new).sorted())
    }
}
