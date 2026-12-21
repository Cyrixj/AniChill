import Foundation

public struct SourceDetails: Hashable, Sendable {
    public var item: SourceItem
    public var banner: String?
    public var status: String?
}

/// Typed access to one approved module.
public final class SourceClient: Sendable {
    public let manifest: ModuleManifest
    public let runtime: ModuleRuntime

    public init(package: ModulePackage, approval: ModuleApproval, transport: ModuleTransport) throws {
        guard approval.moduleId == package.manifest.id, approval.sha256 == package.sha256 else {
            throw ModuleError.couldNotStart("this version hasn't been approved")
        }
        manifest = package.manifest
        let hosts = approval.limitToListedHosts ? Set(approval.permissions.allHosts) : nil
        runtime = try ModuleRuntime(package: package, policy: NetworkPolicy(allowedHosts: hosts), transport: transport)
    }

    public func search(_ query: String) async throws -> [SourceItem] {
        ResponseReader.items(try await runtime.call("searchResults", [.string(query)]), module: manifest.id)
    }

    public func details(_ ref: String) async throws -> SourceDetails {
        let value = try await runtime.call("extractDetails", [.string(ref)])
        let json = value.array?.first ?? value
        guard json.object != nil else { throw ModuleError.badResponse("title details") }
        let item = SourceItem(
            moduleId: manifest.id, ref: ref, title: ResponseReader.title(json) ?? "", alternativeTitles: ResponseReader.aliases(json),
            image: ResponseReader.image(json), summary: json.text("description", "overview", "synopsis"), year: ResponseReader.year(json),
            format: json.text("format", "type"), genres: json.first("genres", "tags")?.array?.compactMap { $0.text ?? $0.text("name") } ?? [],
            anilistId: json.first("anilistId", "aniListId", "anilist_id")?.number.map(Int.init)
        )
        return SourceDetails(item: item, banner: json.text("bannerUrl", "banner", "bannerImage", "backdrop"), status: json.text("status"))
    }

    public func episodes(_ ref: String) async throws -> [SourceEpisode] {
        ResponseReader.episodes(try await runtime.call("extractEpisodes", [.string(ref)], timeout: 40))
    }

    public func stream(_ episodeRef: String, audio: AudioTrack, refresh: Bool = false) async throws -> SourceStream {
        let value = try await runtime.call("extractStreamUrl", [.string(episodeRef), .string(audio.rawValue), .bool(refresh)], timeout: 45)
        guard let stream = ResponseReader.stream(value) else {
            if let reason = value.text("error", "message") ?? value["error"]?.text("message") { throw ModuleError.script(reason) }
            throw ModuleError.script("The source has no playable stream for this episode.")
        }
        return stream
    }

    public func home() async throws -> [SourceSection] {
        if manifest.supportsLive {
            let value = try await runtime.call("liveHome", [], timeout: 40)
            let list = value["items"]?.array ?? value.array ?? []
            var groups: [(String, [SourceItem])] = []
            for json in list {
                guard let item = ResponseReader.item(json, module: manifest.id) else { continue }
                let category = json.text("category") ?? "Live"
                if let index = groups.firstIndex(where: { $0.0 == category }) { groups[index].1.append(item) } else { groups.append((category, [item])) }
            }
            return groups.map { SourceSection(id: "live-" + $0.0, title: $0.0, items: $0.1) }
        }
        guard manifest.supportsDiscovery else { return [] }
        return ResponseReader.sections(try await runtime.call("discoveryHome", [], timeout: 40), module: manifest.id)
    }

    public func feed(_ id: String, page: Int) async throws -> SourcePage {
        let value = try await runtime.call("discoveryFeed", [.string(id), .number(Double(page))], timeout: 40)
        return SourcePage(items: ResponseReader.items(value, module: manifest.id), page: page, hasMore: value["hasMore"]?.bool ?? false)
    }
}
