import Foundation

/// Every Jellyfin account of one `MediaService`, one `JellyfinAccountProvider`
/// per server (docs/accounts/equal-accounts-plan.md §4.1, §4.2). The factory
/// reaches the accounts through it: the roster restores and stores them, and
/// the pool finds a server's account by the server id.
///
/// Built once with the factory. When it may read the stored sign-in, it
/// first drops what 2.0 builds stored for Jellyfin (`JellyfinAccountStore
/// .dropLegacyKeys`); a 1.9 container has none of it and is not written to.
/// An account is built when first asked for and loads its own entry of
/// `JellyfinAccounts.v2`; the same instance answers every later call.
@MainActor
final class JellyfinAccountDirectory {
    let sessions: JellyfinSessions
    let storage: AccountStorage
    /// The sign-in flow's account: bound to no server, only its transport is
    /// used. Before the roster it was also the facade's Jellyfin account,
    /// and it still hands the directory the facade's pool and host.
    let signInAccount: JellyfinAccountProvider
    /// false: screenshot mode or `-DuskScreenshotSignedOut`, which never read
    /// a real sign-in.
    private(set) var readsStoredSignIn: Bool
    /// The servers whose 2.0 sign-ins were dropped at this launch, so the
    /// facade can forget their sessions and Server Priority rows.
    private(set) var droppedServerIDs: Set<String> = []
    private var accounts: [String: JellyfinAccountProvider] = [:]
    /// The servers `JellyfinAccounts.v2` held at launch, read once: the
    /// registry asks `ownsServer` for every server id it routes. Accounts
    /// added later are built at once, so they are in `accounts`.
    private var launchServerIDs: Set<String> = []
    private weak var recovering: (any SessionRecovering)?
    private weak var host: (any AccountSessionHost)?
    private var restored = false

    init(sessions: JellyfinSessions, storage: AccountStorage, signInAccount: JellyfinAccountProvider? = nil) {
        self.sessions = sessions
        self.storage = storage
        self.signInAccount = signInAccount ?? JellyfinAccountProvider(sessions: sessions, storage: storage)
        self.readsStoredSignIn = Self.readsStoredSignInByDefault
        self.signInAccount.directory = self
        restore(readsStoredSignIn: readsStoredSignIn)
    }

    private static var readsStoredSignInByDefault: Bool {
        #if DEBUG
        !ScreenshotMode.isActive && !ScreenshotMode.startsSignedOut
        #else
        true
        #endif
    }

    /// Launch: drops the 2.0 keys and builds screenshot mode's account. Runs
    /// once; `readsStoredSignIn` false keeps every real sign-in unread.
    func restore(readsStoredSignIn reads: Bool) {
        readsStoredSignIn = readsStoredSignIn && reads
        guard !restored else { return }
        restored = true
        #if DEBUG
        if let baseURL = ScreenshotMode.jellyfinBaseURL {
            let account = makeAccount(serverID: ScreenshotMode.jellyfinServerID)
            account.restoreScreenshotAccount(baseURL: baseURL)
        }
        #endif
        guard readsStoredSignIn else { return }
        droppedServerIDs = JellyfinAccountStore.dropLegacyKeys(storage: storage)
        launchServerIDs = Set(storedServerIDs)
    }

    // MARK: - Accounts

    /// The servers with a stored account, in the order they were stored.
    var storedServerIDs: [String] {
        guard readsStoredSignIn else { return [] }
        return JellyfinAccountStore.loadServers(defaults: storage.defaults).map(\.serverID)
    }

    /// Screenshot mode's in-memory account, when there is one.
    var ephemeralServerIDs: [String] {
        accounts.values.filter(\.isEphemeral).compactMap(\.serverID).sorted()
    }

    /// The account of `serverID` while it holds a saved user (stored, or in
    /// memory); nil otherwise, also once signed out. Built and loaded on
    /// first use.
    func account(forServer serverID: String) -> JellyfinAccountProvider? {
        let id = JellyfinID.normalized(serverID)
        if let account = accounts[id] {
            return account.state.records.isEmpty ? nil : account
        }
        guard launchServerIDs.contains(id) else { return nil }
        return makeAccount(serverID: id)
    }

    /// The account of `serverID`, built empty when there is none yet (a new
    /// sign-in, or a session restored for a server no account holds). The
    /// same instance as before when the server had an account.
    func accountCreatingIfNeeded(serverID: String) -> JellyfinAccountProvider {
        let id = JellyfinID.normalized(serverID)
        return accounts[id] ?? account(forServer: id) ?? makeAccount(serverID: id)
    }

    /// Whether an account with a saved user holds `serverID`.
    func ownsServer(_ serverID: String) -> Bool {
        account(forServer: serverID)?.state.records.isEmpty == false
    }

    /// Stores a finished sign-in in its server's account and returns that
    /// account. A saved user signing in again replaces its session.
    @discardableResult
    func store(_ result: JellyfinSignInFlow.Result) -> JellyfinAccountProvider {
        let account = accountCreatingIfNeeded(serverID: result.record.serverID)
        account.add(result)
        return account
    }

    private func makeAccount(serverID: String) -> JellyfinAccountProvider {
        let account = JellyfinAccountProvider(serverID: serverID, sessions: sessions, storage: storage)
        account.directory = self
        accounts[account.serverID ?? serverID] = account
        account.restoreCredentials(readsStoredSignIn: readsStoredSignIn)
        if let recovering { account.attach(recovering: recovering) }
        if let host { account.session.attach(host: host) }
        return account
    }

    // MARK: - Facade

    /// The facade's pool, for every account built from now on and those
    /// built already. The roster attaches each account itself as well.
    func attach(recovering: any SessionRecovering) {
        self.recovering = recovering
        for account in accounts.values {
            account.attach(recovering: recovering)
        }
    }

    func attach(host: any AccountSessionHost) {
        self.host = host
        for account in accounts.values {
            account.session.attach(host: host)
        }
    }
}
