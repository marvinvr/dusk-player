import SwiftUI

/// Add Server (docs/jellyfin/04-architecture.md §7.3): the sign-in host's
/// Jellyfin flow, opened from Server Priority, whose result becomes a linked
/// account of the active profile instead of the primary account.
///
/// Only Jellyfin can be linked: a Plex account is always the primary one (it
/// brings every server it can reach on its own), so the host's Plex entry is
/// not offered here.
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
