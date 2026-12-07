# Equal accounts: plan

Status: built. Written 2026-12-06 against `main` at `94b63c95`; EA-00..EA-09
merged to `main` the same day. Section 3 describes the code before the plan.

Goal: Plex and Jellyfin accounts are equal. Any mix, any order, several of
each. Today one account is "primary" and the rest are "linked" under it
(`docs/jellyfin/04-architecture.md` §7.3); this plan replaces that section.

Contents: [1 Scope](#1-scope) · [2 Decisions](#2-decisions-confirmed-by-marvin-2026-12-06) ·
[3 Today](#3-what-the-code-does-today) · [4 Target model](#4-target-model) ·
[5 UI](#5-ui) · [6 Invariants](#6-invariants) · [7 Packages](#7-work-packages) ·
[8 Test plan](#8-test-plan) · [9 Risks](#9-risks)

## 1. Scope

In:

- Accounts are peers. Add Server offers Plex and Jellyfin. Several Plex
  accounts and several Jellyfin servers can be signed in at once.
- The profile scope (`ProfileScope.id`, `activeProfileID`) is stored. It is no
  longer derived from a primary account.
- Switch User is driven by the first account in the list (the **driving
  account**). The other accounts stay on the user they signed in with. When
  the driving account is removed, the next account takes over.
- Sign-out per account, plus "sign out of everything".
- An install coming from 1.9.x keeps everything, with no migration step.

Out:

- Any new setting. Any change a single-Plex user can see.
- A migration path for data only 2.0 builds wrote (Jellyfin-first installs,
  linked accounts). It is dropped at first launch. It must not crash.

## 2. Decisions (confirmed by Marvin 2026-12-06)

All defaults confirmed except D3, which flipped to delete.

| # | Decision | Default | Blocks |
| --- | --- | --- | --- |
| D1 | Are accounts device-wide or per profile? | **Device-wide.** Every profile sees every account. Consequence: a restricted member of the driving account still sees the other accounts' libraries as the user those accounts are signed in with. | EA-02 |
| D2 | Driving account removed: what happens to the other stored profiles of that account? | **Kept on disk, unreachable**, and back when that account drives again. Nothing is deleted. | EA-02 |
| D3 | Account removed: what happens to downloads from its servers? | **Deleted.** Removing an account deletes the downloads from its servers; the confirmation dialog says so (with the count/size when known). Sign Out of Everything deletes all downloads the same way. Other accounts' downloads are untouched. | EA-08 (deletion), EA-05 (dialog copy) |
| D4 | Where is an account removed? | **Settings account section** (one row per account). Server Priority keeps Remove only on rows whose account is exactly that one server (Jellyfin), as today. | EA-05 |
| D5 | Single-value account preferences (language defaults) with several accounts | Read from the first account that offers them; written to every account that offers them. | EA-06 |

## 3. What the code does today

- **Two modes, not peers.** `MediaService.accountSession` is nil while a Plex
  token exists and the Jellyfin account otherwise. `activeProfileID`,
  `sessionState`, `connectAllServers`, `switchProfile`, `signOut` and about 40
  other places branch on it (`MediaService.swift`, `+Auth`, `+Servers`,
  `+Networking`, `+Watchlist`, `Providers/Plex/Facade/+Home`, `+History`,
  `+PlexAccount`).
- **Plex is a singleton.** `ProviderSetup.standard` builds one
  `PlexAccountProvider`; `MediaService.plexAccount` force-casts to it. Its Home
  state machine lives on the facade (`+Home`, `+Auth`), forwarded property by
  property in `+PlexAccount`. Its keys have no account in them: Keychain
  `PlexAuthToken`, `PlexActiveHomeUserToken`; defaults `PlexActiveHomeUserData`,
  `PlexAutomaticallySignInHomeUser`, `PlexPrimaryProfileID`,
  `PlexHomeMigrationCompleted`.
- **Primary is positional.** `AccountStore.primary` is `accounts.first`, with
  Plex registered first.
- **Linked accounts are Jellyfin only**: `AccountLinking`,
  `JellyfinLinkedAccounts.swift`, `LinkedAccountStore` (`LinkedAccounts.<scope>`),
  `MediaService+LinkedAccounts`, `SignInAddServerView`.
- **Sign-out is all or nothing** (`MediaService.signOut` → `unlinkAllAccounts`).
- **Account-level features read the primary account**: watchlist
  (`+Watchlist`), Seerr sign-in (`+SeerrAuth`), preferences (`+LibraryOrder`),
  watch history (Plex only), `accountProductName` in 19 files.
- **1.9 and main look alike on disk, not yet proven.** A scan of the account,
  server, IPTV, pin, track, Trakt and Seerr key names finds the same names in
  `origin/release/1.9` and `main`. Settings keys and the `downloads.json`
  shape were not compared. The G4 fixtures were recorded at `55a2ef6`; 1.9
  changed the offline restore in `PlexService+Home.swift` after that, and main
  carries the same change (`restoreOfflineHomeSession`). EA-T0 closes the gap:
  its first run installs **today's main** over 1.9, before any package, so
  differences that already exist are known.

## 4. Target model

### 4.1 Types

```text
AccountRoster            ordered [any MediaAccountProvider]; replaces AccountStore
  driver                 first account; drives Switch User and the session gate
MediaAccountProvider     one instance per signed-in account
  account                AccountDescriptor { id, kind, identity, userName, detail }
  session                AccountSession (never nil; Plex gets one too)
AccountSession           one protocol for both providers
  state                  bootstrapping | needsProfile | ready | needsSignIn
  bootstrap(), restoreOffline()
  profiles, activeUser, switchProfile(_:secret:remember:)
  offersAutomaticSignIn, automaticSignIn
  discoverServers(), storedServers()
  signOut()
ProfileStore             [StoredProfile { scopeID, driverKeys }]
  scopeID(for: driverKey)        find, else mint
  rebind(scopeID, to: driverKey) takeover
SignInResult             what a SignInFlow ends in; handed to roster.add(_:)
```

- `driverKey` = `<kind>:<account identity>:<user id>`. Account identity is the
  Plex account uuid or the Jellyfin server id, so it survives sign-out and
  sign-in.
- **Minting.** A new profile's `scopeID` is the driving user's `Profile.id`,
  computed by the code that computes it today (`PlexHomeUser.stableProfileID`,
  account uuid, `PlexPrimaryProfileID`; `jellyfin-<server>-<user>`). So every
  Plex user, seen or not yet seen since the update, gets the string 1.9 used.
- **Mint source.** The mint uses the whole fallback chain of today's
  `MediaService.activeProfileID` (Home member, else the signed-in user's uuid,
  else `PlexPrimaryProfileID`), not `ProfileProviding.current`, which is nil
  for an account without a Plex Home.
- **Before the key can be formed.** A 1.9 container holds no account identity
  (`PlexAccountIdentity` is new), so on an offline first launch there is no
  `driverKey`. Until one can be formed, `activeProfileID` is today's
  derivation, returned unstored. The profile is stored on the first online
  bootstrap, with that same string.
- **Scope is not a user id.** After a takeover the scope no longer equals the
  driving user's id. Code that means "which user" must ask the account.
- **Takeover.** When the driving account is removed, the active profile keeps
  its `scopeID` and gains the new driving user's key. If another stored
  profile held that key, the key moves; that profile is kept, unreachable.
- **Not cleared on sign-out.** Signing in again to the same account finds the
  same profile.

### 4.2 Storage

New keys, all additive. Nothing a 1.9 install wrote is rewritten or renamed.

| Key | Holds |
| --- | --- |
| defaults `DuskAccounts.v1` | the roster: `[{ id, kind, identity }]` in order. Absent with a `PlexAuthToken` in the Keychain = `[plex]`. |
| defaults `DuskProfiles.v1` | `[StoredProfile]` |
| defaults `PlexAccountIdentity.<accountID>` | uuid, name, avatar: account rows offline, duplicate check |
| `<LegacyPlexName>.<accountID>` | every Plex key in §3, for a Plex account other than `plex` |
| defaults `JellyfinAccounts.v2` | `[{ serverID, users: [JellyfinAccountRecord], activeUserID }]` |
| `PlexServerSnapshots` entries | optional `accountID` (absent = `plex`) |

- **Account ids.** The first Plex account is `plex` and uses the legacy key
  names unchanged. A further one is `plex-<8 hex>`; `plex` is reused when free.
  A Jellyfin account is `jellyfin-<serverID>` and holds that server's saved
  users.
- **Dropped at first launch** (2.0 only): defaults `JellyfinAccounts`,
  `JellyfinActiveAccountID`, `JellyfinLinkedAccounts`, `LinkedAccounts.<scope>`;
  Keychain `JellyfinLinkedAccessToken.<id>` and the tokens of the dropped
  records. `LibraryInterleave.<scope>` stays.
- **Scope-keyed stores are untouched**: `downloads.json` (`accountProfileID`),
  `playback-sync.json`, `IPTVSources.<scope>`, `PinnedHomePlaylists.v1.<scope>`,
  `ShowTrackPreferences.v1.…`, `TraktAccounts`, `SeerrSessions`.

### 4.3 What changes where

- **`MediaService`.**
  - `accounts: AccountRoster` replaces `accountProvider`, `plexAccount`,
    `accountSession`, `primaryAccount`, `linkingProviders`.
  - `activeProfileID` = `profileStore.scopeID(for:)` of the driving account's
    active user; nil while that session is not `ready`.
  - `sessionState` comes from the driving account's session alone. Another
    account that fails never gates the app; its servers show as needing
    sign-in.
  - Verbs: `addAccount(_:)`, `removeAccount(_:)`, `signOutOfEverything()`.
  - Gone: `MediaService+LinkedAccounts`, `LinkedAccountStore`, the forwarders
    in `+PlexAccount`.
- **An account that needs sign-in** (revoked token).
  - The only account: today's recovery screen, unchanged.
  - The driving account, with others present: the app stays up on the active
    profile (its key comes from the cached user). That account's servers show
    as not signed in; its Settings page offers **Sign In Again**. Switch User
    is unavailable until then. Nothing is removed automatically.
  - Any other account: the same, without the Switch User effect.
- **Connect pass (`+Servers`).** One pass over the roster, accounts in
  parallel: `discoverServers()`, and on a transport failure that account's
  stored snapshots. One account failing leaves the others connected.
  `ServerPool` records each session's account and gains `remove(accountID:)`.
- **Plex provider.** The Home state machine moves from the facade into
  `PlexAccountSession` (`Providers/Plex/`), one per account, with its own
  state, router and keys (`PlexAccountKeys(accountID:)`). `PlexClient` stays
  one per install. A Plex account that is not driving stays on the Home
  member chosen when it was added.
- **Jellyfin provider.** One account per server. Saved users and Switch User
  are as today when it drives; otherwise it stays on its active user. The
  linked records and `AccountLinking` go.
- **One server through two Plex accounts.** The account earlier in the roster
  owns the session and its token. When that account is removed, the next pass
  hands the server to the other account.
- **Sign-in.** Every flow ends in a `SignInResult`. `SignInView` (signed out)
  and Add Server share one host; only the completion differs.
- **Account-level features.**

| Feature | Rule |
| --- | --- |
| Watchlist | Each account's own. Home shows one merged row; a bookmark is written to the account of the item's server. |
| Seerr sign-in | The account that owns the Seerr server's media server (`SeerrPlexServerID`), else the first in the roster whose `seerrAuth.accepts(settings)`. |
| Watch history | Per server, where the server's provider offers it, filtered to the user of the account that brought the server (`historyUserIDs(forServers:)`). |
| Library order, hidden libraries | One route per account (`LinkedAccountPreferences` generalised). |
| Language defaults | D5. |
| Manage / Delete Plex Account | On that Plex account's row. |
| Product name in copy | The server's or account's own product; neutral wording when it is about Dusk as a whole. |
| Who's watching (launch, after a while away) | The driving account. |

## 5. UI

Native controls, the look of today's Settings and Server Priority. A single
account sees exactly today's screens.

- **Settings, account section.**
  - One account: unchanged ("Sign Out", "Sign out of Plex?"), plus **Add
    Account** above Sign Out (opens Add Server).
  - Several: one row per account (user name; "Plex" or "Jellyfin", plus
    " · server name" only when two rows would read the same). The row opens a page with Manage / Delete Plex Account (Plex only)
    and **Sign Out** (plus **Sign In Again** while the account needs it).
    Below the rows: **Add Account** (opens Add Server), then **Sign Out of
    Everything**.
  - Sign Out dialog: "Sign out of ‹account›?" (with " on ‹server›" when the
    row names its server) / "Its servers leave Dusk."
  - Everything dialog: "Sign out of everything?" / "Dusk forgets every account
    and returns to sign-in."
  - Removing the last account is signing out.
- **Profiles section** ("Plex Home" / "Users", Switch User, the automatic
  sign-in toggle): the driving account's, unchanged.
- **Server Priority.** Rows unchanged. Add Server opens the host with two
  rows, Plex and Jellyfin (also reached from Add Account). Remove per D4.
- **Add Server, Plex.** The same screens as sign-in (browser hand-off or code
  on iOS and macOS; code and QR on tvOS). An account with a Plex Home then
  shows the existing picker once, PIN included. An account already added is
  refused: "This account is already in Dusk."
- **Profile picker's Sign Out** (shown while a user must be chosen): signs out
  of the driving account.
- Platforms: `SettingsIOSView`, `SettingsTVView`, `MacSettingsView` (account
  pane), `MacCommands` (Sign Out… becomes Sign Out of Everything… with several
  accounts).

## 6. Invariants

Every package keeps these; each has a test in §8.

1. A 1.9 install never gets a scope string it did not have. While the old
   derivation cannot resolve (offline first launch, automatic sign-in off)
   nothing is stored.
2. A Home member with 1.9 data who has not been active since the update lands
   on their old string.
3. Round trip: sign out of everything, sign in to the same account, and the
   data is back. Also after a takeover.
4. Removing an account or signing out deletes no user data except that account's downloads (D3), and only after the dialog said so (D2, D3).
5. The in-place migrations keep working: `migrateLegacySingleServerState()`
   and the `PlexHomeMigrationCompleted` escape hatch.
6. No 1.9 persisted string changes (`04-architecture.md` §19 stays in force).
   2.0-only keys may be dropped; that is the one relaxed rule.
7. A single-Plex install issues the same requests and renders the same pixels
   (G2, G3, no re-record).
8. A container written by any 2.0 build launches without a crash.

## 7. Work packages

Ground rules: `docs/jellyfin/05-plan.md` §1 applies unchanged (one package =
one worktree = one branch, here `ea/<id>`; a package edits only its files;
`git commit -- <paths>`; `xcodegen generate` after adding files; coding agents
build, the verification agent tests). Sizes and **R** as defined there.

**Facade names that stay.** Feature code keeps calling these on
`MediaService`; they become neutral forwarders to the driving account's
session, so their callers (`DuskApp`, `PlaybackCoordinator`,
`SiriPlaybackService`, `DownloadManager`, `OfflinePlaybackSyncManager`,
Settings, `Mac/`) are not edited by the spine: `isAuthenticated`,
`sessionState`, `activeProfileID`, `profiles`, `activeProfile`,
`canSwitchProfiles`, `switchProfile`, `homeBootstrapCompleted`,
`needsHomeUserSelection`, `automaticHomeSignIn`, `primaryProfileID`,
`isUsingOfflineHomeSession`, `offlineSessionIsLocalOnly`. A package that
removes any other symbol greps its users first and lists every file.

```text
t0   EA-00 ∥ EA-T0
t1   EA-01 ∥ EA-07
t2   EA-02 ∥ EA-02J      (merge together)
t3   EA-03 ∥ EA-05 ∥ EA-06 ∥ EA-08 ∥ EA-T1  (EA-T1's Plex + Plex roster after EA-03)
t4   EA-04               (may start with EA-03, merges after it)
t5   EA-09, final verification
```

The spine EA-01 → EA-02 → EA-03 is sequential: all three rewrite
`MediaService+Auth`, `+Servers` and the Plex account files.

### EA-00 Contract and stores — M

- **Does.** Adds the §4.1 types next to the old ones, unwired: `AccountSession`
  (new shape), `AccountRoster`, `SignInResult`, `ProfileStore`,
  `AccountRosterStore`, `PlexAccountKeys`. Puts `KeychainHelper` behind a
  `SecretStore` seam with an in-memory implementation for tests (today the
  suites write the simulator's real Keychain). Adds the facade verbs
  (`addAccount`, `removeAccount`, `signOutOfEverything`, `accountRows`,
  `productName(forServer:)`) with interim bodies that map to today's behaviour,
  so UI packages compile against them.
- **Files.** New files in `Providers/Core/` and `MediaService/`;
  `MediaService/KeychainHelper.swift`; `MediaService+Auth.swift` (verbs only);
  new tests `ProfileStoreTests`,
  `AccountRosterStoreTests`, `PlexAccountKeysTests`.
- **Accept.**
  - `PlexAccountKeys("plex")` returns the six legacy names byte for byte.
  - `ProfileStore`: find, mint, rebind, key moves on conflict, survives a
    cleared roster.
  - No behaviour change: G1–G7 green.

### EA-T0 1.9 capture and upgrade rig — M (verification agent)

- **Does.** Builds `origin/release/1.9` (1.9.4) for the iPhone, iPad and Apple
  TV simulators and produces the upgrade inputs of §8.3: signed-in simulator
  clones, their "before" manifests and screenshots, and a secrets-stripped
  fixture set.
- **Files.** `scripts/upgrade19/` (scripts, README), `DuskTests/Fixtures/Upgrade19/`.
- **Accept.**
  - The five variants of §8.3 exist as clones and as fixtures.
  - A first run with today's main over each clone is recorded as the
    reference: what already differs before any package.
  - No token or credential in the repository.

### EA-01 Plex session off the facade — L, R

- **Does.** Moves the Plex Home state machine into `PlexAccountSession` and
  makes Jellyfin conform to the same new `AccountSession`. The facade reads
  one session; the `accountSession == nil` branches go. Still one Plex
  account; linked accounts untouched. **Behaviour-neutral.**
- **Files.** `Providers/Plex/Facade/MediaService+Home.swift`, `+PlexAccount.swift`,
  `+History.swift`; `Providers/Plex/PlexAccountProvider.swift`,
  `PlexProfiles.swift`, new `PlexAccountSession.swift`;
  `Providers/Jellyfin/Account/JellyfinAccountProvider.swift`;
  `MediaService.swift`, `+Auth`, `+Servers`, `+Networking`, `+Watchlist`
  (its session guard only); `App/ContentView.swift`, `ProfileReturnPrompt.swift`, `OfflineFallback.swift`,
  `ServerConnectionCoordinator.swift`.
- **Accept.**
  - G1–G7 green, nothing re-recorded.
  - Plex account state (`primaryAccountToken`, `activeAccountToken`,
    `activeHomeUser`, `homeUsers`) is named nowhere outside `Providers/`; the
    optional `accountSession` is gone; the facade names above forward.
  - `Upgrade19Tests` (§8.1) pass for all five variants.
  - Invariant 5 has tests.

### EA-02 Roster, stored scope, sign-out verbs — L, R

- **Does.** `AccountRoster` replaces `AccountStore` and the linked seam.
  `activeProfileID` goes through `ProfileStore`. The connect pass iterates the
  roster. Real `addAccount` / `removeAccount` / `signOutOfEverything` and the
  takeover. Drops the 2.0-only keys. Plex is still at most one account and
  only as the driving account.
- **Files.** `MediaService/AccountStore.swift` (removed), `MediaService.swift`,
  `+Auth`, `+Servers`, `+LinkedAccounts.swift` (removed),
  `LinkedAccountStore.swift` (removed), `ServerPool.swift`, `ServerSession.swift`,
  `Domain/AccountServer.swift`, `Providers/ProviderSetup.swift`,
  `Providers/Core/ProviderRegistry.swift`, `AccountLinking.swift` (removed),
  `Features/Settings/ServerPrioritySettingsViewModel.swift`,
  `Features/Account/SignInAddServerView.swift` (completion only, still
  Jellyfin), `+LibraryOrder.swift` and `LinkedAccountPreferences.swift` (routes
  come from the roster), `+SeerrAuth.swift` and `+Watchlist.swift`
  (`primaryAccount` becomes the driving account; EA-06 applies the final
  rules), `DuskTests/LinkedAccountsTests.swift` (rewritten as
  `AccountRosterTests`).
- **Audit.** Every use of `activeProfileID` that means "which user" rather
  than "which scope" (for example a Jellyfin record id) is listed in the
  package report and moved to the account.
- **Accept.**
  - Plex + Jellyfin, Jellyfin + Jellyfin and Jellyfin alone connect, restore
    on a cold launch and merge as before.
  - Remove the driving account: the app stays up, the next account drives,
    `activeProfileID` is unchanged, IPTV sources and pins are still there.
  - One account's discovery failing leaves the others connected.
  - A revoked token follows §4.3 "An account that needs sign-in": nothing is
    removed automatically, and a single-Plex install shows today's recovery
    screen.
  - Invariants 1–4 and 8 pass; G1–G7 green for a single-Plex install.

### EA-02J Jellyfin accounts as peers — M

- **Does.** One Jellyfin account per server on `JellyfinAccounts.v2`; the
  linked records, their keys and `AccountLinking` conformance go.
- **Files.** `Providers/Jellyfin/Account/JellyfinAccountProvider.swift`,
  `JellyfinAccountRecord.swift`, `JellyfinLinkedAccounts.swift` (removed),
  `JellyfinProfiles.swift`, `JellyfinAccountPreferences.swift`,
  `JellyfinProviderFactory.swift`, `Facade/MediaService+JellyfinSignIn.swift`,
  `DuskTests/JellyfinAccountTests.swift`.
- **Accept.**
  - Two servers restore as two accounts, each on its own user, token and
    `DeviceId`.
  - Switch User works when a Jellyfin account drives and is absent otherwise.
  - A container with the old Jellyfin keys starts signed out of Jellyfin, with
    the old keys gone.

### EA-03 Plex as any account — L, R

- **Does.** Several Plex accounts: per-account keys, state and router; the
  server provider built from its own account. A Plex account that is not
  driving: Home bootstrap in the background, pinned to the member chosen at
  add time, never the session gate. Duplicate account refused. Shared-server
  ownership rule.
- **Files.** `Providers/Plex/PlexAccountProvider.swift`, `PlexAccountSession.swift`,
  `PlexProviderFactory.swift`, `PlexServerRouter.swift`, `PlexSignInFlow.swift`,
  `Facade/MediaService+PlexFacets.swift`, `+PlexSignIn.swift`,
  `MediaService+Networking.swift`, `Providers/ProviderSetup.swift`.
- **Accept.**
  - Two Plex accounts restore on a cold launch; each server uses its own
    account's token.
  - Jellyfin first, Plex second: Plex servers connect; Switch User stays
    Jellyfin's.
  - A server both accounts reach appears once; removing the owner hands it to
    the other.
  - `plexAccount` and `PlexAccountProvider.accountID` no longer exist.
  - The account `plex` still reads and writes only the legacy key names.

### EA-04 Add Server host — M

- **Does.** `SignInAddServerView` shows the host with Plex and Jellyfin; the
  Plex flow in add mode; the one-time Home member pick, reusing
  `HomeUserPickerView` with its inputs passed in instead of read from `media`.
- **Files.** `Features/Account/SignInAddServerView.swift`, `SignInView.swift`,
  `SignInPlexFlowView.swift`, `HomeUserPickerView.swift`, `SignInCodeScreen.swift`.
- **Accept.**
  - Add Plex next to Jellyfin and next to Plex, on iOS, tvOS and macOS.
  - A Home account asks for the member once and never again; a wrong PIN
    shows the existing error.
  - Cancel at any step leaves no account and no stored credential.
  - The signed-out sign-in screen is pixel-identical (G3).

### EA-05 Settings: accounts and sign-out — M

- **Does.** §5: account rows and page, Sign Out of Everything, dialogs, Mac
  pane and menu command, Server Priority Remove per D4.
- **Files.** `Features/Settings/SettingsIOSView.swift`, `SettingsTVView.swift`,
  `SettingsContainer.swift`, `ServerPrioritySettingsView.swift`,
  `Mac/MacSettingsView.swift`, `MacCommands.swift`, `MacRootView.swift`,
  `App/ContentView.swift` (recovery screen and picker Sign Out, after EA-01).
- **Accept.**
  - One account: `settings` and `server-priority` match the parity baseline on
    iPhone, iPad and Apple TV.
  - Several accounts: each can be signed out alone; Sign Out of Everything
    returns to sign-in; an account that needs it offers Sign In Again.
  - tvOS: every row is reachable by focus; focus returns to a sensible row
    after a removal.

### EA-06 Account-level features — M

- **Does.** The rules table in §4.3.
- **Files.** `MediaService+Watchlist.swift`, `WatchlistStore.swift`,
  `+SeerrAuth.swift`, `SeerrService/SeerrService.swift`, `+LibraryOrder.swift`,
  `LinkedAccountPreferences.swift`, `Features/Home/HomeRecommendationEngine.swift`,
  `Features/Libraries/LibraryRecommendationEngine.swift`,
  `Features/Seerr/Seerr*ViewModel.swift`, `Features/Settings/AudioSubtitleSettingsView.swift`.
- **Accept.**
  - Plex second: the Plex watchlist is on Home and its bookmark works; a
    Jellyfin title bookmarks to Jellyfin.
  - Seerr signs in with the matching account wherever it sits in the roster.
  - A single-Plex install: G2 unchanged.

### EA-07 Product-name copy — S

- **Does.** Replaces `accountProductName` outside Settings with
  `productName(forServer:)` or neutral wording.
- **Files.** `Features/Detail/ActorDetailView.swift`, `LiveTV/LiveTVView.swift`,
  `Player/PlaybackCoordinator.swift`, `Search/SearchView.swift`,
  `Settings/HiddenLibrariesSettingsView.swift`, `LibraryOrderSettingsView.swift`,
  `LibraryOrderSettingsViewModel.swift`, `Shared/ServerAvailabilityViews.swift`,
  `Siri/SiriPlaybackService.swift`, `Downloads/DownloadManager.swift` (strings only).
- **Accept.** With only Plex signed in every string reads as today (G3). No
  message names the wrong product in a mixed roster.

### EA-08 Downloads and offline — M, R

- **Does.** Downloads with several accounts on iOS and macOS: a removed
  account's downloads are deleted (D3), queue and smart downloads go by each
  server's account, offline launch is decided by the driving account's
  session.
- **Files.** `Downloads/DownloadManager.swift`, `OfflinePlaybackSyncManager.swift`,
  `MediaService+Downloads.swift`, `App/OfflineFallback.swift`.
- **Accept.**
  - Remove an account: the downloads from its servers are deleted, files and
    records, after the dialog said so (D3); a server another account still
    holds keeps its downloads. Other accounts' downloads are untouched.
  - Offline launch with a mixed roster plays downloads of every account.
  - `OfflineFallbackTests` and the G4 tests are green and unchanged.

### EA-T1 Mixed-roster test rig — M (verification agent)

- **Does.** Screenshot mode accepts a roster
  (`-DuskScreenshotAccounts plex,jellyfin,plex`), each entry on its own mock
  (`parity_mock.py`, `scripts/jellyfin/mock_jellyfin.py`, a second Plex mock
  with a Plex Home and a PIN member). Adds the mixed screens to
  `scripts/parity` as a separate, new baseline.
- **Files.** `App/ScreenshotMode.swift`, `scripts/parity/`, `scripts/jellyfin/`.
  The rig signs in through the real stores and Keychain of its disposable
  simulator, not screenshot mode's in-memory sign-in, so a relaunch without
  the flag exercises the real restore.
- **Accept.**
  - One command launches each roster of §8.4 on each simulator.
  - Terminate and relaunch restores the same roster with the mocks still up.

### EA-09 Docs and cleanup — S

- **Does.** Rewrites `04-architecture.md` §7.3; updates `data-layer.md`,
  `ui-features.md`, `codebase-map.md`, `providers-plex.md`,
  `providers-jellyfin.md`, `05-plan.md` (J-13 superseded). Removes dead code
  and stale boundary allowlist entries.
- **Accept.** G7 green with a shorter allowlist. No doc says "primary
  account" or "linked account".

## 8. Test plan

Coding agents run compile-only builds (iOS and tvOS always, macOS when `Mac/`
or shared UI changed). Everything below is run by the verification agent on
the merged result, on simulators, with silent media.

### 8.1 Unit tests

| Suite | Covers |
| --- | --- |
| `ProfileStoreTests` | mint, find, rebind, key conflict, survives sign-out |
| `AccountRosterTests` | order, driver, add, remove, takeover, duplicate refused, one account failing |
| `PlexAccountKeysTests` | legacy names for `plex`; suffixed names otherwise |
| `Upgrade19Tests` | each 1.9 fixture: roster = `[plex]`, same scope string, same Home member, no key removed or changed, only the three new keys added |
| `UnseenMemberTests` | invariant 2: member B's 1.9 downloads and IPTV sources appear when B is chosen after the update |
| `RoundTripTests` | invariant 3, with and without a takeover |
| `Container20Tests` | invariant 8: Jellyfin-first container, Plex + linked Jellyfin container |
| `PlexSessionTests` | the moved Home machine: automatic sign-in on and off, remembered token rejected, offline restore, the migration escape hatch |
| `SharedServerTests` | ownership and hand-over between two Plex accounts |
| Existing | `LegacyContainerTests`, `RealLegacyContainerTests`, `PersistedGoldenStringTests`, `OfflineFallbackTests`, `ProviderContractTests`, `JellyfinAccountTests` stay green; only `LinkedAccountsTests` is rewritten |

### 8.2 Golden harness (`scripts/parity`)

- G1–G7 after every spine package, for a single-Plex install, with **no
  re-record**. G4 and G5 are the 1.9 data and string guards.
- New golden strings in `PersistedGoldenStringTests`: `DuskAccounts.v1`,
  `DuskProfiles.v1`, `JellyfinAccounts.v2`, `PlexAccountIdentity.`.
- Mixed rosters get their own new baseline (EA-T1). It never replaces the
  Plex-only one.

### 8.3 1.9.x upgrade test

Rig (EA-T0), repeated after EA-01, EA-02, EA-03 and at the end:

1. `git worktree add ../dusk-1.9 origin/release/1.9`; build Debug for the
   simulators. Bundle id is `com.dusk-player.app` on both branches, so main
   installs over it and keeps the container and Keychain.
2. Create simulators on the runtimes in `scripts/parity/baseline/manifest.json`
   (iOS 27.0, tvOS 27.0).
3. Sign in to plex.tv as **dusk-plex-tester** with the plex.tv/link code that
   1.9 shows on every platform, approved from a browser outside the
   simulator. Credentials stay with Marvin; nothing is written to the repo.
   The account needs a Plex Home with two members, one with a PIN.
4. Seed in the 1.9 app: two downloads (iOS, iPad), an IPTV source
   (`scripts/iptv_test_source.py`), a pinned playlist, a remembered audio and
   subtitle track, Seerr and Trakt where a test instance exists, five changed
   settings.
5. Record "before": `defaults export`, the container file list, and
   screenshots of Home, Downloads, Settings, Server Priority, IPTV.
6. Shut down and `simctl clone`: the clone is the reusable 1.9 state. Clones
   hold a real token and stay on the verification machine.
7. On a fresh clone: `simctl install` the main build, launch, record "after".

| Variant | Pass |
| --- | --- |
| a. No Plex Home | no sign-in screen; Home loads |
| b. Home, automatic sign-in on, a non-owner member active | same member, no picker |
| c. Home, automatic sign-in off | picker at launch as in 1.9; after choosing, that member's data |
| d. First launch after the update is offline (`-DuskDebugNetwork`) | iOS: downloads play; nothing new stored until online |
| e. Member B has 1.9 data and is not active at the update | switch to B: B's downloads and IPTV sources are there |

For all: the defaults diff shows only added keys; downloads play; IPTV, pins,
tracks, Seerr, Trakt and settings match "before"; screenshots match apart
from the clock.

### 8.4 Simulator UI checks

Screenshots to `~/dusk-qa/equal-accounts/<package>/<platform>/`, reviewed by a
fresh agent against today's Settings and Server Priority.

Rosters: Plex · Plex + Jellyfin · Jellyfin + Plex · Plex + Plex · Jellyfin +
Jellyfin.

| Flow | iPhone, iPad | Apple TV | Mac |
| --- | --- | --- | --- |
| Add Server: host, Plex code, Jellyfin Quick Connect, Home member pick, wrong PIN, cancel, duplicate | ✓ | ✓ focus order | ✓ |
| Settings: one account (baseline), several, account page, both dialogs | ✓ | ✓ | ✓ |
| Server Priority: rows, Remove, Add Server | ✓ | ✓ | ✓ |
| Remove the driving account; Switch User before and after | ✓ | ✓ | ✓ |
| Sign Out of Everything, then sign in again | ✓ | ✓ | ✓ |
| Cold launch restore of each roster (real stores, not in-memory sign-in) | ✓ | ✓ | ✓ |
| Offline launch, downloads | ✓ | n/a | ✓ |

- iOS and tvOS: the mixed-roster rig (EA-T1), driven with the HID injector;
  one live pass against plex-demo and jellyfin-demo with the `duskcompare`
  user only.
- macOS: there is no simulator, and Dusk is not launched on Marvin's Mac
  unless he asks for it in that session. Default: compile-only build, the unit
  tests, and offscreen renders of the account pane and the Server Priority
  sheet hosted on the test fakes. A live Mac pass happens only in a window
  Marvin opens; until then the report lists the Mac rows as unverified.

## 9. Risks

| Risk | Why | Guard |
| --- | --- | --- |
| A 1.9 user is signed out or lands on a new scope | the Home machine moves (EA-01) | behaviour-neutral package, `Upgrade19Tests`, §8.3 after every spine package |
| The moved Plex Home machine changes edge behaviour | offline restore, remembered token, escape hatch, fresh sign-in retry are subtle | `PlexSessionTests` written from the old code before the move; G2 request logs |
| Spine packages conflict | three packages rewrite the same facade files | strictly sequential; side packages own disjoint files |
| D1's consequence surprises users | a restricted member sees other accounts' libraries | Marvin's call before EA-02 |
| The upgrade rig cannot sign in | needs a real plex.tv approval and a Home with a PIN member | link code approved outside the simulator; reusable clones; fixtures as the fallback |
| Mac is unverified | no simulator, no launches on the dev Mac | offscreen renders; explicit Mac window with Marvin |
| Two Plex accounts hit plex.tv rate limits or confuse per-server recovery | discovery runs per account | accounts discover in parallel but each once per pass; `SharedServerTests` |
| Deleting downloads on account removal surprises a user | D3 deletes | the dialog names it before anything is deleted |
| tvOS focus after a removal or in the new account page | focus is fragile on Settings pages | focus checks in §8.4; follow the `TVSettings*` rows |
| 2.0 testers lose their Jellyfin sign-in | 2.0-only keys are dropped | intended; one note in the TestFlight text |
