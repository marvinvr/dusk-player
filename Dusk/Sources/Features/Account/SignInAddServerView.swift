import SwiftUI

/// Add Server (docs/accounts/equal-accounts-plan.md §5): the sign-in host's
/// Jellyfin flow, opened from Server Priority, whose result joins the roster
/// after the accounts already there (`MediaService.addAccount`).
///
/// Only Jellyfin for now: the Plex flow in add mode comes with EA-04.
struct SignInAddServerView: View {
    @Environment(MediaService.self) private var media
    let onDone: () -> Void

    /// Add Server has something to offer.
    static func isAvailable(in media: MediaService) -> Bool {
        media.jellyfinSignInFlow != nil
    }

    var body: some View {
        if let flow = media.jellyfinSignInFlow {
            SignInJellyfinFlowView(
                flow: flow,
                onComplete: { result in
                    try await media.linkJellyfinAccount(result)
                    onDone()
                },
                refusesServer: { media.hasServer($0) },
                onCancel: onDone
            )
        }
    }
}
