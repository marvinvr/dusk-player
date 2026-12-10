# Dusk Data Layer

Agent-facing map for Dusk's data layer. Views call view models, view models
call `MediaService`, and `MediaService` routes each call to the item's server's
provider (see Provider Layering). Plex and Jellyfin are both complete providers
(docs/jellyfin/05-plan.md, J-14). The optional Seerr request companion has a separate boundary
documented in `docs/seerr-integration.md`.

## Provider Docs
- `docs/providers-plex.md`: Plex requests, endpoints, Live TV, playback URLs, Watchlist, playlists, photos, images and library order.
- `docs/providers-jellyfin.md`: the Jellyfin parts of the same areas, plus Jellyfin accounts.

## Provider Layering
docs/jellyfin/04-architecture.md §2–§8 is the design; this is how it is built.
- `Providers/Core/`: the protocols. `MediaServerProvider` (one per server: a
  `descriptor`, live `permissions`, one facet per area) and
  `MediaAccountProvider` (one per account: profiles, preferences, watchlist,
  Seerr sign-in, discovery), `ProviderFactory` / `ProviderRegistry`,
  `ServerRegistry` (server id → kind; no record is Plex), `SessionRecovering`,
  `CredentialTransportPolicy`, `PlaybackTraits` and the request types.
- `MediaService.serverProvider(for:)` (`+Networking`) is where every facet
  route starts: the server's session's provider, else one built for the id,
  so a server without a session still heals on its first request. A nil id is
  the primary-tracking provider, whose facets resolve the highest-priority
  server per request, exactly as `serverID: nil` always has.
- Routing and self-healing are the provider's routed send
  (`Providers/Plex/PlexServerRouter.swift`, one per Plex account): it picks the
  server, re-authorizes a missing session, validates a restored endpoint,
  refreshes the token on a 401 and re-selects a failing connection, asking the
  pool for each step through `SessionRecovering` (`MediaService` implements
  it over `ServerPool` and `+Servers`' per-server recovery). Every facet of a
  `PlexServerProvider` sends through it (`PlexServerTransport` and the facet
  transports refine it). The facade's `rawServerRequest` / `executeRequest`
  forward to it for the facade's own remaining calls.
- plex.tv requests have one path, `PlexAccountProvider.plexTVData`; the
  facade's `plexTVRequest` / `rawPlexTVRequest` forward to it.
- `ProviderSetup` (`Providers/`) builds the account and the registry;
  `MediaService` holds the account as `any MediaAccountProvider`.
- `TransportSecurity` (`Providers/`) is the credential rules for code that
  handles a URL without knowing its server (downloads, artwork, Seerr, the
  relays, the pool); it forwards to the provider policy.
- `Providers/Plex/Facade/`: facade extensions that are Plex-only so far: the
  Plex sign-in's end, the fresh-sign-in retry and the persisted names
  (`+PlexAccount`), PIN sign-in, history, and the routes without a
  neutral facet member yet (`+PlexFacets`: live-stream consumers, raw catalog
  routes, image URL forwarders). Each moves behind a facet member when a
  second provider needs it.
- G7 (`scripts/parity/check_provider_boundary.sh --enforce`) fails on a
  provider type name, `ProviderKind` or `X-Plex` outside `Providers/` and the
  sign-in flow; the few frozen names it allows are listed with their reasons in
  `scripts/parity/provider_boundary_allowlist.txt`.
- Tests reach a fake provider through `FakeMediaServerProvider` (test target);
  a test factory registered after the standard ones wins for its kind
  (`ProviderRegistry.factory(for:)` takes the last).
- **Accounts.** Every account provider has one session
  (`MediaAccountProvider.session`, `AccountSession`): its users, credentials
  and server discovery. Plex's is `PlexAccountSession` (the Plex Home
  machine: bootstrap, remembered member, switch, offline open, the
  `PlexHomeMigrationCompleted` escape hatch), Jellyfin's
  `JellyfinAccountSession` (the active saved user, Switch User).
- **Roster** (docs/accounts/equal-accounts-plan.md §4): `MediaService.accounts`
  is the `AccountRoster` (`DuskAccounts.v1`; an install that never wrote it
  reads as `ProviderFactory.legacyRosterEntries()`, a 1.9 token = `[plex]`,
  without a write). Each entry's provider comes from its factory
  (`restoreAccount(_:)`; a sign-in is stored by `storeAccount(_:id:)` only after
  the roster accepted it). `signedInAccounts` (`MediaService+Accounts`) is the
  roster's accounts whose session `isSignedIn`, plus any account a provider
  holds in memory without an entry (screenshot mode, tests), never stored. The
  list is cached on `AccountRoster.revision` and what the providers hold in
  memory (`SignedInAccountsKey`); `isSignedIn` is read live. The
  first is the **driving account** (`drivingAccount`, the Plex account while
  nobody is signed in). The facade's session names (`MediaService+Session`:
  `isAuthenticated`, `sessionState`, `profiles`, `switchProfile`,
  `homeBootstrapCompleted`, `needsHomeUserSelection`, `automaticHomeSignIn`, …)
  forward to its session. A driving account in `.needsSignIn` keeps the app up
  while another account can carry it; alone, `bootstrapHomeSession` throws and
  `ContentView` shows its recovery screen. Nothing is removed automatically.
- **Scope.** `activeProfileID` is the driving user's stored profile
  (`ProfileStore`, `DuskProfiles.v1`, key `ProfileDriverKey`) or, while none
  holds its key or the key cannot be formed yet (no account identity offline),
  the scope its session derives: 1.9's string. A pure read; the profile is
  stored by `recordActiveProfile()` only once the session is `.ready` online
  (after bootstrap, a switch, a sign-in, each connect pass), with that same
  string. It is a scope, not a user: "which user" is `activeProfile`.
- **Verbs** (`+Auth`): `addAccount` (first account: the pool starts over;
  another: appended, its servers connected; the same account in `.needsSignIn`:
  Sign In Again; else `AccountRosterError.duplicate`, for Plex by plex.tv
  uuid, asked first of an account that does not know it yet
  (`resolveAccountIdentity`); an account held without an entry, a 1.9 `plex`, joins the stored
  roster first), `removeAccount` (its servers leave the pool, the
  priority order and the caches; its session signs out; the driving account's
  scope is rebound to the next driving user, the takeover, so both keys open
  it; a server it shared with another account of the same service is handed
  to that one, asked first: connected with its token, or, when it cannot be
  asked (offline), kept on the stored token and settled at its next discovery
  (`ServerPool.pendingHandovers`, `DuskServerHandover.v1`, written only then);
  the last account is `signOutOfEverything`),
  `signOutOfEverything` (every
  session signs out, the roster is stored empty; profiles and scope data stay).
  Server Priority's Remove (`removableServerIDs`, D4) removes a one-server
  account while another stays.
- **Each account's side of the pool:** every session has its own host
  (`AccountPoolHost`). The driving account's user change tears every server
  session down, as before; another account's takes only its own servers to
  "not authorized". The pool files each server under its account
  (`AccountServer.accountID`, never written for `plex`, so 1.9 snapshots read
  and re-encode unchanged; `ServerPool.accountID(forServer:)`,
  `remove(accountID:)`).
- **Connect pass** (`connectAllServers`): every signed-in account discovers at
  once; one that cannot (offline, revoked, waiting for a user) brings its
  stored servers so they show offline or not authorized, and only the driving
  account's non-transport failure fails the pass. A server two accounts list
  belongs to the earlier one, also when an account is added later
  (`connectServers(of:)`). An account that does not drive and is still
  `.bootstrapping` is bootstrapped first, without gating anything; one left in
  `.needsProfile` beside the driver reads as needing sign-in
  (`accountNeedsSignIn`). A directory account's stored servers
  (`PlexServerSnapshots`) are those filed under it and not another account's
  one server. `reconnectServer` and re-authorization ask the server's own
  account (`owningAccount(forServer:)`).
- **2.0-only keys** are dropped at launch: `LinkedAccounts.<scope>` here, the
  Jellyfin records by their provider, and the pool state of the servers they
  named (`ProviderFactory.droppedServerIDs`).
- **Library order with several accounts** (04 §17): `accountPreferences` becomes
  `LinkedAccountPreferences`: the driving account's layout, then each other
  account's; one write per account with only its own servers' libraries (an
  account failing to read leaves its libraries in server order). How the
  accounts interleave is device-local per profile (`LibraryInterleaveStore`,
  `LibraryInterleave.<scopeID>`, written next to every reorder while there is
  more than one account) and applied by `LibraryOrderArrangement.interleaved`:
  each stored slot goes to its library's account, filled in that account's own
  order. With one account nothing of this runs. Watchlist, Seerr, language
  defaults and watch history follow 04 §16/§17: each account's own, merged
  or routed by server.
- **Which provider a server id belongs to:** `ProviderRegistry.kind(for:registry:)`
  — a `ServerRegistry` record, else the provider whose accounts hold the id
  (`ProviderFactory.ownsServer`), else Plex. Nothing new is persisted for it:
  a Jellyfin account's record already carries its server id, so a restored
  pool session finds its provider at launch.
- **Probing:** the pool asks the server's factory for a `ConnectionProbe`
  (`connectionProbe(serverID:credential:)`); nil is the built-in Plex probe,
  unchanged. Jellyfin's is `/System/Info/Public` (identity gate on `Id`) then
  `/Users/Me` (token check).
- A Plex request never reaches another provider's server:
  `PlexServerRouter.requirePlex` fails the not-yet-routed raw routes instead.
- **Jellyfin accounts**: `docs/providers-jellyfin.md` → Accounts.

## Responsibilities
- `MediaService/` is the facade: routes to each server's provider facets,
  the session pool and its recovery, merging, and the shared stores. The
  provider side (requests, routing, DTOs, mappers) is `Providers/`.
- `Domain/` owns the app's models plus app-level playback models. Plex response
  shapes are DTOs in `Providers/Plex/DTO/`, turned into domain values by
  `Providers/Plex/Mappers/`.
- `MediaService` is `@MainActor @Observable` and is injected from `DuskApp`.
- Plex is the source of truth. Do not persist metadata except for explicit
  offline/download support.
- A new server call is a facet member (`Providers/Core/`), its Plex request
  (`Providers/Plex/`) and a facade route. Seerr is not a media provider.

## Multi-Server Model
Dusk is connected to **every enabled server at once**. There is no "current
server" the user picks: the account's servers are discovered, connected in
parallel, and their content is merged. Server selection exists only as an
*order* (which server wins when a title is on several) and an *on/off switch*
per server, both in Settings -> Server Priority.

Files: `ServerPool.swift` (live sessions), `ServerPriorityStore.swift` (order +
enabled flags), `ServerSession.swift` (one session), `ServerProbe.swift`
(connection candidates, ranking and selection), `ServerAvailability.swift` (aggregate state + UI wording).

- `ServerSession` is one live session: `serverID` (machine identifier),
  `name`, `owned`, `sourceTitle`, `baseURL`, `token`, winning `connection`, plus
  `isLocal` / `isRemote` / `isRelay`. Everything that talks to a server resolves
  one of these first, so a request, an image URL, or a playback decision can
  never land on a different server than the item it belongs to.
- The pool also stores the server's `provider` on each session it records,
  built by the provider's factory from `MediaService.providers`
  (`ProviderRegistry`, `Providers/Core/`); the facade routes through it
  (Provider Layering). The provider is not part of the session's
  `==`/`hash`.
- `ServerPool` (`media.pool`) holds `states: [String: ServerConnectionState]`
  (`idle`/`connecting`/`connected`/`unauthorized`/`offline(reason)`/`disabled`),
  the discovered `servers`, `connections` (connected, in priority order),
  `primary`, and `decoder(for:)`. `connectAll` probes up to four servers at a
  time and **commits each server's state the moment it resolves**, so one
  unreachable server never delays the others. A probe carries its own token, so
  two probes of the same server cannot consume each other's and report a good
  session as `.unauthorized`, and every commit re-checks two things: the pool's
  `generation` (see below) and whether the server is still enabled, because the
  user can switch it off while it is being probed.
- A **disabled server is never connected by accident**. `pool.connect(to:)`
  short-circuits to `.disabled`, and `rawServerRequest` fails fast rather than
  recovering it, so a stray request from a screen that has not reloaded yet
  cannot bring a switched-off server back.
- A **cancelled request never triggers endpoint recovery**. URLSession reports
  cancellation as an ordinary transport failure, which `shouldRefreshServerEndpoint`
  would otherwise read as a dead endpoint, so `rawServerRequest` checks for
  cancellation before recovering. Without that, a superseded or cancelled screen
  load re-probes every server it still had in flight, and a probe that then fails
  marks the server `.offline` — which drops its content out of every merged
  screen and bumps `serverContentRevision`, reloading them all again.
- After a *successful* discovery, a server the pool knows about that plex.tv did
  not return is marked `.offline`: discovery sees the whole account, so a
  session restored from the last launch must not keep claiming it is connected.
- `pool.generation` is the session counter. `clear()` bumps it, and any probe
  that started earlier is discarded when it lands. Together with
  `MediaService.serverSessionToken` (profile + generation, captured before
  `discoverServers()` and re-checked after) this is what stops a connect pass
  from a previous Plex Home member re-registering that member's servers — and
  re-saving their tokens — into the session that replaced it.
- `pool.primary` is simply the highest-priority connected server. It is a
  fallback for the handful of things that are genuinely account-wide — the
  Seerr link and Live TV — and for a call site that has no item in hand. It is
  **not** "the current server": anything holding an item, library, hub or
  download record must pass that value's `serverID` instead. There are no
  single-server compatibility shims on `MediaService`.
- `ServerPriorityStore` (`media.serverPriority`) persists an ordered
  `[{machineIdentifier, isEnabled}]` in UserDefaults (`PlexServerPriority`). It
  is additive: `reconcile(discovered:)` appends unknown servers enabled at the
  end and never drops a server that simply did not answer this time; only
  sign-out prunes it. Every mutation bumps `revision`, which merged screens
  (Home, Libraries, Search) observe to know they must reload.
- `MediaService.serverContentRevision` is the `.task(id:)` key for merged
  screens: it changes when a server connects or drops, when the order or an
  enabled flag changes, or when the profile changes. Key a merged load on it
  rather than on a single server identifier.
- `ServerPool.availability` classifies the whole account for the UI:
  `unknown` / `connecting` / `ready(offlineServerNames:)` / `allDisabled` /
  `unreachable(reason:)`. `unknown` and `connecting` only mean "wait" while a
  pass is actually running: discovery can fail before a single server state
  exists (no internet, fresh install), so `ServerAvailabilityStateView` folds in
  the coordinator's `hasCompletedFirstPass` / `isConnecting` / `lastError` and
  shows the error with Retry instead of a spinner that never ends.
  `ServerStatusText` holds the words for one server
  ("Local", "Remote", "Relay", "Connecting…", "Offline", "Not authorized",
  "Disabled", "Your server", "Shared by X").

Accounts (docs/jellyfin/04-architecture.md §7): `PlexAccountProvider` owns the
Plex account's session (`PlexAccountSession`: credentials, Plex Home
bootstrap and switch, their persistence, over the values in
`PlexAccountState`), the plex.tv request core with the fresh-sign-in retry, and
discovery; `PlexProfiles` the Home member calls; `PlexSignInFlow` the PIN
calls. Nothing outside `Providers/` names the Plex account state; the facade
reads it through the neutral session names (`MediaService+Session`) and keeps
the pool side (each account's host, the roster's verbs) in `+Accounts` and
`+Auth`; `sessionState`
(`signedOut | bootstrapping | needsProfile | ready`) is what `ContentView`
routes on, and the picker shows neutral `Profile`s (`id` = `stableProfileID`).
Every plex.tv request goes through `PlexAccountProvider.plexTVData`
(`MediaService.rawPlexTVRequest` forwards to it).

Tokens and persisted state:
- `primaryAccountToken`: the full Plex account token established by device-link
  sign-in. It is the durable authority for listing and switching Plex Home
  members and is stored in Keychain.
- `activeAccountToken`: the identity used for account/resource requests. With no
  multi-user Plex Home it is the primary token; after a Home switch it is the
  switched user's token. It is persisted only when automatic Home sign-in is on.
- Server state is **per server**, and together it is everything a cold launch
  needs to be usable before plex.tv answers:
  - Keychain `PlexServerAuthToken.<machineID>`: that server's token, written by
    the pool when it connects.
  - `PlexServerURL.<machineID>`: the endpoint the last successful session
    actually used.
  - `PlexLastGoodConnectionURI.<machineID>`: the connection that last won the
    probe race for that server. It can differ from the base URL above — an
    HTTPS connection whose HTTP fallback won reports the former and is reached
    over the latter — so both are kept.
  - `PlexServerSnapshots`: tokenless `AccountServer` snapshots of every server the
    account has seen, in priority order. Only `pool.connectAll` rewrites it, so
    a disabled server keeps its snapshot and costs no round-trip when it is
    turned back on.
- `MediaService.init` restores a session for every *enabled* snapshot that has a
  token and a remembered endpoint the token may travel to right now
  (`ServerPool.restorableBaseURL`), so Home/Libraries/Search have content
  immediately; `ServerConnectionCoordinator`'s pass then verifies and refreshes
  them, and a restored endpoint that has since moved fails over on its next
  request. A restored session has no winning `ServerEndpoint` unless the base
  URL still matches one of the snapshot's connections, so its locality reads as
  unknown until the next probe.
- `PlexServerURL` / `PlexServerData` / `PlexLastGoodConnectionURI` and Keychain
  `PlexServerAuthToken` (the unsuffixed single-server keys) are **never
  written**. `migrateLegacySingleServerState()` reads them once on launch, moves
  their contents onto the per-server keys, and deletes them. `PlexServerID` is
  the one legacy key still kept: `ServerPriorityStore` seeds the first priority
  order from it, and only sign-out removes it.
- `clientIdentifier`: stable UUID sent on every Plex request.

Flow:
1. `generatePin(strong:)` posts to `https://plex.tv/api/v2/pins`.
2. `authURL(for:)` builds Plex's hosted auth page URL for the PIN.
   `SignInPlexFlowView` (inside the `SignInView` host) opens it in an in-app `SFSafariViewController` on iPhone/iPad, but for an iOS
   app on macOS (`isiOSAppOnMac`/`isMacCatalystApp`, where that sheet dismisses
   itself immediately) it opens the external browser instead. Polling is started
   before the browser opens and is independent of the browser's lifecycle:
   closing/dismissing the browser must **not** cancel sign-in — the `plex.tv/link`
   code stays on screen as the fallback and only the explicit Cancel button (or a
   real ~120 s poll-window timeout) ends it. Cancellation exits polling silently;
   the "Sign-in timed out" message is reserved for the full window elapsing.
   On Apple TV there is no browser: the code screen shows the short PIN next to
   a CoreImage QR code for `https://plex.tv/link?token=<code>`. The link page's
   script (`PlexLinkClaim`) reads `token` (not `code`) into its code field, and
   the `plex.tv` → `www.plex.tv` 301 keeps the query. New Code reruns
   `signIn()`; Cancel goes back to the start screen.
3. `checkPin(_:)` polls until `authToken` appears.
4. `completeSignIn(_:credential:)` → `setAuthToken(_:)` stores the primary token
   and clears stale account/server state on account change.
5. Account bootstrap and resource discovery use a dedicated ephemeral session
   with no connectivity waiting and a 3 s request/resource budget. The network
   monitor also rejects new bootstrap requests without a route. Account-wide
   connection passes use this short session for candidate probes, including
   parallel stored-snapshot fallback (disabled snapshots are preserved).
   Diagnostics and individual endpoint recovery retain their longer budgets.
   Account bootstrap fetches Plex Home users from `/api/v2/home/users`. Zero or
   one usable member keeps the legacy flow; multiple members require a user
   selection unless a remembered active Home session is valid. Fast user
   switching uses the separate legacy `/api/home/users/<id>/switch` route.
   Protected members send a transient PIN; Dusk never stores it. On iOS, a
   transport/5xx bootstrap failure can resume only the saved automatically
   signed-in identity for Downloads, without marking it online-validated. See
   [Offline startup and recovery](downloads-and-offline.md#offline-startup-and-recovery).
6. `discoverServers()` fetches `/api/v2/resources` as the active identity with
   HTTPS/relay and keeps
   resources whose `provides` contains `server` **or** whose `product` is
   "Plex Media Server" (`MediaService.isMediaServerResource`): plex.tv listed
   the owner's main server as `provides: "controller"` on 2026-11-10 and Dusk
   silently dropped it — the real cause behind "can't reach my server" that
   the #36 transport fixes were guessing at.
7. `connectAllServers()` is the app's entry point: discover ->
   `serverPriority.reconcile(discovered:)` -> `pool.connectAll(...)`. It never
   fails because a server is unreachable; it throws only when the account itself
   cannot be used. `ContentView` mounts the tab shell first and runs this
   underneath, so nothing waits for the slowest server.
8. `reconnectServer(serverID:)` re-discovers and re-probes exactly one server.
   Use it to recover one server; it never touches the other sessions. The
   request layer goes through `recoverServer(serverID:)` instead, which
   coalesces concurrent callers onto one reconnect and applies the cooldown
   below.

Plex Home invariants:
- Home membership and switching use the primary token. Server discovery,
  current-user lookup, metadata, history, and playback use the active token.
- Select the Home identity before discovering servers; members can have
  different server/library access.
- A switch clears the whole pool (`tearDownServerSessions()`) and invalidates current-user
  and library-order caches. Server tokens belong to the identity
  that obtained them, so the teardown also forgets the token, base URL and
  last-good connection of **every** known server — the ones in the stored
  priority order and snapshots included, not just the ones this launch
  connected to — and cancels any in-flight per-server recovery. The priority order survives the switch;
  `reconcile` folds the new identity's server list into it, so a server the new
  member cannot see simply keeps its slot without being connected.
- Automatic sign-in remembers the switched session token in Keychain, not the
  Home PIN. With automatic sign-in off, a cold Home switch requires internet.
- With automatic sign-in off, `ProfileReturnPrompt` shows the launch picker
  again after 10 minutes in the background (Mac: another app in front). It
  skips while something plays or downloads, and waits for a paused player to
  close or the network to return. The session stays until a profile is picked.
- `activeProfileID` is the local persistence boundary for downloads, cached
  offline metadata, and delayed watch-state actions.

Connection selection (`ServerProbe.swift`: `ConnectionCandidate`,
`ConnectionSelector`; rebuilt 2026-11-10 after the owner's phone could not
reach his server on build 76):
- **Candidates** (`ServerPool.connectionCandidates(for:lastKnownGood:)`): every
  plex.tv resources connection (relay included), the HTTPS form of a public
  `http://` connection (`httpsUpgradeURI`, port 80 → 443; never for LAN /
  tailnet / single-label names), the raw-IP `http://` form of every non-relay
  HTTPS plex.direct connection (`httpFallbackURI`, for routers whose DNS
  refuses plex.direct), and the endpoint used last when plex.tv no longer lists
  it. `::`/`fe80:` are dropped; Docker-bridge 172.17–31 addresses are kept.
  Duplicates (`https://h` vs `https://h:443`) collapse.
- **Probe** (concurrent, per-candidate timeout LAN 5 s / tailnet 8 s / remote
  10 s / relay 12 s, on `MediaService.probeSession`, which never waits for
  connectivity): `GET /identity` must return the expected `machineIdentifier`
  (JSON or XML) — a different server, captive portal or recycled address never
  wins — then `GET /library/sections` must accept the token. A candidate that
  only answers by redirecting (http → https proxy) fails; its target is its
  own candidate. Latency = the `/identity` round trip.
- **Rank** (`ConnectionCandidate.rank`, lower wins, latency breaks ties):
  direct before relay → HTTPS before HTTP (never trade a working HTTPS for
  HTTP, owner's rule) → LAN, then tailnet / private name, then remote → a
  Docker-bridge LAN address after other LAN ones. Locality comes from the
  candidate URL's host as well as plex.tv's `local` flag. Tailscale is **not**
  local for `ServerSession.isLocal` (Plex treats it as remote).
- **Commit**: as soon as no still-running candidate has a strictly better rank,
  or `ConnectionSelector.defaultGrace` (1.5 s) after the first success. A hung
  LAN / Docker address therefore costs at most the grace window, never a
  timeout. Servers race each other too (`ServerPool.connectAll`, max four at a
  time). Do not regress to a sequential loop.
- **Persistence / fast path**: the winner's base URL is stored per server
  (`PlexServerURL.<id>`, plus `PlexLastGoodConnectionURI.<id>`). Cold launch
  adopts it before any probe (`restorePersistedSessions`), the launch pass
  re-selects right behind it, and the stored URL is always a candidate.
- **Failover**: any request failing with a connection-type error (refused,
  DNS, TLS, timeout — all `networkError` — `invalidURL`, or 404/408/421/502/
  503/504) re-selects that server (`recoverServer`, coalesced, 30 s cooldown
  after a failed recovery) and retries once on the new endpoint; if another
  request already moved the server it just retries there. Recovery falls back
  to the stored server snapshot when plex.tv is unreachable, and so does a
  whole pass (`connectAllServers`), so a LAN-only network still connects.
- **Local Network permission** (iOS/tvOS; `MediaService/LocalNetworkAccess.swift`,
  `LocalNetworkGate.swift`): denied access fails LAN requests with -1009,
  exactly like airplane mode. Only when a selection *fails* and a LAN
  candidate failed with a transport error does `ServerPool.resolve` ask the
  gate (`Selection.checkingLocalNetwork`): allowed after a -1009 (the prompt
  the first pass ran into) re-selects once; denied (or the request's path
  said "Local network prohibited") fails with `LocalNetworkAccess.deniedMessage`,
  which `ServerAvailabilityStateView` pairs with Open Settings on iOS. A
  working server never waits for the gate. Jellyfin's address step
  (`JellyfinSignInFlow.connect`) starts the gate alongside the probe for a
  LAN address, so the prompt shows on first sign-in, and maps the same way
  (`Failure.localNetworkDenied`). macOS skips the gate. Simulate with
  `-DuskDebugNetwork localdenied`.
- **Network change** (`ServerConnectionCoordinator`, `NWPathMonitor`): any
  change of interfaces/types (`utun` = VPN, Wi-Fi ↔ cellular), gateways or
  `isExpensive` forces a full re-selection.
- **Diagnostics**: every selection stores a `ConnectionReport`
  (`ServerPool.reports`, in memory, never a token) and logs it under the
  `ServerEndpoint` category. Settings › Server Priority › Connection
  Diagnostics lists each candidate, its outcome, latency and the winner, can
  probe everything to completion (`ServerPool.diagnoseAll`), re-select, and
  copy the report (iOS). Ask testers for that report before guessing. A
  candidate's source label comes from its provider's factory
  (`ProviderFactory.listedConnectionSource`): "plex.tv" for Plex, "server
  address" for Jellyfin's typed address and `LocalAddress`.
- `LiveConnectionProbeTests` is an opt-in real-network check
  (`TEST_RUNNER_DUSK_LIVE_TOKEN_FILE=<file>`, `TEST_RUNNER_DUSK_LIVE_AWAY=1`
  drops LAN/tailnet connections); skipped otherwise.
- **Task group children must not contain a `do`/`catch`, and should return from
  one place.** With Swift 6.4 at `-O`, a child returning a value from both
  branches of a `do`/`catch` can lose its result: `for await` ends with children
  still running, the group is destroyed, and the next child to finish aborts in
  `AsyncTask::completeFuture` -> `__cxa_pure_virtual`, with no app frame in the
  crash log (swiftlang/swift#93208). Debug builds are unaffected, so simulator
  runs do not reproduce it. Use `Result.capturing` or `try?` and return a named
  struct. `TaskGroupChildShapeTests` fails on a `catch` in an `addTask` closure.
- Locality is read off the connection: `ServerSession.isLocal` /
  `isRemote` / `isRelay`.
- Fresh auth has a propagation retry window; missing server tokens or 401s may
  become `.authenticationPending`.
- A 401 is **per server**: the request layer tries authorization recovery for
  that server once, then `pool.markUnauthorized(serverID:)`. It must never clear
  the pool — one revoked share cannot sign the user out of the servers that are
  working. Only sign-out and a Plex Home switch clear the pool.
- A server's endpoint is re-probed after network errors or selected 4xx/5xx
  statuses, again for that server alone.
- Recovery is **coalesced and rate-limited per server** (`recoverServer(serverID:)`):
  one reconnect at a time per server with every caller joined to it, and a
  `serverRecoveryCooldown` (30 s) after a failure during which requests to that
  server fail fast with its last reason. Otherwise a screenful of requests to an
  offline server becomes a screenful of plex.tv discoveries and probe races. An
  account-wide pass (`connectAllServers()`) and the explicit Retry in Server
  Priority clear the cooldown, because those are the user asking again.
- Account-level `.unauthorized` / `.notAuthenticated` are user-facing
  re-authentication, not retryable request failures. `FeatureErrorView`, the
  player overlay and load-error alert, and ContentView bootstrap replace Retry
  with Sign In. Sign In calls `signOut()` so `ContentView` presents `SignInView`.
  Successful re-auth runs home bootstrap and a fresh connect pass; it does not
  resume the failed screen or playback.
- `ServerConnectionCoordinator` (`App/ServerConnectionCoordinator.swift`) owns
  *when* a connect pass runs: first mount, profile switch, return to the
  foreground, and network-path change. One pass at a time; concurrent callers of
  the **same session** join the running one, while a pass belonging to a profile
  that has been left is cancelled rather than joined. A pass is skipped if the
  last one succeeded less than a minute ago and the pool still has a usable
  server. `refresh()` (user Retry, network change) never settles for the pass
  that is already running — that pass started before the reason for the retry
  existed — so it queues another one behind it. It is published in the
  environment, so any screen can offer a retry with `refresh()`.

Remote streaming (Plex Pass / Remote Watch Pass): since 2025 Plex only streams
personal video outside the server's network when the owner has Plex Pass or the
viewer has Plex Pass or a Remote Watch Pass; local playback stays free. **Dusk
never gates this itself** (`MediaService+RemotePlayback.swift`). It used to, from
the account's `subscription.active` and the connection's `local` flag, and that
blocked people at home (a public/plex.direct address that is really NAT
loopback, an unflagged LAN address) and people who had the pass (Remote Watch
Pass is not in `subscription`; the owner's pass covers shared users). Only the
server knows who is entitled and whether a request is local, so playback always
runs and Plex decides:
- `isRemotePlaybackRefusal(_:serverID:)`: an HTTP 403 on a *playback* request
  (after the metadata fetch) over a connection that is not `isLocal`. Any other
  failure is reported as itself.
- Direct play on a non-LAN session first asks for one byte of the file
  (`checkRemoteDirectPlayAccess`): AVPlayer handed a 403 URL never errors, it
  just spins, so without this a refusal is an endless spinner.
- On a refusal, `reconnectOverLocalNetwork(serverID:)` re-races that server's
  connections (only if it advertises a LAN one) and the attempt is retried once
  when the session now runs over the LAN — at session start and in the
  direct-play → server-stream fallback. Otherwise the player shows
  `RemotePlaybackRefusal.message`.
- Plex does not document the refusal's exact shape; 403 is the assumption.
  Revisit with a real refusal log if users still see generic errors away from
  home.

## Identity Across Servers
Rating keys, section keys, and hub identifiers are **per server** counters: two
servers hand out the same `ratingKey` for different titles. Identity therefore
always carries the server.

- `Domain/MediaItemID.swift` defines `CodingUserInfoKey.duskServerID`,
  `Decoder.duskServerID`, and `MediaItemID { serverID, itemID }` (Codable key
  `ratingKey`). Item-family values (items, details, seasons, episodes,
  libraries, hub rows) are decoded as Plex DTOs (`Providers/Plex/DTO/`) and
  built by `Providers/Plex/Mappers/PlexItemMapper.swift` (hub rows by
  `PlexHubMapper.swift`), which takes the fetched server's id and stamps it
  on everything it builds, nested items included. Their remaining direct
  `Decodable` conformances (`Providers/Plex/PlexItemDecodingBridge.swift`) are
  transitional forwarders that map with `decoder.duskServerID`; nothing else
  reads it. Live TV, playlists, photos and history are stamped by their mappers
  (`Providers/Plex/Mappers/`). Do not add post-decode copy helpers or wrappers.
- `MediaItem.id`, `MediaDetails.id`, `Episode.id`, and `Season.id` are
  `MediaItemID`; `==`/`hash` include the server. `Library.id` is
  `"<serverID>|<key>"`. `AppNavigationRoute` carries a `MediaItemID`.
- `serverID` is `String?`: nil means "not stamped" (a model built locally or
  decoded outside the pool), not "the primary server".
- Swift field names are neutral (`itemID`, `parentID`, `grandparentID`,
  `libraryID`); every `CodingKeys` case keeps the Plex/persisted key
  (`ratingKey`, …). Version, part, stream and marker ids are `String`:
  decoded from a number or a string, written back as a number when they are
  one (`Domain/MediaIDCoding.swift`), so `downloads.json` and the
  converted-media blob are unchanged. Order ids with `mediaIDPrecedes`, never
  `<` on the strings.
- More neutral names over unchanged Plex keys: `resumeOffsetMs` (`viewOffset`),
  `playCount` (`viewCount`), `lastPlayedAt` (`lastViewedAt`), `episodeCount` /
  `watchedEpisodeCount` (`leafCount` / `viewedLeafCount`), `MediaStream.kind`
  (`streamType`, `StreamKind` keeps Plex's 1/2/3), `isServerSelected`
  (`selected`), `colorTransfer` (`colorTrc`). The four DOVI fields are
  `dolbyVision: DolbyVisionInfo?`, each still optional on its own.
- External ids are read through `ExternalIDs` (`item.externalIDs`): every
  `<namespace>://<value>` in server order; each caller keeps its own rule
  (first, first numeric, first that looks like an imdb id).
- `Providers/Core/ServerRegistry.swift`: which provider a `serverID` belongs
  to; a server with no record is Plex. Lookup only, nothing stored yet.
- `Domain/ContentKey.swift` is the *cross-server* identity used for merging:
  the scalar `guid` when it starts with `plex://` (`.native`), else tmdb > imdb >
  tvdb from the external ids namespaced by type, else `type|normalizedTitle|year`
  (seasons: show|season, episodes: show|season|episode), else `.instance(id)` —
  this one copy and nothing else. It answers "is this the same title as that one,
  on another server" — never use it as a storage key or a request parameter.
  `contentAliases` lists every strong key a copy carries (native plus each
  external id). The merges use it to canonicalise (J-13, 04 §6.2):
  `MediaItemMerge.canonicalPrimaryKeys` builds an alias → native-key index
  from copies on servers with native ids and re-keys only copies on servers
  without them (`MediaServerProvider.hasNativeContentIDs`, recorded per server
  id by the pool in `ContentIdentityRegistry`), so a Jellyfin show, season or
  episode meets its `plex://` copy. A Plex-only pool registers nothing and is
  never re-keyed. A copy without ids keeps its heuristic key: it can collapse a
  row but is never a playback alternate. `ContentAlternatesIndex.register`
  keeps such a re-keyed copy in its native group when a later list keys it on
  its external id. On jellyfin-demo 244 of 255 episodes carry ids (11 have
  none; 1 of 4 series, 1 of 16 seasons).
  - Namespaces are **per type**, not collapsed: a show, its season and its
    episode routinely carry the same tvdb id and must never merge. Clips
    ("Other Videos", which report `type == "movie"` with `subtype == "clip"`)
    get their own namespace via `isClip`.
  - The heuristic is only allowed for movie/show/season/episode, and only when
    it actually carries information (a title, or a show plus numbering).
    Anything else — a guid-less clip called "Trailer", a season with no show —
    resolves to `.instance` and merges with nothing.
  - `isStrong` marks the two key kinds that identify the *content* (`plex`,
    `external`). Only those may be recorded as playback alternates; a heuristic
    key may collapse a row on screen and nothing more.
  - **Editions** (`editionTitle`, "Director's Cut") are separate Plex items
    with the same guid and external ids, so every non-instance key appends
    the loosely normalized edition. Two editions never merge and are never each
    other's playback fallback; the same edition still merges across servers.
    TV editions live on the show only, so a show's episodes and seasons carry
    no edition and still key on the shared ids. The UI shows the edition after
    the year in poster subtitles and in the detail hero tagline, never as a
    badge.

## Merging Rules
`MediaService/MultiServer/` merges what the connected servers return. Fan-outs use
a `TaskGroup`, a server that fails contributes `[]`, and results are grouped by
`ContentKey`.

Entry points on `MediaService` (`MediaService+MultiServer.swift`):
`mergeServerIDs` (connected servers in priority order),
`fanOutAcrossServers` (all answers, priority-ordered, once they all land),
`streamAcrossServers` (each answer the moment it lands, carrying its `rank`),
`streamHomeHubs` / `streamContinueWatching` / `streamSearch`,
`mergedHubItems(for:size:)` (pages every source of a merged row and re-merges),
and `registerAlternates(_:)`.

Every merge takes its per-server lists in **priority order** and is a pure
function of them. That is what makes progressive rendering safe: a screen can
merge what it has, render, and merge again when the next server answers without
deriving a different list. Strong movie identities also merge across libraries
on one server, even when only one server answers. Movie keys include Plex and
external-ID aliases (TMDB/IMDb), with edition boundaries preserved. Strong TV
identities (show/season/episode GUID or external id) merge across libraries on
one server too — the same show in "Kids TV" and "TV" is one Home entry, and the
same-server copy that wins is the most recently watched, then furthest along
(`isMoreRecentlyWatched`); across servers the priority server's TV copy keeps
the slot. Weak same-server matches stay separate; title/year alone cannot merge
two libraries' items. Individual library grids and playlist membership/order
remain per source; search, Home, merged hubs, recommendations and person titles
use the merged entries. Movie representatives carry watched state first, then
the greatest progress fraction (offset/duration); equal progress keeps source
order. This also governs movie Continue Watching representatives.

- `ContentAlternatesIndex` (`media.alternates`) is the side table the merges
  fill and playback reads: `register(_:for:)` records that these `MediaItemID`s are
  the same content, `instances(of:)` returns every known copy. It accumulates for
  the whole session and is cleared by `tearDownServerSessions()` (sign-out, Plex Home switch),
  because rating keys only mean something for the account that fetched them.
  Only strong keys are recorded, and every server-scoped rating key is kept,
  including multiple libraries on the same server (so dismissing from Continue
  Watching and watched fan-out reach the hidden library copy too). A later registration bridging two keys joins their known copies.
  `MediaItemMerge.alternates(in:)`/`combine(_:_:)` retain the same identities.
- `MediaService.movieCopies(for:)` discovers movies with per-title
  `/library/all?guid=…&includeGuids=1` lookups, filtered against strong aliases,
  edition and hidden-library rules, then loads each copy's details. It also
  works from an unmerged library grid. The detail version picker keeps each
  version's owning item ID, media ID and library name. Startup compares media
  within its selected server; existing server priority stays authoritative.
  Explicit watched/unwatched actions discover same-server movie copies before
  using `setWatchedAcrossServers` to reach every known copy. Timelines still
  belong only to the played copy. `MovieLibraryMergeTests` covers the pure merge,
  aliases, progress, alternate registration and version choices;
  `TVLibraryMergeTests` covers same-server TV copies.
- Continue Watching (TV): representative = newest `lastViewedAt`, then larger
  `viewOffset`, then lowest server rank; the row is then sorted newest-first. The
  other copies are registered as alternates (in rank order) for playback fallback.
- Hubs: keyed on `HomeRow.mergeKey` — for Plex `hubIdentifier` with its
  trailing numeric section suffix stripped, plus type (normalized title as
  fallback), computed by `PlexHubMapper`. Deduped by content key and
  round-robin interleaved in priority order, except merged Recently Added Movies:
  `MediaItemMerge.hubItems` sorts those by `addedAt` descending before deduplication
  (newest addition determines placement; movie progress determines the displayed
  copy; ties keep source priority/order; missing dates come last).
  This applies to full and promoted hub rows, repeated-title folding before its
  cap, inline expansion, and Show All. Single-source rows and TV grouping retain
  Plex's order; update/release dates never replace `addedAt`. `HomeRow.sources` records each
  contributing (serverID, key, size, more) so "Show All" can page each source and
  re-merge. `HubMerge.Mode` decides what "the same row" means, and getting it
  wrong makes whole libraries disappear from Home:
  - `.home` (one list per server, `GET /hubs`): the stripped identifier is not
    enough, because that suffix is the *only* thing telling two movie libraries
    on one server apart. The key therefore also carries the library — its
    normalized `librarySectionTitle`, which is comparable across servers, or the
    server and section id when the title is missing (then it simply never
    merges) — and two rows from the same server never merge whatever their keys
    say.
  - `.libraryType` (one list per library, `GET /hubs/sections/{id}`): a type tab
    exists to show every library of that type as one screen, so rows of the same
    kind merge across libraries, same server or not — but only when their
    titles match too. Plex (and Jellyfin's mapper) name some rows after their
    library ("Recently Added in Anime TV"); those stay one row per library with
    only that library's items (#89), placed next to their siblings from the
    other libraries in Library Order. Rows that read the same in every library
    ("Recently Released Movies", "Top Rated TV") still merge.
  - Mixed providers (J-13): a provider without native ids sends one Recently
    Added row per library, while a Plex user a server is shared with gets one
    per library type ("Recently Added Movies", "Recently Added TV", the latter
    `mixed` and global). Such a provider's library rows fold into another
    server's type-wide row of the same library kind, which keeps its title and
    place, so a shared film is in one row. Rows of servers with native ids
    never fold.
  - After the `.home` merge, `HubMerge.collapsingRepeatedTitles` folds Home rows
    that share a normalized title into the first copy (items merged as above, capped
    at the longest copy, every copy kept as a source for "Show All"). Some Plex
    rows are generated per library under a title that does not name the library
    — the seasonal "Oh, the Horror!" row exists once per movie library — so an
    account with eleven movie libraries otherwise got eleven identical rows.
  - A merged row's `id` is the merge key (`HomeRow.mergeIdentity`), never the
    representative's `hubIdentifier`: that identifier carries one server's
    section id and two merged rows can carry the same one.
- Search: fanned out to every connected server and **republished as each server
  answers**, so results stream in. Grouped by type, deduped by content key,
  interleaved by rank. It is an error only when every server failed and there is
  nothing to show. Seerr results layer on unchanged.
- Libraries are **not** merged into virtual libraries. Each server's libraries
  stay distinct, ordered by the account's `pinnedSources`, and the server name is
  shown **only** when another library of the same type has the same title
  (`ServerLabeling`). A single-server account must look exactly as it did before.
- Live TV uses the highest-priority connected server that has a DVR.

## Model Conventions
- List, hub, and search rows use `MediaItem`; full metadata uses
  `MediaDetails`.
- `ratingKey` is stable only *within* one server; `MediaItemID` is the identity.
- Plex capitalized arrays map directly: `Media`, `Part`, `Stream`, `Genre`,
  `Role`, `Marker`, `Image`, etc.
- Most fields are optional because Plex varies by endpoint, media type, agent,
  library, and ownership.
- `MediaKind` decodes unknown raw values to `.unknown`.
- "Other Videos" (personal media / YouTube) sections report `type="movie"`; the
  section-level discriminator is `Library.libraryType == .video`, classified
  from section `subtype == "clip"`, the none-agents
  (`tv.plex.agents.none`/`com.plexapp.agents.none`), or a "Plex Video Files"
  scanner prefix. Items from those sections are `type="movie"` with item
  `subtype == "clip"` — `MediaItem.isClip`/`MediaDetails.isClip` is the
  per-item marker that drives 16:9 rendering and video-detail routing anywhere
  clips surface (hubs, search, continue watching, downloads).
- `HomeRow` decodes items lossily because search can return suggestion records
  that are not media-shaped.
- `PlexPinnedSource` is a typed *read view* over one `pinnedSources` element; its
  `raw` is the element exactly as plex.tv sent it and writes mutate `raw`, so
  unmodeled fields round-trip intact.
- `DuskJSONValue` is the loss-free JSON tree used for the plex.tv blob. Ints stay
  ints, so `schemaVersion` is never rewritten as `12.0`.
- `Media` / `Part` / `Stream` / `Marker` / `Rating` decode as DTOs in
  `Providers/Plex/DTO/` (`PlexMediaVersionDTO.swift`, `PlexMarkerDTO.swift`,
  `PlexRatingDTO.swift`) and map onto the domain types in
  `Providers/Plex/Mappers/PlexMediaVersionMapper.swift`. That file also holds
  the domain types' `Codable`, because `downloads.json`, `convertedMediaData`
  and the offline metadata cache store the Plex wire shape: never rename a key.
  The stream DTO reads selected/default/forced/hearing-impaired as bool-ish
  values because Plex sends both ints and bools. The transcode decision
  response is `PlexTranscodeDecisionDTO` + `PlexTranscodeDecisionMapper`.
- `SubtitleSearchResult` models one provider hit from the subtitle search.
  Only `key` (the provider download handle) is required; `id` falls back to `key`
  because search hits are not library streams and usually arrive as `id: 0`.
  `score` tolerates int, double, and string, and the flags reuse the same bool-ish
  handling as `MediaStream` through a file-local container helper, so `MediaStream`
  stays untouched. `displayTitle`/`detailText` are the list-UI labels.
- `MediaItem` and `MediaDetails` resolve `clearLogo` from either an explicit
  field or the `Image` array.
- `MediaDetails.markers` are sorted for skip-intro/credits UI.
- Person id helpers tolerate `id`, filter query, and key suffixes.
- `AudioTrack` and `SubtitleTrack` are engine-facing app models, not raw
  responses.

## Extension Points
- Prefer same-type `MediaService` extensions by concern.
- Add new Plex envelopes near `MetadataResponse`, `DirectoryResponse`,
  `StreamResponse`, or `HubResponse`.
- For offline/download-only metadata, expose raw payload helpers deliberately.
- For derived display data, check `PlexItemPresentation` and `MediaFormatting`.
- `rawServerRequest` takes an optional `timeoutInterval`. Use it for server work
  that is genuinely slower than a metadata read (subtitle downloads); leave it nil
  elsewhere rather than raising the session defaults.
- Keep Plex calls async/await; do not introduce Combine for service APIs.

## Safe-Change Checklist
- Keep network calls out of views.
- Use the existing helper matching the Plex envelope.
- Route every server call by the item's `serverID`; never let it fall back to
  the primary by accident.
- Decode through `pool.decoder(for:)` and map with the request's server id so
  models keep their server stamp.
- Keep failure per server: a 401 or an outage on one server must not clear the
  pool or empty the other servers' content.
- Preserve account-token vs server-token separation.
- Preserve first-login auth propagation retries.
- Keep decoding tolerant and optional.
- Avoid logging tokens or token-bearing playback/image URLs.
- Hardware transcoding, HDR tone mapping, or other Plex Pass-gated server
  features may fail with authorization/server errors. Surface a clear failure
  and keep direct playback and browsing usable.
- Check downloads/offline users before changing raw payload helpers.
- If Swift source files are added, removed, or renamed, run `xcodegen generate`.
- For Swift changes, run the compile-only `xcodebuild` from `AGENTS.md`; for
  docs-only changes, no build is needed.
