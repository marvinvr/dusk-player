import Foundation

extension MediaService {
    /// The line under a server's name in Server Priority: Plex's ownership
    /// ("Your server", "Shared by X"), or the product name for a server of
    /// another provider, whose user does not own it and which sits next to
    /// Plex servers once linked (04 §7.3).
    func serverOwnershipLabel(for server: AccountServer) -> String {
        switch providers.kind(for: server.clientIdentifier, registry: serverRegistry) {
        case .plex: ServerStatusText.ownership(of: server)
        case .jellyfin: "Jellyfin"
        }
    }
}
