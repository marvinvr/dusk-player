import Foundation

/// Builds Jellyfin's providers (docs/accounts/equal-accounts-plan.md §4.1).
/// Carries its `MediaService`'s `JellyfinAccountDirectory`: one account per
/// server, id `jellyfin-<serverID>`, found by roster entry or by server id.
struct JellyfinProviderFactory: ProviderFactory {
    let directory: JellyfinAccountDirectory

    var kind: ProviderKind { .jellyfin }

    /// - Parameters:
    ///   - sessions: Tests only: serves every request.
    ///   - storage: Tests only: where the accounts keep their users and
    ///     tokens.
    @MainActor
    init(sessions: JellyfinSessions = .standard, storage: AccountStorage = .standard) {
        directory = JellyfinAccountDirectory(sessions: sessions, storage: storage)
    }

    /// Before the roster (`ProviderSetup` on its own): `account` is the
    /// sign-in flow's unbound account, which hands the directory the
    /// facade's pool and host.
    @MainActor
    init(account: JellyfinAccountProvider) {
        directory = JellyfinAccountDirectory(
            sessions: account.sessions,
            storage: account.storage,
            signInAccount: account
        )
    }

    func makeSignInFlow() -> any SignInFlow {
        JellyfinSignInFlow(account: directory.signInAccount)
    }

    // MARK: - Roster

    /// Jellyfin keeps no sign-in from before the roster (the 2.0 keys are
    /// dropped); only screenshot mode's in-memory account.
    @MainActor
    func legacyRosterEntries() -> [AccountRosterEntry] {
        directory.ephemeralServerIDs.map {
            AccountRosterEntry(id: JellyfinAccountProvider.accountID(serverID: $0), kind: .jellyfin, identity: $0)
        }
    }

    /// The account of a roster entry; nil when no account of its server is
    /// stored (or held in memory).
    @MainActor
    func restoreAccount(_ entry: AccountRosterEntry) -> (any MediaAccountProvider)? {
        guard entry.kind == .jellyfin,
              let serverID = entry.identity ?? JellyfinAccountProvider.serverID(accountID: entry.id) else { return nil }
        return directory.account(forServer: serverID)
    }

    /// Stores a sign-in the roster accepted as account `id` (its server's)
    /// and returns it. A server already held (Sign In Again) gets the user
    /// added and made active; the same instance is returned.
    @MainActor
    func storeAccount(_ result: SignInResult, id: String) -> any MediaAccountProvider {
        guard let payload = result.payload as? JellyfinSignInPayload else {
            assertionFailure("A Jellyfin SignInResult carries its JellyfinSignInPayload")
            return directory.accountCreatingIfNeeded(serverID: result.identity)
        }
        assert(id == JellyfinAccountProvider.accountID(serverID: payload.record.serverID))
        return directory.store(JellyfinSignInFlow.Result(record: payload.record, accessToken: result.credential))
    }

    /// The servers whose 2.0 sign-ins were dropped at this launch.
    @MainActor
    var droppedServerIDs: Set<String> { directory.droppedServerIDs }

    // MARK: - Before the roster

    /// One entry per stored account with a usable active user.
    @MainActor
    func storedAccounts() -> [StoredAccount] {
        (directory.ephemeralServerIDs + directory.storedServerIDs).flatMap { serverID in
            directory.account(forServer: serverID)?.storedAccounts ?? []
        }
    }

    func restoreAccount(from record: StoredAccount) -> any MediaAccountProvider {
        MainActor.assumeIsolated {
            directory.accountCreatingIfNeeded(
                serverID: JellyfinAccountProvider.serverID(accountID: record.id) ?? record.id
            )
        }
    }

    // MARK: - Servers

    func makeServerProvider(_ seed: ServerSessionSeed) -> any MediaServerProvider {
        MainActor.assumeIsolated {
            JellyfinServerProvider(account: directory.accountCreatingIfNeeded(serverID: seed.serverID), seed: seed)
        }
    }

    @MainActor
    func ownsServer(_ serverID: String) -> Bool {
        directory.ownsServer(serverID)
    }

    /// The address the user typed and the server's `LocalAddress`.
    var listedConnectionSource: ConnectionCandidateSource { .serverAddress }

    @MainActor
    func connectionProbe(serverID: String, credential: String) -> ConnectionProbe? {
        directory.account(forServer: serverID)?.connectionProbe(serverID: serverID, credential: credential)
    }
}
