import Foundation

/// Library order, hidden libraries and language defaults across the
/// signed-in accounts (docs/jellyfin/04-architecture.md §17, plan §4.3): one
/// route per account, the driving account's first
/// (`MediaService.accountPreferences`). Used only with more than one account;
/// otherwise the account's own facet is used directly, unchanged.
///
/// Each account keeps the relative order and hidden flags of its own servers'
/// libraries where it always has (plex.tv, Jellyfin's `OrderedViews`). How the
/// accounts' libraries interleave is the device-local `LibraryInterleaveStore`,
/// which `MediaService+LibraryOrder` writes next to every reorder.
struct LinkedAccountPreferences: AccountPreferencesProviding {
    struct Route: Sendable {
        /// The account's servers. nil: every server no other route claims
        /// (the driving account).
        let serverIDs: Set<String>?
        let preferences: any AccountPreferencesProviding
    }

    /// The driving account first, then the roster order.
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

    /// The driving account's layout, then each other account's. Only the
    /// driving account's read failing is a failure; another account that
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
                    LibraryOrderStore.logFailure("read (other account)", error: error)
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

    /// D5: the first account in the roster that offers language defaults.
    /// Dusk writes none back to an account. An account whose read fails ends
    /// the search with that failure, so a later account's languages never
    /// stand in for an earlier one that is only unreachable.
    @MainActor func languageDefaults() async throws -> AccountLanguageDefaults? {
        for route in routes {
            if let defaults = try await route.preferences.languageDefaults() {
                return defaults
            }
        }
        return nil
    }
}

/// How the accounts' libraries interleave in the profile's library order
/// (04 §17): the last order written from Dusk, as `Library.id`s. Device-local,
/// per profile scope, written only while more than one account is signed in.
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
    /// The account a server belongs to: another account's id; a server not
    /// listed is the driving account's (`primaryOwner`).
    let owners: [String: String]

    static let primaryOwner = "primary"

    func owner(of library: Library) -> String {
        library.serverID.flatMap { owners[$0] } ?? Self.primaryOwner
    }
}
