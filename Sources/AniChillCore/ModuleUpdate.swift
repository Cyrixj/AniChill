import Foundation

public enum ModuleUpdateStatus: String, Equatable {
    case current, versionChanged, republished, unavailable, differentRepository

    public static func compare(id: String, version: String, digest: String, repositoryURL: String?, candidate: ModuleInfo, candidateRepository: String) -> Self {
        guard let repositoryURL, repositoryURL == candidateRepository else { return .differentRepository }
        guard candidate.id == id, candidate.isVideo, candidate.packageUrl != nil,
              let hash = candidate.sha256, let candidateVersion = candidate.version else { return .unavailable }
        if candidateVersion == version { return hash.lowercased() == digest.lowercased() ? .current : .republished }
        return .versionChanged
    }
}
