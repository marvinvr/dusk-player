import Foundation

/// Which account signs in to Seerr (docs/jellyfin/04-architecture.md §16,
/// plan §4.3): the account that owns the Seerr server's media server
/// (`SeerrPlexServerID`), else the first account in the roster whose
/// `seerrAuth` takes this Seerr's sign-in. With one account that is the
/// account, as before. Each facet is built on every read, so it always
/// carries the active profile's credential.
extension MediaService {
    /// The account Seerr signs in with.
    ///
    /// - Parameters:
    ///   - serverID: the server Seerr is bound to.
    ///   - settings: Seerr's public settings; nil before anything was read
    ///     from it, when the owner (else the driving account) stands in.
    func seerrAccount(
        boundTo serverID: String?,
        settings: SeerrPublicSettings?
    ) -> any MediaAccountProvider {
        let accounts = signedInAccounts
        guard accounts.count > 1 else { return drivingAccount }
        let owner = serverID?.nilIfEmpty.flatMap { serverID in
            accounts.first { serverIDs(of: $0).contains(serverID) }
        }
        guard let settings else { return owner ?? drivingAccount }
        if let owner, owner.seerrAuth.accepts(settings) {
            return owner
        }
        return accounts.first { $0.seerrAuth.accepts(settings) } ?? owner ?? drivingAccount
    }

    /// The server a new Seerr connection is bound to for `account`: the
    /// usual binding (`seerrBindingServerID`) when it is that account's,
    /// else the account's first server in Server Priority.
    func seerrServerID(for account: any MediaAccountProvider) -> String? {
        let binding = seerrBindingServerID
        let accounts = signedInAccounts
        guard accounts.count > 1 else { return binding }
        let own = serverIDs(of: account)
        if let binding, own.contains(binding) {
            return binding
        }
        let entries = serverPriority.entries.filter { own.contains($0.machineIdentifier) }
        return entries.first(where: \.isEnabled)?.machineIdentifier.nilIfEmpty
            ?? entries.first?.machineIdentifier.nilIfEmpty
            ?? pool.priorityOrderedIdentifiers.first(where: own.contains)
            ?? own.sorted().first
            ?? binding
    }
}
