import Foundation

struct SeerrStoredSession: Codable, Sendable, Hashable {
    let baseURL: String
    let profileID: String
    let serverID: String
    var cookies: [String: String]
    /// The password an account without a reusable credential signs in to
    /// Seerr with (`SeerrAuthProviding.passwordPrompt`: Jellyfin), for silent
    /// re-sign-in on a 401. nil for Plex, and then not encoded at all, so a
    /// Plex session's Keychain item is byte for byte what it always was.
    var password: String? = nil
}

enum SeerrCredentialStore {
    private static let keychainKey = "SeerrSessions"

    static func load() -> [SeerrStoredSession] {
        guard let data = KeychainHelper.load(key: keychainKey),
              let sessions = try? JSONDecoder().decode([SeerrStoredSession].self, from: data) else {
            return []
        }
        return sessions
    }

    static func save(_ sessions: [SeerrStoredSession]) {
        guard !sessions.isEmpty else {
            KeychainHelper.delete(key: keychainKey)
            return
        }

        guard let data = try? JSONEncoder().encode(sessions) else { return }
        KeychainHelper.save(key: keychainKey, data: data)
    }

    static func removeAll() {
        KeychainHelper.delete(key: keychainKey)
    }
}

