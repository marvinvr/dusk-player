import Foundation
import OSLog

/// The Plex account's session (`AccountSession`, docs/accounts/
/// equal-accounts-plan.md §4.3): its Plex Home machine. It resolves the
/// Home's members after launch and sign-in, restores a remembered member,
/// switches members, opens offline on a cached one, and keeps all of that,
/// with the account credential, under the account's keys (`PlexAccountKeys`).
///
/// The values live in the account's `PlexAccountState`, which the router and
/// the facets read for the active token; this type owns every transition and
/// its persistence. It reaches the pool only through its host, at the points
/// the machine decides: before a new member's token replaces the old one,
/// when a member opens offline without signing in, and for the escape hatch.
///
/// One per `PlexAccountProvider` (`plexSession`), alive while signed out too.
/// A Plex account that does not drive runs the same machine in the
/// background (the connect pass bootstraps it), on the member chosen when it
/// was added (`adoptMember`).
@MainActor
final class PlexAccountSession: AccountSession {
    /// The account's values. Shared with the provider, its router and facets.
    let values: PlexAccountState
    let storage: AccountStorage
    let keys: PlexAccountKeys
    /// The account whose plex.tv requests this session sends. Set by the
    /// provider when it is built.
    weak var account: PlexAccountProvider?
    private weak var host: (any AccountSessionHost)?

    init(values: PlexAccountState, storage: AccountStorage, keys: PlexAccountKeys) {
        self.values = values
        self.storage = storage
        self.keys = keys
    }

    func attach(host: any AccountSessionHost) {
        self.host = host
    }

    private var profilesProvider: PlexProfiles {
        get throws {
            guard let account else { throw MediaServiceError.notAuthenticated }
            return account.plexProfiles
        }
    }

    // MARK: - State

    var state: AccountSessionState {
        if values.credentialRevoked { return .needsSignIn }
        if !values.homeBootstrapCompleted { return .bootstrapping }
        if values.needsHomeUserSelection { return .needsProfile }
        return .ready
    }

    var isSignedIn: Bool { values.primaryAccountToken != nil }

    // MARK: - Identity

    /// The owner's plex.tv uuid, learned by the Home bootstrap, else as the
    /// last bootstrap (or the sign-in) recorded it (`PlexAccountIdentity`).
    var accountIdentity: String? { values.accountUUID ?? storedIdentity?.uuid }

    /// Who the account is, as last recorded (`PlexAccountKeys.identity`):
    /// its row offline and the duplicate check. Written only online.
    /// Read once (`activeProfileID` reads it through the driving key on
    /// every view update), then kept in step with every write.
    var storedIdentity: PlexAccountIdentityRecord? {
        if let cachedIdentity { return cachedIdentity }
        let record = storage.defaults.data(forKey: keys.identity)
            .flatMap { try? JSONDecoder().decode(PlexAccountIdentityRecord.self, from: $0) }
        cachedIdentity = .some(record)
        return record
    }

    /// `storedIdentity` as last read or written; nil until read.
    private var cachedIdentity: PlexAccountIdentityRecord??

    /// Asks plex.tv who the account is when it is not known yet, and records
    /// it.
    func resolveAccountIdentity() async -> String? {
        if let accountIdentity { return accountIdentity }
        guard let token = values.primaryAccountToken,
              let profiles = try? profilesProvider,
              let user = try? await profiles.fetchPrimaryAccountIdentity(primaryToken: token),
              let uuid = user.uuid?.nilIfEmpty else { return nil }
        recordIdentity(PlexAccountIdentityRecord(
            uuid: uuid,
            name: user.title?.nilIfEmpty ?? user.friendlyName?.nilIfEmpty ?? user.username?.nilIfEmpty,
            thumb: user.thumb?.nilIfEmpty
        ))
        return uuid
    }

    /// Records who the account is. Writes only when it changed.
    func recordIdentity(_ record: PlexAccountIdentityRecord) {
        guard record.uuid.nilIfEmpty != nil, record != storedIdentity,
              let data = try? JSONEncoder().encode(record) else { return }
        storage.defaults.set(data, forKey: keys.identity)
        cachedIdentity = .some(record)
    }

    /// The active user's id is its scope string: the Home member's stable id,
    /// else the account's uuid.
    var activeUserID: String? { derivedScopeID }

    var derivedScopeID: String? {
        if values.needsHomeUserSelection, values.activeHomeUser == nil {
            return nil
        }
        return values.activeHomeUser?.stableProfileID
            ?? values.currentUser?.uuid?.nilIfEmpty
            ?? (values.activeAccountToken == values.primaryAccountToken ? values.primaryProfileID : nil)
    }

    var ownerScopeID: String? { values.primaryProfileID }

    var adoptsLegacyProfileData: Bool {
        values.homeBootstrapCompleted
            && values.primaryProfileID != nil
            && values.activeAccountToken == values.primaryAccountToken
            && (values.activeHomeUser == nil || values.activeHomeUser?.stableProfileID == values.primaryProfileID)
    }

    var hasOnlineAccount: Bool { true }

    // MARK: - Launch

    /// Loads the account's credentials and remembered Home member from the
    /// account's keys, as the previous launch left them. Runs once, when the
    /// service is built, before anything reads the values.
    ///
    /// - Parameter readsStoredSignIn: false only for `-DuskScreenshotSignedOut`,
    ///   which must never touch a real sign-in.
    func restore(readsStoredSignIn: Bool) {
        if readsStoredSignIn, let token = storage.secrets.load(key: keys.authToken)
            .flatMap({ String(data: $0, encoding: .utf8) }) {
            values.primaryAccountToken = token.nilIfEmpty
        }
        #if DEBUG
        // Screenshot mode signs in to the mock server's demo account and never
        // touches a real Plex sign-in stored in the Keychain. With
        // `-DuskScreenshotJellyfin` it starts signed in to Jellyfin instead,
        // or beside it with `-DuskScreenshotJellyfinBesidePlex`.
        // Only the first Plex account: screenshot mode has one.
        if ScreenshotMode.isActive,
           ScreenshotMode.jellyfinBaseURL == nil || ScreenshotMode.keepsPlexBesideJellyfin,
           keys.usesLegacyNames {
            values.primaryAccountToken = ScreenshotMode.accountToken
        }
        #endif

        if let profileData = storage.defaults.data(forKey: keys.activeHomeUserData),
           let profile = try? JSONDecoder().decode(PlexHomeUser.self, from: profileData) {
            values.activeHomeUser = profile
        }

        let shouldAutomaticallySignIn: Bool
        if storage.defaults.object(forKey: keys.automaticHomeSignIn) == nil {
            shouldAutomaticallySignIn = true
        } else {
            shouldAutomaticallySignIn = storage.defaults.bool(forKey: keys.automaticHomeSignIn)
        }
        values.automaticHomeSignIn = shouldAutomaticallySignIn
        // Every launch writes the choice back and, when it is off, drops the
        // remembered member token, as every later change of it does.
        persistAutomaticSignIn()

        values.primaryProfileID = storage.defaults
            .string(forKey: keys.primaryProfileID)?
            .nilIfEmpty

        if readsStoredSignIn,
           shouldAutomaticallySignIn,
           values.activeHomeUser != nil,
           let data = storage.secrets.load(key: keys.activeHomeUserToken),
           let token = String(data: data, encoding: .utf8)?.nilIfEmpty {
            values.activeAccountToken = token
            values.hasRememberedHomeUserToken = true
        } else {
            values.activeAccountToken = values.primaryAccountToken
        }
    }

    // MARK: - Bootstrap

    /// Resolves the account's Plex Home and restores an automatically
    /// signed-in member when possible.
    ///
    /// Existing installations get one compatibility escape hatch: if their
    /// first Home lookup after upgrading fails transiently, a previously
    /// connected legacy session remains usable for that launch. Once a Home
    /// lookup succeeds, known multi-user accounts require an online selection
    /// or their remembered automatic-sign-in credential. iOS may resume that
    /// cached identity offline, leaving online validation pending.
    func bootstrap() async throws {
        guard let primaryAccountToken = values.primaryAccountToken else {
            throw MediaServiceError.notAuthenticated
        }

        do {
            let profiles = try profilesProvider
            async let fetchedUsers = profiles.fetchHomeUsers(primaryToken: primaryAccountToken)
            async let fetchedPrimaryUser = profiles.fetchPrimaryAccountIdentity(primaryToken: primaryAccountToken)

            let users = try await fetchedUsers
            let primaryUser = try await fetchedPrimaryUser
            updatePrimaryProfileIdentity(from: primaryUser, homeUsers: users)
            values.homeUsers = users

            if users.count <= 1 {
                activatePrimaryAccount(homeUser: users.first)
                markHomeBootstrapCompleted()
                return
            }

            if values.automaticHomeSignIn,
               let restoredUser = restoredHomeUser(in: users),
               values.hasRememberedHomeUserToken,
               let activeAccountToken = values.activeAccountToken {
                if try await profiles.validateRestoredHomeSession(
                    user: restoredUser,
                    token: activeAccountToken
                ) {
                    values.activeHomeUser = restoredUser
                    values.homeSelectionRequested = false
                    persistActiveHomeUser(restoredUser)
                    markHomeBootstrapCompleted()
                    return
                }
            }

            // An old server token may have owner-level access. Do not let it
            // survive the moment we learn this is a multi-user Home.
            host?.accountUserWillChange()
            values.activeAccountToken = primaryAccountToken
            values.activeHomeUser = nil
            values.currentUser = nil
            values.homeSelectionRequested = true
            values.hasRememberedHomeUserToken = false
            storage.secrets.delete(key: keys.activeHomeUserToken)
            markHomeBootstrapCompleted()
        } catch {
            guard !Task.isCancelled else { throw error }
            // Connectivity is not an authentication failure. Keep the remembered
            // profile available for its local downloads, without recording an
            // online validation or completing the Home migration.
            if OfflineFallback.permitsCachedSession(after: error),
               restoreOffline() {
                return
            }
            if values.isUsingOfflineHomeSession {
                values.isUsingOfflineHomeSession = false
                values.homeBootstrapCompleted = false
                noteRevokedCredential(after: error)
                throw error
            }
            let migrationCompleted = storage.defaults.bool(forKey: keys.homeMigrationCompleted)
            if !migrationCompleted, host?.hasServerSession == true {
                // Preserve the pre-Home behavior for one offline/transient
                // upgraded launch. We intentionally do not mark migration as
                // complete, so the next launch checks again.
                values.activeAccountToken = primaryAccountToken
                values.homeBootstrapCompleted = true
                values.homeSelectionRequested = false
                plexAuthLogger.notice(
                    "Plex Home bootstrap unavailable; preserving legacy session until the next launch"
                )
                return
            }
            noteRevokedCredential(after: error)
            throw error
        }
    }

    /// plex.tv answered 401 for the account credential: the account needs a
    /// new sign-in (plan §4.3). Its server sessions go first; beside another
    /// account the app stays up, alone it shows the recovery screen. Nothing
    /// is removed.
    private func noteRevokedCredential(after error: any Error) {
        guard case MediaServiceError.unauthorized = error, !values.credentialRevoked else { return }
        values.credentialRevoked = true
        plexAuthLogger.notice("plex.tv refused the account credential; the account needs a new sign-in")
        host?.accountUserWillChange()
    }

    /// Used immediately when NWPathMonitor reports no route, and after a
    /// transport failure during bootstrap. No profile or token is synthesized.
    ///
    /// A profile that may sign in by itself resumes as before. One that may
    /// not (automatic sign-in off, a Home member that was not remembered) and
    /// has no PIN opens local-only: its downloads play, and the connection
    /// coordinator keeps every server away until plex.tv answers again.
    @discardableResult
    func restoreOffline() -> Bool {
        guard DownloadsFeature.isVisible, isSignedIn, !values.homeSelectionRequested else { return false }
        let homeProfileID = values.activeHomeUser?.stableProfileID
        let canSignIn = OfflineFallback.canRestoreProfile(
            automaticSignIn: values.automaticHomeSignIn,
            primaryProfileID: values.primaryProfileID,
            homeProfileID: homeProfileID,
            hasRememberedToken: values.hasRememberedHomeUserToken && values.activeAccountToken != nil
        )
        guard canSignIn || OfflineFallback.canOpenLocalDownloads(
            primaryProfileID: values.primaryProfileID,
            homeProfileID: homeProfileID,
            homeProfileIsProtected: values.activeHomeUser?.isProtected == true
        ) else { return false }

        if !canSignIn {
            // Launch already seeded the pool with last launch's sessions; a
            // profile that has not signed in must not use them. Their stored
            // tokens stay for the next online launch.
            host?.accountOpensLocalOnly()
            if let homeProfileID, homeProfileID != values.primaryProfileID {
                // A member without its remembered token: the owner's token,
                // which a cold launch loads in its place, must not act for it.
                values.activeAccountToken = nil
            }
        }
        values.isUsingOfflineHomeSession = true
        values.offlineSessionIsLocalOnly = !canSignIn
        values.homeBootstrapCompleted = true
        values.homeSelectionRequested = false
        return true
    }

    var isUsingOfflineSession: Bool { values.isUsingOfflineHomeSession }

    var offlineSessionIsLocalOnly: Bool { values.offlineSessionIsLocalOnly }

    // MARK: - Users

    var profilesTitle: String { "Plex Home" }

    var profiles: [Profile] { values.homeUsers.map(\.profile) }

    var activeUser: Profile? { values.activeHomeUser?.profile }

    var canSwitchProfiles: Bool { values.hasPlexHome }

    var profileSecret: ProfileSecretKind { .pin }

    func switchProfile(_ profile: Profile, secret: String?, remember: Bool) async throws {
        guard let user = try profilesProvider.homeUser(for: profile) else {
            throw MediaServiceError.homeUserUnavailable
        }
        try await switchHomeUser(user, pin: secret, remember: remember)
    }

    /// Switches the active Plex identity. The PIN is sent only in this request
    /// and is never written to Keychain, UserDefaults, logs, or a model.
    private func switchHomeUser(
        _ user: PlexHomeUser,
        pin: String?,
        remember: Bool
    ) async throws {
        guard values.homeUsers.contains(where: { $0.id == user.id }) else {
            throw MediaServiceError.homeUserUnavailable
        }
        guard let primaryAccountToken = values.primaryAccountToken else {
            throw MediaServiceError.notAuthenticated
        }

        let normalizedPIN = pin?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
        if user.isProtected, normalizedPIN == nil {
            throw MediaServiceError.homePINRequired
        }

        let switchedToken = try await profilesProvider.switchToken(
            for: user,
            pin: normalizedPIN,
            primaryToken: primaryAccountToken
        )

        // Commit only after the switch succeeds, so a wrong PIN leaves the
        // existing playback/session state intact.
        values.isUsingOfflineHomeSession = false
        host?.accountUserWillChange()
        values.activeAccountToken = switchedToken
        values.activeHomeUser = user
        values.currentUser = nil
        values.authTokenUpdatedAt = Date()
        values.homeSelectionRequested = false
        values.automaticHomeSignIn = remember
        persistAutomaticSignIn()
        persistActiveHomeUser(user)

        if remember {
            values.hasRememberedHomeUserToken = true
            storage.secrets.save(key: keys.activeHomeUserToken, data: Data(switchedToken.utf8))
        } else {
            values.hasRememberedHomeUserToken = false
            storage.secrets.delete(key: keys.activeHomeUserToken)
        }
    }

    /// Makes the shared picker visible without signing out or discarding the
    /// current session. State is cleared only after another user successfully
    /// switches.
    func requestProfileSelection() {
        guard values.hasPlexHome else { return }
        values.homeSelectionRequested = true
    }

    /// Lets a presented picker be dismissed when it was opened from Settings.
    /// Startup selection remains mandatory because it has no active Home user.
    func cancelProfileSelection() {
        guard values.activeHomeUser != nil else { return }
        values.homeSelectionRequested = false
    }

    var offersAutomaticSignIn: Bool { true }

    /// Every set persists the choice and the remembered member token.
    var automaticSignIn: Bool {
        get { values.automaticHomeSignIn }
        set {
            values.automaticHomeSignIn = newValue
            persistAutomaticSignIn()
        }
    }

    /// Persists `automaticHomeSignIn`: the choice itself, plus the active
    /// member's token while it is on (dropped while it is off).
    private func persistAutomaticSignIn() {
        let enabled = values.automaticHomeSignIn
        storage.defaults.set(enabled, forKey: keys.automaticHomeSignIn)

        guard enabled else {
            values.hasRememberedHomeUserToken = false
            storage.secrets.delete(key: keys.activeHomeUserToken)
            return
        }

        guard values.activeHomeUser != nil, let activeAccountToken = values.activeAccountToken else { return }
        values.hasRememberedHomeUserToken = true
        storage.secrets.save(key: keys.activeHomeUserToken, data: Data(activeAccountToken.utf8))
    }

    // MARK: - Servers

    var hasActiveCredential: Bool { !values.credentialRevoked && values.activeAccountToken?.nilIfEmpty != nil }

    var canDiscoverServers: Bool {
        !values.credentialRevoked && !values.needsHomeUserSelection && values.activeAccountToken != nil
    }

    /// plex.tv lists the account's servers.
    var accountServerID: String? { nil }

    /// The Home bootstrap reads the account; a connect pass has nothing to add.
    func refreshActiveUser() async throws {}

    func discoverServers() async throws -> [AccountServer] {
        guard let account else { throw MediaServiceError.notAuthenticated }
        do {
            return try await account.discoverServers()
        } catch {
            noteRevokedCredential(after: error)
            throw error
        }
    }

    /// The snapshots of every server the account connected; their tokens are
    /// stored per server (`ServerPool`).
    func storedServers() -> [AccountServer] {
        ServerPool.storedSnapshots()
    }

    // MARK: - Sign-in and sign-out

    /// Stores a credential from the sign-in flow. Another account's credential
    /// starts over: `replacingAccount` runs first (the facade forgets every
    /// server), then the Home state of the previous account goes.
    func signIn(token: String, replacingAccount: () -> Void) {
        let normalizedToken = token.nilIfEmpty
        if values.primaryAccountToken != normalizedToken {
            replacingAccount()
            values.currentUser = nil
            reset(clearPreference: true)
        }
        values.primaryAccountToken = normalizedToken
        values.activeAccountToken = normalizedToken
        values.authTokenUpdatedAt = Date()
        values.credentialRevoked = false

        plexAuthLogger.notice("Stored new Plex auth token and opened bootstrap retry window")

        saveCredential(values.primaryAccountToken)
    }

    /// Opens an account just added on the Plex Home member chosen in the
    /// add flow, with that member's token, remembered: an account that does
    /// not drive stays on this member (plan §4.3). Leaves what a successful
    /// Home bootstrap leaves, so the pre-Home escape hatch never applies to it.
    func adoptMember(_ member: PlexHomeUser, token: String) {
        guard let token = token.nilIfEmpty else { return }
        host?.accountUserWillChange()
        values.activeAccountToken = token
        values.activeHomeUser = member
        values.currentUser = nil
        values.homeSelectionRequested = false
        values.automaticHomeSignIn = true
        persistActiveHomeUser(member)
        persistAutomaticSignIn()
        storage.defaults.set(true, forKey: keys.homeMigrationCompleted)
    }

    /// An account added beside others: the Home machine is in place from its
    /// first sign-in, so the pre-Home escape hatch never applies to it.
    func markAddedAccount() {
        storage.defaults.set(true, forKey: keys.homeMigrationCompleted)
    }

    /// Plex sign-out is local: plex.tv has no session to end. Forgets the
    /// account credential and the Home state at once.
    func signOut() {
        clearCredential()
        reset(clearPreference: true)
        plexAuthLogger.notice("Cleared Plex auth token")
    }

    /// Stores (or, for nil, deletes) the account credential.
    private func saveCredential(_ token: String?) {
        if let token {
            storage.secrets.save(key: keys.authToken, data: Data(token.utf8))
        } else {
            storage.secrets.delete(key: keys.authToken)
        }
    }

    private func clearCredential() {
        values.primaryAccountToken = nil
        values.activeAccountToken = nil
        values.authTokenUpdatedAt = nil
        values.currentUser = nil
        storage.secrets.delete(key: keys.authToken)
    }

    private func reset(clearPreference: Bool) {
        values.credentialRevoked = false
        values.homeUsers = []
        values.activeHomeUser = nil
        values.primaryProfileID = nil
        values.accountUUID = nil
        values.homeBootstrapCompleted = false
        values.isUsingOfflineHomeSession = false
        values.homeSelectionRequested = false
        values.hasRememberedHomeUserToken = false
        storage.secrets.delete(key: keys.activeHomeUserToken)
        storage.defaults.removeObject(forKey: keys.activeHomeUserData)
        storage.defaults.removeObject(forKey: keys.homeMigrationCompleted)
        storage.defaults.removeObject(forKey: keys.primaryProfileID)
        storage.defaults.removeObject(forKey: keys.identity)
        cachedIdentity = .some(nil)
        if clearPreference {
            values.automaticHomeSignIn = true
            storage.defaults.removeObject(forKey: keys.automaticHomeSignIn)
        }
    }

    // MARK: - Home bootstrap steps

    private func updatePrimaryProfileIdentity(
        from account: PlexUser,
        homeUsers: [PlexHomeUser]
    ) {
        let matchingHomeUser: PlexHomeUser?
        if let uuid = account.uuid?.nilIfEmpty {
            matchingHomeUser = homeUsers.first { $0.uuid == uuid }
        } else {
            matchingHomeUser = homeUsers.first {
                $0.id == account.id
                    || ($0.username != nil && $0.username == account.username)
            }
        }

        let resolvedID = matchingHomeUser?.stableProfileID
            ?? account.uuid?.nilIfEmpty
            ?? "plex-account-\(account.id)"

        values.accountUUID = account.uuid?.nilIfEmpty
        values.primaryProfileID = resolvedID
        storage.defaults.set(resolvedID, forKey: keys.primaryProfileID)
        if let uuid = account.uuid?.nilIfEmpty {
            recordIdentity(PlexAccountIdentityRecord(
                uuid: uuid,
                name: account.title?.nilIfEmpty ?? account.friendlyName?.nilIfEmpty ?? account.username?.nilIfEmpty,
                thumb: account.thumb?.nilIfEmpty
            ))
        }
    }

    private func activatePrimaryAccount(homeUser: PlexHomeUser?) {
        values.activeAccountToken = values.primaryAccountToken
        values.activeHomeUser = homeUser
        values.currentUser = nil
        values.homeSelectionRequested = false
        storage.secrets.delete(key: keys.activeHomeUserToken)
        values.hasRememberedHomeUserToken = false

        if let homeUser {
            persistActiveHomeUser(homeUser)
            if values.primaryProfileID == nil {
                values.primaryProfileID = homeUser.stableProfileID
                storage.defaults.set(homeUser.stableProfileID, forKey: keys.primaryProfileID)
            }
        } else {
            storage.defaults.removeObject(forKey: keys.activeHomeUserData)
        }
    }

    private func restoredHomeUser(in users: [PlexHomeUser]) -> PlexHomeUser? {
        guard let activeHomeUser = values.activeHomeUser else { return nil }
        return users.first {
            $0.stableProfileID == activeHomeUser.stableProfileID
                || $0.id == activeHomeUser.id
        }
    }

    private func persistActiveHomeUser(_ user: PlexHomeUser) {
        if let data = try? JSONEncoder().encode(user) {
            storage.defaults.set(data, forKey: keys.activeHomeUserData)
        }
    }

    private func markHomeBootstrapCompleted() {
        values.isUsingOfflineHomeSession = false
        values.homeBootstrapCompleted = true
        storage.defaults.set(true, forKey: keys.homeMigrationCompleted)
    }
}

/// Who a Plex account is (`PlexAccountKeys.identity`,
/// `PlexAccountIdentity.<accountID>`): its row while offline and the
/// duplicate check. Persisted: the field names never change.
struct PlexAccountIdentityRecord: Codable, Sendable, Hashable {
    /// The plex.tv account uuid: the roster identity.
    let uuid: String
    let name: String?
    let thumb: String?
}
