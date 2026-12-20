import Foundation
import WebKit

/// Experimental execution for reviewed fixtures and explicitly signed grants.
/// A WebKit content process and nonpersistent data store are used for isolation, but
/// an external-source security audit and fetch permissions are still needed.
@MainActor
public final class IsolatedModulePreview: NSObject, WKNavigationDelegate {
    private let source: String
    private let baseURL: String
    private let runtimeKey = "aniRuntime_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    public let supportsDiscovery: Bool
    private let broker: ModuleFetchBroker?
    public var transportIssue: String? { broker?.lastIssue }
    public var deniedRequest: SourceRequestDiagnostic? { broker?.lastDeniedRequest }
    private var webView: WKWebView?
    private var navigation: CheckedContinuation<Void, Error>?
    private var pending: CheckedContinuation<String, Error>?
    private var deadline: Task<Void, Never>?
    private var handlerTimeout: UInt64 = 8_000_000_000

    public init(reviewedFixture: InspectedModulePackage, pinnedDigest: String, broker: ModuleFetchBroker? = nil) throws {
        guard reviewedFixture.digest == pinnedDigest else { throw PackageIntegrityError.digestMismatch }
        self.source = reviewedFixture.script
        self.baseURL = reviewedFixture.manifest.config.baseUrl ?? ""
        self.supportsDiscovery = reviewedFixture.manifest.supportsDiscovery
        self.broker = broker
        super.init()
    }

    public convenience init(authorizedPackage: InspectedModulePackage, grant: VerifiedModuleGrant) throws {
        guard grant.matches(authorizedPackage) else { throw ModuleGrantError.mismatch }
        try self.init(reviewedFixture: authorizedPackage, pinnedDigest: grant.payload.sha256, broker: ModuleFetchBroker(grant: grant, caps: authorizedPackage.manifest.config.caps))
        if !grant.publisherVerified { handlerTimeout = UInt64(max(8000,min(30000,(authorizedPackage.manifest.config.caps?.timeoutMs ?? 8000) + 2000))) * 1_000_000 }
    }

    public func prepare() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let rules = """
        [{"trigger":{"url-filter":"^http"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ws"},"action":{"type":"block"}},{"trigger":{"url-filter":"^file"},"action":{"type":"block"}}]
        """
        let ruleList: WKContentRuleList = try await withCheckedThrowingContinuation { continuation in
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "AniChillOfflinePreview", encodedContentRuleList: rules) { list, error in
                if let list { continuation.resume(returning: list) }
                else { continuation.resume(throwing: error ?? ModuleRuntimeError.unavailable) }
            }
        }
        config.userContentController.add(ruleList)
        if let broker { config.userContentController.addScriptMessageHandler(broker, contentWorld: .defaultClient, name: "aniFetch") }
        let view = WKWebView(frame: .zero, configuration: config)
        webView = view
        view.navigationDelegate = self
        try await withCheckedThrowingContinuation { continuation in
            navigation = continuation
            deadline = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled else { return }
                self?.finishNavigation(ModuleRuntimeError.rejected("Preview initialization timed out."))
            }
            let html = """
            <!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'"><title>AniChill offline preview</title>
            """
            view.loadHTMLString(html, baseURL: nil)
        }
    }
    /// Report bridge failures even when module JavaScript catches them and returns an empty or partial catalogue.
    public func catalogueObservation(_ query: String, preferDiscovery: Bool = false) async -> SourceSearchObservation {
        do {
            let cards: [ModuleCard]
            if preferDiscovery && query.isEmpty && supportsDiscovery {
                cards = try await discoveryHome().sections.flatMap(\.items)
            } else {
                cards = try await search(query)
            }
            return SourceSearchObservation(cards: cards, issue: transportIssue, diagnostic: deniedRequest)
        } catch {
            return SourceSearchObservation(cards: [], issue: SourceFailure.message(stage: "Catalogue", error: error, transport: transportIssue), diagnostic: deniedRequest)
        }
    }

    public func search(_ query: String) async throws -> [ModuleCard] {
        let cards: [ModuleCard] = try await invoke("searchResults", arguments: [String(query.prefix(200))])
        return Array(cards.prefix(120))
    }
    public func details(_ ref: String) async throws -> ModuleDetails {
        try await invoke("extractDetails", arguments: [ref])
    }
    public func episodes(_ ref: String) async throws -> [ModuleEpisode] {
        let episodes: [ModuleEpisode] = try await invoke("extractEpisodes", arguments: [ref])
        guard episodes.count <= 2500 else { throw ModuleRuntimeError.invalidResult }; return episodes
    }
    public func stream(_ ref: String, language: String, fresh: Bool = false) async throws -> ModuleStream {
        try await invoke("extractStreamUrl", arguments: [ref, language, fresh])
    }
    public func discoveryHome() async throws -> ModuleDiscovery {
        guard supportsDiscovery else { throw ModuleRuntimeError.missingHandler }
        let result: ModuleDiscovery = try await invoke("discoveryHome", arguments: [])
        guard result.sections.count <= 12, Set(result.sections.map(\.id)).count == result.sections.count,
              result.sections.allSatisfy({ $0.items.count <= 30 && Set($0.items.map(\.id)).count == $0.items.count }) else { throw ModuleRuntimeError.invalidResult }
        return result
    }
    public func discoveryFeed(_ id: String, page: Int) async throws -> ModuleDiscoveryFeed {
        guard supportsDiscovery, (1...100).contains(page) else { throw ModuleRuntimeError.invalidResult }
        let result: ModuleDiscoveryFeed = try await invoke("discoveryFeed", arguments: [id, page])
        guard result.page == page, result.items.count <= 50 else { throw ModuleRuntimeError.invalidResult }
        return result
    }

    private func invoke<T: Decodable>(_ handler: String, arguments: [Any]) async throws -> T {
        guard let view = webView, pending == nil, navigation == nil else { throw ModuleRuntimeError.unavailable }
        broker?.clearIssue()
        let script = """
        if (!globalThis[runtimeKey]) {
        """ + "\n" + (broker == nil ? "" : ModuleFetchBroker.shim + "\n") + """
        const __aniModule = {exports:{}};
        const invokeHandler = await (async function(module, exports) {
        """ + "\n" + source + """

        ;const declared = {
            searchResults: typeof searchResults === "function" ? searchResults : null,
            extractDetails: typeof extractDetails === "function" ? extractDetails : null,
            extractEpisodes: typeof extractEpisodes === "function" ? extractEpisodes : null,
            extractStreamUrl: typeof extractStreamUrl === "function" ? extractStreamUrl : null,
            discoveryHome: typeof discoveryHome === "function" ? discoveryHome : null,
            discoveryFeed: typeof discoveryFeed === "function" ? discoveryFeed : null
        };
        return async (handler, inputs) => {
            const receiver = (__aniModule.exports && typeof __aniModule.exports[handler] === "function") ? __aniModule.exports :
                             (__aniModule.exports && __aniModule.exports.default);
            const exported = receiver && receiver[handler];
            const target = typeof exported === "function" ? exported : (declared[handler] || globalThis[handler]);
            if (typeof target !== "function") throw new Error("Missing handler");
            let result = await target.apply(typeof exported === "function" ? receiver : undefined, inputs);
            if (handler === "searchResults" && result && !Array.isArray(result) && Array.isArray(result.results)) result = result.results;
            if (handler === "extractEpisodes" && result && !Array.isArray(result) && Array.isArray(result.episodes)) result = result.episodes;
            const serialized = JSON.stringify(result);
            if (typeof serialized !== "string" || serialized.length > 524288) throw new Error("Invalid result");
            return serialized;
        };
        })(__aniModule, __aniModule.exports);
        Object.defineProperty(globalThis, runtimeKey, {value: invokeHandler, configurable: false});
        }
        return await globalThis[runtimeKey](handler, inputs);
        """
        let json: String = try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            let timeout = handlerTimeout
            deadline = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeout)
                guard !Task.isCancelled else { return }
                self?.finishCall(.failure(ModuleRuntimeError.rejected("Preview handler timed out.")))
                self?.webView?.stopLoading()
                self?.webView = nil
            }
            view.callAsyncJavaScript(script, arguments: ["handler": handler, "inputs": arguments, "runtimeKey": runtimeKey, "moduleBase": baseURL], in: nil, in: .defaultClient) { [weak self] result in
                switch result {
                case .success(let value):
                    if let json = value as? String, json.utf8.count <= 512 * 1024 {
                        self?.finishCall(.success(json))
                    } else { self?.finishCall(.failure(ModuleRuntimeError.invalidResult)) }
                case .failure(let error): self?.finishCall(.failure(error))
                }
            }
        }
        return try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func finishNavigation(_ error: Error?) {
        guard let continuation = navigation else { return }
        navigation = nil
        deadline?.cancel(); deadline = nil
        if let error { continuation.resume(throwing: error); webView?.stopLoading(); webView = nil }
        else { continuation.resume() }
    }
    private func finishCall(_ result: Result<String, Error>) {
        guard let continuation = pending else { return }
        pending = nil
        deadline?.cancel(); deadline = nil
        continuation.resume(with: result)
    }
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finishNavigation(nil) }
    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finishNavigation(error) }
    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finishNavigation(error) }
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishNavigation(ModuleRuntimeError.unavailable)
        finishCall(.failure(ModuleRuntimeError.unavailable))
        self.webView = nil
    }
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
    }
}
