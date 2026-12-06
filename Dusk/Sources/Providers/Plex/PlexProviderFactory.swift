import Foundation

/// Builds Plex's providers. Carries the service's `PlexClient` and its one
/// Plex account, so every server provider shares the client's sessions and
/// headers.
struct PlexProviderFactory: ProviderFactory {
    let account: PlexAccountProvider

    var client: PlexClient { account.client }

    init(account: PlexAccountProvider) {
        self.account = account
    }

    /// A factory around `client` with an account object of its own, signed
    /// out. Only for building server providers outside a `MediaService`.
    @MainActor
    init(client: PlexClient) {
        self.init(account: PlexAccountProvider(client: client))
    }

    var kind: ProviderKind { .plex }

    func makeSignInFlow() -> any SignInFlow {
        PlexSignInFlow(account: account)
    }

    /// The one Plex account while it holds a token (a 1.9 install, a sign-in
    /// in memory): `[plex]`. Its identity is learned by the Home bootstrap.
    @MainActor
    func legacyRosterEntries() -> [AccountRosterEntry] {
        guard account.state.primaryAccountToken != nil else { return [] }
        return [AccountRosterEntry(id: PlexAccountProvider.accountID, kind: .plex)]
    }

    /// An install holds one Plex account (`plex`), loaded at launch. Any
    /// other Plex entry has no provider until several Plex accounts exist.
    @MainActor
    func restoreAccount(_ entry: AccountRosterEntry) -> (any MediaAccountProvider)? {
        guard entry.id == PlexAccountProvider.accountID else { return nil }
        return account
    }

    /// Stores the Plex sign-in's token on the one Plex account. The facade
    /// has forgotten every server first when it replaces another account.
    @MainActor
    func storeAccount(_ result: SignInResult, id: String) -> any MediaAccountProvider {
        account.plexSession.signIn(token: result.credential) {}
        return account
    }

    func makeServerProvider(_ seed: ServerSessionSeed) -> any MediaServerProvider {
        PlexServerProvider(router: account.router, seed: seed)
    }
}
