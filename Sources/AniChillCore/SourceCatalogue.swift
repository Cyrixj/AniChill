import Foundation

public enum BuiltInRepositories {
    public static let synthetiq = "https://raw.githubusercontent.com/kas021/Synthetiq-Modules/main/repository.json"
    public static let aniChill = "https://raw.githubusercontent.com/Cyrixj/AniChill/main/repository.json"
}

public enum CatalogueKind: String, CaseIterable, Identifiable, Sendable {
    case videos = "Video"
    case recommended = "Recommended"
    case all = "All modules"
    public var id: String { rawValue }
}

public enum SourceCatalogue {
    public static func categories(_ modules: [ModuleInfo], kind: CatalogueKind) -> [String] {
        Array(Set(modules.filter { matchesKind($0, kind) }.map(\.category))).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
    public static func filter(_ modules: [ModuleInfo], kind: CatalogueKind, category: String?, query: String) -> [ModuleInfo] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return modules.filter { module in
            guard matchesKind(module, kind), category == nil || category == module.category else { return false }
            let words = [module.title, module.id, module.category, module.presentation?.language ?? ""] + (module.presentation?.languages ?? [])
            return term.isEmpty || words.contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }
    private static func matchesKind(_ module: ModuleInfo, _ kind: CatalogueKind) -> Bool {
        switch kind {
        case .videos: return module.isVideo
        case .recommended: return module.isVideo && module.presentation?.recommended == true
        case .all: return true
        }
    }
}
