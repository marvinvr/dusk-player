import Foundation

/// Jellyfin users linked from Settings › Server Priority › Add Server
/// (docs/jellyfin/04-architecture.md §7.3): a Jellyfin server next to a Plex
/// account, or a second Jellyfin server next to the primary one.
///
/// A linked user is one record with its own `DeviceId` and token, like a saved
/// user, but in its own keys (`JellyfinLinkedAccounts`, Keychain
/// `JellyfinLinkedAccessToken.<id>`): it is never the active user, never in
/// Switch User and never the storage scope. Which profile scope uses it is the
/// facade's `LinkedAccountStore`.
extension JellyfinAccountProvider: AccountLinking {
    var linkedAccountIDs: Set<String> {
        Set(state.linkedRecords.map(\.id))
    }

    func useLinkedAccounts(_ accountIDs: [String]) {
        state.linkedInScope = accountIDs
    }

    func linkedServers(_ accountIDs: [String]) -> [LinkedServer] {
        accountIDs.compactMap { id in
            guard let record = linkedRecord(id: id), let token = state.linkedTokens[id] else { return nil }
            return LinkedServer(accountID: id, server: Self.accountServer(for: record, token: token))
        }
    }

    func linkedPreferences(accountID: String) -> (any AccountPreferencesProviding)? {
        guard linkedRecord(id: accountID) != nil else { return nil }
        return JellyfinAccountPreferences(account: self, recordID: accountID)
    }

    /// Name and permissions from `/Users/Me`. A revoked token is left to the
    /// pool, which shows the server as not authorized.
    func refreshLinkedAccounts(_ accountIDs: [String]) async {
        for id in accountIDs {
            guard let record = linkedRecord(id: id), let client = client(for: record),
                  let user = try? await client.send(JellyfinAPI.currentUser()),
                  let index = state.linkedRecords.firstIndex(where: { $0.id == id }) else { continue }
            var current = state.linkedRecords[index]
            current.policy = JellyfinPolicySnapshot(user.policy)
            current.userName = user.name?.nilIfEmpty ?? current.userName
            current.hasPrimaryImage = user.primaryImageTag?.nilIfEmpty != nil
            guard current != state.linkedRecords[index] else { continue }
            state.linkedRecords[index] = current
            JellyfinAccountStore.saveLinkedRecords(state.linkedRecords)
        }
    }

    func unlinkAccount(_ accountID: String) async {
        guard let record = linkedRecord(id: accountID) else { return }
        let client = client(for: record, baseURL: record.baseURL)
        forgetLinked(accountID)
        guard let client else { return }
        let quick = JellyfinClient(
            baseURL: client.baseURL, identity: client.identity,
            credentials: client.credentials, transport: sessions.probeTransport
        )
        _ = try? await quick.send(JellyfinAPI.logout())
    }

    /// Saves a finished sign-in as a linked user and returns its account id.
    /// Signing the same user in again replaces the old session, which is
    /// logged out.
    @MainActor
    @discardableResult
    func link(_ result: JellyfinSignInFlow.Result) async -> String {
        let record = result.record
        if linkedRecord(id: record.id) != nil {
            await unlinkAccount(record.id)
        }
        state.linkedRecords.append(record)
        state.linkedTokens[record.id] = result.accessToken
        JellyfinAccountStore.saveLinkedToken(result.accessToken, accountID: record.id)
        JellyfinAccountStore.saveLinkedRecords(state.linkedRecords)
        return record.id
    }

    /// Logs out a sign-in that is not kept (best effort).
    @MainActor
    func discard(_ result: JellyfinSignInFlow.Result) async {
        let client = JellyfinClient(
            baseURL: result.record.baseURL,
            identity: .dusk(deviceID: result.record.deviceID),
            credentials: JellyfinCredentials(accessToken: result.accessToken, userID: result.record.userID),
            transport: sessions.probeTransport
        )
        _ = try? await client.send(JellyfinAPI.logout())
    }

    @MainActor
    private func forgetLinked(_ accountID: String) {
        state.linkedRecords.removeAll { $0.id == accountID }
        state.linkedTokens[accountID] = nil
        state.libraryViews[accountID] = nil
        JellyfinAccountStore.deleteLinkedToken(accountID: accountID)
        JellyfinAccountStore.saveLinkedRecords(state.linkedRecords)
    }
}
