import Foundation

/// Jellyfin's `SeerrAuthProviding` (docs/jellyfin/04-architecture.md §16):
/// `POST api/v1/auth/jellyfin` with the active user's name and password.
///
/// Dusk holds only the user's access token, which Seerr cannot use, so the
/// connect prompt asks for the password once (`passwordPrompt`). `SeerrService`
/// keeps it with that Seerr session and re-sends this login on a 401, the way
/// the Plex path re-sends its token.
///
/// Needs a Seerr set up for Jellyfin with media-server sign-in on. A fresh
/// Seerr is not accepted: its first Jellyfin sign-in is the setup wizard's,
/// which also takes the server's address.
struct JellyfinSeerrAuth: SeerrAuthProviding {
    /// Seerr's `MediaServerType.JELLYFIN`.
    static let mediaServerType = 2

    /// The active user's `Name`, which is what Jellyfin signs in with. nil
    /// while no user is signed in.
    let username: String?

    func accepts(_ settings: SeerrPublicSettings) -> Bool {
        settings.mediaServerType == Self.mediaServerType && settings.mediaServerLogin
    }

    var passwordPrompt: SeerrPasswordPrompt? {
        username.map(SeerrPasswordPrompt.init(username:))
    }

    /// Nothing to sign in with until a password is given.
    func login() -> SeerrLogin? { nil }

    /// A user without a password signs in with an empty one.
    func login(password: String?) -> SeerrLogin? {
        guard let username, let password,
              let body = try? JSONEncoder().encode(LoginBody(username: username, password: password)) else {
            return nil
        }
        return SeerrLogin(path: "api/v1/auth/jellyfin", body: body)
    }

    private struct LoginBody: Encodable {
        let username: String
        let password: String
    }
}
