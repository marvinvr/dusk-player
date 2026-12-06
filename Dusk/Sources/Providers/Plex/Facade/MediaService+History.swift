import Foundation

extension MediaService {
    /// The driving account's plex.tv user, cached on the account.
    func getCurrentUser() async throws -> PlexUser {
        // No plex.tv account behind another provider's session.
        guard let account = drivingAccount as? PlexAccountProvider else { throw MediaServiceError.notAuthenticated }
        if let currentUser = account.state.currentUser {
            return currentUser
        }

        let user: PlexUser = try await plexTVRequest(path: "/user")
        account.state.currentUser = user
        return user
    }

    /// The user each server's watch history is filtered to: the plex.tv user
    /// (its Home member, if one is active) of the Plex account that brought
    /// the server, read once per account with that account's own token.
    /// `driverUserID` is the driving account's, which the caller has already
    /// read (`getCurrentUser`). A server of another provider, or of an
    /// account whose user cannot be read, gets none: its history is the
    /// whole section's.
    func historyUserIDs(forServers serverIDs: Set<String>, driverUserID: Int?) async -> [String: Int] {
        guard signedInAccounts.count > 1 else {
            // One account: the driver's id everywhere, no request (as before).
            guard let driverUserID else { return [:] }
            return Dictionary(uniqueKeysWithValues: serverIDs.map { ($0, driverUserID) })
        }
        var byAccount: [ObjectIdentifier: Int?] = [:]
        var ids: [String: Int] = [:]
        for serverID in serverIDs.sorted() {
            let owner = owningAccount(forServer: serverID)
            let key = ObjectIdentifier(owner)
            if byAccount[key] == nil {
                byAccount[key] = .some(await historyUserID(of: owner, driverUserID: driverUserID))
            }
            if let id = byAccount[key] ?? nil {
                ids[serverID] = id
            }
        }
        return ids
    }

    private func historyUserID(of account: any MediaAccountProvider, driverUserID: Int?) async -> Int? {
        if isDriving(account) { return driverUserID }
        guard let plex = account as? PlexAccountProvider else { return nil }
        if let user = plex.state.currentUser { return user.id }
        guard let user: PlexUser = try? await plex.plexTVRequest(path: "/user") else { return nil }
        plex.state.currentUser = user
        return user.id
    }

    /// The catalog's `playbackHistory` of one library.
    func getPlaybackHistory(
        accountId: Int?,
        librarySectionId: String,
        viewedSince: Date,
        limit: Int = 400,
        pageSize: Int = 200,
        serverID: String? = nil
    ) async throws -> [PlaybackHistoryEntry] {
        guard limit > 0 else { return [] }
        return try await catalog(on: resolveServerID(serverID)).playbackHistory(
            libraryID: librarySectionId,
            since: viewedSince,
            limit: limit,
            pageSize: pageSize,
            accountID: accountId
        )
    }
}
