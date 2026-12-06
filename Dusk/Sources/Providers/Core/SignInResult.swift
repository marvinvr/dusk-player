import Foundation

/// What a sign-in flow ends in (docs/accounts/equal-accounts-plan.md §4.1),
/// signing in from the signed-out screen or adding an account from Add
/// Server alike. The facade hands it to `MediaService.addAccount(_:)`; only
/// the completion differs between the two.
///
/// Nothing is stored before the roster accepts the result: a flow cancelled
/// at any step, or an account refused as a duplicate, leaves no account and
/// no credential behind.
struct SignInResult: Sendable {
    let kind: ProviderKind
    /// Who the account is: the Plex account uuid, the Jellyfin server id
    /// (normalised). The roster refuses a second account of the same kind
    /// with the same identity.
    let identity: String
    /// The signed-in user's name, for the account row.
    let userName: String
    /// The one server the account signs in to (Jellyfin); nil for an
    /// account that discovers its servers (plex.tv).
    let serverName: String?
    /// The account credential the flow obtained.
    let credential: String
    /// What else only the provider reads to store and build the account
    /// (a Jellyfin user record, a chosen Plex Home member). Opaque above
    /// `Providers/`.
    let payload: (any SignInPayload)?

    init(
        kind: ProviderKind,
        identity: String,
        userName: String,
        serverName: String? = nil,
        credential: String,
        payload: (any SignInPayload)? = nil
    ) {
        self.kind = kind
        self.identity = identity
        self.userName = userName
        self.serverName = serverName
        self.credential = credential
        self.payload = payload
    }

    /// The roster entry this result becomes, under `id`.
    func rosterEntry(id: String) -> AccountRosterEntry {
        AccountRosterEntry(id: id, kind: kind, identity: identity)
    }
}

/// The provider's own part of a `SignInResult`. Each provider defines its
/// payload type and reads it back when it builds the account; nothing else
/// looks inside.
protocol SignInPayload: Sendable {}
