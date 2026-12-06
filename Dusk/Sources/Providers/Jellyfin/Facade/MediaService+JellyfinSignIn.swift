import Foundation

/// The Jellyfin sign-in on the facade, for `SignInJellyfinFlowView`
/// (docs/accounts/equal-accounts-plan.md §4.3). Both ends hand the result to
/// the roster (`addAccount`): the account is the server, so a server already
/// in Dusk is refused, and its other users are that account's Switch User.
extension MediaService {
    /// The Jellyfin sign-in flow, for its own screens.
    var jellyfinSignInFlow: JellyfinSignInFlow? {
        signInFlows.lazy.compactMap { $0 as? JellyfinSignInFlow }.first
    }

    /// The end of the Jellyfin flow on the sign-in screen: the server becomes
    /// the first account, and its user the active profile.
    func completeJellyfinSignIn(_ result: JellyfinSignInFlow.Result) async throws {
        try await addJellyfinAccount(result)
    }

    /// The end of the Jellyfin flow opened from Add Server: the server joins
    /// the roster as one more account. The driving account stays as it is.
    func linkJellyfinAccount(_ result: JellyfinSignInFlow.Result) async throws {
        try await addJellyfinAccount(result)
    }

    /// A sign-in the roster does not keep is logged out on its server (best
    /// effort): its token would otherwise linger in the dashboard.
    private func addJellyfinAccount(_ result: JellyfinSignInFlow.Result) async throws {
        do {
            try await addAccount(result.signInResult)
        } catch {
            await jellyfinSignInFlow?.account.discard(result)
            if case AccountRosterError.duplicate = error {
                throw JellyfinSignInFlow.Failure.serverAlreadyAdded
            }
            throw error
        }
    }
}
