import Foundation

/// One signed-in account, whatever it signs in to (docs/jellyfin/04-architecture.md
/// §3, §7). Built from a `StoredAccount` by its provider's
/// `ProviderFactory.restoreAccount(from:)`; `AccountStore` holds the result.
///
/// The account owns its credential and the discovery of its servers. Its
/// users and sign-in state are its `session` (`AccountSession`); the facade
/// runs the connect pass over it (`MediaService+Servers`), and the pool
/// probes its servers with `probe(_:in:)`.
protocol MediaAccountProvider: AnyObject, Sendable {
    var account: AccountDescriptor { get }

    /// Every server this account can use, each with the endpoints worth trying.
    func servers() async throws -> [ServerCandidateSet]
    /// Tries one endpoint of one server: does it answer as that server, with
    /// this account's credential?
    func probe(_ candidate: ConnectionCandidate, in set: ServerCandidateSet) async -> ProbeResult
    /// Forgets this account's credentials on this device.
    func signOut() async

    /// Loads the stored credential and profile at launch.
    /// - Parameter readsStoredSignIn: false only for screenshot mode's signed-out
    ///   start, which must never touch a real sign-in.
    @MainActor func restoreCredentials(readsStoredSignIn: Bool)
    /// Hands the account's request core the pool it heals sessions through.
    @MainActor func attach(recovering: any SessionRecovering)

    var profiles: any ProfileProviding { get }
    var preferences: any AccountPreferencesProviding { get }
    var watchlist: (any WatchlistProviding)? { get }
    /// Built on every read, so it carries the active profile's credential.
    @MainActor var seerrAuth: any SeerrAuthProviding { get }

    /// The account's session (`AccountSession`): its users, its credentials
    /// and its servers. One per account, the same instance for its lifetime,
    /// alive while signed out too.
    @MainActor var session: any AccountSession { get }
}

/// Who is signed in, as the account names them (the Mac's account row).
struct AccountUser: Sendable, Hashable {
    let username: String?
    let title: String?
    let friendlyName: String?
    let thumb: String?
    let email: String?
}

/// Who an account is.
struct AccountDescriptor: Sendable, Hashable {
    let id: String
    let kind: ProviderKind
    let displayName: String
}

/// One server an account discovered: who it is, the credential to use with it
/// and every endpoint worth probing. Order of `candidates` is not priority;
/// `ConnectionSelector` ranks them.
struct ServerCandidateSet: Sendable, Hashable {
    let seed: ServerSessionSeed
    /// Server-scoped credential. Never the account credential.
    let credential: String?
    let candidates: [ConnectionCandidate]
}

/// What one probe of one candidate found.
typealias ProbeResult = ConnectionProbeOutcome
