import Foundation

/// Builds Plex's providers. Carries the service's Plex accounts
/// (`PlexAccountDirectory`), so every account and server provider shares the
/// install's `PlexClient`, its sessions and headers.
struct PlexProviderFactory: ProviderFactory {
    let directory: PlexAccountDirectory

    var client: PlexClient { directory.client }

    init(directory: PlexAccountDirectory) {
        self.directory = directory
    }

    /// A factory around `client` with accounts of its own, signed out. Only
    /// for building server providers outside a `MediaService`.
    @MainActor
    init(client: PlexClient) {
        self.init(directory: PlexAccountDirectory(client: client, storage: .standard))
    }

    var kind: ProviderKind { .plex }

    /// The Plex sign-in, on an account of its own that is never stored
    /// (`PlexAccountDirectory.signInAccount`): its requests carry no
    /// signed-in account's token, and a sign-in that is cancelled or refused
    /// leaves nothing behind.
    func makeSignInFlow() -> any SignInFlow {
        MainActor.assumeIsolated { PlexSignInFlow(account: directory.signInAccount) }
    }

    /// The first Plex account while it holds a token without a roster entry
    /// (a 1.9 install, a sign-in in memory): `[plex]`. Its identity is learned
    /// by the Home bootstrap.
    @MainActor
    func legacyRosterEntries() -> [AccountRosterEntry] {
        guard directory.legacy.state.primaryAccountToken != nil else { return [] }
        return [AccountRosterEntry(id: PlexAccountKeys.legacyAccountID, kind: .plex)]
    }

    /// The Plex account of a roster entry, built on its own keys. Its
    /// credentials are loaded when the facade prepares it; one whose token is
    /// gone reads as signed out.
    @MainActor
    func restoreAccount(_ entry: AccountRosterEntry) -> (any MediaAccountProvider)? {
        guard entry.kind == .plex else { return nil }
        return directory.account(id: entry.id)
    }

    /// Stores the Plex sign-in's token as the account `id` (Sign In Again:
    /// the same account, a new token). A Plex Home member chosen in the add
    /// flow (`PlexSignInPayload`) becomes the account's remembered member.
    @MainActor
    func storeAccount(_ result: SignInResult, id: String) -> any MediaAccountProvider {
        let account = directory.account(id: id)
        let session = account.plexSession
        session.signIn(token: result.credential) {}
        if !account.keys.usesLegacyNames {
            session.markAddedAccount()
        }
        if let payload = result.payload as? PlexSignInPayload {
            if let identity = payload.identity {
                session.recordIdentity(identity)
            }
            if let member = payload.member, let token = payload.memberToken {
                session.adoptMember(member, token: token)
            }
        }
        return account
    }

    /// The server's provider, on the router of the account that brought the
    /// server (`ServerSessionSeed.accountID`): its token retry and its
    /// member's restrictions apply.
    func makeServerProvider(_ seed: ServerSessionSeed) -> any MediaServerProvider {
        MainActor.assumeIsolated {
            // A seed that does not say (a server the pool has no record of):
            // the account its stored snapshot was filed under.
            let accountID = seed.accountID ?? seed.serverID.nilIfEmpty.flatMap { serverID in
                ServerPool.storedSnapshots().first { $0.clientIdentifier == serverID }?.rosterAccountID
            }
            return PlexServerProvider(router: directory.account(forServerOf: accountID).router, seed: seed)
        }
    }
}

/// The install's Plex accounts, by roster id (docs/accounts/
/// equal-accounts-plan.md §4.3). Every account has its own state, keys and
/// router; all share one `PlexClient`.
///
/// `legacy` (`plex`) always exists: the first Plex account, the account a 1.9
/// install signed in with, and the session that drives while nobody is
/// signed in. A further Plex account (`plex-<8 hex>`) is built on first use,
/// from its roster entry or a sign-in.
@MainActor
final class PlexAccountDirectory {
    let client: PlexClient
    let storage: AccountStorage
    /// The WAN state every Plex account reads.
    let network = PlexBootstrapNetwork()
    let legacy: PlexAccountProvider
    private var accounts: [String: PlexAccountProvider]
    private var pendingSignIn: PlexAccountProvider?

    init(client: PlexClient, storage: AccountStorage) {
        self.client = client
        self.storage = storage
        let legacy = PlexAccountProvider(
            client: client, id: PlexAccountKeys.legacyAccountID, storage: storage, network: network
        )
        self.legacy = legacy
        self.accounts = [legacy.account.id: legacy]
    }

    /// The account `id`, built on its keys when it does not exist yet.
    func account(id: String) -> PlexAccountProvider {
        if let account = accounts[id] { return account }
        let account = PlexAccountProvider(client: client, id: id, storage: storage, network: network)
        accounts[id] = account
        return account
    }

    /// Every Plex account built so far, `plex` first.
    var all: [PlexAccountProvider] {
        [legacy] + accounts.values.filter { $0 !== legacy }.sorted { $0.account.id < $1.account.id }
    }

    /// The account that brought a server: `accountID`'s, else the first Plex
    /// account that is signed in, else `plex`. Never builds an account.
    func account(forServerOf accountID: String?) -> PlexAccountProvider {
        if let accountID, let account = accounts[accountID] { return account }
        return all.first { $0.state.primaryAccountToken != nil } ?? legacy
    }

    /// The account the sign-in flow sends its plex.tv requests through: no
    /// credential of its own, an in-memory secret store, and keys no roster
    /// account has. Never stored, never in the roster.
    var signInAccount: PlexAccountProvider {
        if let pendingSignIn { return pendingSignIn }
        let account = PlexAccountProvider(
            client: client,
            id: "plex-signin",
            storage: AccountStorage(secrets: InMemorySecretStore(), defaults: storage.defaults),
            network: network
        )
        pendingSignIn = account
        return account
    }
}

/// The Plex part of a `SignInResult`: who the account is, and the Plex Home
/// member chosen in the add flow with that member's token. Read only by
/// `PlexProviderFactory.storeAccount`.
struct PlexSignInPayload: SignInPayload {
    let identity: PlexAccountIdentityRecord?
    let member: PlexHomeUser?
    let memberToken: String?
}
