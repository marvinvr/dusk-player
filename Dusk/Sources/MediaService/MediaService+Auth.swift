import Foundation
import OSLog

/// Sign-in and sign-out: the roster's verbs (docs/accounts/
/// equal-accounts-plan.md §4.3, §5). Each account's credentials and users are
/// its session's (`AccountSession`); this keeps the roster and the pool side
/// (each account's servers, the takeover) in one place.
extension MediaService {
    /// The sign-in host's flows, in registry order.
    var signInFlows: [any SignInFlow] { providers.factories.map { $0.makeSignInFlow() } }

    // MARK: - Accounts

    /// The signed-in accounts, driving account first, for Settings.
    var accountRows: [AccountRow] {
        let accounts = signedInAccounts
        return accounts.enumerated().map { index, account in
            let session = account.session
            return AccountRow(
                id: account.account.id,
                userName: userName(of: account, isDriving: index == 0),
                productName: account.account.displayName,
                serverName: session.accountServerID.flatMap { serverID in
                    session.storedServers().first { $0.clientIdentifier == serverID }?.name
                },
                isDriving: index == 0,
                needsSignIn: session.state == .needsSignIn,
                managesOnlineAccount: session.hasOnlineAccount
            )
        }
    }

    /// The product a server belongs to ("Plex", "Jellyfin"), for copy about
    /// that server. nil, or a server Dusk does not know: the driving
    /// account's product.
    func productName(forServer serverID: String?) -> String {
        guard let serverID = serverID?.nilIfEmpty,
              pool.server(for: serverID) != nil
                || providers.factories.contains(where: { $0.ownsServer(serverID) }) else {
            return accountProductName
        }
        let kind = providers.kind(for: serverID, registry: serverRegistry)
        return providers.factory(for: kind)?.makeSignInFlow().productName ?? accountProductName
    }

    /// Whether a server is in Dusk already, from any account: Add Server
    /// refuses it (another user of a server is that account's Switch User).
    func hasServer(_ serverID: String) -> Bool {
        pool.server(for: serverID) != nil
            || signedInAccounts.contains { $0.session.accountServerID == serverID }
    }

    /// Adds a signed-in account: the first one from the sign-in screen, any
    /// other from Add Server (appended, its servers connected at once). An
    /// account already in Dusk is refused (`AccountRosterError.duplicate`),
    /// unless it needs a new sign-in: then this is its Sign In Again.
    ///
    /// For now a Plex account can only be the first account (EA-03 adds more).
    func addAccount(_ result: SignInResult) async throws {
        let account = try store(result)
        recordActiveProfile()
        guard !isDriving(account) else { return }
        await connectServers(of: account, trigger: "Add Server")
    }

    /// The end of the Plex sign-in flow: the account it signed in to and the
    /// credential it obtained. Jellyfin's flow ends in `addAccount` too
    /// (`completeJellyfinSignIn`).
    func completeSignIn(_ account: StoredAccount, credential: String) {
        let result = SignInResult(
            kind: account.kind, identity: "", userName: account.displayName, credential: credential
        )
        do {
            _ = try store(result)
        } catch {
            accountsLogger.error("A sign-in was refused: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Stores `result` as an account and hooks it up; the connect pass and
    /// the profile come after. Nothing is stored when it is refused.
    @discardableResult
    private func store(_ result: SignInResult) throws -> any MediaAccountProvider {
        guard let factory = providers.factory(for: result.kind) else { throw AccountRosterError.unsupported }
        let current = signedInAccounts

        // Sign In Again: the same account, whose credential stopped working.
        let candidate = AccountRosterEntry(id: "", kind: result.kind, identity: result.identity)
        if let existing = current.first(where: { isSameAccount($0, as: candidate) }) {
            guard existing.session.state == .needsSignIn else { throw AccountRosterError.duplicate }
            let account = factory.storeAccount(result, id: existing.account.id)
            prepare(account, readsStoredSignIn: nil)
            accounts.setProvider(account, forAccount: existing.account.id)
            return account
        }

        // An entry for this account whose sign-in is gone (its credential
        // lost): the sign-in fills it again, in its place in the roster.
        // Nothing after `storeAccount` may throw: it has stored the user.
        if !current.isEmpty, result.kind != .plex,
           let stale = accounts.entries.first(where: { $0.isSameAccount(as: candidate) }) {
            let account = factory.storeAccount(result, id: stale.id)
            prepare(account, readsStoredSignIn: nil)
            accounts.setProvider(account, forAccount: stale.id)
            return account
        }

        guard current.isEmpty else {
            // The Plex account is the driving one until several exist.
            guard result.kind != .plex else { throw AccountRosterError.unsupported }
            if hasServer(result.identity) { throw AccountRosterError.duplicate }
            let id = accounts.mintAccountID(for: result)
            let account = factory.storeAccount(result, id: id)
            prepare(account, readsStoredSignIn: nil)
            try accounts.add(result.rosterEntry(id: id), provider: account)
            return account
        }

        // The first account: Dusk starts over from an empty pool, and an
        // entry left without a sign-in (its credential gone) makes way.
        tearDownServerSessions(forgetServers: true)
        for entry in accounts.entries {
            accounts.remove(id: entry.id)
        }
        let id = accounts.mintAccountID(for: result)
        let account = factory.storeAccount(result, id: id)
        prepare(account, readsStoredSignIn: nil)
        try accounts.add(result.rosterEntry(id: id), provider: account)
        return account
    }

    /// `account` is the account `entry` describes: same kind and, where both
    /// are known, the same identity. Plex's identity is learned only by its
    /// bootstrap, so a Plex sign-in matches the Plex account by kind while
    /// there is only one.
    private func isSameAccount(_ account: any MediaAccountProvider, as entry: AccountRosterEntry) -> Bool {
        guard account.account.kind == entry.kind else { return false }
        if entry.kind == .plex { return true }
        let identity = account.session.accountIdentity ?? accounts.entry(id: account.account.id)?.identity
        guard let identity, let other = entry.identity else { return false }
        return identity == other
    }

    /// Signs out of one account; its servers leave Dusk. Removing the last
    /// account is signing out of everything. When it was the driving account
    /// the next one drives, on the same profile (takeover). Deletes no
    /// profile data except the downloads from its servers (plan D3), which
    /// the confirmation said.
    func removeAccount(_ accountID: String) async {
        let current = signedInAccounts
        guard let account = current.first(where: { $0.account.id == accountID }) else { return }
        guard current.count > 1 else {
            signOutOfEverything()
            return
        }
        let wasDriving = isDriving(account)
        // Read before anything changes: the scope the next account takes over.
        let scopeID = activeProfileID
        let oldKey = drivingProfileKey

        let serverIDs = serverIDs(of: account)
        accountServersWillLeave(with: account)
        forgetServers(serverIDs)
        account.session.signOut()
        accounts.remove(id: accountID)
        accountHosts[accountID] = nil

        if wasDriving, let scopeID {
            takeOver(scopeID: scopeID, from: oldKey)
        }
        accountsLogger.notice("Removed an account with \(serverIDs.count, privacy: .public) server(s); driving=\(wasDriving, privacy: .public)")
    }

    /// The servers Server Priority may remove (plan D4): each is the one
    /// server of its account, and another account stays signed in.
    var removableServerIDs: Set<String> {
        let accounts = signedInAccounts
        guard accounts.count > 1 else { return [] }
        return Set(accounts.compactMap { $0.session.accountServerID })
    }

    /// Server Priority's Remove: removes the account that is this server.
    func removeServer(_ serverID: String) async {
        guard removableServerIDs.contains(serverID),
              let account = signedInAccounts.first(where: { $0.session.accountServerID == serverID }) else { return }
        await removeAccount(account.account.id)
    }

    /// Signs out of every account and returns to sign-in. Stored profiles and
    /// every scope's data stay, so signing in again finds them.
    func signOutOfEverything() {
        let current = signedInAccounts
        tearDownServerSessions(forgetServers: true)
        for account in current {
            account.session.signOut()
        }
        if !current.contains(where: { $0 === plexAccountProvider }) {
            plexAccountProvider.session.signOut()
        }
        accounts.removeAll()
        accountHosts = accountHosts.filter { $0.key == plexAccountProvider.account.id }
        profileScopeCache = [:]
    }

    /// Signs out of everything (the recovery screen, Settings with one
    /// account, the Mac menu).
    func signOut() {
        signOutOfEverything()
    }

    // MARK: - Helpers

    /// Takes `serverIDs` out of the pool, the priority order and every
    /// cache that may hold them; the other accounts' sessions keep running.
    private func forgetServers(_ serverIDs: Set<String>) {
        for id in serverIDs {
            serverRecoveryTasks[id]?.cancel()
            serverRecoveryTasks[id] = nil
            serverRecoveryCooldowns[id] = nil
            pool.remove(serverID: id)
        }
        let remaining = Set(serverPriority.entries.map(\.machineIdentifier)).subtracting(serverIDs)
        serverPriority.prune(keeping: remaining)
        libraryOrder.invalidate()
        playlists.reset()
        watchlist.reset()
        alternates.reset()
    }

    /// An account's user, for its row: the plex.tv account's name for the
    /// driving Plex account, else the active user's.
    private func userName(of account: any MediaAccountProvider, isDriving: Bool) -> String? {
        if isDriving, account.session.hasOnlineAccount, let user = signedInUser,
           let name = user.title?.nilIfEmpty ?? user.friendlyName?.nilIfEmpty ?? user.username?.nilIfEmpty {
            return name
        }
        return account.session.activeUser?.displayName
    }
}
