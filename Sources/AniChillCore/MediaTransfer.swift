import Foundation
import AVFoundation

/// A direct-file media request. Header-bearing requests can only be produced by
/// a reviewed grant; public direct media can use the no-header initializer.
public struct ApprovedMediaRequest: Equatable, Sendable {
    public let url: URL
    public let headers: [String:String]
    public init(url: URL) { self.url = url; headers = [:] }
    init(url: URL, headers: [String:String]) { self.url = url; self.headers = headers }
}

/// Only ordinary content-negotiation headers, never credentials, origin/referer
/// spoofing, cookies or arbitrary module-provided values.
public enum MediaHeaderPolicy {
    public static func normalized(_ values: [String:String]) -> [String:String]? {
        var result: [String:String] = [:]
        for (name, value) in values {
            let key = name.lowercased()
            guard ["accept", "accept-language"].contains(key), result[key] == nil,
                  !value.isEmpty, value.utf8.count <= 512,
                  value.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
            if key == "accept-language" {
                guard value.range(of: #"^[A-Za-z0-9*,; q=\.\-]+$"#, options: .regularExpression) != nil else { return nil }
            } else {
                guard value.range(of: #"^[A-Za-z0-9/*+.,; q=\-]+$"#, options: .regularExpression) != nil else { return nil }
            }
            result[key] = value
        }
        return result
    }
}

private final class DirectMediaNoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// Download into a new file, enforce public HTTPS and bounded size, validate an
/// actual video track, then atomically publish. No redirects or cookie storage.
public enum DirectMediaTransfer {
    public static let maximumBytes = 512 * 1024 * 1024
    public static func download(_ media: ApprovedMediaRequest, to destination: URL, limit: Int = maximumBytes) async throws {
        let url = media.url
        guard destination.isFileURL, !FileManager.default.fileExists(atPath: destination.path),
              ReviewedNetworkScope.supportsMetadata(url.absoluteString),
              ["mp4","mov","m4v"].contains(url.pathExtension.lowercased()),
              MediaHeaderPolicy.normalized(media.headers) == media.headers,
              let host = url.host, await PublicDNS.check(host), limit > 0, limit <= maximumBytes else { throw ModuleGrantError.unsupportedURL }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.urlCache = nil; config.timeoutIntervalForRequest = 20; config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: DirectMediaNoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        for (name, value) in media.headers { request.setValue(value, forHTTPHeaderField: name) }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == url, http.statusCode == 200,
              http.mimeType?.hasPrefix("video/") == true || http.mimeType == "application/octet-stream",
              http.expectedContentLength <= Int64(limit) else { throw RepositoryError.invalidResponse }
        let partial = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + "." + url.pathExtension)
        guard FileManager.default.createFile(atPath: partial.path, contents: nil) else { throw RepositoryError.invalidResponse }
        defer { try? FileManager.default.removeItem(at: partial) }
        let file = try FileHandle(forWritingTo: partial)
        defer { try? file.close() }
        var chunk = Data(); chunk.reserveCapacity(65536)
        var count = 0
        for try await byte in bytes {
            guard count < limit else { throw RepositoryError.oversized }
            count += 1; chunk.append(byte)
            if chunk.count == 65536 { try Task.checkCancellation(); try file.write(contentsOf: chunk); chunk.removeAll(keepingCapacity: true) }
        }
        if !chunk.isEmpty { try file.write(contentsOf: chunk) }
        try file.close()
        try Task.checkCancellation()
        guard count > 0, http.expectedContentLength < 0 || http.expectedContentLength == Int64(count) else { throw RepositoryError.invalidResponse }
        let asset = AVURLAsset(url: partial)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let duration = try await asset.load(.duration)
        guard !tracks.isEmpty, duration.seconds.isFinite, duration.seconds > 0, try await asset.load(.isPlayable) else { throw ModuleRuntimeError.invalidResult }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: partial, to: destination)
    }
}
