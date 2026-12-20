import Foundation
import JavaScriptCore

public enum ModuleRuntimeError: LocalizedError {
    case unavailable, missingHandler, invalidResult, rejected(String)
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "The module runtime could not start."
        case .missingHandler: return "The module is missing a required handler."
        case .invalidResult: return "The module returned invalid or unsupported data."
        case .rejected(let message): return message
        }
    }
}

public struct ModuleCard: Codable, Identifiable, Equatable {
    public let id: String
    public let href: String
    public let title: String
    public let image: String?
}
public struct ModuleDetails: Codable, Equatable {
    public let id: String
    public let href: String
    public let title: String
    public let description: String
    public var image: String? = nil
    public var banner: String? = nil
    public var genres: [String]? = nil
    public var year: Int? = nil
    public var status: String? = nil
}
public struct ModuleEpisode: Codable, Identifiable, Equatable {
    public let number: Double
    public let href: String
    public let title: String
    public let subAvailable: Bool
    public let dubAvailable: Bool
    public var id: String { href }
    public init(number: Double, href: String, title: String, subAvailable: Bool, dubAvailable: Bool) {
        self.number = number; self.href = href; self.title = title; self.subAvailable = subAvailable; self.dubAvailable = dubAvailable
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try? c.decode(Double.self, forKey: .number) { number = value }
        else if let value = Double(try c.decode(String.self, forKey: .number)) { number = value }
        else { throw ModuleRuntimeError.invalidResult }
        guard number.isFinite, number >= 0 else { throw ModuleRuntimeError.invalidResult }
        href = try c.decode(String.self, forKey: .href)
        guard !href.isEmpty else { throw ModuleRuntimeError.invalidResult }
        title = (try c.decodeIfPresent(String.self, forKey: .title)) ?? "Episode " + String(format: "%g", number)
        subAvailable = (try c.decodeIfPresent(Bool.self, forKey: .subAvailable)) ?? false
        dubAvailable = (try c.decodeIfPresent(Bool.self, forKey: .dubAvailable)) ?? false
    }
}
public struct ModuleStreamChoice: Equatable, Identifiable {
    public let label: String
    public let url: String
    public var id: String { url }
}
public struct ModuleStream: Codable, Equatable {
    public let url: String
    public let streamType: String?
    public let headers: [String: String]?
    public let isLive: Bool?
    public let streams: [String]?
    public var validatedURL: URL? { RepositoryParser.httpsURL(url) }

    public var choices: [ModuleStreamChoice] {
        if let streams {
            return stride(from: 0, to: streams.count, by: 2).map {
                ModuleStreamChoice(label: streams[$0], url: streams[$0 + 1])
            }
        }
        return [ModuleStreamChoice(label: "Default", url: url)]
    }
    public func selecting(_ choice: ModuleStreamChoice) -> ModuleStream? {
        guard choices.contains(choice) else { return nil }
        return ModuleStream(url: choice.url, streamType: streamType, headers: headers, isLive: isLive, streams: nil)
    }
    private init(url: String, streamType: String?, headers: [String: String]?, isLive: Bool?, streams: [String]?) {
        self.url = url; self.streamType = streamType; self.headers = headers; self.isLive = isLive; self.streams = streams
    }
    public init(from decoder: Decoder) throws {
        if let value = try? decoder.singleValueContainer().decode(String.self) {
            url = value; streamType = nil; headers = nil; isLive = nil; streams = nil
        } else {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let alternatives = try values.decodeIfPresent([String].self, forKey: .streams)
            if let alternatives {
                guard !alternatives.isEmpty, alternatives.count <= 32, alternatives.count % 2 == 0 else { throw ModuleRuntimeError.invalidResult }
                var seen = Set<String>()
                for i in stride(from: 0, to: alternatives.count, by: 2) {
                    guard !alternatives[i].isEmpty, alternatives[i].count <= 80,
                          RepositoryParser.httpsURL(alternatives[i + 1]) != nil,
                          seen.insert(alternatives[i + 1]).inserted else { throw ModuleRuntimeError.invalidResult }
                }
            }
            guard let primary = try values.decodeIfPresent(String.self, forKey: .url) ?? alternatives?[1] else { throw ModuleRuntimeError.invalidResult }
            url = primary
            streamType = try values.decodeIfPresent(String.self, forKey: .streamType)
            headers = try values.decodeIfPresent([String: String].self, forKey: .headers)
            isLive = try values.decodeIfPresent(Bool.self, forKey: .isLive)
            streams = alternatives
        }
        guard validatedURL != nil else { throw ModuleRuntimeError.invalidResult }
    }
}

public struct ModuleDiscovery: Codable, Equatable {
    public let sections: [ModuleSection]
}
public struct ModuleSection: Codable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let style: String?
    public let items: [ModuleCard]
    public init(id: String, title: String, style: String?, items: [ModuleCard]) { self.id = id; self.title = title; self.style = style; self.items = items }
}
public struct ModuleDiscoveryFeed: Codable, Equatable {
    public let items: [ModuleCard]
    public let page: Int
    public let hasMore: Bool
}

/// Executes only the built-in, developer-reviewed demo. No external code, filesystem,
/// native objects or HTTP bridge is accepted. A process-isolated external runtime is
/// a separate milestone; JavaScriptCore by itself is not a resource isolation boundary.
@MainActor
public final class BundledDemoRuntime {
    public static let mediaReference = "https://example.com/anichill-original-demo.mp4"
    private let context: JSContext
    public init() throws {
        guard let ctx = JSContext() else { throw ModuleRuntimeError.unavailable }
        context = ctx
        ctx.evaluateScript(Self.script)
        guard ctx.exception == nil else { throw ModuleRuntimeError.unavailable }
        for handler in ModuleManifest.videoHandlers {
            guard let value = ctx.objectForKeyedSubscript(handler), !value.isUndefined else { throw ModuleRuntimeError.missingHandler }
        }
    }

    public func search(_ query: String) throws -> [ModuleCard] {
        try invoke("searchResults", [String(query.prefix(200))])
    }
    public func details(_ reference: String) throws -> ModuleDetails {
        try invoke("extractDetails", [reference])
    }
    public func episodes(_ reference: String) throws -> [ModuleEpisode] {
        try invoke("extractEpisodes", [reference])
    }
    public func stream(_ reference: String, language: String) throws -> ModuleStream {
        try invoke("extractStreamUrl", [reference, language])
    }

    private func invoke<T: Decodable>(_ handler: String, _ arguments: [Any]) throws -> T {
        context.exception = nil
        guard let function = context.objectForKeyedSubscript(handler),
              let result = function.call(withArguments: arguments),
              context.exception == nil, !result.isUndefined else {
            context.exception = nil
            throw ModuleRuntimeError.rejected("The demo module does not recognize this request.")
        }
        guard let json = context.objectForKeyedSubscript("JSON")?.invokeMethod("stringify", withArguments: [result]),
              !json.isUndefined, let value = json.toString(), let data = value.data(using: .utf8),
              data.count <= 128 * 1024 else { throw ModuleRuntimeError.invalidResult }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static let script = """
    (() => {
      const ref = "https://example.com/anichill/demo";
      const episode = ref + "/preview";
      const card = { id: ref, href: ref, title: "AniChill Motion Demo", image: "" };
      function check(actual, expected) { if (actual !== expected) throw Error("Unknown item"); }
      globalThis.searchResults = (query) => {
        const term = String(query).toLowerCase().trim();
        return card.title.toLowerCase().includes(term) ? [card] : [];
      };
      globalThis.extractDetails = (id) => {
        check(id, ref);
        return { ...card, description: "An original, bundled animation used to test the complete search-to-playback path." };
      };
      globalThis.extractEpisodes = (id) => {
        check(id, ref);
        return [{ number: 1, href: episode, title: "Motion test", subAvailable: true, dubAvailable: false }];
      };
      globalThis.extractStreamUrl = (id, language) => {
        check(id, episode);
        check(language, "sub");
        return { url: "https://example.com/anichill-original-demo.mp4", streamType: "mp4", headers: {}, isLive: false };
      };
    })();
    """
}
