import Foundation

/// An account provider that can hold **linked accounts**
/// (docs/jellyfin/04-architecture.md §7.3): accounts added from Settings ›
/// Server Priority › Add Server next to the primary account, each bringing its
/// servers into the same pool.
///
/// The provider keeps the linked accounts' records and credentials device-wide;
/// which profile scope uses which linked account is the facade's
/// (`LinkedAccountStore`). Linked records are never the primary account: they
/// stay out of `ProviderFactory.storedAccounts()` and the provider's
/// `AccountSession`.
@MainActor
protocol AccountLinking: AnyObject {
    /// Every linked account this provider holds on the device, whatever
    /// profile scope uses it.
    var linkedAccountIDs: Set<String> { get }

    /// The linked accounts the active profile scope uses. When two scopes
    /// link different users of one server, a server id resolves to the one
    /// in use. Set before the pool restores or connects anything.
    func useLinkedAccounts(_ accountIDs: [String])

    /// The servers of `accountIDs` that this provider holds, with their
    /// credentials, in the given order. Never reaches the network.
    func linkedServers(_ accountIDs: [String]) -> [LinkedServer]

    /// A linked account's library order, hidden libraries and language
    /// defaults. nil for an id this provider does not hold.
    func linkedPreferences(accountID: String) -> (any AccountPreferencesProviding)?

    /// Re-reads what each server says about its linked account (name,
    /// permissions). Best effort: a failure keeps the last known values.
    func refreshLinkedAccounts(_ accountIDs: [String]) async

    /// Logs the linked account out on its server (best effort) and forgets it
    /// here.
    func unlinkAccount(_ accountID: String) async
}

/// One server a linked account brings into the pool.
struct LinkedServer: Sendable {
    let accountID: String
    let server: AccountServer
}
