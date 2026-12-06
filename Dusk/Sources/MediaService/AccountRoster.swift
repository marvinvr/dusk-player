import Foundation

/// The accounts signed in on this device, in order, each with its provider
/// (docs/accounts/equal-accounts-plan.md §4.1). Accounts are peers: Plex and
/// Jellyfin, any mix, several of each. The first one is the **driving
/// account**: its session drives Switch User and the session gate; the others
/// stay on the user they signed in with.
///
/// Every change is written through to `AccountRosterStore` at once. The
/// providers are built by the caller (`restore`), from the stored entries at
/// launch and from a `SignInResult` when an account is added.
///
/// `MediaService.accounts`; the facade reads it through `signedInAccounts`
/// (`MediaService+Accounts`).
@MainActor
@Observable
final class AccountRoster {
    /// Every account, in order, as stored. An entry whose provider could not
    /// be restored stays here, so a write never drops it from disk.
    private(set) var entries: [AccountRosterEntry]
    /// Changes whenever an account joins, leaves or gets its provider back:
    /// what the facade's account list is cached on. An identity learned
    /// later does not change it.
    private(set) var revision = 0
    @ObservationIgnored private var providers: [String: any MediaAccountProvider]
    @ObservationIgnored private let store: AccountRosterStore

    /// - Parameters:
    ///   - entries: the roster to start from, usually
    ///     `store.load(legacyRoster:)`. Nothing is written until it changes.
    ///   - restore: builds the provider of a stored entry; nil when this
    ///     build cannot (the entry is kept, without a provider).
    init(
        store: AccountRosterStore,
        entries: [AccountRosterEntry],
        restore: (AccountRosterEntry) -> (any MediaAccountProvider)?
    ) {
        self.store = store
        self.entries = entries
        var providers: [String: any MediaAccountProvider] = [:]
        for entry in entries {
            providers[entry.id] = restore(entry)
        }
        self.providers = providers
    }

    // MARK: Reading

    /// The accounts that have a provider, in roster order.
    var accounts: [any MediaAccountProvider] {
        entries.compactMap { providers[$0.id] }
    }

    /// The account that drives Switch User and the session gate: the first
    /// one with a provider.
    var driver: (any MediaAccountProvider)? { accounts.first }

    var driverEntry: AccountRosterEntry? {
        entries.first { providers[$0.id] != nil }
    }

    var isEmpty: Bool { entries.isEmpty }

    func entry(id: String) -> AccountRosterEntry? {
        entries.first { $0.id == id }
    }

    func provider(id: String) -> (any MediaAccountProvider)? {
        providers[id]
    }

    /// Whether `entry` is an account already in the roster (same id, or the
    /// same kind and identity).
    func contains(_ entry: AccountRosterEntry) -> Bool {
        entries.contains { $0.isSameAccount(as: entry) }
    }

    /// The id a new account of `kind` gets (`AccountRosterEntry.mintID`).
    func mintAccountID(for result: SignInResult) -> String {
        AccountRosterEntry.mintID(kind: result.kind, identity: result.identity, taken: Set(entries.map(\.id)))
    }

    // MARK: Changing

    /// Appends an account. Refuses an account that is already in the roster.
    func add(_ entry: AccountRosterEntry, provider: any MediaAccountProvider) throws {
        guard !contains(entry) else { throw AccountRosterError.duplicate }
        entries.append(entry)
        providers[entry.id] = provider
        revision += 1
        store.save(entries)
    }

    /// Removes an account and returns its entry; nil for an unknown id. When
    /// it was the driving account, the next one drives from now on.
    @discardableResult
    func remove(id: String) -> AccountRosterEntry? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = entries.remove(at: index)
        providers[id] = nil
        revision += 1
        store.save(entries)
        return removed
    }

    /// Hands an account already in the roster its provider again (a sign-in
    /// that filled an entry whose credential was gone). Writes nothing.
    func setProvider(_ provider: any MediaAccountProvider, forAccount id: String) {
        guard entries.contains(where: { $0.id == id }) else { return }
        providers[id] = provider
        revision += 1
    }

    /// Records an account's identity once it is learned (the `plex` entry of
    /// an install from before the roster, on its first online bootstrap).
    func setIdentity(_ identity: String, forAccount id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              let identity = identity.nilIfEmpty,
              entries[index].identity != identity else { return }
        entries[index].identity = identity
        store.save(entries)
    }

    /// Sign out of everything: the roster is stored empty. Stored profiles
    /// and every scope's data stay.
    func removeAll() {
        entries = []
        providers = [:]
        revision += 1
        store.save(entries)
    }
}
