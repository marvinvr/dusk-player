import Foundation

/// A sign-in flow's description of the account it signs in to (the Plex flow
/// hands it to `MediaService.completeSignIn`). Nothing here is persisted; the
/// roster (`AccountRoster`) is what lists the signed-in accounts.
struct StoredAccount: Sendable, Hashable, Identifiable {
    let id: String
    let kind: ProviderKind
    let displayName: String
    /// The Keychain item that holds the account's credential.
    let credentialRef: String
    /// The device id the provider signs requests with for this account, when
    /// it keeps one per account (Jellyfin). nil: the install-wide identifier.
    let deviceID: String?
}
