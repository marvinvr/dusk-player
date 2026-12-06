import Foundation
import Security

/// Where Dusk keeps its secrets: account and server tokens, Seerr and Trakt
/// sessions, IPTV header values. The app uses the Keychain
/// (`KeychainSecretStore`); a store under test takes an `InMemorySecretStore`
/// instead, so a suite never writes the simulator's real Keychain and suites
/// running side by side never see each other's items.
///
/// Stores that need a secret take one of these. `KeychainHelper` is the
/// app-wide Keychain behind the same calls, for the code that predates the
/// seam.
protocol SecretStore: Sendable {
    /// Stores `data` under `key`, replacing what was there.
    @discardableResult func save(key: String, data: Data) -> Bool
    func load(key: String) -> Data?
    /// Removes `key`. Succeeds when there was nothing to remove.
    @discardableResult func delete(key: String) -> Bool
}

extension SecretStore {
    /// The UTF-8 string stored under `key`; nil when absent, not UTF-8 or
    /// empty (how every token reader treats an empty item).
    func string(key: String) -> String? {
        load(key: key).flatMap { String(data: $0, encoding: .utf8) }?.nilIfEmpty
    }

    @discardableResult
    func save(key: String, string: String) -> Bool {
        save(key: key, data: Data(string.utf8))
    }
}

/// The app's Keychain: generic-password items of one service, one account
/// name per key. The service name and accessibility are persisted contract
/// (docs/jellyfin/04-architecture.md §19): existing sign-ins live there.
struct KeychainSecretStore: SecretStore {
    #if os(macOS)
    /// The Mac uses the shared login keychain, where every build would see one
    /// item named after the App Store bundle ID: a local beta (other bundle ID)
    /// or QA build would pick up, and overwrite, another build's sign-in. The
    /// bundle ID keeps them apart; the App Store build still uses
    /// "com.dusk-player.app".
    private static let service = Bundle.main.bundleIdentifier ?? "com.dusk-player.app"
    #else
    private static let service = "com.dusk-player.app"
    #endif

    #if DEBUG && os(macOS)
    /// Mac screenshot mode and `-DuskScreenshotSignedOut` captures never touch the
    /// real Keychain: its items are real sign-ins, and a rebuilt ad-hoc signed
    /// build blocks on a Keychain access prompt reading them. They get an
    /// in-memory store for the life of the process instead. Decided on every
    /// call, as before the seam.
    private static var usesMemoryStore: Bool {
        ScreenshotMode.isActive || ScreenshotMode.startsSignedOut
    }
    private static let memoryStore = InMemorySecretStore()
    #endif

    @discardableResult
    func save(key: String, data: Data) -> Bool {
        #if DEBUG && os(macOS)
        if Self.usesMemoryStore {
            return Self.memoryStore.save(key: key, data: data)
        }
        #endif
        delete(key: key)

        #if os(macOS)
        // The Mac app keeps the default file-based login keychain (it works for
        // an ad-hoc signed sandboxed build); accessibility classes only apply to
        // the data-protection keychain, so none is set.
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: key,
            kSecValueData as String: data,
        ]
        #else
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: key,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        #endif

        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    func load(key: String) -> Data? {
        #if DEBUG && os(macOS)
        if Self.usesMemoryStore {
            return Self.memoryStore.load(key: key)
        }
        #endif
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else {
            return nil
        }
        return result as? Data
    }

    @discardableResult
    func delete(key: String) -> Bool {
        #if DEBUG && os(macOS)
        if Self.usesMemoryStore {
            return Self.memoryStore.delete(key: key)
        }
        #endif
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: key,
        ]

        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// Secrets held in memory for the life of the instance: tests, and the Mac's
/// screenshot captures. Each instance is its own empty store.
final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private var items: [String: Data]
    private let lock = NSLock()

    init(_ items: [String: Data] = [:]) {
        self.items = items
    }

    /// Every key currently stored, for tests that check what was written.
    var keys: Set<String> {
        lock.withLock { Set(items.keys) }
    }

    @discardableResult
    func save(key: String, data: Data) -> Bool {
        lock.withLock { items[key] = data }
        return true
    }

    func load(key: String) -> Data? {
        lock.withLock { items[key] }
    }

    @discardableResult
    func delete(key: String) -> Bool {
        lock.withLock { items[key] = nil }
        return true
    }
}

/// The app's Keychain (`KeychainSecretStore`) behind static calls, for the
/// code that predates `SecretStore`. New stores take a `SecretStore` instead,
/// so their tests can hand them an `InMemorySecretStore`.
enum KeychainHelper {
    /// The one Keychain store every static call uses. Not swappable: tests
    /// inject a store into the type under test instead of changing this.
    static let store: any SecretStore = KeychainSecretStore()

    @discardableResult
    static func save(key: String, data: Data) -> Bool {
        store.save(key: key, data: data)
    }

    static func load(key: String) -> Data? {
        store.load(key: key)
    }

    @discardableResult
    static func delete(key: String) -> Bool {
        store.delete(key: key)
    }
}
