# Dusk Plex Provider

Plex side of the data layer: requests, endpoints and Plex wire facts. The
neutral layer (provider layering, the server pool with Plex sign-in, Plex Home
and remote streaming, identity, merging) is `docs/data-layer.md`; Jellyfin is
`docs/providers-jellyfin.md`.

## Request And Decode Helpers
Files: `Providers/Plex/PlexServerRouter.swift` (routing and self-healing),
`Providers/Plex/PlexClient.swift` (the four `URLSession`s, `X-Plex-*` headers,
sending one attempt and mapping its status, URL and decode helpers) and the
facade's entry points in `MediaService+Networking.swift`, which forward to them.
- Use `plexTVRequest<T>` for `plex.tv` JSON.
- Use `rawServerRequest` for server calls. It takes an optional `serverID:`,
  resolves that server's `ServerSession` from the pool (nil = the
  primary), applies **that server's** token, recovers auth, re-probes the
  endpoint, and returns `Data`.
- Use `fetchMetadata<T>` for `MediaContainer.Metadata`.
- Use `fetchDirectories<T>` for `MediaContainer.Directory`.
- `MediaContainer.Hub` rows come from the home facet (`PlexHomeRows`, reached
  through `MediaService.home(on:)` in `MediaService+Hubs.swift`); search's
  `/hubs/search` groups come from the catalog facet (`PlexCatalog`).
- The fetch helpers decode through `pool.decoder(for: serverID)`. A DTO carries
  no server id: pass the resolved server id to its mapper, which stamps it. Items
  still decoded as domain types (the transitional `PlexItemDecodingBridge`) get
  it from that decoder. A hand-rolled `JSONDecoder` loses that stamp and
  produces unattributable items — always go through the pool.
- Use `decodeJSON(_:from:)` so decode failures become `MediaServiceError`.
- Use `buildURL(base:path:queryItems:)` for query parameters.
- `PlexTransportSecurity` is the credential transport boundary (code outside
  `Providers/` reaches it through `TransportSecurity`). Plain HTTP is
  a normal transport like in Plex's own apps (owner's decision 2026-11-10,
  replacing #36's HTTPS-only rule and 93b2243's identity-gated last resort):
  a token goes to any `http`/`https` URL with a host; HTTPS wins through the
  ranking, not through refusal. What stays absolute: a token never follows a
  redirect to a different host, and never follows an HTTPS → HTTP redirect
  (`allowsRedirect`, applied by every Plex session delegate, downloads
  included). Request executors, probes and direct image/subtitle/download/media
  fetches validate header/query/Seerr-JSON credentials before sending; add the
  same validation to any new fetch path that bypasses `executeRequest`.
  `PlexTransportSecurityTests` + `ConnectionSelectionTests` cover it without
  opening sockets.
- `applyHeaders(to:token:)` centralizes Plex headers, platform/device metadata,
  and optional `X-Plex-Token`.
- Plex requests should identify Dusk consistently with the stable client
  identifier, product/version, platform, and device name headers expected by
  Plex. Keep header changes centralized in `applyHeaders`.

Pitfalls:
- `rawServerRequest` needs a connected server: either the one `serverID` names
  or the primary.
- Pass the item's `serverID` through. A call that falls back to the primary for
  an item that came from another server reads the wrong library, and with
  colliding rating keys it can silently read the *wrong item*.
- Keep the account token (`primaryAccountToken`), the active token (the Home
  member's, else the account's) and server tokens distinct. Home
  membership/switch calls use the account token, `plex.tv` resources use the
  active token, and per-server APIs use that server's token. Each Plex
  account has its own pair; an account's plex.tv call (its `/user` for watch
  history included) goes out with that account's tokens, never the driving
  account's.
- Several Plex accounts (docs/accounts/equal-accounts-plan.md §4.3):
  `PlexAccountDirectory` (in `PlexProviderFactory.swift`) holds one
  `PlexAccountProvider` per roster id over the one `PlexClient`; each has its
  own `PlexAccountState`, `PlexAccountSession`, router and keys
  (`PlexAccountKeys`: `plex` = the legacy names, `plex-<8 hex>` suffixed).
  `plex` always exists (the signed-out session). A server's provider is built
  on the router of the account that brought it (`ServerSessionSeed.accountID`);
  facade server routes go through `plexRouter(forServer:)`, plex.tv routes
  without a server through `plexTVAccount` (the driving Plex account, else the
  first signed-in one). Never reach for "the" Plex account.
- A Plex account that does not drive bootstraps its Home in the background
  (`bootstrapInBackground`, from the connect pass and Add Server) on the member
  chosen when it was added (`PlexSignInPayload`, remembered). The sign-in flow
  (`PlexSignInFlow`) runs on an account of its own and can work from the token
  alone: `homeUsers`, `memberToken`, `result` (identity = plex.tv uuid, the
  duplicate check; `PlexAccountIdentity.<id>` is written only online).
- Plex is inconsistent: optional fields, int-or-bool flags, unknown media types,
  and multiple person id shapes are normal.
- Do not log token-bearing URLs. Use sanitized playback URL logging where it
  exists.
- Be intentional about cache policy; `MediaService` uses `AppImageCache.shared`.

## Library, Search, Hubs, And Detail Endpoints
Files: the facade routes in `MediaService+Library.swift`, `+Collections`,
`+People`, `+Extras`, `+Photos`, `+Ratings`; the Plex requests in
`Providers/Plex/PlexCatalog.swift` (`CatalogProviding`, docs/jellyfin/04 §9) and
`PlexUserRating.swift` (`UserRatingProviding`), reached through the server's
provider (`catalog(on:)`, `userRating(on:)`). The raw routes whose callers still
pass Plex sort strings and filter parameters (`getLibraryItems`,
`getLibraryItemCount`) are in
`Providers/Plex/Facade/MediaService+PlexFacets.swift`. Hidden
libraries, merging, alternates and the next/previous episode walk stay in the
facade.

Folders (`folderPage`): `/library/sections/{id}/folder`, a subfolder with
`parent=<id>`, paged by `X-Plex-Container-Start/Size` with a `totalSize`. Folder
rows carry only `title` and a `key` holding the `parent` id; file rows are full
items with watch state (`PlexFolderRowDTO`). Sort and filter parameters are
ignored. Paging counts the server's rows, also ones Dusk can't show.

Sorts and filters are neutral (`LibrarySortOption`, `LibraryFilter`,
`LibraryFilterField`/`LibraryFilterChoice` in `Domain/LibraryBrowse.swift` and
`Providers/Core/CatalogProviding.swift`). `PlexCatalog` maps them:
`sortValue` (`titleSort`, `addedAt:desc`, …; `LibrarySortOption.plexValue` for
callers that send their own request), `queryFilters` (collection, genre, the
watch-state parameter by library kind, picked values, toggles as `=1`,
`includeCollections=1` for folding), the `offeredFilters` list, and the fixed
sort lists (`sortFields(for:)`). The grid (`LibraryItemsViewModel`) uses the
neutral routes (`libraryItems(in:…)`, `libraryLetterCounts`,
`librarySortFields`, `libraryFilterFields`, `libraryFilterChoices`), the genre
menu `libraryGenreChoices` (catalog `genreChoices`: Plex reads the section's
`genre` `/filters` row, then its values, as before) and the libraries list's
empty-library check `libraryItemCount(in:)`; the recommendation shelves, Siri
and video channels still pass Plex strings through `getLibraryItems` /
`getLibraryItemCount`, which forward unchanged to `PlexCatalog.raw…` (Plex
servers only). The watchlist's server lookup (`serverItems(guid:)`) is the
catalog's `items(matching:…)` (Plex: `/library/all?guid=`) and
`getPlaybackHistory` its `playbackHistory` (Plex:
`/status/sessions/history/all`); both send the requests they always did.

Jellyfin's catalog, Home rows, collections, library order and language defaults: `docs/providers-jellyfin.md` → Library, Search, Hubs, And Detail Endpoints.

Library:
- `getLibraries()` -> `/library/sections`, decoded as `[Library]`.
- `getLibraryItems(sectionId:start:size:sort:filters:)` /
  `libraryItems(in:start:size:sort:filter:)` ->
  `/library/sections/{sectionId}/all` with Plex pagination; filter parameters
  are sent in key order.
- `getLibraryItemCount(sectionId:filters:)` reads `totalSize`/`size` from a
  one-item page.
- `libraryGenreChoices(sectionId:)` (the genre menu) and `libraryFilterFields` /
  `libraryFilterChoices` (the sheet) read the section's `/filters` rows and a
  row's values.
- `getLibraryCollections(sectionId:)` -> `/library/sections/{sectionId}/collection`
  filter values, decoded as `[MediaCollection]` (key + title). Fetch a
  collection's items with `getLibraryItems(filters: ["collection": key])`.
  This filter view is what video libraries use for their channel rows.

Plex collections (`MediaService+Collections.swift`, movie and TV libraries):
- A collection is a metadata item of `type: "collection"` (`MediaKind.collection`);
  `subtype` says what it holds, `smart` ("1"/"0") whether a saved filter fills it,
  `index` is the tag id. Before `.collection` existed these decoded as `.unknown`
  and were dropped everywhere, which is why "collections" never showed up.
- `getCollections(sectionId:start:size:)` -> `/library/sections/{id}/collections`,
  `getCollectionItems(itemID:start:size:sort:)` -> `/library/collections/{rk}/children`
  (the collection's `key`; the server resolves a smart collection's filter here, in the
  collection's sort). That path ignores `sort=`, so a picked `LibrarySortOption` asks
  `/library/metadata/{rk}/children` first, which sorts manual collections but is empty
  for smart ones (PMS 1.43, #95) and then falls back to the collection path,
  `getCollection(ratingKey:)` -> `/library/metadata/{rk}`. The two listings return
  `MediaItemPage` (items + `totalSize`) and page with `X-Plex-Container-Start/Size`.
- An item's `Collection` tags carry `id` (= the collection's `index`) and `tag`
  (title), never a rating key: `PlexCatalog.collections(containing:)` (the "Part
  of" rows, `MediaService.collections(containing:)`) resolves them against the
  section's collection listing (id first, title as fallback). Smart collections
  never tag their titles, so they have no "Part of" row.
- `collectionMode(sectionId:)` reads the section's `collectionMode` pref from
  `/library/sections/{id}/prefs` (0 Disabled, 1 Hide items which are in collections,
  2 Show both), cached per server+section for the launch; an unreadable pref (shared
  users) counts as 2. Disabled hides every collection entry point. Hide-items sends
  `includeCollections=1` on the unfiltered library grid so Plex folds a collection's
  titles into the collection, as Plex Web does; a genre/Unwatched-filtered grid lists
  the titles themselves. Per-collection display modes are not read.
- Search still sends `includeCollections=0`.

First characters (`libraryLetterCounts`, `[LibraryLetterCount]`): `/library/sections/{id}/firstCharacter`
answers `Directory` rows `{key: "A", size: 2029}` in ascending title-sort order (only
letters that have titles; "#" for digits/symbols) and honours the same filters as
`/all` (type, unwatched, genre, collection). Cheap (<1 s on 60k titles); cumulative
sizes are exact offsets into `/all?sort=titleSort` (verified on plex-demo Stress Movies).

Extras (`MediaService+Extras.swift`, `Domain/Extra.swift`):
- `getExtras(ratingKey:)` -> `/library/metadata/{rk}/extras` for a movie, show,
  season, or episode. Rows are `type: "clip"` items with a numeric `extraType`
  (1 trailer, 2 deleted scene, 3 interview, 4 music video, 5 behind the scenes,
  6 scene/sample, 7 live music video, 8 lyric video, 9 concert, 10 featurette,
  11 short, 12 other) and the same kind as a camelCase `subtype`; `ExtraKind`
  takes the number (int or string) and falls back to the subtype. The payload is
  decoded twice (`MediaItem` + `PlexExtraFieldsDTO`) and paired by rating key in
  `PlexUserContentMapper.extras(items:fields:)`, so
  `MediaItem` carries no extra-only fields; non-clip rows are dropped.
- Each extra has its own rating key and plays like any clip (`PlaybackCoordinator.play`),
  so pre-rolls (movies only), Up Next and adjacent-episode controls never apply. Its
  content key is instance-only (guid-less clips never merge across servers), so an
  extra always plays from the server whose page listed it.
- Not confirmed against a real PMS: whether `/extras` pages or also lists Plex's
  online (non-local) trailers; whatever the server returns is shown.

Hubs and search:
- `getHubs()` -> `/hubs`.
- `HomeRow.libraryID` decodes int-or-string; `resolvedLibrarySectionID`
  falls back to the paging key, then the numeric suffix of `hubIdentifier`
  ("movie.recentlyadded.3" -> "3") because not every server sends the field.
  That id is what lets Home group a library's rows together.
- Every Plex string rule about a row runs once, in `PlexHubMapper`, and lands
  on the row as `kind` (continue watching / next up / playlists / recently
  added / other), `libraryScope` (section, unresolved library row, global),
  `mergeKey` and `canHide`. `HomeHubFilter`, `HomeHubArrangement`, `HubMerge`
  and `HomeViewModel.isRecentlyAddedHub` read those fields, never
  `hubIdentifier`/titles. The rules read only fields a merge keeps from its
  representative, so a merged row classifies as its representative did.
  Pinned by `PlexHubFixtureTests` (`DuskTests/Fixtures/Plex/plex-hubs-*.json`).
  `MediaItemMerge`, `LibraryRecommendationsViewModel` and
  `HomeWatchlistPlacement` still read the strings themselves.
- Build a changed hub with `HomeRow.replacingItems(_:)`, not the memberwise
  init: the init drops any field the call site forgets.
- `getLibraryHubs(sectionId:count:)` -> `/hubs/sections/{sectionId}` with
  `includeGuids=1`.
- `getContinueWatching()` -> `/hubs/continueWatching`, flattened from hubs.
- `getHubItems(hubKey:start:size:)` follows the hub key and merges `Metadata`
  plus `Directory`.
- `search(query:)` -> `/hubs/search` with `limit=10`, no collections, and GUIDs,
  wrapped as `[SearchSection]`.

Account library order (`MediaService+LibraryOrder.swift`, `LibraryOrderStore`) —
the user's library order is **not** a PMS setting. It lives on plex.tv, per Plex
account, in the `experience` user setting. Order, pinning, and hiding are all the
same array: `sidebarSettings.pinnedSources`. Array position is the order.

The facade routes to the account's `AccountPreferencesProviding`
(`Providers/Plex/PlexAccountPreferences.swift`, through `PlexAccountTransport`):
one read (`libraryLayout()`) or one read-then-write (`saveLibraryLayout`). The
store holds only the neutral `AccountLibraryLayout` (server, library key, hidden,
in account order); `LibraryOrderArrangement` applies it to the sections. The raw
blob and `PlexPinnedSource` entries stay inside the provider, which re-reads them
for every write (`PlexPinnedSourceArrangement` builds the new list). The facade
picks the servers whose pins may be rewritten; the provider may only drop more.

- Read: `GET /api/v2/user?includeSubscriptions=1&includeProviders=1&includeSettings=1&includeSharedSettings=1`
  with the account token. `settings` -> the entry with `id == "experience"` ->
  `value` is a **stringified** JSON document -> decode it, then read
  `sidebarSettings.pinnedSources`.
- Write: `POST /api/v2/user/settings?sharedSettings=1`, `Content-Type: application/json`,
  body `{"value": "<stringified array of setting objects>"}` where the array holds
  one `{id:"experience", type:"json", value:"<stringified blob>", hidden:true}`.
  Double-stringified in both directions; that is Plex Web's own shape.
- A `pinnedSources` element carries `key`, `sourceType`, `machineIdentifier`,
  `providerIdentifier`, `directoryID`, `title`, `serverFriendlyName`, `isHidden`,
  and cloud/ownership flags. `key` is
  `["source", sourceType, machineIdentifier, providerIdentifier, directoryID]`
  joined with `--`. `machineIdentifier` is the PMS machine id, or the literal
  `"myPlex"` for cloud providers; `providerIdentifier` is
  `com.plexapp.plugins.library` for real PMS libraries.
- `sourceType` maps from the section type: movie->movies, show->tv, artist->music,
  photo->photos, clip->videos.
- Effective order (`LibraryOrderArrangement.effectiveOrder`, over the
  `AccountLibraryLayout` that `PlexExperienceSettings.layout` makes of the PMS-library
  entries): take the entries for **every enabled server's** machine id that are not
  hidden, in array order, map (`machineIdentifier`, `directoryID`) to the section, then
  append every section the array does not mention (server priority first, then
  the server's own order). No entries at all means plain `/library/sections`
  order per server. The pairing must include the machine id: `directoryID` is a
  per-server counter, so keying on it alone aliases two servers' sections.
- Merge on write (`PlexPinnedSourceArrangement.merged(existing:reordered:machineIdentifiers:)`,
  in `Providers/Plex/PlexPinnedSource.swift`):
  the participating servers' entries collapse into **one** contiguous block placed
  where the first of them was — the user's order is one cross-server list, not one
  block per server. Entries for cloud providers, disabled servers, servers that are
  not connected, and servers whose sections fetch **failed** are carried through
  verbatim. `writeOrder(userOrder:existing:servers:)` takes the participating servers
  keyed by machine identifier, because a never-pinned section's new entry has to be
  built from *its own* server; a section whose server is missing is skipped, never
  guessed at.
- HARD INVARIANT: never write entries for a server whose sections could not be
  read. A failed fetch looks exactly like "this server has no libraries", and the
  write would unpin that server's libraries in every Plex client.
  `LibraryOrderStore.machineIdentifiers` is the set that answered **with at least
  one section** and `failedServerIDs` the set that failed; the write path
  intersects them (the facade does this and hands the provider the set, which may
  only narrow it to servers still in the pool). A server that answered with *nothing* is in neither: it has no
  pins to write, and an empty answer is also what a still-scanning or half-started
  server returns, so it must not be able to delete what the account has pinned
  for it.
- `LibraryOrderStore` caches per `"<connected serverIDs in priority order>|<profileID>"`
  — priority order, not sorted, because reordering Server Priority changes the
  unpinned tail and must invalidate the cache — and commits each
  server's sections the moment they land (`applyServerSections`), so the library list
  paints from the first server rather than the slowest. `sections` is reassembled in
  server-priority order each time. Identify a section by `orderedSectionIdentities`
  (`Library.id`, `"<serverID>|<key>"`), never by the bare section key — those
  are per-server counters that collide.

Traps:
- The write is a **full-blob replace**. Read the whole `experience` document,
  mutate only `sidebarSettings.pinnedSources` (plus `hasCompletedSetup`), and POST
  it back. A partial POST wipes the user's Plex Web home customization.
- Preserve `schemaVersion` exactly as read and never invent one — writing a newer
  value disables syncing in other clients.
- Preserve other servers' and cloud (`myPlex`) entries. Dropping them unpins those
  sources everywhere.
- A 404 or a missing `experience` setting means "never customized", not an error.
  Fall back to server order and keep browsing usable.
- Last writer wins. Re-read the blob immediately before every write; never write
  from cache.
- Decode the blob into `DuskJSONValue`, not a strict `Codable` struct: unknown keys
  must survive the round-trip.
- The setting is per **account**, not per server. One flat list spans every server
  and provider, and Plex Home members each have their own (their own token), so the
  cache identity has to include the profile.
- Both calls pass `timeoutInterval: 6` to `rawPlexTVRequest` instead of the session's
  15s default. Home and Libraries await the read before their first paint, so a
  LAN-only session (PMS reachable, internet not) would otherwise hold that paint for
  the full 15s. Keep any future plex.tv call that blocks a first paint on the same
  short timeout.

Detail and hierarchy:
- `getMediaDetails(ratingKey:)` -> `/library/metadata/{ratingKey}` with markers
  and GUIDs; this feeds detail screens, exact Seerr matching, and playback
  resolution.
- `getSeasons(showKey:)` and `getEpisodes(seasonKey:)` use
  `/library/metadata/{ratingKey}/children`.
- `getNextEpisode(after:)` walks current season episodes, then later seasons.
- `getMediaDetailsPayload` returns the raw details payload. Downloads make the
  same details and children reads through `PlexMetadataSnapshotFormat.fetchRequest` for
  `MetadataSnapshotCache`; keep the two in step.

Subtitle search and download (`MediaService+Subtitles.swift` routes to the
item's server's `SubtitleSearchProviding`; Plex requests in
`Providers/Plex/PlexSubtitleSearch.swift`, Jellyfin's in
`Providers/Jellyfin/Facets/JellyfinSubtitleSearch.swift`):
- Plex Media Server proxies OpenSubtitles, so Dusk needs no OpenSubtitles
  account, API key, or rate limiting of its own.
- `search(itemID:languageCode:hearingImpaired:forced:)` ->
  `GET /library/metadata/{ratingKey}/subtitles?language=&hearingImpaired=0|1&forced=0|1`,
  decoded through `StreamResponse<SubtitleSearchResult>`. `language` is the
  ISO 639-1 code Plex Web sends (`en`); servers also accept 639-2 (`eng`), and
  the value is only trimmed/lowercased, never mapped. Servers may answer
  `size: 0` with no `Stream` array, which decodes to `[]`.
- `install(_:itemID:)` -> `PUT` on the same path with
  `key` plus the optional `codec`/`language`/`hearingImpaired`/`forced`/
  `providerTitle`/`title` params, sent only when the result carries them. The
  server fetches the file, writes it as a sidecar, and refreshes the item; the
  200 body is empty. Refetch `getMediaDetails(ratingKey:)` to see the new track.
  `PlexSubtitleSearchRequestTests` pins both requests.
- The PUT passes `timeoutInterval: 30` to `rawServerRequest` because the provider
  round-trip routinely exceeds the session's 15s request default. 30s is also the
  session's `timeoutIntervalForResource`, so it is the practical ceiling.
- Jellyfin: `docs/providers-jellyfin.md` → Library, Search, Hubs, And Detail Endpoints (subtitle search).
- `externalSubtitleURL(for:)` builds the item's server base URL + `stream.key` +
  `X-Plex-Token` for sidecar streams (`kind == .subtitle` with a non-nil `key`) so the
  engine can attach them via VLCKit `addPlaybackSlave`. Server token, never the
  account token; log only through `sanitizedPlaybackURLString`.
- `canDownloadSubtitles(serverID:)` gates the affordance per server: the server
  has a `subtitleSearch` facet and `permissions.canInstallSubtitles` (Plex: an
  owned server and a non-restricted Home user; Jellyfin: subtitle management).
  Everyone else never sees the entry point instead of a 403.

Where to edit:
- Browse/library/detail endpoints: `Providers/Plex/PlexCatalog.swift`, routed from
  `MediaService+Library.swift` (and `+Collections`, `+People`, `+Extras`, `+Photos`).
- Cast/person endpoints: `MediaService+People.swift`; account/history endpoints:
  `MediaService+History.swift`.
- Direct play/transcode/remux URLs and stream selection: routes in
  `MediaService+Streams.swift`, Plex requests in
  `Providers/Plex/PlexPlayback.swift`; playback progress and watch state:
  `MediaService+WatchState.swift` routes them to the server's
  `UserDataProviding`, whose Plex requests (`/:/timeline`, `/:/scrobble`,
  `/:/unscrobble`) live in `Providers/Plex/PlexUserData.swift`.
- Home, Continue Watching and library hub rows: `MediaService+Hubs.swift`
  (routes) and `Providers/Plex/PlexHomeRows.swift` (the Plex requests), rows
  mapped by `Providers/Plex/Mappers/PlexHubMapper.swift`.
- Subtitle search/download endpoints: `Providers/Plex/PlexSubtitleSearch.swift`
  (Jellyfin: `JellyfinSubtitleSearch.swift`), routed from `MediaService+Subtitles.swift`.
- Account-level plex.tv settings (library order, language defaults):
  `MediaService+LibraryOrder.swift` / `+LanguageDefaults.swift` route to
  `Providers/Plex/PlexAccountPreferences.swift`, with the shared state in
  `LibraryOrderStore.swift`.
- New response shapes: a DTO in `Dusk/Sources/Providers/Plex/DTO/` plus its
  mapping in `Providers/Plex/Mappers/`; the domain type gets a memberwise
  initialiser, not `Decodable`.

## Live TV And Guide Endpoints

Files: `MediaService+LiveTV.swift` (discovery across servers, and routes),
`Providers/Core/LiveTVProviding.swift` (the facet), `Providers/Plex/PlexLiveTV.swift`
(every Plex Live TV request and the tune), `Providers/Plex/PlexLiveChannelMatcher.swift`
(filing airings under channels), `Domain/LiveTV.swift` and `Domain/LiveTVDevice.swift`
(the `Live*` models, memberwise only), `Providers/Plex/DTO/PlexLiveTVDTO.swift`
(every Live TV response shape and its lenient decoding) and
`Providers/Plex/Mappers/PlexLiveTVMapper.swift` (DTO → `Live*`, including the
id/time fallbacks, tune media and the server id on `LiveTVProvider`). Jellyfin's files are listed under its own part below.
Jellyfin: `docs/providers-jellyfin.md` → Live TV.

- Routing: each `MediaService` Live TV method resolves the facet of the
  source's server (`liveTV(for:)`: the source's `serverID`, else
  `liveTVServerID`) and calls it. A source whose server the pool does not know
  (an IPTV source, `IPTVImages.serverID`) gets no facet: nothing is sent, the
  call throws `noServerConnected` (`liveTVLineup` files nothing). This replaces
  the `isIPTV` guards that kept IPTV away from Plex calls.

- Live TV uses one server only (v1): the highest-priority connected server
  whose `/media/providers` lists an EPG provider. Every connected server is
  asked, the provider carries that `serverID`, and all channel/grid/tune calls
  go back to it. Discovery only latches once a DVR is found; "none" is
  re-checked whenever the connected servers change.
- Discovery (`discoverLiveTVProvider` → `LiveTVDiscovery`) is `.found`,
  `.none` (every server answered without a DVR; 401/403/404 and an unreadable
  list count as answers) or `.inconclusive` (a server timed out, 5xx'd or
  dropped and no other has a DVR). `LiveTVViewModel.discover()` retries an
  inconclusive pass with backoff (2s doubling to 60s) on its own shell task,
  never behind the library load. 1.7.2 (4) hid Live TV for the session after
  one slow or failed `/media/providers`, because a4ef6ea stopped re-sending
  timed-out requests and nothing else asked again.
- A pass decides once a DVR is found and every higher-priority server has
  answered, or after a 2s grace, so an unreachable server can't hold the tab
  back. `/media/providers` runs on `slowQuerySession` (its own connections,
  120s budget) so it never queues behind Home's slow reads.
  The provider advertises its grid path and DVR identifier; do not hard-code
  `tv.plex.providers.epg.*` identifiers.
- Load stations from the provider's `/lineups/dvr/channels` path and currently
  airing programs from `/watchnow/all`.
- The guide grid takes a time range with no `channelGridKey`
  (`grid?endsAt>=<start>&beginsAt<=<end>`, sent as the strict, percent-encoded
  `endsAt%3E=` / `beginsAt%3C=`) and then answers for every channel at once,
  like Plex Web (`getLiveTVGuideAirings`, checked on PMS 1.43.5 XMLTV). The
  older form, ONE `channelGridKey` plus `date=yyyy-MM-dd` per channel
  (`getLiveTVGuide(dates:)`), answers only for the last of repeated
  `channelGridKey` values and nothing for comma lists; it stays as the fallback
  when a server ignores the range (nothing at all for today and tomorrow), and
  for the player's schedule. Plex drops airings that already ended (only the
  one still on is kept), so there is no Plex past beyond recordings.
- `LiveTVViewModel` loads the Plex guide continuously, like an IPTV source:
  one ranged request per local day, today + tomorrow first (refreshed every
  15 min), then the following days 3 at a time (every 3 h) until a day comes
  back with nothing at all, 21 days, or 20 000 airings. The section draws its
  whole guide on one axis (`timelineWindow(of:)`); the day menu only scrolls.
  Past days in the menu exist only while an IPTV source has catch-up.
- Catch-up on Plex: Plex has none. A past airing (`LiveProgram.guid`,
  `plex://…`) is playable only when `/library/all?guid=` on the DVR's server
  finds a library copy (`liveTVRecording`, normally the DVR recording);
  `LiveTVViewModel.findRecordings` looks up ended airings, 40 per pass,
  caching hits and misses per guid. Unverified against a real DVR: that EPG
  airings carry the same guid as their matched recording. `LiveTVViewModel.load()` refetches when the
  guide is 15 minutes old, the day changed or the selection changed, else just
  trims ended programs; the view calls it on appearance and scene activation
  and `keepFresh()` re-checks every minute while it is on screen. Issue #17:
  a date captured at launch kept an Apple TV on an old day, and the
  calendar-day window showed only the last hour of the evening.
- Grid items list every airing in `Media`; the facet's
  `lineup(source:channels:programs:)` (Plex: `LiveTVLineup(provider:channels:programs:)`,
  `MediaService.liveTVLineup` for features) splits them into one program per airing and files each through
  `PlexLiveChannelMatcher`: identifiers first (`gridKey`, `channelIdentifier`,
  `channelID` against the channel's `gridKey`/`id`/`identifier`/`key`), then
  channel number, call sign and title only when they name exactly one channel.
  Which key a provider uses is not uniform (issue #17: HDHomeRun lineup with
  an empty guide; its real response shape is still unconfirmed).
- A channel is always tunable, with or without guide data: tune with a nil
  program. On tvOS every row leads with a focusable channel card (Watch Live)
  in line with the program cards: a Watch button in the row header was never
  reached by focus, and a row with nothing focusable stops focus moving down.
  Guide cards use the system `.card` style (no stacked `.hoverEffect`) plus a
  lighter neutral platter on focus for artwork-less tiles.
- The program sheet's Watch Live parks the request and plays it from the
  sheet's `onDismiss` (the `PhotoBrowserView` pattern): presenting the player
  while the sheet was still dismissing never started it on tvOS. The sheet
  opens with Watch Live focused on tvOS.
- Tuning is `POST /livetv/dvrs/{dvrID}/channels/{channel-id}/tune`. The channel
  `id` from the lineup is Plex's internal DVR mapping key; never substitute the
  display-only `vcn` value. Send a distinct `X-Plex-Session-Identifier` with the
  tune request and reuse it for timeline keepalives. Plex server
  versions return playable media under direct Metadata or nested
  `MediaSubscription > MediaGrabOperation > Metadata/Video`; nodes can be
  objects or arrays, so decoding must tolerate every form. Numbers are not
  typed either: PMS 1.43 (Threadfin/HDHomeRun tuner) sends `Media.id`,
  `Part.id` and `Stream.id` as strings, so `TuneMedia`/`TunePart`/`TuneStream`
  read every number leniently. A strict `Int` used to drop the whole Media and
  play the session as codec-less media through VLCKit.
- A refused tune has no session key: the grab operation carries
  `status: "error"`, an `error` text and, for a busy tuner, `Conflicts`
  ("The recording conflicts with other recordings"). `tuneFailureMessage`
  turns that into "All tuners are in use…". One-tuner devices are common
  (Threadfin defaults to 1). Plex keeps a channel's tuner session for ~3–4
  minutes after the last consumer stops, and a re-tune of the SAME channel
  reuses it (it is shared between viewers), so Dusk stops only its own
  consumer transcode and never the `/livetv/sessions` static transcode.
- Direct play first (`liveTVDirectPlayURL`): when the tuned stream plays in
  AVPlayer as is (`TuneMedia.supportsLiveDirectPlay`: MPEG-TS, progressive
  8-bit H.264, AAC/AC-3/E-AC-3/MP3), Dusk sends a `directPlay=1` decision for
  the session with `session` = the tune's `X-Plex-Session-Identifier` and
  plays the answered `Part.key`,
  `/livetv/sessions/{uuid}/{sessionIdentifier}/index.m3u8`: the grabber's
  copy of the tuner stream in 1 s TS segments, no second transcoder. That
  playlist 404s ("Failed to find consumer") until such a decision registered
  the consumer. Strip the `X-Plex-Incomplete-Segments=1` Plex puts on the key.
  `transcodeSessionID` is nil (nothing to ping/stop). An engine error on it
  re-tunes once through the transcoder (`startLiveDirectPlayFallbackWatch`).
- Why not the transcoder (PMS 1.43.5, 2026-11-12): Live TV media has no
  bitrate, which Plex counts as 2147483647 kbps. On a connection Plex calls
  WAN (everything through the plex.mvr.bz reverse proxy, Tailscale) that
  "exceeds" `WanTotalMaxUploadRate`, and Plex rewrites the request to a
  1280x720 quality-99 VAAPI re-encode with direct stream disabled, whatever
  `directStream`/bitrate/resolution the client sends (log: "Reducing playback
  quality … disable video DS"). Direct play has no such cap. Cold Threadfin
  tune in the simulator: playing after 11.9 s transcoded vs 5.8 s direct.
- Otherwise feed the `/livetv/sessions/{sessionID}` key to Plex's universal
  HLS decision/start flow with direct stream enabled (MPEG-2/interlaced
  broadcast video, MP2 audio). The session key is a virtual resource, not a
  library file.
- Program-guide history is metadata, not a recording catalogue. A tuned HLS
  session can seek only inside Plex's sliding time-shift window; never imply
  that an arbitrary past guide item is playable.

## Playback URL Handling
Files: `Providers/Plex/PlexPlayback.swift` (requests), routed by
`MediaService+Streams.swift`.
- Direct play uses `{connection.baseURL}{part.key}` — the connection of the
  server the item came from — plus `X-Plex-Token` in the URL
  query because AVPlayer/VLCKit load the URL directly.
- Manual video transcoding uses Plex's universal transcoder flow:
  `/video/:/transcode/universal/decision` first, then
  `/video/:/transcode/universal/start.m3u8` when the decision allows it.
- Non-original quality presets force `directPlay=0`, `directStream=0`,
  `protocol=hls`, a Generic client profile, and an H.264/AAC HLS transcode
  target. Do not add HEVC to the current mpegts HLS target without validating
  the resulting package on iOS and tvOS AVPlayer.
- Decision code `1001` means transcode available, `1000` means direct-play only,
  and codes `>= 2000` are treated as failures.
- Transcode start URLs also carry `X-Plex-Token` in the query because playback
  engines do not use `MediaService` request headers.
- Never log raw playback URLs; use `sanitizedPlaybackURLString(for:)`.

## Watchlist (plex.tv Discover; Jellyfin favourites)
File: `MediaService+Watchlist.swift` (load, server matching, optimistic edits),
routed to the account's `WatchlistProviding` = `Providers/Plex/PlexWatchlist.swift`
(the Discover and plex.tv calls) or `Providers/Jellyfin/Account/JellyfinWatchlist.swift`;
the bookmark and menu item ask the account for a title's entry
(`MediaService.watchlistEntry(for:)`); models `Domain/Watchlist.swift` (`WatchlistEntry`,
`WatchlistAvailability`, `HomeLayoutHub`), shared state
`MediaService/WatchlistStore.swift` (`media.watchlist`).
- Account-level, on `https://discover.provider.plex.tv` (`PlexWatchlist.discoverBase`,
  the mock's `/discover` prefix in screenshot mode), with the active profile's token.
  Verified on a real account 2026-10-25: `GET /library/sections/watchlist/all?sort=watchlistedAt:desc`
  (paged, `totalSize`), `PUT /actions/addToWatchlist|removeFromWatchlist?ratingKey=`
  (idempotent, 200 + empty container), `GET /library/metadata/{rk}` (has the `Guid`
  array: tmdb/imdb/tvdb), `GET /library/metadata/{rk}/availabilities` (`Availability[]`
  with `title`, `offerType` subscription/buy/…).
- The discover `ratingKey` is the hex id that ends a modern item's `plex://movie|show/…`
  guid, so adding a server item needs no lookup. Legacy-agent / `local://` items have
  none and get no bookmark (`WatchlistEntry.discoverRatingKey`).
- Matching to servers: `GET /library/all?guid=plex://…` per title per connected
  server, 4 at a time, skipping hidden libraries; the highest-priority server wins.
  Misses are cached 30 min per server, hits are re-read every load (progress). No
  tmdb/title fallback for legacy-agent libraries yet.
- Loads beside Home (never gating its first paint), reused for 2 min unless forced
  (pull-to-refresh, an add without a known server item). A running load is only
  joined for the same server set: one started before a server connected cannot match.
- Jellyfin favourites: `docs/providers-jellyfin.md` → Watchlist.
- Failure is quiet: `.unavailable` = no Home row, no bookmark. Discover calls never
  trigger the fresh-auth retry (a 401 there is "no Watchlist for this profile").
- **plex.tv keeps the `experience` setting per `X-Plex-Product`.** Dusk's own copy
  (product "Dusk") holds only the sidebar; Plex Web's holds `homeSettings.hubs`
  (`hubIdentifier`, `server.machineIdentifier`, `isHidden`, `hasCustomizations`). The
  Watchlist reads Plex Web's copy for Home placement; Plex's watchlist row is
  `home.watchlist`.
- **Current Plex Web (4.163) no longer renders Home from `homeSettings.hubs`**: it only
  migrates it (`hasCustomizations` → `autoHomeHubsEnabled=false`). Hiding a Home row is
  per server: `GET /hubs/sections/{id}/manage` lists the library's rows by kind
  (`movie.curated`, `custom.collection.<section>.<id>`), and
  `PUT …/manage/{identifier}?promotedToRecommended=&promotedToOwnHome=&promotedToSharedHome=`
  (all three, 1/0, as Plex Web sends them) sets them. `GET /hubs` rows usually lack
  `librarySectionID`, and their identifier is kind + section + variant
  (`movie.curated.2.1`), so the trailing number is NOT the section
  (`ManagedHub.matches`). Owner-only. See `MediaService+HomeRows.swift`
(permission, routes) and `PlexHomeRows.managedRow(for:source:libraryIDs:)`.

## Playlists
File: `MediaService+Playlists.swift` (routes, store loading), Plex requests in
`Providers/Plex/PlexPlaylists.swift` behind `PlaylistProviding`
(`MediaService.playlistFacet(on:)`), models `Domain/Playlist.swift`
(`Playlist`, `PlaylistEntry`, `PlaylistAddResult`), shared state
`MediaService/PlaylistStore.swift` (`media.playlists`).
- A playlist belongs to one server and to the signed-in (Home) user. Every call
  routes to the playlist's server; an item can only be added to a playlist on
  its own server (`server://{machineID}/com.plexapp.plugins.library/library/metadata/{rk,rk}`,
  built privately in `PlexPlaylists`).
- `GET /playlists?playlistType=video` per connected server (`streamPlaylists`,
  merged A–Z by the store); `GET /playlists/{id}/items` is paged (200 per page).
- Create `POST /playlists?type=video&title=&smart=0&uri=` (never empty); add
  `PUT /playlists/{id}/items?uri=`; remove `DELETE /playlists/{id}/items/{playlistItemID}`;
  move `PUT …/items/{playlistItemID}/move?after={playlistItemID}` (no `after` =
  top); rename `PUT /playlists/{id}?title=`; delete `DELETE /playlists/{id}`.
- Verified on a real PMS (plex-demo, 1.43.5, 2026-10-22): rename via PUT title
  (and summary) works and answers an empty 200; adding a show or season `uri`
  adds all its episodes and Plex skips ones already present (`leafCountAdded` <
  `leafCountRequested`); smart playlists answer item edits with 400 and list
  items without `playlistItemID`; the list's `duration` is milliseconds but the
  `/items` container's `duration` is **seconds**.
- `PlaylistStore` drops stale answers: every load has a generation that its
  commits must match, and edits/refreshes carry the session generation (bumped
  by sign-out and profile switches) they started in.
- `HomeHubFilter` still keeps Plex's own playlist hub off Home.
- `PlaylistEntry.playlistItemID` is the server's entry handle as a string (Plex's
  number as text, so its requests are unchanged); `id` adds `#n` to repeats that
  share a handle.

Jellyfin playlists: `docs/providers-jellyfin.md` → Playlists.

## Photo Libraries
File: `MediaService+Photos.swift`, model `Domain/PhotoItem.swift`.
- Photo sections are decoded as `PhotoItem`, never `MediaItem` (which keeps
  `type: "photo"` as `.unknown`, and that is what keeps photos off Home, Search and the
  detail routes). In JSON an album and a photo are both `type: "photo"` under
  `Metadata`; only an album's `key` ends in `/children`. Clips are `type: "clip"`,
  `subtype: "photo"`, with normal video `Media`/`Part`.
- Everything is queried through `/library/sections/{id}/all` with Plex search types
  (clip 12, photo 13, album 14): albums `type=14&parent=<album>` (no parent = root),
  an album's photos `type=13,12&parent=<album>`, root loose photos `type=13,12`, the
  timeline `type=13,12&clusterZoomLevel=1` (without it the type filter only reaches the
  root). Not `/children`: it mixes sub-albums into the photos, so a sorted, paged walk
  would bury the albums on the last page. Paging is the usual
  `X-Plex-Container-Start/Size` + `totalSize`.
- `originallyAvailableAt` is a camera-local day; `PhotoItem.displayDate` parses it
  in the device's time zone. Place names (`Place` tags) only exist when the server
  saves location names (and are admin-only by default); there is no lat/lon.
- Sources: python-plexapi `photo.py`/`library.py`, the LukeHagar plex-api-spec, and
  JSON fixtures from another Swift client measured on PMS 1.43. Not yet checked
  against a real PMS from Dusk.
- Jellyfin: `docs/providers-jellyfin.md` → Photo Libraries.

## Image URL And Data Handling
Files: `MediaService+Images.swift` (routing, fetching), `Providers/Plex/PlexImages.swift`
(Plex URLs), `Providers/Jellyfin/JellyfinImages.swift` (Jellyfin URLs),
`IPTVService/IPTVImageProvider.swift`; the facet is
`Providers/Core/ImageProviding.swift`.
- Call `media.imageURL(for: ArtworkRef, size: ImageSize)` from view models/UI
  helpers. An `ArtworkRef` is the server id plus an opaque locator (for Plex the
  server-relative path); `MediaItem.artwork` is an `ArtworkSet`, and the poster/
  landscape fallback order lives on it (`preferredPoster(for:)`, …). A ref keeps
  the call site's server, never a guessed one.
- Routing: the facade resolves `pool.connection(for: ref.serverID)` and asks that
  session's provider (`session.provider.images`), passing the session in, since
  providers hold no endpoint or token. No session (server not connected) or no
  provider (a session built outside the pool) falls back to `PlexImages`, so
  absolute-URL artwork still resolves. The `IPTVImages.serverID` sentinel goes to
  `IPTVImageProvider` before any pool lookup.
- Plex: with dimensions, URLs go through `/photo/:/transcode` using display-scaled
  pixel dimensions (`ImageDisplayScale`), `minSize=1`, and `upscale=0`.
- Jellyfin: `docs/providers-jellyfin.md` → Image URL And Data Handling.
- The transcode `url` is the server-relative path (`transcodeSourceURLString`),
  as Plex Web sends it. With the server's own absolute URL the server fetches
  itself, which 404s over a LAN address and left every poster blank at home.
- Without dimensions, `PlexImages.directImageURL` builds the server-relative URL
  without embedding a token.
- `imageRequestURLString(for:includeToken:)` accepts absolute URLs as-is and
  builds relative paths from the connection of the item's server, resolved via
  `pool.connection(for:)`.
- `imageData(for:)` authenticates URLs matching a connected server's
  scheme/host/defaulted port (`imageServerConnection`): the provider builds the
  request (`authenticatedRequest`, Plex headers + token), the facade does the
  cache, the send with its fresh-sign-in retry, and one token refresh on a 401
  (then `markUnauthorized`). Other URLs are fetched as plain binary requests.
- `DuskAsyncImage` uses `DuskImageLoader`, delegating to
  `media.imageData(for:)`.
- `AppImageCache.shared` is the shared URL cache and can be cleared in settings.
- Image cache entries have a max TTL of 3 days. Older URL cache responses are
  discarded on read and reloaded on demand.
- Player scrub previews use Plex's BIF index endpoint
  `/library/parts/{partID}/indexes/sd`, behind the marker facet:
  `media.scrubPreview(forPartID:serverID:)` (`MediaService+Markers.swift`)
  routes to `PlexMarkers` (`MarkerProviding`), which requests and parses the
  BIF file opportunistically for online playback only; failures return no
  preview source and should not affect normal image or playback behavior. The
  read has its own healing (re-authorize a missing session, one token refresh
  on 401) and never goes through `rawServerRequest`, so a missing index (404)
  cannot start connection recovery. The iOS, tvOS and Mac players all load
  previews this way.

Pitfalls:
- Transcoded image and playback URLs can contain token-bearing query
  parameters. Avoid logging them raw.
- Cache keys include the full URL, including requested dimensions.
- Keep width and height optional; callers rely on poster/art/banner/logo
  fallbacks.
