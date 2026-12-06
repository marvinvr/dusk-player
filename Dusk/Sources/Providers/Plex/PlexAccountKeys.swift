import Foundation

/// The Keychain and UserDefaults names one Plex account keeps its state under
/// (docs/accounts/equal-accounts-plan.md §4.2).
///
/// The account `plex` (the first Plex account, and every install from before
/// the roster) uses the legacy names unchanged: they hold existing users'
/// sign-in and are frozen (docs/jellyfin/04-architecture.md §19). Any other
/// Plex account (`plex-<8 hex>`) uses the same names with `.<accountID>`
/// appended. The identity record is new, so it carries the account id for
/// every account, `plex` included.
///
/// Not wired yet (EA-00): `PlexAccountProvider` still reads its own constants.
struct PlexAccountKeys: Sendable, Hashable {
    /// The account that keeps the legacy names.
    static let legacyAccountID = "plex"

    // The legacy names. Never change them.
    private static let authTokenName = "PlexAuthToken"
    private static let activeHomeUserTokenName = "PlexActiveHomeUserToken"
    private static let activeHomeUserDataName = "PlexActiveHomeUserData"
    private static let automaticHomeSignInName = "PlexAutomaticallySignInHomeUser"
    private static let primaryProfileIDName = "PlexPrimaryProfileID"
    private static let homeMigrationCompletedName = "PlexHomeMigrationCompleted"
    private static let identityPrefix = "PlexAccountIdentity"

    let accountID: String

    init(accountID: String) {
        self.accountID = accountID
    }

    /// The keys of the account every install from before the roster has.
    static let legacy = PlexAccountKeys(accountID: legacyAccountID)

    var usesLegacyNames: Bool { accountID == Self.legacyAccountID }

    // MARK: Keychain

    /// The plex.tv account token.
    var authToken: String { name(Self.authTokenName) }
    /// The remembered Plex Home member's token (automatic sign-in on).
    var activeHomeUserToken: String { name(Self.activeHomeUserTokenName) }

    // MARK: UserDefaults

    /// The active Plex Home member, JSON.
    var activeHomeUserData: String { name(Self.activeHomeUserDataName) }
    /// Whether the account opens on its remembered member.
    var automaticHomeSignIn: String { name(Self.automaticHomeSignInName) }
    /// The owner's storage scope.
    var primaryProfileID: String { name(Self.primaryProfileIDName) }
    /// The first online Plex Home lookup after the Home upgrade succeeded.
    var homeMigrationCompleted: String { name(Self.homeMigrationCompletedName) }
    /// Who the account is (uuid, name, avatar), for its row offline and the
    /// duplicate check. New with the roster: `PlexAccountIdentity.<accountID>`
    /// for every account.
    var identity: String { "\(Self.identityPrefix).\(accountID)" }

    /// Every Keychain item of the account.
    var keychainKeys: [String] { [authToken, activeHomeUserToken] }
    /// Every UserDefaults key of the account.
    var defaultsKeys: [String] {
        [activeHomeUserData, automaticHomeSignIn, primaryProfileID, homeMigrationCompleted, identity]
    }

    private func name(_ legacyName: String) -> String {
        usesLegacyNames ? legacyName : "\(legacyName).\(accountID)"
    }

    // MARK: Roster before the roster

    /// The roster of an install that never wrote `DuskAccounts.v1`: the
    /// `plex` account while its token is in the Keychain (every 1.9 sign-in),
    /// else nothing. A pure read; its identity is learned later.
    static func legacyRoster(secrets: any SecretStore) -> [AccountRosterEntry] {
        guard secrets.string(key: legacy.authToken) != nil else { return [] }
        return [AccountRosterEntry(id: legacyAccountID, kind: .plex)]
    }
}
