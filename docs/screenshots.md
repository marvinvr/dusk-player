# App Store Screenshots

The App Store screenshots live in `screenshots/<version>/` (`iphone-6.9`,
`ipad-13`, `appletv`, `mac`). They are rendered by a separate, private tool that
builds this repo's Debug app, captures it in the simulators (the Mac app on
the Mac itself, under its own bundle ID) against a local
demo Plex server and composes the marketing panels; it writes its output back
into `screenshots/<version>/`. The demo library shows metadata and cover art
of real titles only; the player shows neutral public-domain frames, never
scenes from those titles.

## App side: DEBUG screenshot mode

`Dusk/Sources/App/ScreenshotMode.swift` is the only part of the pipeline in
this repo. It is compiled out of Release builds (`#if DEBUG`) and driven purely
by launch arguments:

| Argument | Effect |
| --- | --- |
| `-DuskScreenshotMode YES` | Signs in with a fake account token (Keychain untouched); hero rotation off |
| `-DuskScreenshotPlexTV <url>` | Replaces `https://plex.tv` (`MediaService.plexTVBase`) |
| `-DuskScreenshotJellyfin <url>` | Starts signed in to the Jellyfin mock at that address instead of Plex (see Jellyfin mode below); item ids are Jellyfin ids |
| `-DuskScreenshotJellyfinBesidePlex YES` | With `-DuskScreenshotJellyfin`: the Plex demo account stays signed in and the Jellyfin user joins it as a second account, both in memory (Server Priority and Settings show a mixed roster) |
| `-DuskScreenshotJellyfinServerName <name>` / `-DuskScreenshotJellyfinUserName <name>` | Server and user name of the in-memory Jellyfin account (default "Jellyfin" / "Demo") |
| `-DuskScreenshotSettingsCategory <category>` | iPad Settings sidebar starts on that category (`libraries` for Server Priority) instead of Playback |
| `-DuskScreenshotScreen <name>` | `home`, `movies`, `shows`, `library`, `collections`, `detail`, `search`, `player`, `downloads`, `settings`, `serverPriority`, `connectionDiagnostics`, `hiddenLibraries`, `trakt`, `supporter`, `icons`, `playlists`, `playlist`, `playlistPlay`, `addToPlaylist`, `seerrSeason` |
| `-DuskScreenshotPlaylistStart <n>` | `playlistPlay` (with `-DuskScreenshotItem <playlist rk>`): plays the playlist from item `n`; `addToPlaylist` opens the item's page with the Add to Playlist sheet |
| `-DuskScreenshotItem <ratingKey>` / `-DuskScreenshotItemType <type>` | Item for `detail`/`player`; type also picks the `library` tab |
| `-DuskScreenshotPlayOffset <seconds>` | Exact player start position, ignoring the resume point |
| `-DuskScreenshotKeepHUD YES` | Player controls never auto-hide |
| `-DuskScreenshotSearch <query>` | Pre-filled search |
| `-DuskScreenshotDownloads movie:<rk>,episode:<rk>` | Queues real downloads |
| `-DuskScreenshotSeedDownloads movie:<rk>,season:<rk>` | Records finished downloads (metadata and artwork through the normal cache path, a sparse placeholder file); `season:` expands to its episodes |
| `-DuskScreenshotTrakt <url>` | Replaces `https://api.trakt.tv` and the iOS authorize page (a mock answering the device flow); `-DuskScreenshotTraktSignIn 1` starts sign-in when Settings › Trakt opens (screen `trakt`; the build also needs Trakt keys in `Dusk/Support/Secrets.xcconfig`) |
| `-DuskScreenshotSeerr <url>` | Acts as signed in to a demo Seerr at that URL (Keychain untouched) |
| `-DuskScreenshotSeerrSeason <tmdbID>:<n>` | Screen `seerrSeason`: that Seerr season page, pushed over the Plex show `-DuskScreenshotItem` when given |
| `-DuskScreenshotPlayerSheet audio\|subtitles` | iOS player: opens that picker once the tracks are in and keeps it open |
| `-DuskScreenshotUpNext <seconds>` | Episode player shot: raises the full-screen Up Next for the next episode; every Up Next countdown stops at that many seconds |
| `-DuskScreenshotHeroIndex <n>` | iOS/iPadOS Home hero opens on item `n` instead of the first (rotation is off in screenshot mode) |
| `-DuskScreenshotHeroRotation <seconds>` | the Home hero auto-rotates in screenshot mode at that interval (min 0.5 s), for checking rotation and wraps in the simulator |
| `-DuskScreenshotRecommendationDay yyyy-MM-dd` | the day Home and library recommendations seed their daily rotation with; screenshot mode pins it to 2026-01-01 so captures and the parity gates load the same rows every day |
| `-DuskScreenshotTVInputs "wait:3500,up,panel:subtitles"` | tvOS player: synthetic Siri Remote input (`pan:<points>` leaves the play bar scrubbing) |
| `-DuskScreenshotCaptureFile <png>` / `-DuskScreenshotCaptureAfter <s>` | Mac: after `s` seconds the app writes its main window (plus its own menus over it) to `<png>` via ScreenCaptureKit and quits (`Mac/MacScreenshotRouting.swift`) |
| `-DuskScreenshotPlayerMenu media\|more` | Mac player: that play-bar menu opens on its own once its rows settle and stays open |
| `-DuskScreenshotMute 1` | AVPlayer and VLCKit stay muted whatever the player's volume says (Mac captures run on the host); also works outside screenshot mode, where VLCKit on iOS/tvOS opens media with `:no-audio` (no audio tracks) |
| `-DuskDebugPlayItem <itemID>` | Not screenshot mode: once the signed-in server is connected, plays that item from its resume point (`-DuskDebugPlayOffset <seconds>` starts there), for checking a server whose browse screens are not built yet (`App/DebugPlaybackLink.swift`) |
| `-DuskDebugNetwork offline\|hang\|refuse\|plextv\|localdenied` | Not screenshot mode only: fakes a network outage inside the app (no route, no answer, refused, or only plex.tv refused; `localdenied`: LAN hosts fail as iOS does with Local Network access off) for offline startup and permission checks (`App/DebugNetworkCondition.swift`, docs/downloads-and-offline.md) |
| `-DuskSignInAddress <address>` | DEBUG, with `-DuskSignInFlow jellyfin`: fills in and submits the Jellyfin server address at launch (`SignInJellyfinFlowView`) |

Hooks: `MediaService` (plex.tv base + token), `MainTabView` (routing + sheet),
`AppNavigationRoute.screenshotServerPriority`, `SearchView` (query),
`PlayerViewModel` (HUD auto-hide), `PlaybackCoordinator.playForScreenshot`
(exact start, forced Up Next), `PlaybackCoordinator+UpNext` (frozen
countdowns), `PlayerView` (tvOS input replay, iOS picker),
`DownloadManager.seedCompletedDownloadForScreenshot`, `SeerrService` (demo
session), `HomeCinematicHero` (rotation).

## Jellyfin mode

`scripts/jellyfin/mock_jellyfin.py` is a record-and-replay mock of a Jellyfin
server. With `-DuskScreenshotJellyfin http://127.0.0.1:<port>` the app holds
one in-memory Jellyfin user (`JellyfinAccountProvider.restoreScreenshotAccount`:
server `feedface…`, user `5ca1ab1e…`, the fake token) and no Plex account.

- `mock_jellyfin.py serve --port 47900` answers from
  `scripts/jellyfin/mock-snapshot/` (`index.json` + `responses/`): by method,
  path and sorted query (tokens, device fields and clock-relative dates
  ignored), then by method and path, else an empty list logged as `MISS`
  (`--log` writes one JSON line per request). Images are solid colours per
  item and image type; writes answer 204; nothing streams, so player screens
  are out of reach.
- `mock_jellyfin.py record --port 47900` proxies to jellyfin-demo as the
  comparison user with its own DeviceId (logged out on exit), forwards GET and
  `PlaybackInfo` only, maps the placeholder ids to the real ones and back, and
  scrubs like `scripts/jellyfin/record_fixtures.sh`. Launch the app once per
  screen against it, then commit the snapshot.
- The 2026-11-28 snapshot covers, on iPhone, iPad and Apple TV: `home`,
  `movies`, `shows` (not Apple TV), `detail` (Knives Out
  `980dffd6dfa0d8cfd69e5bd6b350e983`, The Office
  `4eb7e22c1653ab565cf44daa4176ca56`), `search` (`Knives`), `settings`,
  `serverPriority`, and on iPhone `playlists`, `collections`, `photos`.
  Replayed, all requests hit and the screenshots match the recording. Each
  device asks its own row sizes, so a new device or screen needs a record
  pass first (replies that match only by path show up as `path` in the log).

When changing routing, sign-in, the player HUD or Home loading, keep these
hooks compiling and behaving; a broken hook only shows up when screenshots are
regenerated.
