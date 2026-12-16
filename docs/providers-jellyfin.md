# Dusk Jellyfin Provider

Jellyfin side of the data layer (`Providers/Jellyfin/`), with the server facts
measured per package (`docs/jellyfin/05-plan.md`). The neutral layer is
`docs/data-layer.md`; routes, shared files and Plex's side are `docs/providers-plex.md`.

## Accounts
- **Jellyfin accounts** (`Providers/Jellyfin/Account/`, equal accounts
  EA-02J): **one account per server**, id `jellyfin-<serverID>`, a peer in the
  roster like any Plex account. `JellyfinAccountDirectory` (one per
  `MediaService`, inside `JellyfinProviderFactory`) builds one
  `JellyfinAccountProvider` per server on first use; the factory restores an
  account from its roster entry, stores a `SignInResult` the roster accepted
  (`storeAccount`, also Sign In Again), and routes a server id to its
  account. The account holds that server's saved users: one record per user
  (`JellyfinAccountRecord`, id = storage scope `jellyfin-<serverID>-<userID>`)
  in UserDefaults `JellyfinAccounts.v2` (`[{serverID, users, activeUserID}]`,
  each account writes only its own entry), the token in Keychain
  `JellyfinAccessToken.v2.<recordID>`, all through `AccountStorage`. Switch
  User moves between the saved users of the account's server; the facade
  offers it only while the account drives. The keys of 2.0 builds before the
  roster (`JellyfinAccounts`, `JellyfinActiveAccountID`,
  `JellyfinLinkedAccounts`, Keychain `JellyfinAccessToken.<id>` and
  `JellyfinLinkedAccessToken.<id>`) are dropped when the directory is built
  (`JellyfinAccountStore.dropLegacyKeys`, only when one is present): those
  installs start signed out of Jellyfin. Each record has its own random
  `DeviceId`, created when its sign-in starts (one token per DeviceId,
  03 §10.2). The pool's per-server token copy (`PlexServerAuthToken.<id>`) is
  disposable; Switch User tears the pool down and never logs a user out.
  Candidates are the typed URL and the server's `LocalAddress`; a bare host
  tries `https://host`, `http://host:8096`, `https://host:8920`, `http://host`
  in parallel and takes the first in that order that answers (an earlier one
  that times out holds the answer for up to 8 s), a typed scheme only itself. `Policy` maps to `ServerPermissions`
  (`JellyfinPolicySnapshot`) and is refreshed from `/Users/Me` on every
  connect pass. A revoked token (401) keeps the user (its scope still
  forms) and puts the account in `needsSignIn`: no Switch User, its server
  without a token, until the user signs in again.

## Library, Search, Hubs, And Detail Endpoints
Routes, files and Plex's side: `docs/providers-plex.md` → Library, Search, Hubs, And Detail Endpoints.

Jellyfin's catalog (`Providers/Jellyfin/Facets/JellyfinCatalog.swift`, J-02):
- One base `/Items` query per listing (`JellyfinBrowseVocabulary.baseQuery`:
  `parentId` = library, `recursive`, item types by library kind) serves the
  page, the count (`limit=0`) and the A–Z table, so the letter offsets match
  the grid. Sorts map onto `SortName`, `PremiereDate`, `ProductionYear`,
  `DateCreated`, `DateLastContentAdded`, `CriticRating`, `CommunityRating`,
  `Runtime`, `DatePlayed`, `Random`, with a `SortName` tiebreak; there is no
  "Your Rating" sort.
- Filters: genre (`/Genres` names), watch state (`isPlayed`, `IsResumable`),
  decade (expanded to `years`), year and content rating (`/Items/Filters`),
  resolution (`is4K` / `isHD`, only values with titles), studio (`/Studios`,
  shows too), director / actor (`/Persons`, `personIds` + `personTypes`) and
  collection (a BoxSet's member ids matched inside the library with `ids=`,
  because BoxSets are server-wide). No HDR, Dolby Vision or audio-language
  filter exists. A field's `.values(source:)` handle carries library id and
  kind (`ChoiceSource`), since `filterChoices(for:)` gets only the field.
- A–Z: 26 `nameLessThan` counts in parallel (`#` = before "A", "Z" keeps the
  rest), cached in memory per server, user and query until the total changes.
- A `homevideos` view is a photo library when it holds more photos than
  videos (two `limit=0` counts, cached for the launch); otherwise a Videos
  library.
- Folders (`JellyfinFolders`, video libraries only): `/Items?parentId=…&
  recursive=false` sorted `IsFolder,SortName`, which puts folders first, without
  photos. `IsFolder` decides, not the type: a directory with a loose picture in
  it is a `PhotoAlbum`.
- Details are `/Items/{id}`; a title without a local trailer carries its first
  https `RemoteTrailers` link as `MediaDetails.remoteTrailerURL`, which the
  hero's Trailer button opens outside the app on iOS and macOS (hidden on
  tvOS). Extras are `/LocalTrailers` then `/SpecialFeatures` (theme videos
  dropped). Episodes of a season are `/Items?parentId={season}` in
  `ParentIndexNumber, IndexNumber` order, `isMissing=false`.
- Cast members carry their person id in `Person.filter` (`personIds=<id>`),
  which `Person.personID` reads like Plex's `actor=<id>`.
- Search: one request per group (films + videos as "Movies", "Shows",
  "Episodes", `limit=10`), the same `type`s Plex's hubs use. No people group:
  Plex's actor hub never showed either.
- `items(matching:)` searches by title (and year, kind) and keeps the items
  whose `ProviderIds` match; `playbackHistory` is `DatePlayed`-sorted items
  until one predates `since` (one entry per title, not per play).
- No Rate button: `MediaService.canRate` is false while a server's provider has
  no `rating` facet.

Jellyfin's Home rows (`Providers/Jellyfin/Facets/JellyfinHome.swift`, J-04).
Jellyfin has no hub API, so each row is a fixed query (`JellyfinHomeRowSpec`):
- Rows carry the identifier, title and type Plex gives the same row of a
  library (`movie.recentlyadded.<viewID>`, "Recently Added in Movies",
  `movie`; TV `tv.recentlyadded` / `mixed`, videos `video.recent` / `clip`),
  so `mergeKey`, the library tab's string checks and a mixed account's merge
  treat both servers alike. `HomeRow.key` is `jellyfin-row/<row>/<kind>/<viewID>`,
  which `rowItems` pages.
- Home (`homeRows`): one Recently Added row per film, TV and video library
  (from `/UserViews`, so libraries the user hid in `MyMediaExcludes` are gone)
  that is not in `LatestItemsExcludes`. The row, its expansion and Show All
  all read `/Items/Latest` (episodes grouped into season or show, the user's
  "hide played" setting applied); Latest cannot page, so Show All asks for up
  to 500.
- Continue Watching: `/UserItems/Resume` and (TV libraries) `/Shows/NextUp`
  per library, so each title carries its library. One entry per show, newest
  first. A Next Up episode is dated by the user's latest played episode of
  its show (one `DatePlayed` query of 100 played episodes); undated ones go
  last in the server's order.
- Library Recommended tab (`libraryRows`): Continue Watching, Recently
  Released (films: the last year; TV: episodes by air date), Recently Added,
  Top Unwatched Movies / Top Rated TV (unplayed, `CommunityRating` ≥ 7),
  Recently Watched (played, by `DatePlayed`); videos get Continue Watching,
  Recently Added, Recently Watched. Empty rows are left out.
  `promotedLibraryRows` is the first and the third.
- Dismiss (`HomeProviding.dismissFromContinueWatching`; Plex keeps
  `PUT /actions/removeFromContinueWatching` in `PlexHomeRows`): clears the
  resume point (`PlaybackPositionTicks: 0`; Jellyfin cannot hide and keep it)
  and, for an episode, records it in UserDefaults `JellyfinDismissedNextUp`
  (`{ "<serverID>|<userID>": { seriesID: episodeID } }`, device-local) so Next
  Up leaves it out until a different episode of that show is next.
- Hide Row / Hidden Rows: only Recently Added has a switch (`canHide`); it
  writes the library id into `LatestItemsExcludes`, which other Jellyfin apps
  honour. The write re-reads `/Users/Me` and changes only that key in the raw
  `Configuration` (`JellyfinJSONValue`), because `POST /Users/Configuration`
  resets every field it leaves out and the typed DTO does not carry them all.
  Allowed when the user's policy has `EnableUserPreferenceAccess`.

Jellyfin's collections (`Providers/Jellyfin/Facets/JellyfinCatalog+Collections.swift`, J-07):
- BoxSets are server-wide, but `/Items?parentId={library}&recursive=true&includeItemTypes=BoxSet`
  lists the ones with a title in that library (a BoxSet of films and a show is
  in both), paged by the server. The library's collections, the grid's
  "has collections" probe and the filter's choices read it.
- **`/Items` ignores `parentId` when `ids=` is given** (measured on 12.4: every
  library "contains" every id). So the collection filter narrows a BoxSet's
  titles to the library by each title's `/Items/{id}/Ancestors` (the
  `CollectionFolder` id is the view id), only for the picked BoxSet.
- The page is `/Items?parentId={boxSet}` in the server's display order
  (year), or the picked sort.
- A BoxSet's titles are read once per 10 minutes (six requests at a time):
  count and noun ("5 movies"), and the poster a BoxSet without artwork
  (Jellyfin draws none) borrows from its first title.
- Items name no BoxSet, so "Part of" (`collections(containing:)`) reads the
  membership index: every BoxSet with its titles, built on first use, kept in
  memory per server and user for 10 minutes. Nothing is persisted.
- Read-only like Plex; no channels; `collectionMode` is always `.showItems`.

Account library order (Plex's side: `docs/providers-plex.md` → Library, Search, Hubs, And Detail Endpoints):
Jellyfin (`Providers/Jellyfin/Account/JellyfinAccountPreferences.swift`): the
order is the user's `Configuration.OrderedViews`, hidden is `MyMediaExcludes`
(view ids, the lists Jellyfin Web's Home settings edit), per user on its one
server.
- `/UserViews` is read with `includeHidden=true`: without it an excluded view
  disappears from Dusk entirely and could never be shown again.
- Write: re-read `/Users/Me`, send the whole `Configuration` back as raw JSON
  with only the two arrays changed (`POST /Users/Configuration` replaces the
  object, so a typed DTO would reset keys Dusk has no field for). Dusk's
  libraries take the slots Dusk's libraries hold in the server's effective
  order (`/UserViews`); Collections, Playlists and other views Dusk does not
  show keep theirs, and their exclusions stay.
- Without `Policy.EnableUserPreferenceAccess` (or on a `403`) the lists are
  kept on the device (UserDefaults `JellyfinLibraryViews.<accountID>`), seeded
  from the server's.
- Jellyfin's search ignores `MyMediaExcludes` and its items name no library
  (`ParentId` is the folder on disk), so `JellyfinHiddenLibraries` asks each
  search again per hidden view (`parentId`, same order and limit) and drops
  those hits before `HiddenLibraryFilter` sees the rows.
- Language defaults: `AudioLanguagePreference`, `SubtitleLanguagePreference`
  (ISO 639-2, mapped to 639-1 by `JellyfinLanguageCodes`) and `SubtitleMode`
  (`Smart` → Auto, `Always`, `None`/`OnlyForced` → Off, `Default` says
  nothing). `PlayDefaultAudioTrack` is ignored: it is on for every new user.

Subtitle search and download (routes and the `canDownloadSubtitles` gate: `docs/providers-plex.md` → Library, Search, Hubs, And Detail Endpoints):
- Jellyfin: `GET /Items/{id}/RemoteSearch/Subtitles/{lang}` with the ISO 639-2/B
  code (`ger`, `fre`: `JellyfinLanguageCodes.threeLetter`), filtered on the
  client for hearing impaired / forced (the server has no such filter); install
  is `POST /Items/{id}/RemoteSearch/Subtitles/{resultId}` (30 s). Needs
  `Policy.EnableSubtitleManagement` (or admin), else `403`, and a subtitle
  plugin, else every search is `[]`.

## Live TV
Routing, the lineup and Plex's side: `docs/providers-plex.md` → Live TV And Guide Endpoints.

Jellyfin (`Providers/Jellyfin/Facets/JellyfinLiveTV.swift`,
`Mappers/JellyfinLiveTVMapper.swift`, `JellyfinAPI+LiveTV.swift`; J-09,
measured on a 12.4 container with an M3U tuner and an XMLTV guide, since
jellyfin-demo has no tuner):
- One Live TV per server. `source()` is the server when the user's policy has
  `EnableLiveTvAccess` and `/LiveTv/Channels?limit=1` counts a channel;
  `/LiveTv/Info` cannot tell (`IsEnabled` always true, `Tuners` empty even
  with a tuner). 403/404 = none. `dvrID`/`gridKey` stay inert, no devices
  (one guide section).
- Channels `/LiveTv/Channels` (sorted by number like Plex); every guide read
  is one `POST /LiveTv/Programs` (no `ChannelIds` = all channels,
  `Fields=Overview,ChannelInfo`). Both bounds are inclusive, so the facet
  filters by the window and the lineup files each entry id once. `Name` is
  the show, `EpisodeTitle` the episode (→ `grandparentTitle` / `title`).
  Entries of today that ended stay in the guide.
- Tune: `POST /Items/{channelId}/PlaybackInfo` with `AutoOpenLiveStream`, no
  direct play, one HLS MPEG-TS transcoding profile (H.264; AAC/AC-3/E-AC-3).
  Always the answer's `TranscodingUrl`, never the tuner URL. The server
  copies H.264 + AAC as is (confirmed via `TranscodingInfo`); the tune counts
  that as direct play, so an engine error re-tunes with copies off. A first
  tune of a channel takes ~3–6 s (the server probes the stream), later ones
  are instant (cached probe). Live streams' `MediaStreams` all have `Index`
  -1, so the tuned media lists what the HLS delivers, not tracks.
- The play session is registered in `JellyfinServerStreams` (ping, stop
  encoding through the playback facet). Reports carry the channel as
  `ItemId` and the `LiveStreamId` (`JellyfinLiveReportKey` in
  `LiveTuneResult.reportKey`); the stopped report ends ffmpeg and closes the
  live stream on the server. A tune the player never started (viewer left or
  switched while tuning) is given back by `LiveTVProviding.release`
  (`/LiveStreams/Close`; Plex: no-op).
- Catch-up = the user's recordings (`/LiveTv/Recordings`, one list per
  minute for a lookup pass). A recording in progress names its airing
  (`ChannelName`, `StartDate`; `ChannelId` null); a finished one becomes a
  plain `Movie`/`Episode` that keeps only its title, `DateCreated` and
  `RunTimeTicks`. Match: the show (or episode) title, a start from 15 min
  before the airing to its end, a recording that covers the airing's midpoint
  (so a pre-padded recording does not also claim the airing before), plus the
  channel when the entry still names it.

## Watchlist
Routing and shared state: `docs/providers-plex.md` → Watchlist (plex.tv Discover; Jellyfin favourites).
- **Jellyfin** (decided 2026-11-28, 04 §21 row 2): the Watchlist is the active
  user's favourite films and shows (`/Items?isFavorite=true&includeItemTypes=Movie,Series`,
  newest in the library first: Jellyfin keeps no favourite date), and the
  bookmark is `POST`/`DELETE /UserFavoriteItems/{id}`. Each entry carries its
  server item (`WatchlistEntry.serverItem`), so nothing is matched; its key is
  `jellyfin://<server>/<item>`. No availabilities, no Home layout (default
  placement). Favourites carry no library id, so a hidden library does not hide
  its favourites from the row.

## Playlists
Routing and shared state: `docs/providers-plex.md` → Playlists.

Jellyfin playlists (`Providers/Jellyfin/Facets/JellyfinPlaylists.swift`, J-07),
measured on jellyfin-demo 12.4 as a non-admin user:
- List `/Items?includeItemTypes=Playlist&recursive=true` (`ChildCount`,
  `RunTimeTicks`, the server-drawn `Primary` mosaic), entries
  `/Playlists/{id}/Items` paged by 200.
- An entry's `PlaylistItemId` is its item id: repeats share it and
  `DELETE /Playlists/{id}/Items?entryIds=` removes all of them (the detail page
  re-reads then). Jellyfin appends repeats and expands a show or season itself;
  Dusk expands shows and seasons to episodes (`/Items?ids=` for the kinds), drops
  what `GET /Playlists/{id}` `ItemIds` already holds and posts the rest, so adds
  count and skip like Plex's.
- Move is `POST …/Items/{entry}/Move/{index}` with the final index: "after X" is
  X's position in the current order without the moved entry, plus one.
- Rename `POST /Playlists/{id}` `{Name}`; delete `DELETE /Items/{id}` works for
  the owner without `EnableContentDeletion`. No smart playlists.

## Photo Libraries
Plex's photo model and queries: `docs/providers-plex.md` → Photo Libraries.
- Jellyfin (`Providers/Jellyfin/Facets/JellyfinPhotos.swift`, mapper
  `JellyfinItemMapper+Photos.swift`): one `/Items` page per query. Albums are
  `PhotoAlbum` and plain `Folder` children of the album or library, by
  `SortName`; an album's media is its `Photo` and `Video` children by
  `PremiereDate, SortName` (Plex's order for EXIF-dated photos; undated ones go by name, where Plex uses the file time); the timeline is the
  library's `Photo` and `Video` items, recursive, by `DateCreated, SortName`
  descending. Albums and media send `recursive=false` explicitly: with a library
  as parent, `includeItemTypes` alone walks the whole tree.
  - The timeline sorts by `DateCreated` because the server sets it from the EXIF
    date when a photo has one and from the file otherwise, the date Plex orders
    by. `PremiereDate` is absent without EXIF, so it would put every undated
    photo last. A clip's `DateCreated` is its file date, so a clip with an older
    recording date sits by its file date.
  - The server reads the zone-less EXIF time in its own zone and stores it as
    UTC (EXIF 09:15 in Zurich is `07:15Z`). `originallyAvailableAt` is that
    instant's day in the device's zone, usually the server's.
  - No `partKey`: `photoDisplayURL` falls back to the Primary image, which the
    server already rotates by EXIF orientation. It is fetched with `fill*`, so
    the image covers the screen box instead of fitting inside it, larger than
    Plex's for photos whose shape differs from the screen.
  - No place names (Jellyfin has only latitude and longitude) and no album
    composite.

## Image URL And Data Handling
Routing and fetching: `docs/providers-plex.md` → Image URL And Data Handling.
- Jellyfin: the locator is `jf:<itemID>:<type>:<index>:<tag>`
  (`JellyfinArtworkLocator`, item id = the image's owner, so an episode's show
  poster names the series). URLs are `/Items/{id}/Images/{type}[/{index}]?tag=`
  plus `fillWidth`/`fillHeight` (display-scaled) and `quality=90`. `fill*`
  covers the box without cropping or upscaling, so the same `ImageSize` gives
  the same pixels as Plex's `minSize=1&upscale=0`; chapter images ignore `fill*`
  and use `maxWidth`/`maxHeight`. The tag makes the URL an immutable cache key.
  No token in the URL or the request (images are unauthenticated), no `format`
  (logos stay PNG). A `jf:` ref whose server is not connected falls through to
  `PlexImages` and gives an unloadable URL, i.e. the placeholder.
