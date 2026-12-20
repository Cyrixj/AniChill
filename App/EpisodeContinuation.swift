import Foundation
import AniChillCore

@MainActor
enum EpisodeContinuation {
    struct Result {
        let request: ApprovedMediaRequest
        var url: URL { request.url }
        let info: LocalEpisodeInfo
        let quality: String
        var title: String { info.seriesTitle + " · " + info.episodeTitle }
    }

    static func resolve(after item: MediaItem, packages: InstalledModuleStore, retrySame: Bool = false, excludeURL: URL? = nil) async throws -> Result? {
        guard let info = item.episode else { return nil }
        let sourceID = info.key.title.sourceID
        let grant: VerifiedModuleGrant?
        let engine: IsolatedModulePreview
        if sourceID == NetworkDemo.builtInSourceID {
            grant = nil
            guard let zip = Bundle.main.url(forResource: "anichill-network-demo", withExtension: "zip") else { throw ModuleRuntimeError.unavailable }
            let package = try ModulePackageInspector.inspect(Data(contentsOf: zip))
            engine = try IsolatedModulePreview(reviewedFixture: package, pinnedDigest: NetworkDemo.packageDigest, broker: ModuleFetchBroker())
        } else {
            guard let installed = packages.modules.first(where: { $0.id == sourceID }), let approved = packages.sessionGrants[sourceID] else {
                throw ModuleRuntimeError.rejected("Enable this source in Sources to continue to the next episode.")
            }
            grant = approved
            engine = try IsolatedModulePreview(authorizedPackage: packages.load(installed), grant: approved)
        }

        try await engine.prepare()
        let nextRef: String
        let nextTitle: String
        let nextNumber: Double
        if retrySame { nextRef = info.key.reference; nextTitle = info.episodeTitle; nextNumber = info.number }
        else {
            let episodes = try await engine.episodes(info.key.title.reference)
            guard let next = LocalWatch.nextAfter(episodes, current: info.key) else { return nil }
            nextRef = next.href; nextTitle = next.title; nextNumber = next.number
        }
        try Task.checkCancellation()
        let stream = try await engine.stream(nextRef, language: info.key.language, fresh: true)
        let choices = stream.choices.filter {
            guard let selected = stream.selecting($0), selected.validatedURL != excludeURL else { return false }
            return grant.map { $0.approvedMediaRequest(selected) != nil } ?? (ModuleFetchBroker.approvedStream(selected) != nil)
        }
        guard let preferred = LocalWatch.preferredChoice(choices, label: item.qualityLabel) else {
            throw ModuleRuntimeError.rejected("No approved stream is available for the episode.")
        }
        for choice in [preferred] + choices.filter({ $0 != preferred }) {
            try Task.checkCancellation()
            guard let selected = stream.selecting(choice) else { continue }
            if let grant, packages.sessionGrants[sourceID] != grant { throw ModuleGrantError.invalid }
            do {
                let request: ApprovedMediaRequest
                if let grant { request = try await grant.prepareMediaRequest(selected) }
                else {
                    guard let approved = ModuleFetchBroker.approvedStream(selected) else { continue }
                    request = ApprovedMediaRequest(url: approved)
                }
                try Task.checkCancellation()
                if let grant, packages.sessionGrants[sourceID] != grant { throw ModuleGrantError.invalid }
                let key = LocalEpisodeKey(title: info.key.title, reference: nextRef, language: info.key.language)
                return Result(request: request, info: .init(key: key, seriesTitle: info.seriesTitle, episodeTitle: nextTitle, number: nextNumber), quality: choice.label)
            } catch {
                try Task.checkCancellation()
                if let grant, packages.sessionGrants[sourceID] != grant { throw ModuleGrantError.invalid }
            }
        }
        throw ModuleRuntimeError.rejected("All approved stream alternatives failed validation.")
    }
}
