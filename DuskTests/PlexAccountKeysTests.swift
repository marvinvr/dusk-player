import Foundation
import Testing
@testable import Dusk

/// EA-00 (docs/accounts/equal-accounts-plan.md §4.2, §8.1): the names one Plex
/// account keeps its state under. The account `plex` must read and write the
/// 1.9 names byte for byte; any other account suffixes them. The literals
/// here are the contract: never edit them to make a test pass.
@Suite("Plex account keys")
struct PlexAccountKeysTests {
    @Test func theFirstAccountUsesTheSixLegacyNames() {
        let keys = PlexAccountKeys(accountID: "plex")
        #expect(keys.usesLegacyNames)
        #expect(keys.authToken == "PlexAuthToken")
        #expect(keys.activeHomeUserToken == "PlexActiveHomeUserToken")
        #expect(keys.activeHomeUserData == "PlexActiveHomeUserData")
        #expect(keys.automaticHomeSignIn == "PlexAutomaticallySignInHomeUser")
        #expect(keys.primaryProfileID == "PlexPrimaryProfileID")
        #expect(keys.homeMigrationCompleted == "PlexHomeMigrationCompleted")
        #expect(PlexAccountKeys.legacy == keys)
    }

    /// The provider still reads its own constants until EA-01/EA-03 move it
    /// onto `PlexAccountKeys`; the two must never drift apart.
    @Test func theLegacyNamesAreTheProvidersNames() {
        let keys = PlexAccountKeys.legacy
        #expect(keys.authToken == PlexAccountProvider.keychainTokenKey)
        #expect(keys.activeHomeUserToken == PlexAccountProvider.keychainActiveHomeTokenKey)
        #expect(keys.activeHomeUserData == PlexAccountProvider.defaultsActiveHomeUserDataKey)
        #expect(keys.automaticHomeSignIn == PlexAccountProvider.defaultsAutomaticHomeSignInKey)
        #expect(keys.primaryProfileID == PlexAccountProvider.defaultsPrimaryProfileIDKey)
        #expect(keys.homeMigrationCompleted == PlexAccountProvider.defaultsHomeMigrationCompletedKey)
    }

    @Test func anotherAccountSuffixesEveryName() {
        let keys = PlexAccountKeys(accountID: "plex-1a2b3c4d")
        #expect(!keys.usesLegacyNames)
        #expect(keys.authToken == "PlexAuthToken.plex-1a2b3c4d")
        #expect(keys.activeHomeUserToken == "PlexActiveHomeUserToken.plex-1a2b3c4d")
        #expect(keys.activeHomeUserData == "PlexActiveHomeUserData.plex-1a2b3c4d")
        #expect(keys.automaticHomeSignIn == "PlexAutomaticallySignInHomeUser.plex-1a2b3c4d")
        #expect(keys.primaryProfileID == "PlexPrimaryProfileID.plex-1a2b3c4d")
        #expect(keys.homeMigrationCompleted == "PlexHomeMigrationCompleted.plex-1a2b3c4d")
    }

    /// The identity record is new with the roster, so it is suffixed for
    /// `plex` too.
    @Test func theIdentityKeyAlwaysNamesTheAccount() {
        #expect(PlexAccountKeys(accountID: "plex").identity == "PlexAccountIdentity.plex")
        #expect(PlexAccountKeys(accountID: "plex-1a2b3c4d").identity == "PlexAccountIdentity.plex-1a2b3c4d")
    }

    @Test func theKeyListsCoverEveryName() {
        let keys = PlexAccountKeys(accountID: "plex")
        #expect(keys.keychainKeys == ["PlexAuthToken", "PlexActiveHomeUserToken"])
        #expect(keys.defaultsKeys == [
            "PlexActiveHomeUserData",
            "PlexAutomaticallySignInHomeUser",
            "PlexPrimaryProfileID",
            "PlexHomeMigrationCompleted",
            "PlexAccountIdentity.plex",
        ])
        let other = PlexAccountKeys(accountID: "plex-00ff00ff")
        #expect(Set(other.keychainKeys + other.defaultsKeys).isDisjoint(with: keys.keychainKeys + keys.defaultsKeys))
    }

    // MARK: Roster before the roster

    @Test func aStoredPlexTokenIsThePlexAccount() {
        let secrets = InMemorySecretStore(["PlexAuthToken": Data("token".utf8)])
        #expect(PlexAccountKeys.legacyRoster(secrets: secrets) == [
            AccountRosterEntry(id: "plex", kind: .plex, identity: nil),
        ])
        // A pure read.
        #expect(secrets.keys == ["PlexAuthToken"])
    }

    @Test func noTokenOrAnEmptyOneIsNoAccount() {
        #expect(PlexAccountKeys.legacyRoster(secrets: InMemorySecretStore()).isEmpty)
        let empty = InMemorySecretStore(["PlexAuthToken": Data()])
        #expect(PlexAccountKeys.legacyRoster(secrets: empty).isEmpty)
        // Another account's token, or a member token alone, is not the 1.9 sign-in.
        let other = InMemorySecretStore([
            "PlexAuthToken.plex-1a2b3c4d": Data("token".utf8),
            "PlexActiveHomeUserToken": Data("member".utf8),
        ])
        #expect(PlexAccountKeys.legacyRoster(secrets: other).isEmpty)
    }
}
