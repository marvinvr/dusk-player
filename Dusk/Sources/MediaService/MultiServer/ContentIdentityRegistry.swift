import Foundation
import os

/// The servers whose provider has no global id of its own
/// (`MediaServerProvider.hasNativeContentIDs`), for the merge layer's
/// canonicalisation (docs/jellyfin/04-architecture.md §6.2).
///
/// The merges are pure functions called from every screen, so this is a
/// process-wide set the pool fills as it builds providers. It only grows: a
/// server id never changes provider. A Plex-only install never adds anything,
/// so its merges never re-key an item.
enum ContentIdentityRegistry {
    private static let serverIDs = OSAllocatedUnfairLock(initialState: Set<String>())

    static func markWithoutNativeIDs(_ serverID: String) {
        guard !serverID.isEmpty else { return }
        serverIDs.withLock { _ = $0.insert(serverID) }
    }

    static var serversWithoutNativeIDs: Set<String> {
        serverIDs.withLock { $0 }
    }

    static func hasNativeIDs(_ serverID: String?) -> Bool {
        guard let serverID else { return true }
        return !serverIDs.withLock { $0.contains(serverID) }
    }
}
