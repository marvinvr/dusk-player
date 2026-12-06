import Foundation

/// Which user of which account drives a stored profile
/// (docs/accounts/equal-accounts-plan.md §4.1): `<kind>:<account
/// identity>:<user id>`. The account identity is the Plex account uuid or the
/// Jellyfin server id, so the key survives sign-out and sign-in, and signing
/// in again to the same account finds the same profile (`ProfileStore`).
///
/// Persisted inside `DuskProfiles.v1`: the format never changes. A `%` or `:`
/// inside a part is percent-escaped, so no two different triples share a key.
struct ProfileDriverKey: Sendable, Hashable, Codable, CustomStringConvertible {
    let rawValue: String

    init(kind: ProviderKind, accountIdentity: String, userID: String) {
        rawValue = [kind.rawValue, accountIdentity, userID]
            .map(Self.escaped)
            .joined(separator: ":")
    }

    /// A key as stored.
    init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// The driving key of `session`'s active user. nil while the account's
    /// identity is unknown (a container from before the roster, offline) or
    /// no user is active: the scope is then the derived one, unstored.
    @MainActor
    init?(kind: ProviderKind, session: any MediaAccountSession) {
        guard let identity = session.accountIdentity?.nilIfEmpty,
              let userID = session.activeUserID?.nilIfEmpty else { return nil }
        self.init(kind: kind, accountIdentity: identity, userID: userID)
    }

    var description: String { rawValue }

    init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    private static func escaped(_ part: String) -> String {
        part
            .replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: ":", with: "%3A")
    }
}
