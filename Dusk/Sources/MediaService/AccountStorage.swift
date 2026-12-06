import Foundation

/// Where an account keeps its sign-in on this device: credentials in a
/// `SecretStore`, everything else in a defaults domain.
///
/// The app uses the Keychain and the standard domain (`standard`). A test
/// passes an `InMemorySecretStore` and a scratch domain, so it never reads or
/// writes the simulator's real sign-in and suites running side by side never
/// see each other's accounts.
///
/// `@unchecked`: `UserDefaults` is documented as thread-safe but not marked
/// `Sendable`; the secret store is.
struct AccountStorage: @unchecked Sendable {
    let secrets: any SecretStore
    let defaults: UserDefaults

    init(secrets: any SecretStore, defaults: UserDefaults) {
        self.secrets = secrets
        self.defaults = defaults
    }

    /// The Keychain and `UserDefaults.standard`.
    static var standard: AccountStorage {
        AccountStorage(secrets: KeychainHelper.store, defaults: .standard)
    }
}
