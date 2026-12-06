import Foundation

/// Library order and hidden libraries across the signed-in accounts
/// (docs/jellyfin/04-architecture.md §17): the driving account's route first,
/// then one per other account (`MediaService.accountPreferences`). Used only
/// with more than one account; otherwise the account's own facet is used
/// directly, unchanged.
///
/// Each account keeps the relative order and hidden flags of its own servers'
/// libraries where it always has (plex.tv, Jellyfin's `OrderedViews`). How the
/// accounts' libraries interleave is the device-local `LibraryInterleaveStore`,
/// which `MediaService+LibraryOrder` writes next to every reorder.
struct LinkedAccountPreferences: AccountPreferencesProviding {
    struct Route: Sendable {
        /// The account's servers. nil: every server no other route claims
        /// (the primary account).
        let serverIDs: Set<String>?
        let preferences: any AccountPreferencesProviding
    }

    /// The primary account first.
    let routes: [Route]
    /// The layout already in the store, for the accounts a write leaves alone.
    let current: AccountLibraryLayout

    private var claimed: Set<String> {
        routes.reduce(into: Set<String>()) { $0.formUnion($1.serverIDs ?? []) }
    }

    private func owns(_ route: Route, serverID: String?) -> Bool {
        guard let serverID else { return route.serverIDs == nil }
        if let ids = route.serverIDs { return ids.contains(serverID) }
        return !claimed.contains(serverID)
    }

    /// The primary account's layout, then each linked account's. Only the
    /// primary account's read failing is a failure; a linked account that
    /// cannot be read leaves its libraries in server order.
    @MainActor func libraryLayout() async throws -> AccountLibraryLayout {
        var entries: [AccountLibraryLayout.Entry] = []
        for (index, route) in routes.enumerated() {
            let layout: AccountLibraryLayout
            if index == 0 {
                layout = try await route.preferences.libraryLayout()
            } else {
                do {
                    layout = try await route.preferences.libraryLayout()
                } catch {
                    LibraryOrderStore.logFailure("read (linked account)", error: error)
                    continue
                }
            }
            entries += layout.entries.filter { owns(route, serverID: $0.serverID) }
        }
        return AccountLibraryLayout(entries: entries)
    }

    /// One write per account, each with only its own servers' libraries.
    /// Every account is written even when one fails; the first failure is
    /// thrown afterwards.
    @MainActor func saveLibraryLayout(
        _ order: [Library],
        hidden: Set<String>?,
        serverIDs: Set<String>,
        didRead: (AccountLibraryLayout) -> Void
    ) async throws -> AccountLibraryLayout {
        var layouts: [AccountLibraryLayout] = routes.map { route in
            AccountLibraryLayout(entries: current.entries.filter { owns(route, serverID: $0.serverID) })
        }
        func combined() -> AccountLibraryLayout {
            AccountLibraryLayout(entries: layouts.flatMap(\.entries))
        }
        var failure: (any Error)?
        for (index, route) in routes.enumerated() {
            let ids = serverIDs.filter { owns(route, serverID: $0) }
            guard !ids.isEmpty else { continue }
            let libraries = order.filter { owns(route, serverID: $0.serverID) && $0.serverID.map(ids.contains) == true }
            let ownHidden = hidden.map { hidden in
                Set(libraries.map(\.id).filter(hidden.contains))
            }
            do {
                let written = try await route.preferences.saveLibraryLayout(
                    libraries, hidden: ownHidden, serverIDs: ids,
                    didRead: { read in
                        layouts[index] = AccountLibraryLayout(entries: read.entries.filter { owns(route, serverID: $0.serverID) })
                        didRead(combined())
                    }
                )
                layouts[index] = AccountLibraryLayout(entries: written.entries.filter { owns(route, serverID: $0.serverID) })
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
        return combined()
    }

    /// The primary account's, as before.
    @MainActor func languageDefaults() async throws -> AccountLanguageDefaults? {
        try await routes.first?.preferences.languageDefaults()
    }
}

/// How the accounts' libraries interleave in the profile's library order
/// (04 §17): the last order written from Dusk, as `Library.id`s. Device-local,
/// per profile scope, written only while the profile has a linked account.
///
/// - UserDefaults `LibraryInterleave.<scopeID>`: `[String]`.
enum LibraryInterleaveStore {
    static let keyPrefix = "LibraryInterleave"

    static func key(scopeID: String) -> String { "\(keyPrefix).\(scopeID)" }

    static func load(scopeID: String, defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: key(scopeID: scopeID)) ?? []
    }

    static func save(_ libraryIDs: [String], scopeID: String, defaults: UserDefaults = .standard) {
        defaults.set(libraryIDs, forKey: key(scopeID: scopeID))
    }

    static func remove(scopeID: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(scopeID: scopeID))
    }
}

/// The interleave applied to an order: which account each slot belongs to.
struct LibraryInterleave: Sendable, Equatable {
    /// The stored order (`Library.id`s).
    let slots: [String]
    /// The account a server belongs to (`"primary"` or a linked account id).
    let owners: [String: String]

    static let primaryOwner = "primary"

    func owner(of library: Library) -> String {
        library.serverID.flatMap { owners[$0] } ?? Self.primaryOwner
    }
}
