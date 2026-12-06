import Foundation

/// The Watchlist of every signed-in account, merged into one list (plan
/// §4.3), shared by the Home row, the detail-page bookmark and the card
/// context menus so an edit in one shows everywhere.
/// `MediaService+Watchlist` loads it; screens change it only through
/// `MediaService.setWatchlisted`, which edits optimistically and rolls back.
///
/// Each list is account-level (plex.tv, Jellyfin favourites), so the store is
/// per profile. Entries are in roster order, each title once.
/// `matches` maps each entry's `guid` to the copy on the highest-priority
/// connected server, if any; an entry without one is "not on your servers".
///
/// Failure is quiet by design: a list that could not be read is
/// `.unavailable`, which every consumer treats like an empty list (no Home
/// row, no bookmark). It never blanks anything else.
@MainActor
@Observable
final class WatchlistStore {
    enum State: Equatable {
        case idle
        case loading
        case loaded
        /// plex.tv failed or this profile has no Watchlist. Nothing shows.
        case unavailable
    }

    private(set) var entries: [WatchlistEntry] = []
    private(set) var matches: [String: MediaItem] = [:]
    private(set) var state: State = .idle
    /// Plex Web's own Home layout, when the account customized it; nil means
    /// Plex's default layout (or that it could not be read).
    private(set) var homeHubs: [HomeLayoutHub]?

    @ObservationIgnored private(set) var loadedAt: Date?
    @ObservationIgnored private(set) var profileID: String?
    /// The connected servers (priority order) `matches` was built against.
    @ObservationIgnored private(set) var matchedServerIDs: [String] = []
    /// The accounts (roster order) the list was read from.
    @ObservationIgnored private(set) var loadedAccountIDs: [String] = []
    /// `guid` → the accounts whose list holds it, in roster order: where a
    /// removal goes.
    @ObservationIgnored private(set) var listAccounts: [String: [String]] = [:]
    /// `guid` → the account a bookmark for a server title is written to (the
    /// account of the title's server), noted when its entry is built.
    @ObservationIgnored var itemAccounts: [String: String] = [:]
    @ObservationIgnored var loadTask: Task<Void, Never>?
    /// The servers `loadTask` matches against.
    @ObservationIgnored var loadingServerIDs: [String] = []
    /// `"<serverID>|<guid>"` → when that server last said it does not have
    /// the title. Hits are never cached: they are re-read for their progress.
    @ObservationIgnored var missCheckedAt: [String: Date] = [:]
    /// Bumped by every load, edit and `reset`: an answer from before is
    /// dropped instead of undoing what came after it.
    @ObservationIgnored private(set) var generation = 0

    var isLoaded: Bool { state == .loaded }

    /// Watchlist membership by `guid`; nil while it is not known, which hides
    /// the bookmark rather than showing a guess.
    func contains(guid: String?) -> Bool? {
        guard isLoaded, let guid else { return nil }
        return entries.contains { $0.guid == guid }
    }

    func match(for entry: WatchlistEntry) -> MediaItem? {
        matches[entry.guid]
    }

    /// The entries `accountID`'s list held at the last load or edit, in order.
    func entries(ofAccount accountID: String) -> [WatchlistEntry] {
        entries.filter { listAccounts[$0.guid]?.contains(accountID) == true }
    }

    func isFresh(
        profileID: String?,
        serverIDs: [String],
        accountIDs: [String],
        maxAge: TimeInterval
    ) -> Bool {
        guard isLoaded, self.profileID == profileID, matchedServerIDs == serverIDs,
              loadedAccountIDs == accountIDs,
              let loadedAt else { return false }
        return Date().timeIntervalSince(loadedAt) < maxAge
    }

    // MARK: - Loading (MediaService+Watchlist)

    func beginLoad(profileID: String?) -> Int {
        generation += 1
        if self.profileID != profileID {
            entries = []
            matches = [:]
            homeHubs = nil
            state = .idle
            loadedAt = nil
            missCheckedAt = [:]
            listAccounts = [:]
            itemAccounts = [:]
        }
        self.profileID = profileID
        if state != .loaded {
            state = .loading
        }
        return generation
    }

    /// - Parameter listAccounts: `guid` → the accounts whose list holds it.
    func commit(
        entries: [WatchlistEntry],
        listAccounts: [String: [String]],
        matches: [String: MediaItem],
        homeHubs: [HomeLayoutHub]?,
        serverIDs: [String],
        accountIDs: [String],
        generation expected: Int
    ) {
        guard expected == generation else { return }
        self.entries = entries
        self.listAccounts = listAccounts
        self.matches = matches
        self.homeHubs = homeHubs
        matchedServerIDs = serverIDs
        loadedAccountIDs = accountIDs
        loadedAt = Date()
        state = .loaded
    }

    func fail(generation expected: Int) {
        guard expected == generation else { return }
        // Plex being down for a moment must not take away a list that was
        // already on screen; only a list never read stays hidden.
        if state != .loaded {
            state = .unavailable
        }
    }

    func reset() {
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        entries = []
        matches = [:]
        homeHubs = nil
        state = .idle
        loadedAt = nil
        profileID = nil
        matchedServerIDs = []
        loadedAccountIDs = []
        listAccounts = [:]
        itemAccounts = [:]
        missCheckedAt = [:]
    }

    // MARK: - Edits

    struct Snapshot {
        fileprivate let entries: [WatchlistEntry]
        fileprivate let matches: [String: MediaItem]
        fileprivate let listAccounts: [String: [String]]
    }

    /// Applies an add or remove before the account's service confirms it.
    /// Returns what to restore if it fails. Newest first, like Plex lists it.
    /// - Parameter accountIDs: the accounts written to: the one an add goes
    ///   to, every account a removal takes it off.
    func apply(
        watchlisted: Bool,
        entry: WatchlistEntry,
        match: MediaItem?,
        accountIDs: [String]
    ) -> Snapshot {
        let snapshot = Snapshot(entries: entries, matches: matches, listAccounts: listAccounts)
        generation += 1
        entries.removeAll { $0.guid == entry.guid }
        if watchlisted {
            entries.insert(entry, at: 0)
            listAccounts[entry.guid] = accountIDs
            if let match {
                matches[entry.guid] = match
            }
        } else {
            listAccounts[entry.guid] = nil
        }
        return snapshot
    }

    func restore(_ snapshot: Snapshot) {
        generation += 1
        entries = snapshot.entries
        matches = snapshot.matches
        listAccounts = snapshot.listAccounts
    }
}
