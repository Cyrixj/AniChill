import Foundation
import WebKit

/// Initial network contract for the bundled fixture. Exact HTTPS URL, GET only,
/// no credentials, redirects or arbitrary request headers.
public enum NetworkDemo {
    public static let builtInSourceID = "anichill.built-in.network"
    public static let catalog = "https://raw.githubusercontent.com/Cyrixj/AniChill/main/Fixtures/network-catalog.json"
    public static let video = "https://raw.githubusercontent.com/Cyrixj/AniChill/main/App/Resources/anichill-demo.mp4"
    public static let maxBytes = 32 * 1024
    public static let reviewedMaxBytes = 512 * 1024
    public static let dynamicDigest = "a070885b01faa50b350108a8a2381159692fee72f3e011c0f34101f9430aaab6"
    public static let dynamicLow = "https://raw.githubusercontent.com/Cyrixj/AniChill/main/Fixtures/discovery-motion-144.mp4"
    public static let discoveryDigest = "9f99368c9e502193b195ba25d0824de111019286c7bc82022607382f6d9da4a9"
    public static let packageDigest = "9a80f49c50306fbaa5b7130911b6c63464f88a2a64b004651e4cacbce4660f87"
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public enum SourceRequestDenial: String, Equatable, Sendable {
    case malformed = "Malformed request from module."
    case method = "Request method is unsupported."
    case endpoint = "Endpoint is outside the approved network scope."
    case headers = "Request contains unsupported headers or header values."
    case concurrency = "Too many simultaneous source requests."
    case quota = "Source request limit reached. Reopen the source to retry."
    case body = "Request body is not supported."
}

/// Diagnostics never include query parameters, request bodies, or header values.
public struct SourceRequestDiagnostic: Equatable, Sendable {
    public let reason: SourceRequestDenial
    public let host: String?
    public let suggestedRoute: String?

    init(reason: SourceRequestDenial, url: String, method: String) {
        self.reason = reason
        let components = ReviewedNetworkScope.supportsMetadata(url) ? URLComponents(string: url) : nil
        host = components?.host
        var route = components
        route?.query = nil
        if reason == .endpoint, ["GET", "HEAD"].contains(method),
           let value = route?.string, !value.hasSuffix("/"), ReviewedNetworkScope.supportsRoute(value) {
            suggestedRoute = value
        } else { suggestedRoute = nil }
    }

    public var message: String {
        reason.rawValue + (host.map { " Host: " + $0 } ?? "")
    }
}

@MainActor
public final class ModuleFetchBroker: NSObject, WKScriptMessageHandlerWithReply {
    private let grant: VerifiedModuleGrant?
    private var calls = 0
    private var inFlight = 0
    private var reservedBytes = 0
    private let responseLimit: Int
    private let concurrency: Int
    private let requestTimeout: Double
    public private(set) var lastIssue: String?
    public private(set) var lastDeniedRequest: SourceRequestDiagnostic?
    func clearIssue() { lastIssue = nil; lastDeniedRequest = nil }

    /// Ordinary content negotiation only; never credentials or arbitrary headers.
    static func acceptsHeaders(_ headers: [String: String], method: String) -> Bool {
        guard headers.count <= 3, Set(headers.keys.map { $0.lowercased() }).count == headers.count else { return false }
        return headers.allSatisfy { name, value in
            if name.lowercased() == "content-type" { return method == "POST" && ["application/json", "application/json; charset=utf-8"].contains(value.lowercased()) }
            if name.lowercased() == "accept-language" { return validLanguage(value) }
            guard name.lowercased() == "accept", !value.isEmpty, value.utf8.count <= 512, value.utf8.allSatisfy({ (32...126).contains($0) }) else { return false }
            return value.split(separator: ",", omittingEmptySubsequences: false).allSatisfy {
                let part = $0.trimmingCharacters(in: .whitespaces)
                return part.range(of: #"^[A-Za-z0-9!#$&^_.+*-]+/[A-Za-z0-9!#$&^_.+*-]+(?:[ ]*;[ ]*q=(?:0(?:\.[0-9]{1,3})?|1(?:\.0{1,3})?))?$"#, options: .regularExpression) != nil
            }
        }
    }

    static func validLanguage(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 200 && value.utf8.allSatisfy { (32...126).contains($0) } &&
        value.split(separator: ",", omittingEmptySubsequences: false).allSatisfy {
            $0.trimmingCharacters(in: .whitespaces).range(of: #"^(?:[A-Za-z]{1,8}(?:-[A-Za-z0-9]{1,8})*|\*)(?:[ ]*;[ ]*q=(?:0(?:\.[0-9]{1,3})?|1(?:\.0{1,3})?))?$"#, options: .regularExpression) != nil
        }
    }

    func denial(url: String, method: String, headers: [String: String]) -> SourceRequestDenial? {
        guard ["GET", "HEAD", "POST"].contains(method) else { return .method }
        guard grant?.permits(url: url, method: method) ?? Self.permits(url: url, method: method) else { return .endpoint }
        guard Self.acceptsHeaders(headers, method: method) else { return .headers }
        guard inFlight < concurrency else { return .concurrency }
        guard calls < (grant?.publisherVerified == false ? 80 : 24) else { return .quota }
        return nil
    }

    public override init() { grant = nil; responseLimit = NetworkDemo.maxBytes; concurrency = 1; requestTimeout = 5; super.init() }
    public init(grant: VerifiedModuleGrant, caps: ModuleManifest.Limits? = nil) {
        self.grant = grant
        responseLimit = grant.publisherVerified ? NetworkDemo.maxBytes : min(2_500_000,max(16384,caps?.maxResponseBytes ?? NetworkDemo.reviewedMaxBytes))
        concurrency = grant.publisherVerified ? 1 : min(4,max(1,caps?.maxConcurrentRequests ?? 1))
        requestTimeout = grant.publisherVerified ? 5 : min(20,max(5,Double(caps?.timeoutMs ?? 6000)/1000))
        super.init()
    }

    public static func permits(url: String, method: String) -> Bool {
        url == NetworkDemo.catalog && method == "GET"
    }

    public static func approvedStream(_ stream: ModuleStream) -> URL? {
        guard stream.url == NetworkDemo.video, stream.headers?.isEmpty != false,
              stream.isLive != true, stream.streamType == nil || stream.streamType == "mp4" else { return nil }
        return stream.validatedURL
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, let request = message.body as? [String: Any],
              let url = request["url"] as? String, let method = request["method"] as? String,
              let headers = request["headers"] as? [String: String] else {
            lastIssue = SourceRequestDenial.malformed.rawValue
            replyHandler(nil, lastIssue); return
        }
        if let reason = denial(url: url, method: method, headers: headers) {
            let diagnostic = SourceRequestDiagnostic(reason: reason, url: url, method: method)
            lastDeniedRequest = diagnostic
            lastIssue = diagnostic.message
            replyHandler(nil, reason.rawValue); return
        }
        let body: Data?
        if method == "POST" {
            guard let text = request["bodyJSON"] as? String, text.utf8.count <= 16 * 1024,
                  let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
                  JSONSerialization.isValidJSONObject(parsed) else {
                lastIssue = "POST requires a bounded JSON object or array."
                replyHandler(nil, lastIssue); return
            }
            body = Data(text.utf8)
        } else {
            guard request["hasBody"] as? Bool == false else { lastIssue = SourceRequestDenial.body.rawValue; replyHandler(nil, lastIssue); return }
            body = nil
        }
        let hint = (request["maxBytesHint"] as? Int) ?? NetworkDemo.maxBytes
        let limit = max(1, min(hint, responseLimit))
        guard reservedBytes <= 12 * 1024 * 1024 - limit else { lastIssue = "Module response budget exhausted."; replyHandler(nil,lastIssue); return }
        calls += 1; inFlight += 1; reservedBytes += limit
        Task { @MainActor in
            defer { inFlight -= 1 }
            do {
                if grant?.publisherVerified == false {
                    guard let host = URL(string: url)?.host, await PublicDNS.check(host) else { throw ModuleRuntimeError.rejected("Non-public DNS destination") }
                }
                let response = try await Self.fetchApproved(url: url, limit: limit, accept: headers.first(where: { $0.key.lowercased() == "accept" })?.value ?? "application/json", method: method, body: body, language: headers.first(where: { $0.key.lowercased() == "accept-language" })?.value, timeout: requestTimeout)
                reservedBytes -= max(0,limit - (response["bodyBytes"] as? Int ?? limit))
                if let status = response["status"] as? Int, !(200..<300).contains(status) { lastIssue = "Source returned HTTP \(status)." }
                else if response["bodyDropped"] as? Bool == true { lastIssue = "Response exceeded the body limit or was not UTF-8." }
                replyHandler(response, nil)
            }
            catch { lastIssue = "Network transport failed or destination was not public."; replyHandler(["status": 0, "ok": false, "error": "Source transport failed"], nil) }
        }
    }

    public static func fetchCatalog(limit: Int = NetworkDemo.maxBytes) async throws -> [String: Any] {
        try await fetchApproved(url: NetworkDemo.catalog, limit: limit)
    }

    private static func fetchApproved(url: String, limit: Int, accept: String = "application/json", method: String = "GET", body: Data? = nil, language: String? = nil, timeout: Double = 5) async throws -> [String: Any] {
        guard let endpoint = URL(string: url) else { throw ModuleRuntimeError.invalidResult }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout + 1
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint)
        request.httpMethod = method
        if let body { request.httpBody = body; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let language { request.setValue(language, forHTTPHeaderField: "Accept-Language") }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == endpoint else { throw ModuleRuntimeError.invalidResult }
        let maximum = max(1, min(limit, 2_500_000))
        var data = Data()
        var dropped = false
        for try await byte in bytes {
            if data.count == maximum { dropped = true; break }
            data.append(byte)
        }
        let text = String(data: data, encoding: .utf8)
        dropped = dropped || text == nil
        var responseHeaders: [String:String] = [:]
        for name in ["Content-Type","Content-Length","Cache-Control","ETag","Last-Modified"] {
            if let value = http.value(forHTTPHeaderField: name), value.utf8.count <= 1024 { responseHeaders[name.lowercased()] = value }
        }
        return ["status": http.statusCode, "ok": (200..<300).contains(http.statusCode),
                "headers": responseHeaders,
                "body": dropped ? "" : (text ?? ""), "bodyDropped": dropped,
                "dropReason": dropped ? "Body limit or encoding" : "",
                "bodyBytes": data.count, "contentType": http.mimeType ?? "",
                "finalUrl": endpoint.absoluteString, "finalUrlKnown": true]
    }

    static let shim = """
    const aniResolveURL = input => {
        const value = String(input);
        return moduleBase ? new URL(value, moduleBase).href : new URL(value).href;
    };
    const aniHeaders = value => {
        const result = {};
        for (const [key, val] of new Headers(value || {})) result[key] = val;
        return result;
    };
    globalThis.fetchv2 = async (url, headers = {}, method = "GET", body = null, options = {}) => {
        const r = await window.webkit.messageHandlers.aniFetch.postMessage({
            url: aniResolveURL(url), headers: aniHeaders(headers), method: String(method).toUpperCase(), hasBody: body !== null,
            bodyJSON: body === null ? "" : (typeof body === "string" ? body : JSON.stringify(body)),
            maxBytesHint: options.maxBytesHint ?? 524288
        });
        r.text = async () => {
            if (r.bodyDropped || r.status === 0) throw new Error("Body unavailable");
            return r.body;
        };
        r.json = async () => JSON.parse(await r.text());
        return r;
    };
    // Standard fetch syntax is only an adapter to the same permission-checked bridge.
    globalThis.fetch = async (input, init = {}) => {
        const original = input instanceof Request ? input : null;
        if (!original && typeof input !== "string" && !(input instanceof URL)) throw new TypeError("Use a URL string or Request");
        if (init.credentials && init.credentials !== "omit" || original && original.credentials === "include" ||
            init.redirect && init.redirect !== "error" && init.redirect !== "manual" || init.signal)
            throw new TypeError("Credentials, automatic redirects and signals are not supported");
        const method = String(init.method || (original ? original.method : "GET")).toUpperCase();
        const headers = aniHeaders(init.headers || (original ? original.headers : {}));
        let body = init.body ?? null;
        if (original && body === null && method === "POST") body = await original.clone().text();
        const response = await globalThis.fetchv2(original ? original.url : String(input), headers, method, body, {maxBytesHint:524288});
        if (response.status === 0 || response.bodyDropped) throw new TypeError("Source response unavailable");
        const result = new Response(response.status === 204 || response.status === 205 || response.status === 304 || method === "HEAD" ? null : response.body, {
            status: response.status, headers: response.headers
        });
        Object.defineProperty(result, "url", {value: response.finalUrl || ""});
        return result;
    };
    """
}
