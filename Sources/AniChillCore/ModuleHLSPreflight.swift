import Foundation

private final class HLSNoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Validates a narrowly supported, immutable, unencrypted VOD playlist graph.
public enum ModuleHLSPreflight {
    public static func references(_ text: String, playlist: URL, allowed: Set<String>) throws -> [URL] {
        func rejected() -> ModuleRuntimeError { .rejected("Unsupported or unapproved HLS playlist reference.") }
        guard text.utf8.count <= 65536, allowed.contains(playlist.absoluteString),
              ReviewedNetworkScope.immutableHLSResource(playlist.absoluteString),
              playlist.pathExtension == "m3u8" else { throw rejected() }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
        guard lines.first == "#EXTM3U", lines.count <= 250 else { throw rejected() }
        var refs: [URL] = []
        var expected: String?
        var master = false, media = false, ended = false, hasInit = false
        func add(_ name: String, extensions: Set<String>) throws {
            guard name.count <= 100, !name.contains(".."), name.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,46,95].contains($0)
            }), let url = URL(string: name, relativeTo: playlist)?.absoluteURL,
                extensions.contains(url.pathExtension), allowed.contains(url.absoluteString),
                ReviewedNetworkScope.immutableHLSResource(url.absoluteString) else { throw rejected() }
            refs.append(url)
        }
        for line in lines.dropFirst() {
            guard !ended, line == line.trimmingCharacters(in: .whitespaces), line.utf8.allSatisfy({ (32...126).contains($0) }) else { throw rejected() }
            if let kind = expected {
                guard !line.hasPrefix("#") else { throw rejected() }
                try add(line, extensions: kind == "playlist" ? ["m3u8"] : (hasInit ? ["m4s","mp4"] : ["ts","vtt"]))
                expected = nil
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
                guard !media, !line.contains("URI"), !line.contains("$") else { throw rejected() }
                master = true; expected = "playlist"
            } else if line.hasPrefix("#EXT-X-MEDIA:TYPE=SUBTITLES,") || line.hasPrefix("#EXT-X-MEDIA:TYPE=AUDIO,") {
                guard !media, !line.contains("$"), let range = line.range(of: ",URI=\""),
                      line.hasSuffix("\""), line.components(separatedBy: "URI").count == 2 else { throw rejected() }
                let name = String(line[range.upperBound..<line.index(before: line.endIndex)])
                try add(name, extensions: ["m3u8"])
                master = true
            } else if line.hasPrefix("#EXT-X-MAP:URI=\""), line.hasSuffix("\"") {
                guard !master, !hasInit, !media else { throw rejected() }
                let name = String(line.dropFirst("#EXT-X-MAP:URI=\"".count).dropLast())
                try add(name, extensions: ["mp4"])
                hasInit = true
            } else if line == "#EXT-X-DISCONTINUITY" || line == "#EXT-X-INDEPENDENT-SEGMENTS" {
                continue
            } else if line.hasPrefix("#EXT-X-PROGRAM-DATE-TIME:") {
                let value = String(line.dropFirst("#EXT-X-PROGRAM-DATE-TIME:".count))
                guard value.utf8.count <= 40, !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) || [43,45,46,58,84,90].contains($0) }) else { throw rejected() }
                continue
            } else if line.hasPrefix("#EXT-X-DISCONTINUITY-SEQUENCE:") {
                guard let sequence = Int(line.dropFirst("#EXT-X-DISCONTINUITY-SEQUENCE:".count)), sequence >= 0 else { throw rejected() }
                continue
            } else if line.hasPrefix("#EXTINF:") {
                guard !master, let duration = Double(line.dropFirst(8).split(separator: ",", omittingEmptySubsequences: false).first ?? ""), duration > 0, duration.isFinite else { throw rejected() }
                media = true; expected = "segment"
            } else if line == "#EXT-X-ENDLIST" {
                guard media, !master else { throw rejected() }
                ended = true
            } else if line == "#EXT-X-PLAYLIST-TYPE:VOD" || ["#EXT-X-VERSION:", "#EXT-X-TARGETDURATION:", "#EXT-X-MEDIA-SEQUENCE:"].contains(where: { prefix in
                line.hasPrefix(prefix) && Int(line.dropFirst(prefix.count)) != nil
            }) {
                continue
            } else { throw rejected() }
        }
        guard expected == nil, !refs.isEmpty, (master && !media) || (media && ended) else { throw rejected() }
        return refs
    }

    public static func verify(_ root: URL, grant: VerifiedModuleGrant) async throws {
        let allowed = Set(grant.payload.mediaURLs)
        guard !grant.publisherVerified, allowed.contains(root.absoluteString), ReviewedNetworkScope.immutableHLSResource(root.absoluteString) else { throw ModuleGrantError.unsupportedURL }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 8
        let session = URLSession(configuration: configuration, delegate: HLSNoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var pending = [root], seen = Set<URL>()
        while let url = pending.popLast() {
            guard seen.insert(url).inserted else { continue }
            guard seen.count <= 8 else { throw ModuleRuntimeError.invalidResult }
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), http.url == url else { throw ModuleRuntimeError.invalidResult }
            var data = Data()
            for try await b in bytes {
                guard data.count < 65536 else { throw ModuleRuntimeError.invalidResult }
                data.append(b)
            }
            guard let text = String(data: data, encoding: .utf8) else { throw ModuleRuntimeError.invalidResult }
            pending += try references(text, playlist: url, allowed: allowed).filter { $0.pathExtension == "m3u8" }
        }
    }
}
