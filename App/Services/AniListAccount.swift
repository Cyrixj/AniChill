import AuthenticationServices
import Foundation
import LibraryCore
import Observation
import Security
import UIKit

/// Optional AniList sign-in. The person signs in on AniList's own page; the
/// app only ever receives the access token, which stays in the Keychain.
@MainActor @Observable
final class AniListAccount: NSObject {
    private(set) var viewer: AniListClient.Viewer?
    private(set) var isWorking = false
    private(set) var message: String?
    var clientId: String { didSet { UserDefaults.standard.set(clientId, forKey: "anilistClientId") } }

    @ObservationIgnored private let client: AniListClient
    @ObservationIgnored private var session: ASWebAuthenticationSession?
    static let callback = "anichill://anilist"

    init(client: AniListClient) {
        self.client = client
        clientId = UserDefaults.standard.string(forKey: "anilistClientId") ?? ""
        super.init()
        if let data = UserDefaults.standard.data(forKey: "anilistViewer"), token != nil { viewer = try? JSONDecoder().decode(AniListClient.Viewer.self, from: data) }
    }

    var token: String? { Keychain.read("anilist-token") }
    var isConnected: Bool { viewer != nil && token != nil }

    func connect() {
        let id = clientId.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty, id.allSatisfy(\.isNumber), let url = URL(string: "https://anilist.co/api/v2/oauth/authorize?client_id=\(id)&response_type=token") else {
            message = "Enter the numeric client ID from your AniList developer page."
            return
        }
        message = nil
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "anichill") { [weak self] address, error in
            Task { @MainActor in
                guard let self else { return }
                guard let fragment = address?.fragment, let token = Self.token(in: fragment) else {
                    if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin { self.message = "AniList didn't finish signing you in. Try again." }
                    return
                }
                await self.finish(token)
            }
        }
        session.presentationContextProvider = self
        self.session = session
        session.start()
    }

    static func token(in fragment: String) -> String? {
        var parts = URLComponents()
        parts.percentEncodedQuery = fragment
        return parts.queryItems?.first { $0.name == "access_token" }?.value
    }

    private func finish(_ token: String) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let viewer = try await client.viewer(token: token)
            Keychain.write("anilist-token", token)
            UserDefaults.standard.set(try? JSONEncoder().encode(viewer), forKey: "anilistViewer")
            self.viewer = viewer
        } catch { message = error.localizedDescription }
    }

    func disconnect() {
        Keychain.write("anilist-token", nil)
        UserDefaults.standard.removeObject(forKey: "anilistViewer")
        viewer = nil
        message = nil
    }

    /// Reports a watched episode. A failure never interrupts watching.
    func sync(_ title: Title, episode: Double) async {
        guard let token, let id = title.anilistId, episode >= 1 else { return }
        do { try await client.syncProgress(mediaId: id, episode: Int(episode), total: title.episodes, token: token) } catch MetadataError.signedOut {
            disconnect()
            message = MetadataError.signedOut.errorDescription
        } catch {}
    }

    func importWatchlist() async -> [Title] {
        guard let token, let viewer else { return [] }
        isWorking = true
        defer { isWorking = false }
        do { return try await client.watchlist(viewerId: viewer.id, token: token) } catch {
            message = error.localizedDescription
            return []
        }
    }
}

extension AniListAccount: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }
}

enum Keychain {
    private static func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "AniChill", kSecAttrAccount: name]
    }

    static func read(_ name: String) -> String? {
        var query = query(name)
        query[kSecReturnData] = true
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ name: String, _ value: String?) {
        SecItemDelete(query(name) as CFDictionary)
        guard let value else { return }
        var item = query(name)
        item[kSecValueData] = Data(value.utf8)
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
