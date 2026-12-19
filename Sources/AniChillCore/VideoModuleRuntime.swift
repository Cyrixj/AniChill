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
}
public struct ModuleEpisode: Codable, Identifiable, Equatable {
    public let number: Double
    public let href: String
    public let title: String
    public let subAvailable: Bool
    public let dubAvailable: Bool
    public var id: String { href }
}
public struct ModuleStream: Codable, Equatable {
    public let url: String
    public let streamType: String?
    public let headers: [String: String]?
    public let isLive: Bool?
    public var validatedURL: URL? { RepositoryParser.httpsURL(url) }

    public init(from decoder: Decoder) throws {
        if let value = try? decoder.singleValueContainer().decode(String.self) {
            url = value; streamType = nil; headers = nil; isLive = nil
        } else {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            url = try values.decode(String.self, forKey: .url)
            streamType = try values.decodeIfPresent(String.self, forKey: .streamType)
            headers = try values.decodeIfPresent([String: String].self, forKey: .headers)
            isLive = try values.decodeIfPresent(Bool.self, forKey: .isLive)
        }
        guard validatedURL != nil else { throw ModuleRuntimeError.invalidResult }
    }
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
