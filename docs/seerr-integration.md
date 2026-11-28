# Seerr Integration

Seerr is an optional discovery-and-request companion to the media server. It never provides
playback, watch state, downloads, or library ownership; Plex remains the source
of truth for all playable media.

## Ownership

- `SeerrService/` owns URL validation, sending the sign-in, cookie sessions,
  endpoint calls, request status mapping, and Seerr artwork URLs
  (`SeerrImageURL`).
- The account's `SeerrAuthProviding` facet (`MediaService.seerrAuth`; Plex:
  `Providers/Plex/PlexSeerrAuth.swift`, Jellyfin:
  `Providers/Jellyfin/Account/JellyfinSeerrAuth.swift`) decides which Seerr
  accepts the account (`accepts(_:)`) and builds the sign-in request
  (`login()` / `login(password:)`: path and JSON body). `passwordPrompt` is
  set when the sign-in needs a password Dusk does not hold (Jellyfin). The
  facet never sends; `SeerrService` posts it on its own session for connect
  and for every re-authentication.
- `Domain/SeerrModels.swift` mirrors only the Seerr response fields Dusk uses.
- `Features/Settings/SeerrSettings*` owns opt-in setup.
- `Features/Search/SearchMediaResult.swift` is the presentation union used to
  place Plex and Seerr cards in the same search groups.
- `Features/Seerr/` owns request-only movie, show, and season screens.
- `ShowDetailViewModel` may add missing Seerr seasons to an online Plex show.

Seerr is not a playback backend and must stay a focused optional integration:
the only provider-specific part is the sign-in facet above.

## Connection Flow

The user enters one Seerr base URL in Settings. The field placeholder is
`http://192.168.1.10:5055`. Dusk normalizes the text before opening a connection:

- `192.168.1.10:5055`, `http://192.168.1.10:5055/`, and `http://host/seerr/api/v1`
  become one base URL. A trailing slash and a trailing `/api/v1` are removed.
  A reverse-proxy base path such as `/seerr` is kept. Requests are appended to
  that path, so the URL does not gain a double slash.
- An address with `http://` or `https://` is used as entered, including its port.
  IPv6 is accepted as `[address]:port` or a bare address without a port.
- An IP address, `localhost`, a single-label name, or a local suffix
  (`.local`, `.lan`, `.home`, `.internal`) without a scheme uses HTTP only.
- Any other hostname without a scheme is tried as HTTPS, then HTTP.

Dusk resolves `/api/v1/settings/public` before asking the user to confirm that
it may send the active Plex credential to the resolved host. An HTTP response
that redirects to HTTPS on the same host is followed, and that HTTPS URL is
what gets stored. A redirect to another host, an HTTPS-to-HTTP downgrade, or a
redirect to `/login` is rejected. Connect requests time out after about 10
seconds and do not wait for general network connectivity. Dusk then:

1. fetches `/api/v1/settings/public`;
2. checks the account's facet: a Plex account takes a Plex Seerr with
   media-server login enabled, or a fresh Seerr that has not chosen a media
   server yet (the first `POST /api/v1/auth/plex` creates the admin;
   `initialized` is not required). A Jellyfin account takes only a Seerr set
   up for Jellyfin (`mediaServerType` 2) with media-server login on; a fresh
   Seerr's first Jellyfin sign-in is its setup wizard's, which also needs the
   server address, so it is refused. A mismatch is `mediaServerLoginUnavailable`;
3. Plex: posts the active Plex Home account token to `/api/v1/auth/plex`.
   Jellyfin: the confirmation is an alert with a password field ("Dusk will
   sign in to Seerr as <user> and keep the password on this device") and posts
   `{username, password}` to `/api/v1/auth/jellyfin`, the user name being the
   signed-in Jellyfin user's. Either way Dusk reads `connect.sid` from the
   response (including when the host is an IP address);
4. stores the returned session cookies in Keychain, with the Jellyfin password
   in the same `SeerrSessions` entry (`SeerrStoredSession.password`, nil and
   not encoded for Plex, so a Plex entry is byte for byte what it was);
5. verifies/restores sessions through `/api/v1/auth/me`.

There is no browser or API-key mode. This keeps tvOS setup to URL entry (and,
for Jellyfin, one password) using the system keyboard. Plex-token login has to
work against a fresh Seerr, not only one that has already finished the setup
wizard. Seerr returns users without `email`, so a Jellyfin-backed Seerr's user
is named by `jellyfinUsername`. HTTP URLs are allowed for
private-address, localhost and `.local` deployments; public hosts require HTTPS
for Plex-token login. `PlexTransportSecurity` validates the JSON `authToken`,
and `JellyfinCredentialPolicy` the JSON `password`, at the request boundary. Probing never sends a Plex credential and the confirmation
explicitly warns when the resolved credential transport is unencrypted. A
self-signed HTTPS certificate on a LAN host fails with a TLS error and a
"Trust this certificate" action that pins that leaf certificate for the host
and port. The connect screen reports a specific failure: unreachable, nothing
listening on that port, not a Seerr server, login redirect, unauthorized,
local network permission denied, or TLS. On tvOS the URL editor is a flat settings row with
appearance-aware text and the shared row focus treatment. Selecting it opens a
system text-entry alert and keyboard. Do not put a live `TextField` back inside
the section card: tvOS forces focused inline text fields into a white editing
capsule that conflicts with the grouped settings layout.

Request confirmations are attached to the request control so iPad presents them
from that button. Once an item is no longer requestable, the action is replaced
by a noninteractive, appearance-aware status capsule rather than a disabled
primary button. Seerr movie, show, and season detail scroll views support native
pull-to-refresh so request and availability state can be fetched on demand.

Sessions are partitioned by normalized Seerr URL, active Plex profile ID, and a
Plex server ID. A Seerr instance is configured against one Plex server, so the
binding is `media.seerrBindingServerID`: the first **enabled** entry of
Server Priority (falling back to the first entry). That value is persisted, so
it is already known at launch before any server has answered and it does not
move when the top server is offline — unlike `pool.primary?.serverID`, which
would flip the binding and make an existing session look unconfigured. Seerr is
deliberately not merged across servers.

Session matching is tolerant on purpose: the bound server wins, but a stored
session recorded against any other server this account knows still counts as
connected, so an upgrade never forces the user to re-link the same Seerr
instance. Sessions whose stored id is a pre-multi-server base URL are re-keyed
once through `media.serverID(forLegacyConnectionURI:)` when it resolves.
Changing Plex Home identity (or Jellyfin user) never reuses another profile's
Seerr session, and signing out clears stored Seerr sessions. A Jellyfin user
forgotten after a revoked token keeps its session and password in the Keychain
until sign-out or Disconnect. Account-specific copy (the Connect button, the
status line, the four errors that name the account) takes
`MediaService.accountProductName`, so Plex reads exactly as before.

## Search And Detail Flow

Search starts Plex and Seerr work together but publishes Plex results as soon as
they arrive. A Seerr timeout or error is silent and cannot replace a successful
Plex result set with an error. Supported Seerr movie/show hits are appended to
the native Movies/Shows groups and deduplicated by TMDB GUID, with normalized
title/type/year only as a fallback.

External cards use the standard poster primitive with a small request-state
badge. Search cards carry a fallback artwork URL and, when no artwork loads at
all, a placeholder with the title (`PosterArtwork.placeholderTitle`). Their routes open dedicated request-only details: no play, download,
watched, or context-menu actions are present. Status is resolved from Seerr's
media, request, and per-season records and is refreshed after a request and when
returning to the foreground.
A season's state comes from its own per-season record or request. The show's
`partiallyAvailable` status never stands in for a season: it means some other
season is in Plex, so a season with no status of its own is requestable (#62:
a missing season read "Partial" with no Request button). The tvOS season page
makes its episode rows focus stops, so a season that cannot be requested still
has content to focus. TMDB often lists a renewed season before any episode: the
season page then says no episodes have been announced (never "0 episodes"), and
on tvOS its status pill is a no-op focus stop so focus never strands on the tab
bar (1.8.1: an approved season with no episodes looked like an empty page).
Search suppresses media Seerr marks fully available or blocklisted; partial,
pending, processing, and otherwise requestable records remain visible.

TV requests respect Seerr's partial-request setting. A season route requests
only that season when partial requests are enabled; otherwise it requests all
missing seasons. Whole-show detail always offers all missing seasons.

## Missing Seasons On Plex Shows

Online Plex show details request GUIDs. Missing-season enrichment runs only when:

- Seerr is connected for the current Plex profile and its bound server;
- live Plex metadata is in use, not cached offline metadata; and
- the Plex show has an exact `tmdb://` GUID.

Dusk fetches that exact Seerr TV record, removes season numbers already present
in Plex, and sorts the remaining request-only seasons into the same grid.
Never use fuzzy title matching here: a false match could submit a request for the
wrong series. Seerr failures are ignored so Plex detail loading remains intact.

## Invariants And Traps

- Never send the Plex token before the user confirms the exact normalized host.
  Confirmation cannot override the transport rule: public destinations require
  HTTPS, including for token reauthentication.
- Redirects stay on the same host. HTTP may upgrade to HTTPS. HTTPS must not
  downgrade, and a different host is refused, so a credential or session cookie
  cannot leak. A redirect to `/login` is not followed.
- Keep session cookies in Keychain and the non-secret base URL/server binding in
  UserDefaults.
- A 401 re-signs in once with the account's login (Plex token, or the stored
  Jellyfin password). Seerr answers a request without a session with **403**,
  not 401 (`isAuthenticated()` middleware), so the one 403 that means "session
  gone" is the one from `GET api/v1/auth/me`, which needs no permission:
  `refreshConnectionStatus` (launch, profile change) re-signs in on it. Every
  other 403 remains a permission/quota error and must not be mistaken for an
  expired session; a session that expires mid-run still surfaces Seerr's 403
  message until the next refresh. A failed re-sign-in maps through `mapLogin`
  (one attempt, no loop).
- Never pass Seerr items into playback, download, offline-sync, or Plex
  watch-state code.
- Never let Seerr availability suppress a Plex item; Plex wins deduplication.
- Artwork follows Seerr's own web app: `/imageproxy/tmdb/...` only when the
  public `cacheImages` setting is on (the proxy is a 404 "Image caching is
  disabled." otherwise, Seerr's default), else TMDB's public CDN
  (`https://image.tmdb.org/t/p/<size><path>`). The other source stays as a
  fallback, because the proxy also fails on Overseerr (no `/tmdb` segment), a
  pinned self-signed certificate (the image loader does not use Seerr's pins),
  or a forward-auth proxy (images carry no Seerr cookie).
- Preserve reverse-proxy subpaths when building endpoints.

## Verification

Compile both the iOS and tvOS schemes after changes. On-device checking should
cover a Plex-enabled Seerr, a Jellyfin-backed Seerr (connect, wrong password,
silent re-sign-in after the session is pruned), an unauthorized Plex Home member, reconnect after a
session expires, pending/approved/available states, partial TV requests, an
offline Plex show, and a show with an exact TMDB GUID plus missing seasons.
