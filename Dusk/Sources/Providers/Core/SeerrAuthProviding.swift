import Foundation

/// How an account signs in to Seerr (docs/jellyfin/04-architecture.md §16).
///
/// The facet only describes the sign-in; `SeerrService` sends it through its own
/// session, because Seerr requests carry that session's cookies, XSRF token and
/// pinned certificates. A 401 on any later call re-sends the same login.
protocol SeerrAuthProviding: Sendable {
    /// Whether a Seerr with these public settings takes this account's
    /// sign-in. Answered before anything is sent, also while signed out.
    func accepts(_ settings: SeerrPublicSettings) -> Bool

    /// The sign-in request for this account, or nil while the account has no
    /// credential to sign in with.
    func login() -> SeerrLogin?

    /// Set when Seerr's sign-in needs the account's password, which Dusk does
    /// not hold: the connect prompt asks for it and `SeerrService` keeps it
    /// with that Seerr session (Keychain, this device only) for re-signing in.
    /// nil when the account signs in with what it already has (Plex's token).
    var passwordPrompt: SeerrPasswordPrompt? { get }

    /// The sign-in with `password`, the one typed into the connect prompt or
    /// kept with the Seerr session. Accounts without a `passwordPrompt` ignore it.
    func login(password: String?) -> SeerrLogin?
}

extension SeerrAuthProviding {
    var passwordPrompt: SeerrPasswordPrompt? { nil }

    func login(password: String?) -> SeerrLogin? { login() }
}

/// What the Seerr connect prompt shows when it asks for a password.
struct SeerrPasswordPrompt: Sendable, Equatable {
    /// The name Seerr signs in with: the account's own user name.
    let username: String
}

/// One Seerr sign-in request: the endpoint below `api/v1/auth/` and its JSON
/// body. The body holds a credential.
struct SeerrLogin: Sendable, Equatable {
    /// Relative to the Seerr base URL, for example `api/v1/auth/plex`.
    let path: String
    let body: Data
}
