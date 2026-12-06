import Foundation

/// Plex's sign-in (docs/jellyfin/04-architecture.md §7.2): a plex.tv PIN,
/// approved in the browser (iOS, macOS) or by entering the link code at
/// plex.tv/link (tvOS), polled until it carries the account token. The steps
/// are `SignInPlexFlowView`.
///
/// Signing in from the signed-out screen ends in `MediaService.completeSignIn`.
/// Adding a Plex account beside others (docs/accounts/equal-accounts-plan.md
/// §5) works from the token alone until the roster accepts it: `homeUsers`
/// and `memberToken` for the one-time member pick, then `result` for
/// `MediaService.addAccount`. Nothing is stored before that.
///
/// `account` is the flow's own account (`PlexAccountDirectory.signInAccount`),
/// never a signed-in one: its requests carry only the token passed in.
struct PlexSignInFlow: SignInFlow {
    let account: PlexAccountProvider

    var kind: ProviderKind { .plex }
    var productName: String { "Plex" }

    @MainActor
    func generatePin(strong: Bool = false) async throws -> PlexPin {
        try await account.plexTVRequest(
            method: "POST",
            path: "/api/v2/pins",
            formBody: strong ? ["strong": "true"] : nil
        )
    }

    /// The account token once the PIN was approved, nil while it is pending.
    @MainActor
    func checkPin(_ pinId: Int) async throws -> String? {
        let pin: PlexPin = try await account.plexTVRequest(path: "/api/v2/pins/\(pinId)")
        return pin.authToken
    }

    @MainActor
    func authURL(for pin: PlexPin) -> URL? {
        URL(string: "https://app.plex.tv/auth#?clientID=\(account.client.clientIdentifier)&code=\(pin.code)&context%5Bdevice%5D%5Bproduct%5D=Dusk")
    }

    /// The signed-in account a returned token stands for, on the signed-out
    /// screen: the first Plex account.
    func storedAccount() -> StoredAccount {
        StoredAccount(
            id: PlexAccountKeys.legacyAccountID,
            kind: .plex,
            displayName: "Plex",
            credentialRef: PlexAccountKeys.legacy.authToken,
            deviceID: nil
        )
    }

    // MARK: - Adding an account

    /// The Plex Home members of the account `token` signs in to; one member
    /// (or none) for an account without a Plex Home. A token plex.tv issued
    /// moments ago is retried while it propagates.
    @MainActor
    func homeUsers(token: String) async throws -> [PlexHomeUser] {
        openPropagationWindow()
        return try await account.plexProfiles.fetchHomeUsers(primaryToken: token)
    }

    /// The token of `member`, for the account `token` signs in to. The PIN
    /// is sent only in this request (`homePINIncorrect` when plex.tv refuses
    /// it).
    @MainActor
    func memberToken(for member: PlexHomeUser, pin: String?, token: String) async throws -> String {
        let pin = pin?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if member.isProtected, pin == nil { throw MediaServiceError.homePINRequired }
        return try await account.plexProfiles.switchToken(for: member, pin: pin, primaryToken: token)
    }

    /// The `SignInResult` of the account `token` signs in to: its plex.tv
    /// uuid as the identity (the roster refuses an account already in Dusk)
    /// and, when a member was picked, that member and its token.
    @MainActor
    func result(token: String, member: PlexHomeUser? = nil, memberToken: String? = nil) async throws -> SignInResult {
        openPropagationWindow()
        let user = try await account.plexProfiles.fetchPrimaryAccountIdentity(primaryToken: token)
        guard let uuid = user.uuid?.nilIfEmpty else {
            throw MediaServiceError.decodingError("Plex did not say which account signed in.")
        }
        let name = user.title?.nilIfEmpty ?? user.friendlyName?.nilIfEmpty ?? user.username?.nilIfEmpty
        return SignInResult(
            kind: .plex,
            identity: uuid,
            userName: member?.displayName ?? name ?? "Plex",
            credential: token,
            payload: PlexSignInPayload(
                identity: PlexAccountIdentityRecord(uuid: uuid, name: name, thumb: user.thumb?.nilIfEmpty),
                member: member,
                memberToken: member == nil ? nil : memberToken
            )
        )
    }

    /// A token from a PIN is fresh: plex.tv and servers may refuse it until
    /// it has propagated, so the flow's requests retry for a while.
    @MainActor
    private func openPropagationWindow() {
        if !account.isAuthenticationFresh {
            account.state.authTokenUpdatedAt = Date()
        }
    }
}
