import Foundation

/// The providers this build ships, wired for one `MediaService`
/// (docs/jellyfin/04-architecture.md §2): the factories the roster restores
/// its accounts from and the pool builds each session's server provider
/// with. The only place outside a provider's folder that names a provider
/// type.
enum ProviderSetup {
    struct Standard {
        /// The one Plex account an install holds (until several Plex accounts
        /// exist, EA-03): the sign-in flow's account, and the session that
        /// drives while nobody is signed in.
        let plexAccount: any MediaAccountProvider
        let registry: ProviderRegistry
    }

    /// - Parameters:
    ///   - clientIdentifier: This install's stable device id.
    ///   - urlProtocolClasses: Tests only: serves every session's requests.
    ///   - accountStorage: Tests only: where the accounts keep their sign-in.
    @MainActor
    static func standard(
        clientIdentifier: String,
        urlProtocolClasses: [AnyClass]? = nil,
        accountStorage: AccountStorage = .standard
    ) -> Standard {
        let client = PlexClient(clientIdentifier: clientIdentifier, urlProtocolClasses: urlProtocolClasses)
        let plex = PlexAccountProvider(client: client, storage: accountStorage)
        let jellyfin = JellyfinProviderFactory(
            sessions: urlProtocolClasses.map { JellyfinSessions(urlProtocolClasses: $0) } ?? .standard,
            storage: accountStorage
        )
        return Standard(
            plexAccount: plex,
            registry: ProviderRegistry([PlexProviderFactory(account: plex), jellyfin])
        )
    }
}
