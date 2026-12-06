import Foundation
import OSLog

/// Every signed-in account's watchlist, merged into one list (plan §4.3),
/// each routed to its account's `WatchlistProviding`
/// (docs/jellyfin/04-architecture.md §17; Plex: plex.tv Discover, Jellyfin:
/// the user's favourites). A title the list names by guid is matched to a
/// copy on a connected server by asking each server for that guid; a title
/// the list already names on its server (`WatchlistEntry.serverItem`) is
/// its own copy. A bookmark is written to the account of the title's server;
/// a removal goes to every account whose list holds the title.
///
/// Everything here degrades to "no Watchlist": a failure is logged by outcome
/// only and never surfaces on Home.
extension MediaService {
    /// The accounts with a watchlist and a credential to read it with, in
    /// roster order. With one account this is that account alone, as before.
    var watchlistAccounts: [any MediaAccountProvider] {
        signedInAccounts.filter { $0.watchlist != nil && $0.session.hasActiveCredential }
    }

    /// The account a title on `serverID` is bookmarked to: the server's
    /// account, when it keeps a watchlist. With one account, that account.
    private func watchlistAccount(forServer serverID: String?) -> (any MediaAccountProvider)? {
        let accounts = watchlistAccounts
        guard signedInAccounts.count > 1, let serverID = serverID?.nilIfEmpty else {
            return accounts.first
        }
        let owner = owningAccount(forServer: serverID)
        return accounts.first { $0 === owner }
    }

    private func watchlistAccount(id: String) -> (any MediaAccountProvider)? {
        watchlistAccounts.first { $0.account.id == id }
    }

    /// How long a loaded list is reused when Home reloads.
    private static let watchlistMaxAge: TimeInterval = 120
    /// How long "this title is not on that server" is believed before asking
    /// again. A hit is re-read every load so its progress stays current.
    private static let watchlistMissMaxAge: TimeInterval = 30 * 60
    private static let watchlistMatchConcurrency = 4

    // MARK: - Load

    /// Loads the lists, Plex's Home layout and the server matches. Joins a
    /// load already running; reuses a recent one unless `force`.
    func loadWatchlist(force: Bool = false) async {
        let accounts = watchlistAccounts
        guard !accounts.isEmpty, let profileID = activeProfileID else { return }
        let serverIDs = mergeServerIDs
        let accountIDs = accounts.map(\.account.id)
        if !force, watchlist.isFresh(
            profileID: profileID,
            serverIDs: serverIDs,
            accountIDs: accountIDs,
            maxAge: Self.watchlistMaxAge
        ) {
            return
        }
        // Join a load already running for the same servers. One started
        // before a server connected cannot match against it, so a load for a
        // different server set replaces it.
        if !force, let running = watchlist.loadTask, watchlist.loadingServerIDs == serverIDs {
            await running.value
            return
        }

        watchlist.loadTask?.cancel()
        let generation = watchlist.beginLoad(profileID: profileID)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performWatchlistLoad(accounts: accounts, serverIDs: serverIDs, generation: generation)
        }
        watchlist.loadTask = task
        watchlist.loadingServerIDs = serverIDs
        await task.value
        if watchlist.loadTask == task {
            watchlist.loadTask = nil
        }
    }

    private func performWatchlistLoad(
        accounts: [any MediaAccountProvider],
        serverIDs: [String],
        generation: Int
    ) async {
        // Every account's list and Home layout at once.
        let reads = accounts.map { account -> Task<WatchlistRead, Never>? in
            guard let provider = account.watchlist else { return nil }
            return Task { @MainActor in
                async let layout = provider.homeLayout()
                do {
                    let entries = try await provider.entries()
                    return WatchlistRead(entries: .success(entries), layout: await layout)
                } catch {
                    return WatchlistRead(entries: .failure(error), layout: await layout)
                }
            }
        }
        var results: [WatchlistRead?] = []
        for read in reads {
            results.append(await read?.value)
        }

        // Roster order, each title once (the earlier account's entry). An
        // account whose read failed keeps what it listed before, so one
        // account being down for a moment takes nothing off the row.
        var entries: [WatchlistEntry] = []
        var listAccounts: [String: [String]] = [:]
        var anyRead = false
        for (index, account) in accounts.enumerated() {
            let id = account.account.id
            let accountEntries: [WatchlistEntry]
            switch results[index]?.entries {
            case .success(let read)?:
                anyRead = true
                accountEntries = read
            case .failure(let error)?:
                logWatchlistFailure("list", error: error)
                accountEntries = watchlist.entries(ofAccount: id)
            case nil:
                accountEntries = []
            }
            for entry in accountEntries {
                if listAccounts[entry.guid] == nil {
                    entries.append(entry)
                }
                listAccounts[entry.guid, default: []].append(id)
            }
        }
        guard anyRead else {
            watchlist.fail(generation: generation)
            return
        }

        let matches = await matchWatchlist(entries, serverIDs: serverIDs)
        let layout = results.lazy.compactMap { $0?.layout }.first
        guard !Task.isCancelled else { return }
        watchlist.commit(
            entries: entries,
            listAccounts: listAccounts,
            matches: matches,
            homeHubs: layout,
            serverIDs: serverIDs,
            accountIDs: accounts.map(\.account.id),
            generation: generation
        )
        watchlistLogger.notice(
            "Watchlist: \(entries.count, privacy: .public) titles, \(matches.count, privacy: .public) on a server"
        )
    }

    // MARK: - Server matching

    /// Each entry's copy on the highest-priority connected server, skipping
    /// libraries hidden on the account. Per-title lookups only: a full guid
    /// index of a 60k library is never built.
    private func matchWatchlist(
        _ entries: [WatchlistEntry],
        serverIDs: [String]
    ) async -> [String: MediaItem] {
        guard !serverIDs.isEmpty, !entries.isEmpty else { return [:] }
        let hidden = await loadedHiddenLibraryFilter()
        let previous = watchlist.matches
        let now = Date()

        var jobs: [WatchlistMatchJob] = []
        for entry in entries where entry.serverItem == nil {
            for serverID in serverIDs {
                if let checked = watchlist.missCheckedAt["\(serverID)|\(entry.guid)"],
                   now.timeIntervalSince(checked) < Self.watchlistMissMaxAge {
                    continue
                }
                jobs.append(WatchlistMatchJob(guid: entry.guid, type: entry.type, serverID: serverID))
            }
        }

        let service = self
        var found: [String: [String: MediaItem]] = [:]
        var misses = Set<String>()
        var next = 0
        var completed = 0
        await withTaskGroup(of: WatchlistMatchResult.self) { group in
            while next < jobs.count || !group.isEmpty {
                while next < jobs.count, next < Self.watchlistMatchConcurrency + completed {
                    let job = jobs[next]
                    next += 1
                    group.addTask { await service.matchWatchlistJob(job, hidden: hidden) }
                }
                guard let result = await group.next() else { break }
                completed += 1
                let key = result.job.missKey
                if let item = result.item {
                    found[result.job.guid, default: [:]][result.job.serverID] = item
                    watchlist.missCheckedAt[key] = nil
                } else if !result.failed {
                    misses.insert(key)
                    watchlist.missCheckedAt[key] = now
                }
            }
        }

        var matches: [String: MediaItem] = [:]
        for entry in entries {
            if let item = entry.serverItem {
                if let serverID = item.serverID, serverIDs.contains(serverID), !hidden.hides(item) {
                    matches[entry.guid] = item
                }
                continue
            }
            if let item = serverIDs.lazy.compactMap({ found[entry.guid]?[$0] }).first {
                matches[entry.guid] = item
            } else if let item = previous[entry.guid], let serverID = item.serverID,
                      serverIDs.contains(serverID),
                      !misses.contains("\(serverID)|\(entry.guid)") {
                // A lookup that failed, or was not due, keeps the last answer
                // rather than flipping the card to "not on your servers".
                matches[entry.guid] = item
            }
        }
        return matches
    }

    private func matchWatchlistJob(_ job: WatchlistMatchJob, hidden: HiddenLibraryFilter) async -> WatchlistMatchResult {
        do {
            let items = try await serverItems(guid: job.guid, serverID: job.serverID)
            let item = items.first { $0.type == job.type && !hidden.hides($0) }
            return WatchlistMatchResult(job: job, item: item, failed: false)
        } catch {
            return WatchlistMatchResult(job: job, item: nil, failed: true)
        }
    }

    func serverItems(guid: String, serverID: String) async throws -> [MediaItem] {
        try await catalog(on: serverID).items(matching: ExternalIDs(uris: [guid]), kind: nil, title: nil, year: nil)
    }

    // MARK: - Entries

    /// The entry a server title is on the Watchlist as, built by the account
    /// of the title's server; nil when that account cannot list it (no
    /// bookmark).
    func watchlistEntry(for item: MediaItem) -> WatchlistEntry? {
        guard let account = watchlistAccount(forServer: item.serverID),
              let entry = account.watchlist?.entry(for: item) else { return nil }
        watchlist.itemAccounts[entry.guid] = account.account.id
        return entry
    }

    func watchlistEntry(for details: MediaDetails) -> WatchlistEntry? {
        guard let account = watchlistAccount(forServer: details.serverID),
              let entry = account.watchlist?.entry(for: details) else { return nil }
        watchlist.itemAccounts[entry.guid] = account.account.id
        return entry
    }

    /// Where an edit goes. A removal: every account whose list holds the
    /// title. An add: the account of the title's server (the one that built
    /// its entry), else the account that listed it before, else the first.
    private func watchlistAccounts(
        forEdit watchlisted: Bool,
        entry: WatchlistEntry,
        match: MediaItem?
    ) -> [any MediaAccountProvider] {
        let listed = (watchlist.listAccounts[entry.guid] ?? []).compactMap(watchlistAccount(id:))
        if !watchlisted, !listed.isEmpty {
            return listed
        }
        let serverID = match?.serverID ?? entry.serverItem?.serverID
        if let serverID, let account = watchlistAccount(forServer: serverID) {
            return [account]
        }
        if let id = watchlist.itemAccounts[entry.guid], let account = watchlistAccount(id: id) {
            return [account]
        }
        if let account = listed.first ?? watchlistAccounts.first {
            return [account]
        }
        return []
    }

    /// The account a title the list holds was read from, for its details.
    private func watchlistAccount(forItemID itemID: String) -> (any MediaAccountProvider)? {
        if let entry = watchlist.entries.first(where: { $0.itemID == itemID }),
           let id = watchlist.listAccounts[entry.guid]?.first,
           let account = watchlistAccount(id: id) {
            return account
        }
        return watchlistAccounts.first
    }

    // MARK: - Edits

    /// Adds or removes a title, optimistically: the store changes first and
    /// is restored if the account's service refuses. Throws that refusal for the caller's
    /// inline error.
    func setWatchlisted(_ watchlisted: Bool, entry: WatchlistEntry, match: MediaItem? = nil) async throws {
        let accounts = watchlistAccounts(forEdit: watchlisted, entry: entry, match: match)
        if !watchlisted, let id = accounts.first?.account.id {
            // Added back from the same page: to the account it came off.
            watchlist.itemAccounts[entry.guid] = watchlist.itemAccounts[entry.guid] ?? id
        }
        let snapshot = watchlist.apply(
            watchlisted: watchlisted,
            entry: entry,
            match: match,
            accountIDs: accounts.map(\.account.id)
        )
        do {
            guard !accounts.isEmpty else { throw MediaServiceError.notAuthenticated }
            for account in accounts {
                guard let provider = account.watchlist else { throw MediaServiceError.notAuthenticated }
                try await provider.setWatchlisted(watchlisted, entry: entry)
            }
        } catch {
            logWatchlistFailure(watchlisted ? "add" : "remove", error: error)
            watchlist.restore(snapshot)
            throw error
        }
        // Added from a detail page, which has no `MediaItem` to show: read the
        // list back so the Home card finds its server copy.
        if watchlisted, match == nil {
            Task { await loadWatchlist(force: true) }
        }
    }

    // MARK: - Details (titles not on a server)

    func getWatchlistMetadata(itemID: String) async throws -> WatchlistEntry? {
        guard let provider = watchlistAccount(forItemID: itemID)?.watchlist else {
            throw MediaServiceError.notAuthenticated
        }
        return try await provider.details(itemID: itemID)
    }

    func getWatchlistAvailabilities(itemID: String) async throws -> [WatchlistAvailability] {
        guard let provider = watchlistAccount(forItemID: itemID)?.watchlist else {
            throw MediaServiceError.notAuthenticated
        }
        return try await provider.availabilities(itemID: itemID)
    }

    /// Outcomes only: requests carry the account token.
    private func logWatchlistFailure(_ stage: String, error: any Error) {
        let outcome: String
        switch error as? MediaServiceError {
        case .httpError(let statusCode)?: outcome = "HTTP \(statusCode)"
        case .unauthorized?: outcome = "unauthorized"
        case .requestTimedOut?: outcome = "timed out"
        case .networkError?: outcome = "network error"
        case .decodingError?: outcome = "decoding error"
        default: outcome = error is CancellationError ? "cancelled" : "unavailable"
        }
        watchlistLogger.notice("Watchlist \(stage, privacy: .public) failed: \(outcome, privacy: .public)")
    }
}

/// One account's list and Home layout.
private struct WatchlistRead: Sendable {
    let entries: Result<[WatchlistEntry], any Error>
    let layout: [HomeLayoutHub]?
}

private struct WatchlistMatchJob: Sendable {
    let guid: String
    let type: MediaKind
    let serverID: String

    var missKey: String { "\(serverID)|\(guid)" }
}

private struct WatchlistMatchResult: Sendable {
    let job: WatchlistMatchJob
    let item: MediaItem?
    let failed: Bool
}

let watchlistLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Dusk",
    category: "Watchlist"
)
