import Foundation

/// Builds one provider's objects (docs/jellyfin/04-architecture.md §3).
protocol ProviderFactory: Sendable {
    var kind: ProviderKind { get }
    /// The provider's sign-in screens, for the sign-in host.
    func makeSignInFlow() -> any SignInFlow
    /// The accounts this provider holds without a roster entry
    /// (docs/accounts/equal-accounts-plan.md §4.2): what an install from
    /// before the roster signed in with (a 1.9 Plex token is `[plex]`), and
    /// an account signed in in memory only (screenshot mode). A pure read of
    /// what the provider has loaded; writes nothing.
    @MainActor func legacyRosterEntries() -> [AccountRosterEntry]
    /// The account of a roster entry, with its credentials as this device
    /// stores them. nil when the provider holds no sign-in for it (the entry
    /// stays in the roster). The same instance on every call.
    @MainActor func restoreAccount(_ entry: AccountRosterEntry) -> (any MediaAccountProvider)?
    /// Stores a finished sign-in as the account `id` and returns its
    /// provider. Called only after the roster accepted the account; for an
    /// account already in the roster (Sign In Again) it replaces that
    /// account's credential and returns the same instance.
    @MainActor func storeAccount(_ result: SignInResult, id: String) -> any MediaAccountProvider
    @MainActor func makeServerProvider(_ seed: ServerSessionSeed) -> any MediaServerProvider
    /// The servers whose 2.0-only records the provider dropped at this
    /// launch (plan §4.2): the facade forgets their per-server state too.
    @MainActor var droppedServerIDs: Set<String> { get }
    /// Whether one of this provider's signed-in accounts holds `serverID`.
    /// How a server id finds its provider when `ServerRegistry` has no record
    /// of it: a provider's accounts already persist their server ids.
    @MainActor func ownsServer(_ serverID: String) -> Bool
    /// How the pool tests one endpoint of `serverID` with `credential`. nil:
    /// the pool's built-in probe (Plex's `/identity` + `/library/sections`).
    @MainActor func connectionProbe(serverID: String, credential: String) -> ConnectionProbe?
    /// Where this provider's servers' listed connections come from, as
    /// Connection Diagnostics names it.
    var listedConnectionSource: ConnectionCandidateSource { get }
}

extension ProviderFactory {
    @MainActor func ownsServer(_ serverID: String) -> Bool { false }
    @MainActor var droppedServerIDs: Set<String> { [] }
    @MainActor func connectionProbe(serverID: String, credential: String) -> ConnectionProbe? { nil }
    var listedConnectionSource: ConnectionCandidateSource { .plex }
}

/// Tests one candidate endpoint of one server: does it answer as that server
/// and accept the credential?
typealias ConnectionProbe = @Sendable (ConnectionCandidate) async -> ConnectionProbeOutcome

/// The provider factories of this build, by kind. A fixed table, built once
/// per `MediaService` because a factory carries that service's client. There is
/// no "current provider": the pool holds sessions of every kind at the same
/// time.
struct ProviderRegistry: Sendable {
    /// In registration order, which is the order the sign-in host lists them.
    let factories: [any ProviderFactory]

    init(_ factories: [any ProviderFactory]) {
        self.factories = factories
    }

    /// The last factory registered for `kind`: a test's fake factory, added
    /// after the standard ones, replaces the build's own.
    func factory(for kind: ProviderKind) -> (any ProviderFactory)? {
        factories.last { $0.kind == kind }
    }

    /// The provider of `serverID`: its `ServerRegistry` record, else the
    /// provider whose accounts hold it, else Plex (every id persisted before
    /// Jellyfin support has no record).
    @MainActor
    func kind(for serverID: String?, registry: ServerRegistry) -> ProviderKind {
        guard let serverID = serverID?.nilIfEmpty else { return .plex }
        if let record = registry.record(for: serverID) { return record.kind }
        return factories.last { $0.ownsServer(serverID) }?.kind ?? .plex
    }
}
