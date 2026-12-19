import Foundation
import Security
import SwiftUI
import AniChillCore

@MainActor
final class AniListAccount: ObservableObject {
    @Published private(set) var viewer: AniListViewer?
    @Published private(set) var connected = false
    private let service = "com.anichill.player.anilist"
    private let account = "access-token"

    private var query: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account
    ] }
    init() { connected = token() != nil }

    private func token() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    private func save(_ token: String) throws {
        let data = Data(token.utf8)
        let result = SecItemUpdate(query as CFDictionary, [kSecValueData as String:data] as CFDictionary)
        if result == errSecItemNotFound {
            var entry = query
            entry[kSecValueData as String] = data
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(entry as CFDictionary, nil) == errSecSuccess else { throw AniListError.denied }
        } else if result != errSecSuccess { throw AniListError.denied }
    }
    func connect(_ raw: String) async throws {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let verified = try await AniListClient.shared.viewer(token: token)
        try save(token)
        viewer = verified; connected = true
    }
    func refresh() async throws {
        guard let token = token() else { throw AniListError.notAuthorized }
        viewer = try await AniListClient.shared.viewer(token: token)
        connected = true
    }
    func disconnect() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AniListError.denied }
        connected = false; viewer = nil
    }
    func entry(_ mediaID: Int) async throws -> AniListEntry? {
        guard let token = token() else { throw AniListError.notAuthorized }
        return try await AniListClient.shared.entry(mediaID: mediaID, token: token)
    }
    func update(_ media: AniListTitle, previous: AniListEntry?, progress: Int) async throws -> AniListEntry {
        guard let token = token() else { throw AniListError.notAuthorized }
        return try await AniListClient.shared.updateProgress(media: media, previous: previous, progress: progress, token: token)
    }
}
