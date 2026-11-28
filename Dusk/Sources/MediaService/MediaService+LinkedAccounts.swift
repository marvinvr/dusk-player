import Foundation
import OSLog

/// Linked accounts (docs/jellyfin/04-architecture.md §7.3): accounts added from
/// Settings › Server Priority › Add Server next to the primary account. Their
/// servers join the same pool, Server Priority and merges; the primary account
/// keeps the profile scope.
///
/// Each profile scope has its own list (`LinkedAccountStore`), so a Plex Home
/// switch or a Jellyfin Switch User also switches which extra servers are
/// present. The connect passes (`+Servers`) add the scope's linked servers to
/// the primary account's; a pass that leaves a server out marks it offline.
extension MediaService {
    /// The active scope's linked accounts that a provider still holds, in the
    /// order they were added.
    var linkedAccountIDs: [String] {
        guard let scopeID = activeProfileID else { return [] }
        let held = linkingProviders.reduce(into: Set<String>()) { $0.formUnion($1.linkedAccountIDs) }
        return LinkedAccountStore.accountIDs(scopeID: scopeID).filter(held.contains)
    }

    var hasLinkedAccounts: Bool { !linkedAccountIDs.isEmpty }

    /// The active scope's linked servers, with their credentials.
    func linkedServers() -> [LinkedServer] {
        let ids = linkedAccountIDs
        guard !ids.isEmpty else { return [] }
        return linkingProviders.flatMap { $0.linkedServers(ids) }
    }

    /// Every server any linked account holds, whichever scope links it.
    var allLinkedServerIDs: Set<String> {
        Set(linkingProviders.flatMap { provider in
            provider.linkedServers(Array(provider.linkedAccountIDs)).map(\.server.clientIdentifier)
        })
    }

    /// The linked account a server of the active scope came from; nil for a
    /// server of the primary account.
    func linkedAccountID(forServer serverID: String) -> String? {
        linkedServers().first { $0.server.clientIdentifier == serverID }?.accountID
    }

    func isLinkedServer(_ serverID: String) -> Bool {
        linkedAccountID(forServer: serverID) != nil
    }

    /// Tells the providers which linked accounts the active scope uses.
    func applyLinkedAccountScope() {
        let ids = linkedAccountIDs
        for provider in linkingProviders {
            provider.useLinkedAccounts(ids)
        }
    }

    // MARK: - Adding and removing

    /// Whether a server is already in the pool, from the primary account or a
    /// linked one: Add Server refuses it (another user of the primary server
    /// is Switch User's).
    func hasServer(_ serverID: String) -> Bool {
        pool.server(for: serverID) != nil || linkedServers().contains { $0.server.clientIdentifier == serverID }
    }

    /// Files a freshly linked account under the active scope and connects its
    /// servers. The provider has saved the account already.
    func addLinkedAccount(_ accountID: String) async {
        guard let scopeID = activeProfileID else { return }
        var ids = LinkedAccountStore.accountIDs(scopeID: scopeID).filter { $0 != accountID }
        ids.append(accountID)
        LinkedAccountStore.save(ids, scopeID: scopeID)
        applyLinkedAccountScope()

        let servers = linkedServers().filter { $0.accountID == accountID }.map(\.server)
        serverPriority.reconcile(discovered: servers)
        for server in servers {
            serverRecoveryCooldowns[server.clientIdentifier] = nil
            await pool.connect(to: server, priority: serverPriority, trigger: "Add Server")
        }
        linkedAccountLogger.notice("Linked an account with \(servers.count, privacy: .public) server(s)")
    }

    /// Removes a linked server from this profile. Its account is logged out
    /// and forgotten unless another profile scope still links it.
    func removeLinkedServer(_ serverID: String) async {
        guard let scopeID = activeProfileID, let accountID = linkedAccountID(forServer: serverID) else { return }
        let removedServers = linkedServers().filter { $0.accountID == accountID }.map(\.server.clientIdentifier)
        LinkedAccountStore.save(
            LinkedAccountStore.accountIDs(scopeID: scopeID).filter { $0 != accountID },
            scopeID: scopeID
        )
        applyLinkedAccountScope()
        for id in removedServers {
            serverRecoveryTasks[id]?.cancel()
            serverRecoveryTasks[id] = nil
            serverRecoveryCooldowns[id] = nil
            pool.remove(serverID: id)
        }
        let remaining = Set(serverPriority.entries.map(\.machineIdentifier)).subtracting(removedServers)
        serverPriority.prune(keeping: remaining)

        let usedElsewhere = LinkedAccountStore.allScopes().values.contains { $0.contains(accountID) }
        if !usedElsewhere {
            for provider in linkingProviders where provider.linkedAccountIDs.contains(accountID) {
                await provider.unlinkAccount(accountID)
            }
        }
        linkedAccountLogger.notice("Removed a linked server")
    }

    /// Sign-out: every linked account of every scope is logged out and
    /// forgotten.
    func unlinkAllAccounts() async {
        LinkedAccountStore.removeAll()
        for provider in linkingProviders {
            provider.useLinkedAccounts([])
            for id in provider.linkedAccountIDs {
                await provider.unlinkAccount(id)
            }
        }
    }
}

let linkedAccountLogger = Logger(subsystem: "app.dusk", category: "LinkedAccounts")
