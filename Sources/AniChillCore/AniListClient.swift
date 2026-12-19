import Foundation

public struct AniListViewer: Codable, Equatable, Sendable {
    public let id: Int
    public let name: String
}
public struct AniListTitle: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let title: Names
    public let episodes: Int?
    public let seasonYear: Int?
    public let format: String?
    public struct Names: Codable, Equatable, Sendable {
        public let romaji: String?
        public let english: String?
        public let native: String?
    }
    public var displayTitle: String { title.english ?? title.romaji ?? title.native ?? "Anime \(id)" }
}
public struct AniListEntry: Codable, Equatable, Sendable {
    public let id: Int
    public let progress: Int
    public let status: String
}
public enum AniListError: LocalizedError {
    case invalidToken, invalidResponse, notAuthorized, rateLimited(Int), requestFailed(Int), denied, invalidProgress, changedEntry
    public var errorDescription: String? {
        switch self {
        case .invalidToken: return "Paste a valid AniList access token."
        case .invalidResponse: return "AniList returned an unexpected response."
        case .notAuthorized: return "AniList rejected the token. Connect again."
        case .rateLimited(let seconds): return "AniList request limit. Wait \(seconds) seconds before retrying."
        case .requestFailed(let code): return "AniList request failed (HTTP \(code))."
        case .denied: return "AniList did not accept the request."
        case .invalidProgress: return "Episode progress must be valid and must not decrease."
        case .changedEntry: return "Your AniList entry changed. Reload it before updating."
        }
    }
}

private final class AniListNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// Complementary, explicit progress updates only. No bulk catalogue or account data caching.
public actor AniListClient {
    public static let shared = AniListClient()
    public static let endpoint = URL(string: "https://graphql.anilist.co")!
    private var nextRequest = Date.distantPast
    private var blockedUntil = Date.distantPast
    private var inFlight = false

    public static func authorizationURL(clientID: String) -> URL? {
        guard !clientID.isEmpty, clientID.utf8.count <= 12, clientID.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        var parts = URLComponents(string: "https://anilist.co/api/v2/oauth/authorize")!
        parts.queryItems = [URLQueryItem(name: "client_id", value: clientID), URLQueryItem(name: "response_type", value: "token")]
        return parts.url
    }

    public static func validToken(_ token: String) -> Bool {
        (20...8192).contains(token.utf8.count) && token.utf8.allSatisfy { (33...126).contains($0) }
    }

    public static func validateProgress(_ progress: Int, previous: AniListEntry?, episodes: Int?) throws {
        guard (1...10000).contains(progress), progress >= (previous?.progress ?? 0),
              episodes.map({ $0 <= 0 || progress <= $0 }) ?? true else { throw AniListError.invalidProgress }
    }

    public func viewer(token: String) async throws -> AniListViewer {
        struct Result: Decodable { let Viewer: AniListViewer }
        let data: Result = try await request("query { Viewer { id name } }", token: token)
        return data.Viewer
    }
    public func search(_ term: String) async throws -> [AniListTitle] {
        struct Page: Decodable { let media: [AniListTitle] }
        struct Result: Decodable { let Page: Page }
        let trimmed = String(term.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        guard !trimmed.isEmpty else { return [] }
        let data: Result = try await request("""
            query($term:String) { Page(page:1,perPage:12) { media(search:$term,type:ANIME,isAdult:false) { id title { romaji english native } episodes seasonYear format } } }
            """, variables: ["term":trimmed])
        return data.Page.media
    }
    public func entry(mediaID: Int, token: String) async throws -> AniListEntry? {
        struct Media: Decodable { let mediaListEntry: AniListEntry? }
        struct Result: Decodable { let Media: Media }
        let result: Result = try await request("query($id:Int) { Media(id:$id,type:ANIME) { mediaListEntry { id progress status } } }", variables: ["id":mediaID], token: token)
        return result.Media.mediaListEntry
    }

    public func updateProgress(media: AniListTitle, previous: AniListEntry?, progress: Int, token: String) async throws -> AniListEntry {
        try Self.validateProgress(progress, previous: previous, episodes: media.episodes)
        let current = try await entry(mediaID: media.id, token: token)
        guard current == previous else { throw AniListError.changedEntry }
        if let current, current.progress == progress { return current }
        struct Result: Decodable { let SaveMediaListEntry: AniListEntry }
        let response: Result
        if let current {
            // Target the actual entry ID; leave status, score, dates and other fields untouched.
            response = try await request("mutation($id:Int,$progress:Int) { SaveMediaListEntry(id:$id,progress:$progress) { id progress status } }", variables: ["id":current.id,"progress":progress], token:token)
        } else {
            response = try await request("mutation($id:Int,$progress:Int) { SaveMediaListEntry(mediaId:$id,progress:$progress,status:CURRENT) { id progress status } }", variables: ["id":media.id,"progress":progress], token:token)
        }
        return response.SaveMediaListEntry
    }

    private struct Envelope<T: Decodable>: Decodable {
        let data: T?
        let errors: [Failure]?
        struct Failure: Decodable { let status: Int? }
    }

    private func request<T: Decodable>(_ query: String, variables: [String: Any] = [:], token: String? = nil) async throws -> T {
        if let token, !Self.validToken(token) { throw AniListError.invalidToken }
        guard !inFlight else { throw AniListError.rateLimited(3) }
        let now = Date()
        guard now >= blockedUntil else { throw AniListError.rateLimited(max(1, Int(ceil(blockedUntil.timeIntervalSince(now))))) }
        inFlight = true
        defer { inFlight = false }
        let wait = nextRequest.timeIntervalSinceNow
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        nextRequest = Date().addingTimeInterval(2.2)
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil; config.urlCache = nil
        config.timeoutIntervalForRequest = 15; config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: AniListNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AniChill/0.10.0", forHTTPHeaderField: "User-Agent")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query":query,"variables":variables])
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url?.host == Self.endpoint.host else { throw AniListError.invalidResponse }
        if http.statusCode == 429 {
            let seconds = max(1, min(3600, Int(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60))
            blockedUntil = Date().addingTimeInterval(Double(seconds))
            throw AniListError.rateLimited(seconds)
        }
        if http.statusCode == 401 { throw AniListError.notAuthorized }
        guard (200..<300).contains(http.statusCode) else { throw AniListError.requestFailed(http.statusCode) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 256 * 1024 else { throw AniListError.invalidResponse }
            data.append(byte)
        }
        let result = try JSONDecoder().decode(Envelope<T>.self, from: data)
        if result.errors?.contains(where: { $0.status == 401 }) == true { throw AniListError.notAuthorized }
        if result.errors?.contains(where: { $0.status == 429 }) == true { blockedUntil = Date().addingTimeInterval(60); throw AniListError.rateLimited(60) }
        guard result.errors?.isEmpty != false, let value = result.data else { throw AniListError.denied }
        return value
    }
}
