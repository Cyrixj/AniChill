import Foundation
import JavaScriptCore

public enum ModuleError: LocalizedError, Equatable {
    case couldNotStart(String)
    case missingHandler(String)
    case timedOut
    case stopped
    case script(String)
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .couldNotStart(let reason): return "The source couldn't start: \(reason)"
        case .missingHandler(let name): return "This source doesn't provide \(name)."
        case .timedOut: return "The source took too long to answer."
        case .stopped: return "The source was closed."
        case .script(let message): return message
        case .badResponse(let what): return "The source sent \(what) in a form AniChill can't read."
        }
    }
}

/// What happened during a module's network calls, kept for the source test screen.
public struct ModuleTraffic: Sendable, Identifiable {
    public let id = UUID()
    public let host: String
    public let status: Int
    public let bytes: Int
    public let error: String?
}

/// Runs one module in its own JavaScript context on its own queue.
///
/// The script sees no files, no app data and no network of its own: every
/// request goes through `ModuleTransport` under the approved `NetworkPolicy`.
public final class ModuleRuntime: @unchecked Sendable {
    private let queue: DispatchQueue
    private let transport: ModuleTransport
    private let policy: NetworkPolicy
    private let caps: ModuleManifest.Caps
    private let moduleName: String

    // Touched only on `queue`.
    private var context: JSContext?
    private var pending: [Int: CheckedContinuation<String, Error>] = [:]
    private var timers: [Int: DispatchSourceTimer] = [:]
    private var requests: [Int: Task<Void, Never>] = [:]
    private var waitingRequests: [(id: Int, request: ModuleHTTPRequest)] = []
    private var activeRequests = 0
    private var closed = false

    private let lock = NSLock()
    private var nextCall = 0
    private var trafficLog: [ModuleTraffic] = []
    private var messages: [String] = []

    public var traffic: [ModuleTraffic] { lock.withLock { trafficLog } }
    public var consoleOutput: [String] { lock.withLock { messages } }

    public init(package: ModulePackage, policy: NetworkPolicy, transport: ModuleTransport) throws {
        let manifest = package.manifest
        self.queue = DispatchQueue(label: "module." + manifest.id, qos: .userInitiated)
        self.transport = transport
        self.policy = policy
        self.caps = manifest.caps
        self.moduleName = manifest.name

        guard let url = Bundle.module.url(forResource: "prelude", withExtension: "js"),
              let prelude = try? String(contentsOf: url, encoding: .utf8) else {
            throw ModuleError.couldNotStart("the module environment is missing")
        }
        var failure: String?
        queue.sync {
            guard let context = JSContext(virtualMachine: JSVirtualMachine()) else {
                failure = "JavaScript is unavailable"
                return
            }
            context.name = manifest.name
            context.exceptionHandler = { _, value in failure = value?.toString() ?? "unknown script error" }
            self.install(in: context, baseURL: manifest.apiBaseUrl ?? manifest.baseUrl)
            context.evaluateScript(prelude)
            if failure == nil { context.evaluateScript(package.script, withSourceURL: URL(string: "module:///index.js")) }
            context.exceptionHandler = { [weak self] _, value in self?.note("error: " + (value?.toString() ?? "")) }
            self.context = context
        }
        if let failure { throw ModuleError.couldNotStart(failure) }
    }

    private func install(in context: JSContext, baseURL: String?) {
        let fetch: @convention(block) (Int, String) -> Void = { [weak self] id, json in self?.enqueueFetch(id, json) }
        let timer: @convention(block) (Int, Double, Bool) -> Void = { [weak self] id, delay, repeats in self?.startTimer(id, delay, repeats) }
        let clear: @convention(block) (Int) -> Void = { [weak self] id in self?.timers.removeValue(forKey: id)?.cancel() }
        let log: @convention(block) (String, String) -> Void = { [weak self] level, text in self?.note(level + ": " + text) }
        let settle: @convention(block) (Int, Bool, String) -> Void = { [weak self] id, ok, text in self?.settle(id, ok, text) }
        let random: @convention(block) (Int) -> [Int] = { count in (0..<max(0, min(count, 65_536))).map { _ in Int(UInt8.random(in: .min ... .max)) } }
        context.setObject(fetch, forKeyedSubscript: "__nativeFetch" as NSString)
        context.setObject(timer, forKeyedSubscript: "__nativeTimer" as NSString)
        context.setObject(clear, forKeyedSubscript: "__nativeClearTimer" as NSString)
        context.setObject(log, forKeyedSubscript: "__nativeLog" as NSString)
        context.setObject(settle, forKeyedSubscript: "__nativeSettle" as NSString)
        context.setObject(random, forKeyedSubscript: "__nativeRandom" as NSString)
        context.setObject(baseURL ?? "", forKeyedSubscript: "__nativeBaseURL" as NSString)
    }

    // MARK: Calls

    public func provides(_ handler: String) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                let answer = self.context?.objectForKeyedSubscript("__has")?.call(withArguments: [handler])?.toBool() ?? false
                continuation.resume(returning: answer)
            }
        }
    }

    /// Calls a handler and returns its settled value.
    public func call(_ handler: String, _ arguments: [JSONValue], timeout: TimeInterval = 30) async throws -> JSONValue {
        let encoded = String(decoding: try JSONEncoder().encode(arguments), as: UTF8.self)
        let id = lock.withLock { () -> Int in
            nextCall += 1
            return nextCall
        }
        // The deadline runs off the module's queue, so a script stuck in a loop
        // still produces an error for the caller.
        let deadline = Task { [weak self] in
            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            self?.finish(id, .failure(ModuleError.timedOut))
        }
        defer { deadline.cancel() }
        let text = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                lock.withLock { pending[id] = continuation }
                if Task.isCancelled {
                    finish(id, .failure(CancellationError()))
                    return
                }
                queue.async {
                    guard !self.closed, let context = self.context else {
                        self.finish(id, .failure(ModuleError.stopped))
                        return
                    }
                    context.objectForKeyedSubscript("__invoke")?.call(withArguments: [id, handler, encoded])
                }
            }
        } onCancel: {
            finish(id, .failure(CancellationError()))
        }
        var value = try JSONValue.parse(text)
        // Older modules return JSON text instead of an object.
        if case .string(let inner) = value, let first = inner.first(where: { !$0.isWhitespace }), first == "{" || first == "[",
           let parsed = try? JSONValue.parse(inner) {
            value = parsed
        }
        return value
    }

    private func settle(_ id: Int, _ ok: Bool, _ text: String) {
        if ok {
            finish(id, .success(text))
        } else if text.hasPrefix("missing handler ") {
            finish(id, .failure(ModuleError.missingHandler(String(text.dropFirst(16)))))
        } else {
            finish(id, .failure(ModuleError.script(text)))
        }
    }

    private func finish(_ id: Int, _ result: Result<String, Error>) {
        let continuation = lock.withLock { pending.removeValue(forKey: id) }
        continuation?.resume(with: result)
    }

    public func close() {
        let waiting = lock.withLock { () -> [CheckedContinuation<String, Error>] in
            let all = Array(pending.values)
            pending.removeAll()
            return all
        }
        waiting.forEach { $0.resume(throwing: ModuleError.stopped) }
        queue.async {
            self.closed = true
            self.timers.values.forEach { $0.cancel() }
            self.timers.removeAll()
            self.requests.values.forEach { $0.cancel() }
            self.requests.removeAll()
            self.waitingRequests.removeAll()
            self.context = nil
        }
    }

    // MARK: Timers

    private func startTimer(_ id: Int, _ delay: Double, _ repeats: Bool) {
        guard timers.count < 500 else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let interval = min(delay, 600_000) / 1000
        timer.schedule(deadline: .now() + interval, repeating: repeats ? interval : .infinity)
        timer.setEventHandler { [weak self] in
            guard let self, !self.closed else { return }
            if !repeats { self.timers.removeValue(forKey: id)?.cancel() }
            self.context?.objectForKeyedSubscript("__fireTimer")?.call(withArguments: [id])
        }
        timers[id] = timer
        timer.resume()
    }

    // MARK: Requests

    private struct FetchInput: Decodable {
        var url: String
        var headers: [String: String]
        var method: String
        var body: String?
        var followRedirects: Bool
        var timeoutMs: Double
        var maxBytes: Double
    }

    private struct FetchOutput: Encodable {
        var status = 0
        var headers: [String: String] = [:]
        var body = ""
        var finalUrl: String?
        var bytes = 0
        var dropped = false
        var error: String?
    }

    private static let methods: Set<String> = ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"]

    private func enqueueFetch(_ id: Int, _ json: String) {
        guard let input = try? JSONDecoder().decode(FetchInput.self, from: Data(json.utf8)),
              var parts = URLComponents(string: input.url), Self.methods.contains(input.method) else {
            queue.async { self.deliver(id, FetchOutput(error: "Invalid request")) }
            return
        }
        // Plain-http API addresses are upgraded, never sent in the clear.
        if parts.scheme?.lowercased() == "http" { parts.scheme = "https"; if parts.port == 80 { parts.port = nil } }
        guard let url = parts.url else {
            queue.async { self.deliver(id, FetchOutput(error: "Invalid request")) }
            return
        }
        let timeout = input.timeoutMs > 0 ? min(input.timeoutMs, 25_000) : Double(min(caps.timeoutMs, 25_000))
        let limit = input.maxBytes > 0 ? min(Int(input.maxBytes), caps.maxResponseBytes) : caps.maxResponseBytes
        waitingRequests.append((id, ModuleHTTPRequest(
            url: url, method: input.method, headers: input.headers, body: input.body.map { Data($0.utf8) },
            followRedirects: input.followRedirects, timeout: timeout / 1000, maxBytes: limit, policy: policy
        )))
        pump()
    }

    private func pump() {
        while !closed, activeRequests < caps.maxConcurrentRequests, !waitingRequests.isEmpty {
            let next = waitingRequests.removeFirst()
            activeRequests += 1
            let transport = self.transport
            requests[next.id] = Task { [weak self] in
                var output = FetchOutput()
                do {
                    let response = try await transport.send(next.request)
                    output.status = response.status
                    output.headers = response.headers
                    output.finalUrl = response.finalURL.absoluteString
                    output.bytes = response.body.count
                    output.dropped = response.truncated
                    output.body = Self.text(response)
                } catch {
                    output.error = error.localizedDescription
                }
                let result = output
                self?.record(next.request.url.host ?? "", result)
                self?.queue.async {
                    guard let self else { return }
                    self.requests[next.id] = nil
                    self.activeRequests -= 1
                    self.deliver(next.id, result)
                    self.pump()
                }
            }
        }
    }

    private static func text(_ response: ModuleHTTPResponse) -> String {
        if let text = String(data: response.body, encoding: .utf8) { return text }
        let type = response.headers["content-type"]?.lowercased() ?? ""
        if type.contains("8859-1") || type.contains("1252"), let text = String(data: response.body, encoding: .windowsCP1252) { return text }
        return String(decoding: response.body, as: UTF8.self)
    }

    private func deliver(_ id: Int, _ output: FetchOutput) {
        guard !closed, let context, let data = try? JSONEncoder().encode(output) else { return }
        context.objectForKeyedSubscript("__finishFetch")?.call(withArguments: [id, String(decoding: data, as: UTF8.self)])
    }

    private func record(_ host: String, _ output: FetchOutput) {
        lock.withLock {
            trafficLog.append(ModuleTraffic(host: host, status: output.status, bytes: output.bytes, error: output.error))
            if trafficLog.count > 100 { trafficLog.removeFirst(trafficLog.count - 100) }
        }
    }

    private func note(_ line: String) {
        lock.withLock {
            messages.append(line)
            if messages.count > 100 { messages.removeFirst(messages.count - 100) }
        }
    }
}
