import Foundation
import OSLog

/// The roster on the facade (docs/accounts/equal-accounts-plan.md §4.1, §4.3):
/// which accounts are signed in, which one drives, each account's side of the
/// pool, and the stored profile scope.
///
/// The verbs that change the roster (`addAccount`, `removeAccount`,
/// `signOutOfEverything`) are in `MediaService+Auth`; the session names that
/// forward to the driving account are in `MediaService+Session`.
extension MediaService {
    // MARK: - Accounts

    /// Every signed-in account, in roster order. An account a provider holds
    /// in memory without a roster entry (screenshot mode's sign-in, a test
    /// that signs in by setting the account's values) is adopted in front,
    /// never stored. An entry whose account holds no sign-in (a stored `plex`
    /// whose token is gone) is left out: it reads as signed out.
    ///
    /// Read in every view body that reads the session, so the list is kept
    /// (`signedInAccountsCache`) until the roster changes
    /// (`AccountRoster.revision`) or what the providers hold in memory does;
    /// whether each account is signed in is read live.
    var signedInAccounts: [any MediaAccountProvider] {
        // What a provider holds in memory beside the roster, and whether the
        // roster's own account of the same id is signed in: both decide the
        // list, so both are part of the key.
        var adopted: [(factory: any ProviderFactory, entry: AccountRosterEntry, heldSignedIn: Bool)] = []
        for factory in providers.factories {
            for entry in factory.legacyRosterEntries() {
                let heldSignedIn = accounts.provider(id: entry.id)?.session.isSignedIn ?? false
                adopted.append((factory, entry, heldSignedIn))
            }
        }
        let key = SignedInAccountsKey(
            rosterRevision: accounts.revision,
            adopted: adopted.map { "\($0.entry.id):\($0.heldSignedIn)" }
        )
        let candidates: [any MediaAccountProvider]
        if let cache = signedInAccountsCache, cache.key == key {
            candidates = cache.accounts
        } else {
            var result: [any MediaAccountProvider] = []
            // An adopted account its provider could not build yet may be
            // buildable on the next read: such a list is not kept.
            var complete = true
            for item in adopted where !item.heldSignedIn {
                guard let account = item.factory.restoreAccount(item.entry) else {
                    complete = false
                    continue
                }
                guard !result.contains(where: { $0 === account }) else { continue }
                result.append(account)
            }
            for account in accounts.accounts where !result.contains(where: { $0 === account }) {
                result.append(account)
            }
            candidates = result
            signedInAccountsCache = complete ? (key, result) : nil
        }
        return candidates.filter { $0.session.isSignedIn }
    }

    /// The driving account: the first signed-in account. It decides
    /// `sessionState`, Switch User and the storage scope. The first Plex
    /// account while nobody is signed in, so the sign-in flow and a
    /// signed-out read find the session they will sign in to.
    var drivingAccount: any MediaAccountProvider {
        signedInAccounts.first ?? signedOutAccount
    }

    /// The account needs a new sign-in (`AccountSessionState.needsSignIn`),
    /// or does not drive and is waiting for a user: only the driving account
    /// shows the user picker, so another account that lost its member (its
    /// remembered token refused) signs in again to choose one.
    func accountNeedsSignIn(_ account: any MediaAccountProvider) -> Bool {
        switch account.session.state {
        case .needsSignIn: true
        case .needsProfile: !isDriving(account)
        case .bootstrapping, .ready: false
        }
    }

    /// The driving account's session.
    var drivingSession: any AccountSession { drivingAccount.session }

    /// A signed-in account by id.
    func signedInAccount(id: String) -> (any MediaAccountProvider)? {
        signedInAccounts.first { $0.account.id == id }
    }

    /// Whether `account` drives.
    func isDriving(_ account: any MediaAccountProvider) -> Bool {
        account === drivingAccount
    }

    /// The driving account needs a new sign-in (a revoked credential).
    var drivingAccountNeedsSignIn: Bool {
        signedInAccounts.first?.session.state == .needsSignIn
    }

    /// The driving account needs a new sign-in while another account can
    /// carry the app (plan §4.3): the app stays up on the active profile.
    var drivingAccountNeedsSignInWithOthers: Bool {
        let accounts = signedInAccounts
        guard let driver = accounts.first, driver.session.state == .needsSignIn else { return false }
        return accounts.dropFirst().contains { $0.session.state != .needsSignIn }
    }

    /// Hooks a restored or newly signed-in account up to this service: its
    /// credentials (unless `readsStoredSignIn` is nil: already loaded), the
    /// pool its requests heal through, and its own host.
    func prepare(_ account: any MediaAccountProvider, readsStoredSignIn: Bool?) {
        if let readsStoredSignIn {
            account.restoreCredentials(readsStoredSignIn: readsStoredSignIn)
        }
        account.attach(recovering: self)
        let id = account.account.id
        let host = accountHosts[id] ?? AccountPoolHost(accountID: id, media: self)
        accountHosts[id] = host
        account.session.attach(host: host)
    }

    // MARK: - Servers of an account

    /// The servers `account` remembers, each filed under the account. A
    /// directory account's snapshots (plex.tv's) are shared with every
    /// account in the pool's store: it keeps only those filed under it and
    /// not held by another account.
    func storedServers(of account: any MediaAccountProvider) -> [AccountServer] {
        let id = account.account.id
        let stored = account.session.storedServers().map { $0.filed(underAccount: id) }
        guard account.session.accountServerID == nil else { return stored }
        let heldElsewhere = Set(signedInAccounts
            .filter { $0 !== account }
            .compactMap { $0.session.accountServerID })
        return account.session.storedServers()
            .filter { $0.rosterAccountID == id && !heldElsewhere.contains($0.clientIdentifier) }
    }

    /// The account a server belongs to: the one the pool filed it under, else
    /// the account that is that one server, else the driving account.
    func owningAccount(forServer serverID: String) -> any MediaAccountProvider {
        let accounts = signedInAccounts
        if let id = pool.accountID(forServer: serverID),
           let account = accounts.first(where: { $0.account.id == id }) {
            return account
        }
        if let account = accounts.first(where: { $0.session.accountServerID == serverID }) {
            return account
        }
        return drivingAccount
    }

    /// Every server id an account brought into the pool or remembers.
    func serverIDs(of account: any MediaAccountProvider) -> Set<String> {
        pool.serverIDs(ofAccount: account.account.id)
            .union(storedServers(of: account).map(\.clientIdentifier))
    }

    // MARK: - Profile scope

    /// The driving user's key (`ProfileDriverKey`); nil while the driving
    /// account's identity is unknown (a container from before the roster,
    /// offline) or no user is active.
    var drivingProfileKey: ProfileDriverKey? {
        let account = drivingAccount
        return ProfileDriverKey(kind: account.account.kind, session: account.session)
    }

    /// The scope the driving user opens: its stored profile, else the scope
    /// the account derives for it (exactly 1.9's string). A pure read: the
    /// profile is stored at the session's transition points
    /// (`recordActiveProfile`), with that same string.
    var storedOrDerivedScopeID: String? {
        let session = drivingSession
        guard let key = drivingProfileKey else { return session.derivedScopeID }
        if let cached = profileScopeCache[key] { return cached }
        if let stored = profileStore.scopeID(holding: key) {
            profileScopeCache[key] = stored
            return stored
        }
        return session.derivedScopeID
    }

    /// Stores the driving user's profile once the account confirmed it
    /// (online, ready), with the scope it already reads, and records the
    /// account's identity in the roster. Nothing is stored before that, so a
    /// 1.9 install offline, or waiting in the picker, writes nothing.
    func recordActiveProfile() {
        let account = drivingAccount
        let session = account.session
        guard session.state == .ready, !session.isUsingOfflineSession,
              let key = drivingProfileKey else { return }
        if let identity = session.accountIdentity {
            accounts.setIdentity(identity, forAccount: account.account.id)
        }
        guard profileStore.scopeID(holding: key) == nil, let derived = session.derivedScopeID else { return }
        profileStore.scopeID(for: key, minting: derived)
        profileScopeCache = [:]
    }

    /// Takeover (plan §4.1): the scope that was active keeps going with the
    /// next driving user. The removed driver's key stays on it too, so
    /// signing in to that account again finds the same profile.
    func takeOver(scopeID: String, from oldKey: ProfileDriverKey?) {
        if let oldKey {
            profileStore.rebind(scopeID: scopeID, to: oldKey)
        }
        if let newKey = drivingProfileKey {
            profileStore.rebind(scopeID: scopeID, to: newKey)
        } else {
            accountsLogger.notice("Takeover: the next account has no key yet; its derived scope applies")
        }
        profileScopeCache = [:]
    }

    // MARK: - 2.0-only keys

    /// Drops the per-scope linked-account lists only 2.0 builds wrote
    /// (`LinkedAccounts.<scope>`, plan §4.2). Each Jellyfin record they named
    /// is dropped by its provider.
    func dropLinkedAccountScopes(in defaults: UserDefaults) {
        let prefix = "LinkedAccounts."
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            defaults.removeObject(forKey: key)
        }
    }

    /// Forgets what the pool stored for the servers whose 2.0-only account
    /// records a provider dropped at this launch (a linked Jellyfin server
    /// also sat in the snapshots, the priority order and the per-server
    /// keys). Writes nothing when nothing was dropped.
    func forgetDroppedServers() {
        let dropped = providers.factories.reduce(into: Set<String>()) { $0.formUnion($1.droppedServerIDs) }
        guard !dropped.isEmpty else { return }
        for serverID in dropped {
            ServerPool.forget(serverID: serverID)
        }
        let snapshots = ServerPool.storedSnapshots()
        if snapshots.contains(where: { dropped.contains($0.clientIdentifier) }) {
            ServerPool.saveSnapshots(snapshots.filter { !dropped.contains($0.clientIdentifier) })
        }
        let kept = Set(serverPriority.entries.map(\.machineIdentifier)).subtracting(dropped)
        if kept.count != serverPriority.entries.count {
            serverPriority.prune(keeping: kept)
        }
        accountsLogger.notice("Forgot \(dropped.count, privacy: .public) server(s) of dropped 2.0 accounts")
    }

    #if DEBUG
    /// A defaults domain that lives only for this launch, for screenshot
    /// mode's roster and profiles.
    static func volatileAccountDefaults() -> UserDefaults {
        let suite = "app.dusk.screenshot-accounts"
        guard let defaults = UserDefaults(suiteName: suite) else { return .standard }
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
    #endif

    // MARK: - Pool side of each account

    /// An account's user is about to change. The driving account's credential
    /// is behind every scope-wide cache, so all server sessions go, as before
    /// the roster. Another account, or a driving account whose credential was
    /// revoked while another account carries the app, only takes its own
    /// servers down: their tokens belong to the user that is leaving.
    func accountUserWillChange(accountID: String) {
        guard let account = signedInAccount(id: accountID),
              !isDriving(account) || drivingAccountNeedsSignInWithOthers else {
            tearDownServerSessions()
            return
        }
        for serverID in serverIDs(of: account) {
            serverRecoveryTasks[serverID]?.cancel()
            serverRecoveryTasks[serverID] = nil
            pool.markUnauthorized(serverID: serverID)
        }
    }

    func accountOpensLocalOnly(accountID: String) {
        guard let account = signedInAccount(id: accountID), !isDriving(account) else {
            pool.clear(forgetCredentials: false)
            return
        }
        for serverID in serverIDs(of: account) {
            pool.markOffline(serverID: serverID, reason: "Not signed in.")
        }
    }

    func hasServerSession(accountID: String) -> Bool {
        guard let account = signedInAccount(id: accountID), !isDriving(account) else {
            return pool.primary != nil
        }
        return serverIDs(of: account).contains { pool.state(for: $0).isConnected }
    }
}

/// One account's side of the pool (`AccountSessionHost`): what its session
/// may ask of the facade, scoped to that account.
@MainActor
final class AccountPoolHost: AccountSessionHost {
    let accountID: String
    private weak var media: MediaService?

    init(accountID: String, media: MediaService) {
        self.accountID = accountID
        self.media = media
    }

    func accountUserWillChange() {
        media?.accountUserWillChange(accountID: accountID)
    }

    func accountOpensLocalOnly() {
        media?.accountOpensLocalOnly(accountID: accountID)
    }

    var hasServerSession: Bool {
        media?.hasServerSession(accountID: accountID) ?? false
    }
}

let accountsLogger = Logger(subsystem: "app.dusk", category: "Accounts")

/// What `signedInAccounts` was built from: the roster's revision and the
/// accounts the providers hold in memory beside it.
struct SignedInAccountsKey: Equatable {
    let rosterRevision: Int
    let adopted: [String]
}
