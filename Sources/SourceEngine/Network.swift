import Foundation

public struct ModuleHTTPRequest: Sendable {
    public var url: URL
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    public var followRedirects: Bool
    public var timeout: TimeInterval
    public var maxBytes: Int
    public var policy: NetworkPolicy
}

public struct ModuleHTTPResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data
    public var finalURL: URL
    /// Set when the body was larger than the module may receive.
    public var truncated: Bool

    public init(status: Int, headers: [String: String] = [:], body: Data = Data(), finalURL: URL, truncated: Bool = false) {
        self.status = status
        self.headers = headers
        self.body = body
        self.finalURL = finalURL
        self.truncated = truncated
    }
}

public protocol ModuleTransport: Sendable {
    func send(_ request: ModuleHTTPRequest) async throws -> ModuleHTTPResponse
}

public enum NetworkPolicyError: LocalizedError, Equatable {
    case insecure
    case privateAddress(String)
    case notApproved(String)
    case unresolvable(String)

    public var errorDescription: String? {
        switch self {
        case .insecure: return "Only https:// addresses can be requested."
        case .privateAddress(let host): return "\(host) is on a private network, which modules can't reach."
        case .notApproved(let host): return "\(host) isn't on this source's approved host list."
        case .unresolvable(let host): return "\(host) couldn't be found."
        }
    }
}

/// Keeps modules on the public internet, whatever the user approved.
public struct NetworkPolicy: Sendable {
    /// `nil` allows any public host.
    public var allowedHosts: Set<String>?

    public init(allowedHosts: Set<String>? = nil) {
        self.allowedHosts = allowedHosts
    }

    public func check(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), !host.isEmpty else {
            throw NetworkPolicyError.insecure
        }
        if Self.isPrivateName(host) || Self.isPrivateAddress(host) { throw NetworkPolicyError.privateAddress(host) }
        if let allowedHosts, !allowedHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            throw NetworkPolicyError.notApproved(host)
        }
    }

    static func isPrivateName(_ host: String) -> Bool {
        host == "localhost" || !host.contains(".") && !host.contains(":")
            || [".localhost", ".local", ".lan", ".internal", ".home.arpa"].contains { host.hasSuffix($0) }
    }

    public static func isPrivateAddress(_ text: String) -> Bool {
        let host = text.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            return isPrivateV4(UInt32(bigEndian: v4.s_addr))
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
                return isPrivateV4(bytes[12..<16].reduce(0) { $0 << 8 | UInt32($1) })
            }
            let loopbackOrAny = bytes[0..<15].allSatisfy { $0 == 0 } && bytes[15] <= 1
            return loopbackOrAny || bytes[0] & 0xfe == 0xfc || (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80)
        }
        return false
    }

    private static func isPrivateV4(_ value: UInt32) -> Bool {
        func within(_ base: UInt32, _ bits: UInt32) -> Bool { value >> (32 - bits) == base >> (32 - bits) }
        return within(0x0000_0000, 8) || within(0x0A00_0000, 8) || within(0x7F00_0000, 8)
            || within(0xA9FE_0000, 16) || within(0xAC10_0000, 12) || within(0xC0A8_0000, 16)
    }
}

/// Resolves names so a public-looking host can't point at the home network.
actor HostGuard {
    static let shared = HostGuard()
    private var cache: [String: (safe: Bool, expires: Date)] = [:]

    func check(_ host: String) async throws {
        if let hit = cache[host], hit.expires > Date() {
            if !hit.safe { throw NetworkPolicyError.privateAddress(host) }
            return
        }
        let addresses = await Self.resolve(host)
        guard !addresses.isEmpty else { throw NetworkPolicyError.unresolvable(host) }
        let safe = !addresses.contains(where: NetworkPolicy.isPrivateAddress)
        if cache.count > 500 { cache.removeAll() }
        cache[host] = (safe, Date().addingTimeInterval(300))
        if !safe { throw NetworkPolicyError.privateAddress(host) }
    }

    private static func resolve(_ host: String) async -> [String] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo()
                hints.ai_socktype = SOCK_STREAM
                var list: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, nil, &hints, &list) == 0 else {
                    continuation.resume(returning: [])
                    return
                }
                defer { freeaddrinfo(list) }
                var found: [String] = []
                var node = list
                while let current = node {
                    var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(current.pointee.ai_addr, current.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let address = String(cString: name)
                        found.append(address.split(separator: "%").first.map(String.init) ?? address)
                    }
                    node = current.pointee.ai_next
                }
                continuation.resume(returning: found)
            }
        }
    }
}

/// Requests for one module. Cookies live in memory and are never shared
/// between modules or with the rest of the app.
public final class URLSessionTransport: ModuleTransport, @unchecked Sendable {
    public static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1"

    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForResource = 60
        session = URLSession(configuration: configuration)
    }

    public func invalidate() { session.invalidateAndCancel() }

    public func send(_ request: ModuleHTTPRequest) async throws -> ModuleHTTPResponse {
        try request.policy.check(request.url)
        if let host = request.url.host { try await HostGuard.shared.check(host) }

        var native = URLRequest(url: request.url, timeoutInterval: request.timeout)
        native.httpMethod = request.method
        native.httpBody = request.body
        native.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in request.headers where !["host", "content-length", "connection"].contains(name.lowercased()) {
            native.setValue(value, forHTTPHeaderField: name)
        }

        let (bytes, response) = try await session.bytes(for: native, delegate: RedirectRule(follow: request.followRedirects, policy: request.policy))
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
        }
        let final = http.url ?? request.url
        if http.expectedContentLength > Int64(request.maxBytes), request.method != "HEAD" {
            bytes.task.cancel()
            return ModuleHTTPResponse(status: http.statusCode, headers: headers, finalURL: final, truncated: true)
        }
        var body = Data()
        body.reserveCapacity(max(0, min(Int(http.expectedContentLength), request.maxBytes)))
        var chunk: [UInt8] = []
        chunk.reserveCapacity(16_384)
        for try await byte in bytes {
            chunk.append(byte)
            if chunk.count == 16_384 {
                body.append(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
                if body.count > request.maxBytes {
                    bytes.task.cancel()
                    return ModuleHTTPResponse(status: http.statusCode, headers: headers, finalURL: final, truncated: true)
                }
            }
        }
        body.append(contentsOf: chunk)
        return ModuleHTTPResponse(status: http.statusCode, headers: headers, body: body, finalURL: final)
    }

    private final class RedirectRule: NSObject, URLSessionTaskDelegate {
        let follow: Bool
        let policy: NetworkPolicy
        init(follow: Bool, policy: NetworkPolicy) {
            self.follow = follow
            self.policy = policy
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            guard follow, let url = request.url, let host = url.host, (try? policy.check(url)) != nil else {
                completionHandler(nil)
                return
            }
            Task {
                let safe = (try? await HostGuard.shared.check(host)) != nil
                completionHandler(safe ? request : nil)
            }
        }
    }
}
