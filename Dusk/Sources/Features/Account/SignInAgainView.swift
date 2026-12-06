import SwiftUI

/// Sign In Again (docs/accounts/equal-accounts-plan.md §4.3, §5): the sign-in
/// flow of an account whose stored credential stopped working, opened from
/// its Settings page while another account keeps the app up. The flow ends in
/// `MediaService.addAccount`'s Sign In Again branch, which refreshes the
/// account in its place in the roster; this closes once it no longer needs a
/// sign-in.
struct SignInAgainView: View {
    @Environment(MediaService.self) private var media
    let accountID: String
    let onDone: () -> Void

    var body: some View {
        flow
            .onChange(of: needsSignIn) { _, needsSignIn in
                if !needsSignIn { onDone() }
            }
    }

    @ViewBuilder
    private var flow: some View {
        switch account?.account.kind {
        case .jellyfin:
            if let flow = media.jellyfinSignInFlow {
                SignInJellyfinFlowView(
                    flow: flow,
                    onComplete: { result in
                        try await media.linkJellyfinAccount(result)
                        onDone()
                    },
                    // Only this account's server: any other already in Dusk
                    // is refused as on Add Server.
                    refusesServer: { $0 != accountServerID && media.hasServer($0) },
                    onCancel: onDone
                )
            }
        case .plex:
            if let flow = media.signInFlows.lazy.compactMap({ $0 as? PlexSignInFlow }).first {
                SignInPlexFlowView(flow: flow)
            }
        case nil:
            Color.duskBackground.ignoresSafeArea()
        }
    }

    private var account: (any MediaAccountProvider)? {
        media.signedInAccount(id: accountID)
    }

    private var accountServerID: String? {
        account?.session.accountServerID
    }

    private var needsSignIn: Bool {
        media.accountRows.first { $0.id == accountID }?.needsSignIn ?? false
    }
}
