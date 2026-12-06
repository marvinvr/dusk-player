import Foundation

/// The `provider` analytics property (docs/jellyfin/04-architecture.md §18,
/// docs/analytics.md), mapped here so analytics never names a provider kind.
extension MediaService {
    /// The signed-in accounts' providers: `both` once accounts of both kinds
    /// are signed in, nil while signed out.
    var analyticsProvider: AnalyticsProvider? {
        AnalyticsProvider(kinds: Set(signedInAccounts.map(\.account.kind)))
    }

    /// The provider of one server, for a report about that server's playback.
    func analyticsProvider(serverID: String?) -> AnalyticsProvider? {
        guard let serverID = serverID?.nilIfEmpty else { return nil }
        return AnalyticsProvider(kinds: [providers.kind(for: serverID, registry: serverRegistry)])
    }
}

extension AnalyticsProvider {
    init?(kinds: Set<ProviderKind>) {
        switch (kinds.contains(.plex), kinds.contains(.jellyfin)) {
        case (true, true): self = .both
        case (true, false): self = .plex
        case (false, true): self = .jellyfin
        case (false, false): return nil
        }
    }
}
