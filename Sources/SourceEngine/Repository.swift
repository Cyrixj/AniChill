import CryptoKit
import Foundation

public enum RepositoryError: LocalizedError, Equatable {
    case invalidURL
    case notFound
    case http(Int)
    case notARepository
    case oversized
    case unsupportedSchema(Int)
    case disabled
    case badSignature
    case publisherChanged

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "Enter a full https:// address for a module repository."
        case .notFound: return "No module repository was found at that address."
        case .http(let code): return "The repository answered with HTTP \(code)."
        case .notARepository: return "That address loads, but it isn't a module repository."
        case .oversized: return "The repository index is larger than AniChill accepts."
        case .unsupportedSchema(let version): return "This repository uses format \(version), which AniChill doesn't support yet."
        case .disabled: return "The publisher has switched this repository off."
        case .badSignature: return "The repository's signature doesn't match its contents, so it wasn't added."
        case .publisherChanged: return "This repository is now signed by a different publisher. Remove it and add it again if you expected that."
        }
    }
}

public struct PublisherKey: Codable, Hashable, Sendable {
    public var kty: String
    public var crv: String
    public var x: String
    public var y: String

    public init(kty: String, crv: String, x: String, y: String) {
        self.kty = kty
        self.crv = crv
        self.x = x
        self.y = y
    }

    var verifier: P256.Signing.PublicKey? {
        guard kty == "EC", crv == "P-256", let x = Data(base64URL: x), let y = Data(base64URL: y) else { return nil }
        return try? P256.Signing.PublicKey(rawRepresentation: x + y)
    }

    public func verifies(_ signature: String?, message: String) -> Bool {
        guard let signature, let raw = Data(base64Encoded: signature), let key = verifier,
              let parsed = try? P256.Signing.ECDSASignature(rawRepresentation: raw) else { return false }
        return key.isValidSignature(parsed, for: Data(message.utf8))
    }
}

extension Data {
    init?(base64URL text: String) {
        var value = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while value.count % 4 != 0 { value += "=" }
        self.init(base64Encoded: value)
    }
}

public struct ModuleListing: Codable, Identifiable, Hashable, Sendable {
    public var moduleId: String
    public var name: String
    public var moduleFamilyId: String?
    public var moduleIdentity: String?
    public var moduleIdentityNumber: Int?
    public var contentType: String
    public var version: String
    public var minAppVersion: String?
    public var packageUrl: String
    public var packagePath: String?
    public var sha256: String?
    public var signature: String?
    public var publishedAtMs: Int64?
    public var changelog: [String]
    public var category: String?
    public var language: String?
    public var iconUrl: String?
    public var recommended: Bool

    public var id: String { moduleId }
    public var isVideo: Bool { contentType == "video" }
    public var isLive: Bool { category?.lowercased() == "live tv" }

    /// The exact text the publisher signs for one package.
    var signedMessage: String {
        let number: String = moduleIdentityNumber.map { String($0) } ?? ""
        let published: String = publishedAtMs.map { String($0) } ?? ""
        let identity: [String] = [moduleId, version, moduleFamilyId ?? "", moduleIdentity ?? "", number, contentType]
        let file: [String] = [minAppVersion ?? "", published, packagePath ?? "", sha256 ?? ""]
        return (identity + file).joined(separator: "\n")
    }

    init?(_ json: JSONValue, base: URL) {
        guard let id = json.text("moduleId", "id") else { return nil }
        guard let address = json.text("packageUrl", "file", "url"),
              let package = URL(string: address, relativeTo: base)?.absoluteURL,
              package.scheme == "https" else { return nil }
        let presentation = json["presentation"]
        moduleId = id
        name = json.text("name") ?? id
        moduleFamilyId = json.text("moduleFamilyId")
        moduleIdentity = json.text("moduleIdentity")
        moduleIdentityNumber = json["moduleIdentityNumber"]?.number.map(Int.init)
        contentType = (json.text("contentType") ?? "video").lowercased()
        version = json.text("version", "moduleVersion") ?? "0"
        minAppVersion = json.text("minAppVersion")
        packageUrl = package.absoluteString
        packagePath = json.text("packagePath")
        sha256 = json.text("sha256")?.lowercased()
        signature = json.text("signature")
        publishedAtMs = json["publishedAtMs"]?.number.map(Int64.init)
        changelog = json["changelog"]?.array?.compactMap(\.text) ?? []
        category = presentation?.text("category")
        language = presentation?.text("language") ?? presentation?["languages"]?.array?.compactMap(\.text).joined(separator: " / ")
        iconUrl = presentation?.text("iconUrl")
        recommended = presentation?["recommended"]?.bool ?? false
    }
}

public struct ModuleRepository: Codable, Identifiable, Hashable, Sendable {
    public enum Trust: String, Codable, Sendable {
        /// The index and every listed package carry valid signatures from one publisher key.
        case signed
        /// The publisher doesn't sign; downloads are still checked against listed digests.
        case unsigned
    }

    public var url: URL
    public var name: String
    public var repositoryId: String?
    public var publisher: PublisherKey?
    public var trust: Trust
    public var modules: [ModuleListing]
    public var skippedEntries: Int
    public var fetchedAt: Date

    public var id: String { url.absoluteString }
    public var videoModules: [ModuleListing] { modules.filter(\.isVideo) }

    public static let maxBytes = 8 * 1024 * 1024

    /// Parses an index. A malformed entry is skipped and counted, never fatal.
    /// `pinned` is the publisher key remembered from the first import.
    public static func decode(_ data: Data, url: URL, pinned: PublisherKey? = nil, now: Date = Date()) throws -> ModuleRepository {
        guard data.count <= maxBytes else { throw RepositoryError.oversized }
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw RepositoryError.notARepository }
        let entries: [JSONValue]
        if let list = json["modules"]?.array { entries = list }
        else if let list = json.array { entries = list }
        else { throw RepositoryError.notARepository }
        if let schema = json["schemaVersion"]?.number, schema != 1 { throw RepositoryError.unsupportedSchema(Int(schema)) }
        if json["enabled"]?.bool == false { throw RepositoryError.disabled }

        var seen = Set<String>()
        let modules = entries.compactMap { ModuleListing($0, base: url) }.filter { seen.insert($0.moduleId).inserted }
        guard !modules.isEmpty || entries.isEmpty else { throw RepositoryError.notARepository }

        var publisher: PublisherKey?
        if let key = json["publicKeyJwk"], let x = key.text("x"), let y = key.text("y") {
            publisher = PublisherKey(kty: key.text("kty") ?? "", crv: key.text("crv") ?? "", x: x, y: y)
        }
        if let pinned, pinned != publisher { throw RepositoryError.publisherChanged }

        var trust = Trust.unsigned
        if let publisher {
            guard publisher.verifies(json.text("signature"), message: signedMessage(json)),
                  modules.allSatisfy({ publisher.verifies($0.signature, message: $0.signedMessage) }) else {
                throw RepositoryError.badSignature
            }
            trust = .signed
        }
        return ModuleRepository(
            url: url,
            name: json.text("name") ?? url.host ?? "Repository",
            repositoryId: json.text("repositoryId"),
            publisher: publisher,
            trust: trust,
            modules: modules,
            skippedEntries: entries.count - modules.count,
            fetchedAt: now
        )
    }

    private static func signedMessage(_ json: JSONValue) -> String {
        var lines: [String] = [
            json.text("schemaVersion") ?? "",
            json.text("repositoryId") ?? "",
            json.text("name") ?? "",
            (json["enabled"]?.bool ?? true) ? "true" : "false",
            json.text("publishedAtMs") ?? "",
            json["bundle"]?.text("signature") ?? ""
        ]
        lines += json["modules"]?.array?.map { $0.text("signature") ?? "" } ?? []
        return lines.joined(separator: "\n")
    }

    /// Addresses to try, in order, for whatever the user pasted.
    public static func candidates(for input: String) throws -> [URL] {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), host.contains("."), url.user == nil, url.password == nil else {
            throw RepositoryError.invalidURL
        }
        let parts = url.path.split(separator: "/").map(String.init)
        if host == "github.com" || host == "www.github.com", parts.count >= 2 {
            let owner = parts[0]
            let repo = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
            let root = "https://raw.githubusercontent.com/\(owner)/\(repo)/"
            if parts.count >= 4, parts[2] == "blob" || parts[2] == "raw" || parts[2] == "tree" {
                let rest = parts[3...].joined(separator: "/")
                let file = rest.hasSuffix(".json") ? rest : rest + "/repository.json"
                return [URL(string: root + file)].compactMap { $0 }
            }
            return ["main", "master"].compactMap { URL(string: root + "\($0)/repository.json") }
        }
        if url.pathExtension.lowercased() == "json" { return [url] }
        return [url.appendingPathComponent("repository.json"), url]
    }
}

public enum VersionOrder {
    /// Compares release versions; a pre-release sorts below its final release.
    public static func compare(_ left: String, _ right: String) -> ComparisonResult {
        func split(_ text: String) -> ([Int], [Int], Bool) {
            let halves = text.split(separator: "-", maxSplits: 1).map(String.init)
            func numbers(_ part: String) -> [Int] {
                part.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            }
            return (numbers(halves.first ?? ""), halves.count > 1 ? numbers(halves[1]) : [], halves.count > 1)
        }
        func order(_ a: [Int], _ b: [Int]) -> ComparisonResult {
            for index in 0..<max(a.count, b.count) {
                let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
                if x != y { return x < y ? .orderedAscending : .orderedDescending }
            }
            return .orderedSame
        }
        let a = split(left), b = split(right)
        let main = order(a.0, b.0)
        if main != .orderedSame { return main }
        if a.2 != b.2 { return a.2 ? .orderedAscending : .orderedDescending }
        return order(a.1, b.1)
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        compare(candidate, current) == .orderedDescending
    }
}
