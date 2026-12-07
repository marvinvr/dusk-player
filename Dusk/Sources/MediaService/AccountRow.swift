import Foundation

/// One signed-in account as Settings lists it
/// (docs/accounts/equal-accounts-plan.md §5): the user name over "Plex" or
/// "Jellyfin · server name". Built by `MediaService.accountRows`; carries no
/// credential.
struct AccountRow: Sendable, Hashable, Identifiable {
    /// The account id, for `MediaService.removeAccount(_:)`.
    let id: String
    /// Who is signed in; nil while the account has not said.
    let userName: String?
    /// "Plex", "Jellyfin".
    let productName: String
    /// The one server the account signs in to (Jellyfin); nil for an account
    /// that discovers its servers (plex.tv).
    let serverName: String?
    /// The first account: Switch User and the profiles section are its.
    let isDriving: Bool
    /// The stored credential stopped working; the account page offers
    /// Sign In Again.
    let needsSignIn: Bool
    /// The account lives on a website Dusk links to for managing or deleting
    /// it (plex.tv).
    let managesOnlineAccount: Bool
    /// Another row would read the same (same user, same product): the copy
    /// adds the server name so the two can be told apart.
    var namesServer = false

    /// The row's title: the user name, else the product.
    var title: String { userName ?? productName }

    /// The row's subtitle: "Plex", "Jellyfin · Living Room".
    var detail: String {
        guard let serverName = serverName?.nilIfEmpty else { return productName }
        return "\(productName) · \(serverName)"
    }
}
