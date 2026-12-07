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
        var rows = accounts.enumerated().map { index, account in
            let session = account.session
            return AccountRow(
                id: account.account.id,
                userName: userName(of: account, isDriving: index == 0),
                productName: account.account.displayName,
                serverName: session.accountServerID.flatMap { serverID in
                    session.storedServers().first { $0.clientIdentifier == serverID }?.name
                },
                isDriving: index == 0,
                needsSignIn: accountNeedsSignIn(account),
                managesOnlineAccount: session.hasOnlineAccount
            )
        }
        // Server names stay out of the rows unless two would read the same
        // (one user on two Jellyfin servers): a server in Docker reports its
        // container id as its name.
        for index in rows.indices where rows[index].serverName?.nilIfEmpty != nil {
            let row = rows[index]
            rows[index].namesServer = rows.contains {
                $0.id != row.id && $0.title == row.title && $0.productName == row.productName
            }
        }
        return rows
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
    func addAccount(_ result: SignInResult) async throws {
        // An account of the same service that does not know who it is yet (a
        // 1.9 install not online since) is asked first, so the same account
        // added again is still refused.
        if result.identity.nilIfEmpty != nil {
            for account in signedInAccounts
            where account.account.kind == result.kind && account.session.accountIdentity == nil {
                if let identity = await account.session.resolveAccountIdentity() {
                    accounts.setIdentity(identity, forAccount: account.account.id)
                }
            }
        }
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
            guard accountNeedsSignIn(existing) else { throw AccountRosterError.duplicate }
            let account = factory.storeAccount(result, id: existing.account.id)
            prepare(account, readsStoredSignIn: nil)
            accounts.setProvider(account, forAccount: existing.account.id)
            return account
        }

        // An entry for this account whose sign-in is gone (its credential
        // lost): the sign-in fills it again, in its place in the roster.
        // Nothing after `storeAccount` may throw: it has stored the user.
        if !current.isEmpty, candidate.identity != nil,
           let stale = accounts.entries.first(where: { $0.isSameAccount(as: candidate) }) {
            let account = factory.storeAccount(result, id: stale.id)
            prepare(account, readsStoredSignIn: nil)
            accounts.setProvider(account, forAccount: stale.id)
            return account
        }

        guard current.isEmpty else {
            // A Plex sign-in that does not say who it is (the signed-out
            // screen's) cannot be told apart from the accounts already in.
            guard candidate.identity != nil else { throw AccountRosterError.duplicate }
            if result.kind != .plex, hasServer(result.identity) { throw AccountRosterError.duplicate }
            // An account held without an entry (a 1.9 install's `plex`)
            // joins the roster first, so the stored order is the real one
            // and its id is taken.
            for held in current where accounts.entry(id: held.account.id) == nil {
                let entry = AccountRosterEntry(
                    id: held.account.id, kind: held.account.kind, identity: held.session.accountIdentity
                )
                try? accounts.add(entry, provider: held)
            }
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

    /// `account` is the account `entry` describes: same kind and the same
    /// identity. A Plex sign-in that does not say who it is (the signed-out
    /// screen's, whose identity the Home bootstrap learns) matches any Plex
    /// account, as it did while an install held one.
    private func isSameAccount(_ account: any MediaAccountProvider, as entry: AccountRosterEntry) -> Bool {
        guard account.account.kind == entry.kind else { return false }
        guard let other = entry.identity else { return entry.kind == .plex }
        let identity = account.session.accountIdentity ?? accounts.entry(id: account.account.id)?.identity
        guard let identity else { return false }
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
        let serverIDs = serverIDs(of: account)
        // A directory account's server may also be another account's of the
        // same service (one server through two Plex accounts): that account
        // takes it over (plan §4.3), its place and on/off switch in Server
        // Priority kept. Each is asked before anything changes.
        let heirs = account.session.accountServerID == nil && !serverIDs.isEmpty
            ? current.filter {
                $0 !== account && $0.account.kind == account.account.kind && $0.session.accountServerID == nil
            }
            : []
        var listings: [(heir: any MediaAccountProvider, servers: [AccountServer]?)] = []
        for heir in heirs {
            if heir !== drivingAccount {
                await bootstrapInBackground(heir)
            }
            listings.append((heir, try? await heir.session.discoverServers()))
        }
        guard heirs.isEmpty || signedInAccounts.contains(where: { $0 === account }) else { return }
        let wasDriving = isDriving(account)
        // Read before anything changes: the scope the next account takes over.
        let scopeID = activeProfileID
        let oldKey = drivingProfileKey

        // An heir that answered takes what it lists, connected with its own
        // token. One that could not be asked (offline) keeps what it listed
        // earlier this launch, or every server when it was never asked: they
        // stay on their stored token and settle at its next discovery
        // (`noteDiscovery`).
        var handedOver: [AccountServer] = []
        var waiting: [String: String] = [:]
        var kept = Set<String>()
        for (heir, servers) in listings {
            let heirID = heir.account.id
            let open = serverIDs.subtracting(kept)
            if let servers {
                noteDiscovery(of: heirID, listed: servers)
                let mine = servers.filter { open.contains($0.clientIdentifier) }
                handedOver += mine.map { $0.filed(underAccount: heirID) }
                kept.formUnion(mine.map(\.clientIdentifier))
            } else {
                let known = listedServerIDs[heirID].map { Set($0).intersection(open) } ?? open
                for serverID in known {
                    waiting[serverID] = heirID
                }
                kept.formUnion(known)
            }
        }

        // Downloads leave with the servers that leave (plan D3), not with
        // the ones another account takes over.
        accountServersWillLeave(with: account, keeping: kept)
        forgetServers(serverIDs.subtracting(kept))
        account.session.signOut()
        accounts.remove(id: accountID)
        accountHosts[accountID] = nil
        listedServerIDs[accountID] = nil

        if wasDriving, let scopeID {
            takeOver(scopeID: scopeID, from: oldKey)
        }
        accountsLogger.notice("Removed an account with \(serverIDs.count, privacy: .public) server(s); driving=\(wasDriving, privacy: .public); handed over \(kept.count, privacy: .public)")

        if !waiting.isEmpty {
            for (serverID, heirID) in waiting {
                pool.refile(serverID: serverID, underAccount: heirID)
            }
            ServerPool.pendingHandovers.merge(waiting) { _, new in new }
        }
        for server in handedOver {
            serverRecoveryCooldowns[server.clientIdentifier] = nil
            await pool.connect(to: server, priority: serverPriority, trigger: "Account removed")
        }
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
        if !current.contains(where: { $0 === signedOutAccount }) {
            signedOutAccount.session.signOut()
        }
        accounts.removeAll()
        listedServerIDs = [:]
        accountHosts = accountHosts.filter { $0.key == signedOutAccount.account.id }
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
    func forgetServers(_ serverIDs: Set<String>) {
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

    /// An account's user, for its row: the plex.tv account's name for a Plex
    /// account (the driving one's as its watch history read it, another's as
    /// recorded at sign-in), else the active user's.
    private func userName(of account: any MediaAccountProvider, isDriving: Bool) -> String? {
        if account.session.hasOnlineAccount, let user = signedInUser(of: account),
           let name = user.title?.nilIfEmpty ?? user.friendlyName?.nilIfEmpty ?? user.username?.nilIfEmpty {
            return name
        }
        return account.session.activeUser?.displayName
    }
}
