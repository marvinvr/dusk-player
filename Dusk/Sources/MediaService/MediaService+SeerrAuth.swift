import Foundation

extension MediaService {
    /// How Dusk signs in to Seerr (docs/jellyfin/04-architecture.md §16): the
    /// driving account's own facet, built on every read so it always carries
    /// the active profile's credential. EA-06 picks the account that owns
    /// the Seerr server's media server.
    var seerrAuth: any SeerrAuthProviding {
        drivingAccount.seerrAuth
    }
}
