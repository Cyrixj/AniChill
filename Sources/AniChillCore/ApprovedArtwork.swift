import Foundation

public enum ApprovedArtwork {
    // Artwork uses the approved GET scope, public DNS and bounded image transport.
    public static func allowed(_ value: String, grant: VerifiedModuleGrant) -> Bool {
        guard grant.permits(url: value, method: "GET"), !grant.publisherVerified || VerifiedModuleGrant.supportsURL(value),
              ReviewedNetworkScope.supportsMetadata(value),
              let ext = URL(string: value)?.pathExtension.lowercased() else { return false }
        return ["jpg","jpeg","png","webp"].contains(ext)
    }
    private final class RejectRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    public static func load(_ value: String, grant: VerifiedModuleGrant) async throws -> Data {
        guard allowed(value, grant: grant), let url = URL(string: value), let host = url.host, await PublicDNS.check(host) else { throw ModuleGrantError.unsupportedURL }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 8
        let session = URLSession(configuration: config, delegate: RejectRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), http.url == url, ["image/jpeg","image/png","image/webp"].contains(http.mimeType ?? "") else { throw RepositoryError.invalidResponse }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 512 * 1024 else { throw RepositoryError.oversized }
            data.append(byte)
        }
        return data
    }
}
