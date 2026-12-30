# Playback System
Operational notes for changing Dusk playback without crossing layer boundaries.

## Boundaries
- `MediaService/` owns Plex endpoints, timeline, scrobble, and watch-state
  calls. Playback streams go through the server's `PlaybackProviding` facet
  (`Providers/Core/PlaybackProviding.swift`): `MediaService+Streams.swift`
  routes, `Providers/Plex/PlexPlayback.swift` builds the Plex requests
  (direct-play/sidecar URLs, decision + `start.m3u8`, ping/stop, the part
  selection PUT, pre-rolls). The ladder and its acceptance rules
  (`StreamDecisions.isLosslessRemux` & co.) stay Dusk's.
- `Playback/` owns engine selection and concrete AVPlayer/VLCKit engines.
- `Features/Player/` owns session orchestration and UI. It should depend on
  `PlaybackEngine`, not on AVPlayer or VLCKit types.
- `Features/Settings/` owns persisted playback preferences in `UserPreferences`.
- The server is the source of truth. Playback requests go through the item's
  server's `PlaybackProviding` facet (`MediaService.playback(for:)`); the
  engines and `RemuxHLSLoader` check URLs against the `PlaybackSource`'s
  `CredentialTransportPolicy` and read its `PlaybackTraits`, never a provider
  type.

## End-to-End Play Flow
1. Detail/list UI asks `PlaybackCoordinator` to play a `MediaItemID` (server +
   rating key) through
   `play`, `playFromStart`, or `playVersion`, passing a `PlaybackPlaceholder`
   (the title/poster art paths the caller already holds). The coordinator
   also receives the initiating model's `viewOffset` as a resume fallback:
   freshly fetched item details remain authoritative when they contain a
   positive offset, but a hub/list offset is preserved when that detail
   response omits one or reports zero. `playFromStart` always overrides both
   with zero. Callers that know the item's runtime also pass
   `resumeOffsetDurationMilliseconds`, which decides whether that offset may
   follow the item onto another server's copy (see "Choosing The Server").
   The coordinator
   presents the player cover IMMEDIATELY on `PlayerLoadingView` (poster + title +
   spinner) via `enterLoadingState`, stamps a `currentPlaybackAttemptID`, and
   then loads in the background — pressing Play feels instant instead of blocking
   on the metadata round-trip. The loading state is cancellable (iOS close
   button, tvOS Menu → `dismissFailedPlayback`), which supersedes the in-flight
   attempt so a slow/hung load never pins the user on a spinner.
2. `startPlaybackSession` gets `MediaDetails` from completed-download cache
   when playable, otherwise from `media.getMediaDetails(checkFiles: true)`
   so each part carries accurate `accessible`/`exists` flags.
3. The coordinator chooses a `MediaVersion` version, then its first *available*
   part (`MediaVersion.firstAvailablePart`).
4. If a matching completed download exists, playback uses the local file URL.
   Otherwise `MediaService.directPlayURL(for:)` builds
   `{connection.baseURL}{part.key}` from the connection of the item's own server
   and adds that server's `X-Plex-Token` when available.
5. `StreamResolver.evaluate` records the intended engine, a human-readable
   reason, and `requiresServerTranscode` (media direct play cannot render
   correctly, e.g. Dolby Vision profile 5). Flagged online media skips direct
   play: it first tries the Dolby Vision remux (see "Dolby Vision Profile 5"),
   then the server-stream rung (see "Delivery Ladder"). The recorded engine
   still follows the container, so the last-resort direct play of a DV5 MKV
   opens on VLCKit rather than an AVPlayer that cannot read MKV at all.
   `PlaybackEngineFactory.makeEngine` returns an AVPlayer or VLCKit engine,
   reusing a warmed engine when available.
6. The coordinator creates `PlaybackSource`, `PlaybackAttemptContext`, and
   `PlaybackDebugInfo`, starts now-playing/timeline work, and commits the engine
   under the already-visible cover (it no longer presents the cover itself).
   Every `await` in `startPlaybackSession` is followed by a
   `currentPlaybackAttemptID` guard, so a dismissal or a newer Play supersedes a
   slow load instead of committing over it — a transcode session started for the
   superseded attempt is stopped. A pre-engine failure sets `loadError`, which
   `PlayerView` surfaces as a "Couldn’t Play" alert (only while no engine is
   live) whose dismissal tears down the cover. A `.unauthorized` load error or
   in-session `PlaybackError.unauthorized` offers Sign In instead of OK/Close;
   that signs out and returns to `SignInView` instead of retrying with a dead
   token.
7. `PlayerSessionView` creates `PlayerViewModel`, configures preferences and
   markers, then calls `engine.load(source:)` once.
8. The engine validates the URL, loads media, auto-plays, and publishes
   state/time/tracks through the `PlaybackEngine` contract.
9. For online direct-play sessions the coordinator arms a one-shot failure
   watch; an engine error swaps the session onto a Plex server stream at the
   same position instead of dead-ending (see "Delivery Ladder").

## Live TV Play Flow

- `PlaybackCoordinator.playLiveTV` presents the same cancellable loading cover
  and asks `MediaService.tuneLiveTV` for a DVR session. The tuned session path
  goes through Plex's universal HLS endpoint with direct stream enabled; it is
  not validated as a library file. `StreamResolver.evaluateLiveTV` ignores the
  source-file container because Plex already packaged HLS, while retaining
  codec and force-engine rules. Media without any video codec details (an
  unreadable tune answer) goes to AVPlayer, never to VLCKit as "unknown":
  Plex delivers what Dusk's profile asks for (H.264 + AAC/AC-3/E-AC-3 MPEG-TS),
  and VLCKit's HLS demuxer started ~13 s late and lost its clock on every
  timestamp jump of a looping slate.
- Plex re-encodes Live TV video even for plain H.264 sources (seen on PMS
  1.43, whatever the client profile says) and serves 1 s segments. A slate
  that loops every ~4 s arrives in 4 s bursts, so AVPlayer needs ~11–16 s to
  start and may hit one live-edge stall that `recoverFromStall` clears.
- Live TV transcode requests never send `X-Plex-Incomplete-Segments=1`
  (library transcodes still do). With it, a cold tune's first media playlist
  is one `#EXTINF:0.000000` segment (the one still being written); AVPlayer
  loads it once, then never reloads, never requests a segment and never fails,
  so the player hangs on the spinner (TestFlight builds 94/95, Nov 2026; server
  log: one `base/index.m3u8`, no `.ts`, `state=buffering` timelines). A warm
  tune (the channel already held) opens with whole segments and plays, which
  is why it looked device-only. Without the flag Plex holds the first playlist
  (~3–4 s) until whole segments exist, as for the Plex app. Reproduce with a
  plain AVPlayer on the start URL right after a cold tune.
- AVPlayer gets `play()` as soon as a live item (`PlaybackSource.isLiveStream`)
  is attached, not after `.readyToPlay`. Needed as well: even with whole
  segments, a cold tune at rate 0 loads the first playlist once and never
  becomes ready (simulator, 40 s), so a readiness-gated play() never comes.
  Both halves were verified against a cold tune of the real server; either
  one alone still hangs.
- `AVPlayerEngine` mirrors the item's access and error logs (query stripped)
  and stalls into the `AVPlayerEngine` log category, so a stream that never
  starts shows the last playlist or segment AVPlayer touched. The same
  observers feed opt-in error reports (error-log domain + status, stalls,
  dropped frames; never the URI or comment): see `analytics.md` → Error reports.
- Debug harness: `-DuskScreenshotScreen plexLivePlayer
  -DuskScreenshotIPTVChannel <n>` tunes the n-th channel of the server's Plex
  Live TV lineup (with a fake plex.tv listing a real server, it plays a real
  tuner in the simulator).
- `PlaybackSource.liveTVContext` carries the lineup, channel/program, and
  session ID into the player. The header and gear menu use it for identity and
  channel switching by finalizing and re-tuning. The loading cover leads with a
  centered channel-logo tile (`PlaybackPlaceholder.Artwork.liveChannel`), not a
  poster frame: program art is frequently absent on live lineups, and the
  channel logo is the one image that is reliably there.
- AVPlayer publishes `seekableTimeRanges` as
  `PlaybackEngine.seekableTimeRange`. Gestures, iOS scrubbing, tvOS scrubbing,
  remote commands, and Go Live clamp to that range, so seeking cannot move into
  the future. Pause/rewind reach only as far back as Plex retains the tuned
  session's sliding window.
- Live playback disables 2× hold, manual Quality, scrub thumbnails, markers,
  Up Next, completion scrobbling, and offline progress. Now Playing marks the
  item live. Timeline reports use `/livetv/sessions/{sessionID}` as their key
  and still send stopped so Plex can release the consumer.

- IPTV channels (`LiveChannel.iptv`) branch off in `playLiveTV` to
  `playIPTV`: always AVPlayer with the source's headers and a FairPlay key
  session, never VLCKit, never Plex timeline/scrobble. See `iptv.md`.

## Live TV Timeline

`PlayerLiveTimeline.swift` owns everything the live play bar shows.
`PlayerViewModel.sync()` rebuilds a `LiveTimelineSnapshot` on each 0.25 s tick,
so the whole live HUD is derived from one instant.

- **Never derive the live edge from `seekableTimeRange`.** Its upper bound is
  the newest segment the playlist advertises, which sits a play-out buffer
  *ahead* of what any player is rendering, and it only moves when a segment
  lands. Both readings of it failed in turn: taking the fraction from the whole
  range made the bar jump as the window slid, and folding the upper bound into
  the edge estimate pinned it a segment or two in front of the playhead and left
  a standing "−0:10" flickering across the LIVE threshold. Seeking still clamps
  to that range; only the edge estimate ignores it.
- `LiveEdgeClock` anchors to the **playhead** and projects it forward in real
  time — a live stream produces one second of content per second of wall clock.
  It ratchets up when the playhead overtakes the projection (startup, Go Live, a
  catch-up skip), and while playback is running it collapses any residual under
  `liveEdgeTolerance`, so buffering hiccups too small to report cannot
  accumulate into a permanent drift off LIVE. A real pause or rewind is larger
  than the tolerance and survives untouched. Feed it `engine.currentTime`, never
  `PlayerViewModel.currentTime`: that one freezes at the scrub preview while
  dragging, which the clock would read as falling behind live.
- The snapshot pairs `anchorPosition` (engine clock) with `anchorDate` (wall
  clock), which is what lets positions and broadcast times convert both ways.
  `secondsBehindLive` below `LiveTimelineSnapshot.liveEdgeTolerance` reads LIVE.
- The bar spans the **scheduled program the playhead is inside**, taken from the
  tuned channel's guide, but its left edge is clipped to the oldest instant the
  session can still reach. A tuner only starts buffering when the channel is
  tuned, so the part of the program before that is unreachable on any client and
  drawing it only gives the bar a dead zone. Clipped this way every point left
  of the playhead is seekable and the bar behaves like an ordinary one; the left
  edge slides back toward the program's start as the session buffers. With no
  guide coverage the window is the rewindable session itself, floored at
  `fallbackWindowSpan`. `timelineRange` returns the window mapped onto the engine
  clock, so the shared seek-bar, scrubbing, and tvOS cursor code keeps working in
  playback positions, and seeks stay clamped to `seekableRange`.
- The header leads with the **series** (`LiveProgram.primaryDisplayTitle`),
  with the episode below it and the channel name as the subtitle. Guides put the
  episode name in `title` and the series in `grandparentTitle`, so leading with
  `displayTitle` showed an episode name that rarely says what is on.
- `PlaybackCoordinator` refreshes the tuned channel's schedule for the length of
  the session (`liveTVScheduleRefreshTask`) and republishes
  `activeLiveTVContext`; `PlayerSessionView` forwards it into the view model.
  The lineup a caller passes in is a snapshot — the home shelf carries only
  what was airing when it loaded — so without this the bar and header would
  still describe a finished program. Programs roll over from the local schedule
  on the next sync; the network fetch only runs when the held schedule stops
  covering the next hour (and pulls the next day in at the date boundary).

## Choosing The Server

- An item can exist on several connected servers. `PlaybackSourceResolver`
  builds the candidate list — the item itself plus its merge `alternates`,
  filtered to currently connected servers and sorted by strict server priority.
  Plex's remote-streaming rule is not judged up front: a server that refuses the
  stream as remote gets one LAN re-race and retry, and only then the Plex Pass /
  Remote Watch Pass explanation (see `data-layer.md` → Multi-Server Model, Remote streaming).
- Strong movie alternates include other libraries on the same server. Automatic
  startup discovers same-server copies with `MediaService.movieCopies`, applies
  `StreamResolver.selectMediaVersion` to their combined Media versions, and starts
  the owning item. A failed preferred copy can retry the requested copy before
  leaving the server. Exact Play Version and SharePlay choices stay on the
  requested item; local downloads keep their existing selection rules.
- **A copy that carries progress plays first.** When the caller passes a
  positive `resumeOffsetMilliseconds`, that instance becomes candidate #0
  regardless of priority (`prefersRequestedInstance`): the offset belongs to
  that copy, and re-resolving by priority is what makes a merged Continue
  Watching row resume server A's copy at server B's position and then split the
  progress across both.
- `PlaybackCoordinator.runPlaybackAttempt` walks those candidates on a **hard**
  failure: details fetch throws, no playable part, transcode decision failure, or
  a nil URL. A soft failure (an engine error mid-stream) stays inside the current
  server and uses the delivery ladder below. Every candidate but the last gets
  only `candidateFetchDeadline` (10 s) for its metadata fetch — enough for a
  sleeping NAS to answer a `checkFiles` request, far less than the full 15 s
  request timeout.
- The initiating offset travels with the walk only where it means something: the
  copy it was measured on uses it unconditionally, and another server's copy
  inherits it only when both runtimes are within
  `resumeOffsetDurationTolerance` (2 %, from `resumeOffsetDurationMilliseconds`
  passed by the caller). Otherwise the fallback server's own `viewOffset`
  decides. A positive `viewOffset` in the candidate's own details always wins.
- A completed local download is always tried first — it needs no server at all.
  If the file on disk turns out not to match the record, the same candidate is
  immediately retried online (`suppressLocalDownload`) instead of ending the
  walk on a download error.
- Explicit version selection (`playVersion`) never leaves its server, and
  neither does SharePlay: `prepareForSharePlay` calls
  `playFromStart(restrictToItemServer: true)`, because the group is watching the
  copy the activity names and the readiness post-check rejects any other server.
- `activePlaybackServerID` is authoritative for the session. Timelines and
  scrobbles go **only** to the server the session is actually playing from —
  never fanned out to the pool, which would corrupt watch state on the others.
  An explicit "Mark as Watched/Unwatched" is the deliberate exception: see
  `MediaService.setWatchedAcrossServers`.
- The Plex Pass message is shown when *every* candidate is restricted, and also
  when the walk exhausted a list that ended in restricted candidates — the
  missing entitlement is a more useful answer than the first server's error.

### Watch State Across Servers

- `MediaService.setWatchedAcrossServers(_:id:)`
  (`Shared/MediaService+WatchedFanOut.swift`) marks an item watched/unwatched on
  the requested instance **and** on every connected server holding a known
  alternate of the same content. Detail screens and item context menus use it.
- The requested instance decides the result (its error is thrown and surfaced);
  the other copies are best effort and never twice per server.
- Removing an item from Continue Watching (`HomeViewModel`) fans out the same
  way and for the same reason: the row shows one copy of a title that may be in
  progress on several servers, and dismissing only that copy makes it come back
  from another server on the next load.
- Those two are the only watch-state fan-outs. Timeline reporting and scrobbles
  during playback stay on `activePlaybackServerID`, because those describe one
  file being played, not a statement the user made about the content.
- Reports are neutral `PlaybackReport`s (`Providers/Core/UserDataProviding.swift`):
  `reportTimelineOrQueueOfflineSync` builds one per tick and
  `MediaService.report(_:)` sends it to the item's server's `UserDataProviding`
  (Plex: `/:/timeline`, same query as before). The 90 % rule stays Dusk's:
  `recordFinishedPlayback` (Trakt + the watched write) skips the server write
  when `MediaService.serverAppliesWatchedThreshold(serverID:)` says the server
  marks the item played itself (never for Plex).
- A report also carries the playing version, the play method and the tracks
  the viewer picked (`manuallySelected…StreamID`; `PlaybackReport.subtitlesOff`
  for Off, nil when they picked none). Automatic picks are left out because
  Jellyfin remembers reported tracks as the item's choice. Plex's timeline
  ignores all three.
- Jellyfin (`JellyfinUserData`): the session's first report opens it with
  `/Sessions/Playing`, the rest go to `/Progress`, the last to `/Stopped`
  (ticks, `PlaySessionId` = the player session id). Every `Playing` call counts
  a play on the server, so `JellyfinPlaybackSessions` opens each session once,
  however many engines it goes through. The server marks the item played from
  a stop past 90 % (`PlayCount` +1 for the session, never +2), drops resume
  points under 5 % or on items under 5 min, and remembers the reported track
  indexes as the item's choice; a report without them keeps the old choice.

## Delivery Ladder and Session Hygiene

- The ladder is: direct play → server stream (HLS with `directStream=1`,
  video copied without re-encoding when the profile allows) → error surface.
  It never triggers for local downloads or sessions already on a server
  stream/transcode (except a remembered quality that never started, see
  "Manual Transcoding"), and it must not change the direct-play-first startup rule:
  the server rung is entered only on resolver `requiresServerTranscode` or an
  actual direct-play failure. The ladder stays **within one server**; moving to
  another server is the candidate walk above, not a rung.
- `MediaService.serverStreamURL` drives the fallback rung via
  `StreamIntent.videoCopyFallback` (no bitrate caps, `directPlay=0`,
  `directStream=1`, `directStreamAudio=1`); manual Quality keeps
  `.quality(preset)` semantics (forced re-encode at the chosen bitrate).
- The coordinator's failure watch (`directPlayFallbackWatchTask`, ~500 ms
  cadence, one-shot per session) detects `engine.state == .error`, snapshots
  the position, and swaps engine/source through the same helper `switchQuality`
  uses. The snapshot also retains `PlaybackSource.startPosition`: a forced
  engine can fail before its clock advances or the first timeline tick, and the
  replacement must still inherit Plex's saved resume offset. Automatic recovery
  is silent: the failed direct-play engine's transient error overlay stays
  hidden while Plex prepares the replacement stream, while the loading
  presentation and player controls remain visible across the handoff.
  `PlaybackCoordinator.playerLoadingState` is the single presentation state for
  preparation, startup, delayed mid-play buffering, and automatic recovery.
  Remux recovery uses the same loading/error suppression as direct play.
  Cleanup is scoped to the failed presentation: a DV7 retry or return to
  direct play re-arms its own watch, whose flags the outgoing attempt must
  not clear.
  `PlayerView` owns its only spinner above the replaceable player-session
  identity, so loading phases cannot stack indicators and its native animation
  phase does not restart when the engine swaps. A failed fallback reveals the
  normal error overlay. The mid-play buffering leg
  (`PlayerViewModel.updateBufferingPresentation`, 2 s debounce) never fires
  while the session is `.paused`: the iOS controls hide the play/pause button
  while the spinner is up, so a user who pauses a stalling stream would
  otherwise be left with no way to resume.
- Stall recovery (`PlayerViewModel.recoverStalledPlaybackIfNeeded`, 12 s)
  reloads the item, so it never runs while `.paused`, and a pause does not count
  towards the 12 s. `AVPlayerEngine` clears `isBuffering` on pause (it used to
  survive pausing out of `waitingToPlayAtSpecifiedRate`), and a resume that has
  to wait reports `.playing` + buffering rather than staying `.paused`, so it
  shows the spinner like any other stall (#59).
  Only the view model the player view keeps may sync: `PlayerViewModel.init`
  does not start its 250 ms timer, the session view (`PlayerSessionView`,
  `MacPlayerSessionView`) calls `startSync()` on appear. SwiftUI evaluates
  `State(initialValue:)` on every re-init of the view, and the throwaway copy
  lives on with the current view value; when it synced too, it ran a second
  recovery on the same engine right after the first, and that one reopened the
  item at 0:00 (the first had already replaced the item).
- Transcode/server-stream sessions are now closed on the server:
  `stopTranscodeSession` fires on finalize, on quality switches (only after
  the replacement decision succeeded), and when a fallback replaces a
  transcode; `pingTranscodeSession` keeps active sessions alive every ~60 s
  from the timeline timer.
- Transcode/decision URLs identify the client honestly
  (`X-Plex-Platform` iOS/tvOS, `X-Plex-Device`, `X-Plex-Platform-Version`);
  the capability constraints stay in `X-Plex-Client-Profile-Extra`.
- That profile declares E-AC-3 and AC-3 as additional HLS transcode-target
  audio codecs with a 6-channel limitation. With only the Generic profile's
  lone AAC target, Plex downmixed every 5.1/7.1 source to 2-channel AAC on the
  server-side rungs — which is what the direct-stream fallback and every
  TrueHD title (undecodable in stock VLCKit, so routed through the server
  before Dusk's own build) received. AVPlayer decodes AC-3/E-AC-3 in HLS/mpegts natively on
  both platforms. `.airPlay` is deliberately excluded: that rung targets
  whatever receiver the user picked, which is not necessarily AC-3 capable.
  There is deliberately no `aac` channel limitation — capping it would fight
  Plex's decision engine rather than widening what Dusk accepts.

### Jellyfin server streams

Same ladder, same acceptance rules; only the request differs
(`JellyfinPlayback`, `JellyfinStreamProfile`, docs/jellyfin/03-prior-art.md
§5, 04-architecture.md §12.2–12.3).

- One `/Items/{id}` read for the chosen version's streams, then
  `POST /Items/{id}/PlaybackInfo` with a profile built for that request: no
  direct-play entry, one HLS transcoding profile, explicit `MediaSourceId`,
  `AudioStreamIndex` and `SubtitleStreamIndex` (`-1` off). Without the
  indexes the server swaps the audio track or burns in a PGS subtitle.
- Per intent: lossless remux = exactly the source's video codec and the
  chosen track's audio codec (fMP4); converted audio = the target's codec
  (`flac` for a lossless source, else `eac3`; FLAC has no 5.1 encoder cap); the
  server-stream rung = `hevc,h264` + `eac3,ac3,aac` (H.264 in MPEG-TS when
  it burns a subtitle in); AV1 fallback = no AV1
  in the list; manual quality = H.264 in MPEG-TS with
  `AllowVideoStreamCopy`/`AllowAudioStreamCopy` false, the preset's bitrate
  and a width/height condition; AirPlay = H.264 + stereo AAC in MPEG-TS.
  Re-encodes of that kind are MPEG-TS because the server's fMP4 init segment
  for a re-encode of a Dolby Vision MKV (Knives Out) is unreadable.
- Dolby Vision is a range-type claim (`ServerStreamRequest.dolbyVision`,
  filled by `remuxDolbyVisionRequest(for:)` from the same two decisions that
  configure the loader and the profile 7 proxy). None: the server strips
  Dolby Vision and copies the HDR10/HLG base layer. Native: 5 / 8.1 / 8.4 as
  they are (the server writes `dvcC`/`dvvC` itself). Profile 7 conversion:
  `DOVIWithEL` **and** `DOVI`; without `DOVI` the server drops the `dvcC`
  the proxy needs.
- The answer only predicts the copy (`.predicted`), from the transcoding
  URL's codec lists, `TranscodeReasons`, copy flags and `SubtitleMethod`
  (`Encode` appears in every URL; it means burn-in only with a subtitle
  index). The coordinator's gates run on that prediction; `confirm` reads
  `GET /Sessions?deviceId=` → `TranscodingInfo` after the first frame and a
  mismatch is logged.
- The master lists a tone-mapped H.264 variant next to the copy (DV 5 a
  third), every text subtitle as a rendition, and a trickplay image stream.
  `PlaybackTraits.remuxNeedsVariantFilter` makes every server HLS stream on
  AVPlayer (`PlaybackDecision.isServerHLSStream`, so not AirPlay) go through
  `RemuxHLSLoader`, which keeps the first variant, the `DEFAULT=YES`
  subtitle (the requested one) and strips a `dvh1` supplemental codec the
  server advertises after stripping Dolby Vision (`HLSVariantFilter`). The
  profile 7 proxy filters its master the same way. Plex never sets the trait.
- Text subtitles ride a remux as WebVTT renditions (`Hls`), like Plex's
  segments; a new subtitle is a new stream. 04 §12.4's external-WebVTT
  overlay does not exist on AVPlayer.
- One ffmpeg job per start and per seek (T-0595). Jellyfin runs one job
  per transcode path, and the path hashes the User-Agent; the job starts at
  the first segment asked for, the init segment starts it at 0, and a request
  for an earlier or a far (> 24 s) segment kills and restarts it under the
  same `PlaySessionId`. `PlaybackTraits.remuxTranscodeFollowsSegmentRequests`
  (Jellyfin only) makes `RemuxSegmentRelay` forward the player's User-Agent
  (the loader's init request carries it; segments AVPlayer fetches itself do
  too), and `HLSStartOffset` starts a resumed stream there:
  `#EXT-X-START:TIME-OFFSET=t,PRECISE=NO` in the video media playlist
  (`PRECISE=YES` made AVPlayer start three segments early; MPEG-TS
  playlists of a manual quality get it too) and, for fMP4, a one-byte
  request for that segment before the init (`RemuxHLSLoader`; the Dolby
  Vision 7 proxy in its preflight), so the init is on disk when asked for.
  The engine still seeks to the exact position when ready. Measured on
  jellyfin-demo 12.4, tvOS sim: Knives Out (DV 8.1) at 600 s went from 3 jobs
  (init, segment 0 under the relay's User-Agent, the resume seek) to 1, Dune
  Part Two (DV7) from 4 (one of them the simulator-only failed-proxy retry)
  to 1; a far seek is one restart (it already was). Master-accepted path
  checked with the server-stream rung (Pilot, SDR, at 600 s): the primed
  segment is AVPlayer's first, 1 job; the HDR runs went through the
  simulator's media-playlist fallback. The MPEG-TS start offset is
  unit-tested only. Before, the relay's own User-Agent and the killed jobs
  left Jellyfin with several ffmpeg processes (`-probesize 1G`) at once.
- `PlaySessionId` is the server's; `JellyfinServerStreams` maps the
  coordinator's stream id to it for `/Sessions/Playing/Ping` and
  `DELETE /Videos/ActiveEncodings` (a stream closed while its request is in
  flight is stopped when the answer lands).
- Log URLs go through `PlaybackURLRedaction` (`X-Plex-Token`, `ApiKey`).

## Automatic Track Languages

- Audio: `defaultAudioLanguage` scopes the pre-start pick
  (`preferredAudioStreamPosition` and friends) and the runtime
  `preferredAudioTrack()`; "" (Original) keeps the part's selected/default
  language and only re-ranks codecs inside it. `UserPreferences.storedAudioLanguage`
  resolves it: the viewer's choice, then the Plex account, then the device
  language (`Locale.preferredLanguages`, the same codes as subtitles), then
  English. A stored choice, including Original and English, is not replaced.
- Subtitles: `SubtitleSelectionPolicy` is the one rule for every path — the
  startup pick on Plex metadata (`PlayerViewModel.preferredSubtitleStreamID(inPart:policy:audioStream:)`,
  feeding direct-play routing, remux and AirPlay) and the runtime pick on engine
  tracks (`preferredSubtitleTrack()`, AVPlayer and VLCKit, embedded and sidecar).
  Off = forced only; Auto = full subtitles when the audio is not in the subtitle
  language (Plex's "shown with foreign audio"; the audio preference deliberately
  does not count, so Japanese audio + English subtitles shows subtitles), forced
  otherwise; Always = full subtitles. Full prefers non-forced, non-SDH in the
  subtitle language, falling back to SDH, then forced. Forced looks in the
  subtitle language, then the audio's language, then untagged forced tracks, and
  never appears when Forced Subtitles is off. Untagged/`und` audio counts as
  understood.
- The audio Auto compares against: startup uses the remembered audio, else the
  stream the audio preference opens on; at runtime subtitles can be picked before
  audio (audio waits for steady playback), so `automaticSubtitleAudioLanguage()`
  uses the pending audio pick first. A later manual audio change does not
  re-run Auto.
- A per-show remembered choice (below) is resolved first and always wins.
- A manual audio pick wins for the current item, including movies: the view
  model retains its manual-selection guard across reconfiguration, and the
  coordinator carries the Plex stream ID across PiP/player and engine
  replacements. A new item clears that session override; episodes still save
  the semantic per-show preference. Server-rendered pickers update their local
  server-selection snapshot immediately so synchronization cannot restore the
  startup language while Plex prepares the replacement.
- `AudioTrackSelectionTests` uses silent fake engines to cover deferred
  automatic selection, repeated configuration, server-picker synchronization
  and a movie's explicit selection reaching a replacement player.
- `SubtitleSelectionPolicyTests` covers the modes, fallbacks, startup audio,
  legacy-setting migration, the Plex account profile decoding, and the
  first-launch audio language (device language, English only as fallback,
  stored choices left alone).

## Per-show Track Choices

- Explicit audio/subtitle picker actions and downloaded-subtitle selection save
  `ShowTrackPreferences` in UserDefaults, keyed by active Plex profile ID,
  server machine ID, and the episode's **grandparent** rating key. Seasons share
  the same record. Movies and Live TV never read or write it; no settings UI.
- `ShowTrackDescriptor` matches language (canonical ISO codes/tags) and purpose
  (forced, SDH, commentary, descriptive audio). Codec and channel count break
  ties, then source order. Stream IDs are used only within the active part,
  never persisted. Unknown language or a missing language/purpose match uses
  existing automatic selection. A miss does not erase the saved choice.
- Downloaded (Plex sidecar) subtitles: the descriptor records `external` and
  reads purpose only from Plex's flags and `displayTitle`, never the provider
  release name Plex puts in `title`/`extendedDisplayTitle` (it differs per
  episode and trips the SDH/forced markers). A remembered sidecar matches the
  next episode on language and forced only: a same-language sidecar wins, else
  an embedded track in that language (same SDH flag first). Nothing is fetched
  automatically; the next episode's download is still the viewer's. Choices
  saved before `external` existed decode as nil and keep the strict rule.
- Subtitles have three states: unspecified, explicitly Off, or a descriptor.
  Off overrides forced/default/global subtitles too. Changing audio only keeps
  the independently saved subtitle preference, and vice versa. Automatic picks,
  decoder recovery and rejected-remux fallback never rewrite either preference.
- Startup resolves the preference **before** AirPlay/remux/direct-play decisions
  and VLCKit audio preselection. Local engines receive `ExplicitTrackSelection`;
  remux/AirPlay use the resolved Plex IDs. Up Next and autoplay use the same
  startup path; UserDefaults survives relaunch. PiP re-presentation retains the
  effective selection. Profile changes invalidate in-flight startup and queued
  Plex selection writes.
- Plex's [stream-selection API](https://developer.plex.tv/pms/)
  remembers selections per user/part (`subtitleStreamID=0` means Off), not a rich
  rule for future episodes. Plex's account/show language auto-selection cannot
  express this complete descriptor, so Dusk keeps the per-show rule locally and
  best-effort syncs direct-play choices and resolved episodes through the existing
  `selectStreams` PUT. The existing remux PUT remains mandatory before HLS
  creation (including On → Off → On). All PUTs share a serialized queue in
  `MediaService`; local downloads skip server writes. Per-show preferences are
  device-local; another client can observe the per-part Plex selection, but
  there is no Dusk per-show sync across devices.
- tvOS's existing enhanced-SDR/embedded-subtitle routing receives the resolved
  subtitle ID. Remembered SDR sidecars can start on VLCKit. HDR/DV never gains a
  subtitle-induced VLC route at startup (picture first, 1.9.1): any startup
  subtitle the remux cannot carry (PGS/VobSub, ASS/SSA), automatic or
  remembered, is replaced in the HDR/DV remux by a text subtitle of the same
  language and purpose (`ShowTrackPreferences.remuxSubtitleStreamID` →
  `textSubtitleFallback`: forced only for forced, commentary only for
  commentary, matching SDH flag preferred), or none. The preference is not
  erased, and direct play (when no remux is possible, e.g. an SDR display)
  still opens on the original subtitle. Picking an image subtitle
  mid-session is still declined to keep HDR.
  Remembered audio that cannot be copied is converted by Plex when needed to
  preserve HDR. The existing remux conversion retention and declined-HDR-change
  guard remain in charge of later track changes (the `a310f05` behavior).
- `ShowTrackPreferenceTests` covers semantic matches across IDs/seasons,
  forced/SDH distinctions, codec/channel ties, commentary/description, missing
  matches, Off/relaunch, profile/server/show isolation, movie exclusion and
  SDR versus HDR/DV routing. `PlaybackFallbackTests` also checks that explicit
  Off waits until engine loading has finished before marking it applied.
  Compile with `build-for-testing` to check test sources without executing tests or launching the app.

## Dolby Atmos and Spatial Audio

- Why it exists: VLCKit decodes Dolby audio to plain PCM. That drops Atmos
  objects (E-AC-3 + JOC) and never reaches AirPods spatial audio; there is no
  bitstream passthrough on this libvlc. AVPlayer renders both. MP4/MOV files
  with Dolby audio already play on AVPlayer and need nothing extra.
- Eligibility (`StreamResolver.spatialAudioRemuxBlocker`): the resolver would
  pick VLCKit for direct play (not DV5, not forced engines, setting
  `spatialAudioRemuxEnabled` on), single part, 8-bit H.264 or HEVC video, and
  the audio stream the remux decision is made for
  (`preferredRemuxAudioStream`, which skips TrueHD) is E-AC-3 Atmos — or, on iPhone/iPad only, any 5.1+
  AC-3/E-AC-3 (spatial audio; on tvOS VLCKit already outputs discrete PCM).
  The auto-selected subtitle, if any, must be text (SRT/WebVTT/mov_text):
  bitmap subtitles would be burned in (a video re-encode) and ASS would lose
  styling. For HDR/DV the startup pick has already been swapped for a text
  fallback (see per-show tracks above), so only SDR files stay on VLCKit for
  an image subtitle. HDR video additionally needs `AVPlayer.eligibleForHDRPlayback`:
  Plex declares the remux's only variant `VIDEO-RANGE=PQ`, AVFoundation
  refuses it on an SDR display (`AVErrorNoCompatibleAlternatesForExternalDisplay`,
  e.g. every simulator) and rejects it with CoreMedia -12927 if the attribute
  is removed. VLCKit keeps those files.
- Delivery (`MediaService.spatialAudioRemuxURL`, intent `.losslessRemux` /
  `.convertedAudioRemux`):
  HLS with an fMP4 target first (`container=mp4&videoCodec=hevc,h264&audioCodec=eac3,ac3,aac`;
  AAC is last so audio Plex has to convert still lands on E-AC-3)
  — HEVC in MPEG-TS HLS plays audio-only on AVPlayer — plus a WebVTT subtitle
  target. Plex takes the session subtitle from the part's server-side
  selection, so `requestSpatialAudioRemux` first mirrors the audio/subtitle
  choice with `PUT /library/parts/{id}` (what Plex clients do on a track
  change; always written because the part metadata is a startup snapshot) and
  requests `subtitles=auto` (`subtitles=none` plus an explicit selection of `0`
  for Off). Never compare the requested selection with that stale snapshot.
  The session is accepted only when the decision's streams say video `copy`,
  audio `copy`, and any active subtitle `segments-subs`. A subtitle explicitly
  marked `ignore` is also safe, even with `location=embedded`
  (`StreamDecisions.isLosslessRemux`); anything else stops the Plex
  session and keeps plain direct play. It never lowers quality.
- Atmos signaling (`Playback/RemuxHLSLoader.swift`): Plex's fMP4 muxer writes a
  13-byte `dec3` box without `flag_ec3_extension_type_a`/complexity index, so
  AVFoundation sees plain 5.1 E-AC-3 (no `ec+3` layer in the format list).
  For Atmos streams (Plex profile "dolby digital plus + dolby atmos") the
  AVPlayer item is built through `RemuxHLSLoader`, an `AVAssetResourceLoader`
  delegate: playlists and the `EXT-X-MAP` init segment go through it, the
  init segment's `dec3` gets the trailer back (complexity 16), and media
  segments are rewritten to absolute server URLs so they never pass through
  the app. It must not be used for non-Atmos E-AC-3 — the patch asserts JOC.
  MPEG-TS remuxes do not need this (AVFoundation reads the bitstream there).
  `AVPlayerEngine` logs `AVPlayer audio format …, Dolby Atmos: yes/no` from
  the item's format list once ready.
- Provider traits: the loader takes the source's `PlaybackTraits` and
  `CredentialTransportPolicy` (`PlaybackSource.traits` / `.credentialPolicy`,
  set from the playing server's `PlaybackProviding`). The `dec3` and
  `dvcC`/`dvvC` init-segment patches run only when the traits ask for them
  (Plex: both); the `#EXT-X-STREAM-INF` line is always written from Dusk's
  own Dolby Vision decision. Requests are validated against the policy, not a
  named provider.
- Session behavior: `PlaybackDecision.spatialAudio`, AVPlayer, Video
  Enhancement off, and server track selection (`usesServerTrackSelection`):
  the pickers list Plex streams. A pick rebuilds the remux around the new
  streams (`scheduleSpatialAudioTrackChange`), or — when the new combination
  cannot ride a lossless remux (TrueHD, AAC, PGS, …) — `leaveSpatialAudioRemux`
  moves to plain direct play at the live position, carrying the choice as an
  `ExplicitTrackSelection` (audio via `:audio-track` preselection, subtitle
  applied once by `PlayerViewModel`). The subtitle rendition in the HLS item is
  switched on by `PlayerViewModel` (`pendingServerSubtitleRenditionSelection`).
  HDR/DV track changes that cannot rebuild the remux retain the loaded AVPlayer
  session and restore its confirmed stream choices, with an error message.
  They never fall back to VLC. `remuxTrackSelection` records the loaded choices
  separately from an in-flight request, including across repeated On/Off picks.
- The same session type carries the undecodable-audio fallback (video copied,
  audio converted by Plex); see "Dolby TrueHD decoding" below. The setting
  gates only the Dolby remux, not that fallback.
- Failure: the failure watch is armed for remux sessions too. SDR remux
  errors return to direct play. HDR/Dolby Vision startup errors first try a
  fresh Plex fMP4 remux with copied HEVC/audio, then copied video with E-AC-3
  audio conversion, before the last-resort direct play (VLCKit for MKV).
  `PlaybackSource.hdrRemuxFallback` bounds those two rungs; both validate the
  server's actual decision and reject video conversion, MPEG-TS, and subtitle
  burning. They omit optional Atmos restoration so a signaling-loader failure
  can be bypassed, retaining Dolby Vision signaling and the resume position.
  A declined/failed initial remux request also tries the converted-audio rung
  after eligibility has passed. Forced engines and disabled HDR preferences
  keep their normal eligibility rules.
  Once a remux has played (`didRemuxReachPlayback`), recovery never switches
  HDR to VLC mid-film (#59): `recoverLiveHDRRemux` requests fresh sessions up
  to 3 times per item, then leaves the error overlay up. This includes DV5 and
  the server fallback rungs. A file that never plays can still reach VLC (#75).
- Display refusal (-11868, `AVErrorNoCompatibleAlternatesForExternalDisplay`,
  underlying CoreMedia -17223): tvOS measures an HLS master's variants against
  the display before loading anything, and refuses Plex's `VIDEO-RANGE=PQ`
  remux or server-stream master when the panel stays SDR (Match Dynamic Range
  off) or is still mid mode switch. `AVPlayerEngine.fallBackToMediaPlaylist`
  then reloads the same session in place from the first variant's media
  playlist (`HLSMediaPlaylistFallback`), which has no range/codec gate; the
  loader or Dolby Vision 7 proxy still fronts it. Once per attempt, before the
  item was ready, and not when the master has `EXT-X-MEDIA` renditions with a
  `URI` (a WebVTT subtitle would vanish): those fail into the ladder above.
  Reported as `engine_fallback` / `media_playlist`. Sim-verified: tvOS 26.4 and
  27.2 sims refuse a PQ master (as NSURLErrorDomain -1002, not -11868) and play
  the same fMP4 via its media playlist; device behaviour unverified.
  `PlaybackFallbackTests` exercises the coordinator's real ladder using silent
  fake engines and Plex decisions, including rejected decisions and exhaustion.
- AirPlay: selecting a route rebuilds a remux session as AirPlay HLS, like
  direct play, because the fMP4/HEVC remux targets this device.

## Dolby Vision Profile 5

- Why: DV5 has no HDR10/SDR base layer (IPTPQc2 color). libvlc shows it
  green/purple, and the server stream asks Plex to transcode 4K DV5 to H.264,
  which fails on most servers. Apple's decoders render DV5 natively from MP4
  (what Infuse does) when the track is labelled `dvh1` and carries `dvcC`.
- Delivery: DV5 media (`StreamResolver.isDolbyVisionProfile5`) goes through
  the same video-copy fMP4 remux as Atmos (`requestSpatialAudioRemux`, session
  type `.spatialAudio`), independent of the spatial-audio setting. Eligibility
  is `StreamResolver.dolbyVisionRemuxBlocker`: single part, HEVC, an HDR
  capable display (`AVPlayer.eligibleForHDRPlayback`, same PQ-variant reason as
  above), and a text subtitle if any (the startup pick drops a bitmap one
  rather than burn it in). Audio the fMP4 cannot carry (TrueHD, DTS) is
  converted by Plex (`convertsAudio`); E-AC-3/AC-3/AAC is copied.
- Signaling (`DolbyVisionSignaling` in `RemuxHLSLoader.swift`): Plex labels the
  copied track `hvc1`. The loader renames the sample entry `hvc1`→`dvh1`
  (`hev1`→`dvhe`), appends a `dvcC` (`dvvC` for profile > 7) built from Plex's
  `DOVIProfile`/`DOVILevel`/`DOVIBLCompatID` when the entry has none, and
  rewrites the HEVC entry of `EXT-X-STREAM-INF` `CODECS` to `dvh1.PP.LL`. The
  Atmos `dec3` patch runs only when the audio is Atmos
  (`PlaybackSource.restoresDolbyAtmos`); the DV patch only with
  `PlaybackSource.dolbyVisionRemux`.
- tvOS display matching requests a `dvh1` / PQ / BT.2020 mode for these
  sessions (DV5 streams carry no usable color tags).
- Ladder: a declined remux tries copied video with E-AC-3 first; startup
  decoder failures follow the HDR server-remux rungs above. A remux that has
  played stays on AVPlayer during recovery.
- Not yet verified against a real PMS: whether Plex already writes `dvcC` or
  `dvh1` itself (the patch then changes nothing) and whether it keeps the RPU
  NAL units on copy. Picking an unsupported subtitle mid-session keeps the
  working remux and reports that the track change could not preserve HDR.
  PMS logs (2026-10) confirmed an Off rebuild returning
  copied video/audio plus `ignore/embedded` for the previous SRT. Rejecting that
  harmless subtitle decision used to drop DV5 into VLC and produce pink video.
- Verified (2026-09) against PMS 1.43.4 on tvOS/iPadOS simulators and a macOS
  AVPlayer harness: H.264 and HEVC/DV8 MKV remuxes copy both tracks, the
  patched init exposes the `ec+3` layers (7.1.4/9.1.6), WebVTT subtitles
  render, seeking works, and the fallback paths engage. Atmos output itself
  (HDMI receiver, AirPods) needs real hardware.

## HEVC tagged hev1 (MP4/MOV)
- Plex reports `hvc1` and `hev1` HEVC alike as `codec=hevc`. AVPlayer opens a
  `hev1` MP4, plays the audio and never shows a picture, with no error, so the
  failure watch never fires (customer report, Nov 2026; reproduced in the
  simulator with `ffmpeg -c:v libx265 -pix_fmt yuv420p10le -tag:v hev1`, the
  same encode tagged `hvc1` plays).
- Detection: before choosing, `startPlaybackSession` probes HEVC files bound
  for AVPlayer (`StreamResolver.needsHEVCSampleEntryProbe`: AVPlayer
  container, HEVC, no known tag, no forced engine, not AirPlay) with
  `HEVCSampleEntryProbe`. It reads the video format description through
  AVURLAsset (moov only; ~30 ms on a LAN mock), with a 4 s timeout and a
  per-file cache; nil keeps plain direct play. The tag is stamped on the
  details' video streams as `MediaStream.codecID` (also decoded from Plex's
  `codecID` when the server sends one), so every later `StreamResolver` call
  in the session sees it.
- Routing: `StreamResolver.evaluate` turns an AVPlayer decision for
  `containsHEV1Video` into `.vlcKit` + `requiresServerTranscode`. The ladder
  asks for the lossless remux (`requestSpatialAudioRemux`, `isHEV1Remux`,
  audio converted only when not copyable); `RemuxHLSLoader` with
  `retagsHEV1SampleEntry` renames the init segment's `hev1` entry `hvc1`
  (`HEVCSampleEntryRetag`, only when its `hvcC` holds VPS/SPS/PPS) and the
  variant's `CODECS`. ffmpeg's copy-remux keeps `hev1`, so Plex's likely does
  too; the retag is a no-op otherwise. A declined remux skips the server
  stream (it would copy `hev1` again) and direct plays on VLCKit. Forced
  engines are left alone.
- Verified (2026-11, iPhone simulator, mock PMS): direct play black before,
  remux + retag shows the picture after, declined remux plays on VLCKit, an
  `hvc1` file keeps AVPlayer direct play. Not verified: real PMS remux output
  for a `hev1` source, devices.

## Lossless audio on the HDR remux (FLAC)

- Why: the picture-first conversion made TrueHD/DTS-HD MA lossy (E-AC-3
  5.1/7.1 at 640k–1 Mbps). FLAC in the same fMP4 HLS remux carries the
  decoded PCM bit for bit; AVPlayer decodes it to multichannel LPCM, HDR/DV
  untouched. Atmos objects are lost either way (TrueHD's lossless bed only).
- Which sources: `StreamResolver.isLosslessAudio` — TrueHD/MLP, DTS-HD MA,
  DTS:X (Plex `dca` + profile `ma`, DTS:X included, or `dca-ma`; Jellyfin
  `dts` + `dts-hd ma…`). Lossy DTS (core, HRA, Express) stays on E-AC-3.
- Where: every non-AV1 remux that converts such a track, i.e. HDR
  picture first, DV5, the hev1 retag and the undecodable-audio fallback
  (`playConvertedAudioRemux`). AV1 remuxes stay on E-AC-3 (FLAC beside AV1
  is unmeasured).
- Ladder (`requestSpatialAudioRemux`): `AudioTarget.losslessFLAC` first,
  then the unchanged E-AC-3 request when the server declines, throws, or
  answers anything but FLAC with the source's channel count
  (`isConvertedAudioRemux(sourceChannels:target:)`). The HDR recovery
  rungs (`requestHDRServerRemux`) always ask for E-AC-3, so a FLAC stream
  AVPlayer cannot start lands on today's behaviour. Rebuilds
  (`rebuildSpatialAudioSession`: track/subtitle change, DV7 retry, live
  recovery) keep E-AC-3 once the stream's conversion is E-AC-3, and the
  second live recovery stops asking for FLAC. No setting.
- Requests: Plex `audioCodec=flac` target + `add-transcode-target-audio-codec`
  flac + flac `audio.channels ≤ 8`, no E-AC-3 offered in that request;
  Jellyfin `AudioCodec=flac`, `MaxAudioChannels=8`.
- Plex's master has no `CODECS`: `RemuxAudioConversion.codec` feeds
  `RemuxVariantCodecs` (`flac` → `fLaC`) so DV8 `SUPPLEMENTAL-CODECS` and the
  DV7 proxy preflight still work. The DV7 init rewrite only touches the
  video `trak`; Plex's real DV7 + `fLaC` init is a test fixture
  (`LosslessAudioRemuxTests`).
- Measured 2026-11-30 (jellyfin-demo 12.4, PMS 1.43.5; report in
  `~/dusk-qa/lossless-audio/report.md`): both servers copy HEVC (Plex keeps
  `dvcC`, Jellyfin `dvh1`+`dvcC` with the DV7 claim) and write `fLaC`+`dfLa`;
  Dune Part Two TrueHD 7.1 → FLAC 8 ch 48 kHz/24-bit, the DV P7 TrueHD 5.1
  clip → 6 ch 96 kHz; decoded FLAC = decoded TrueHD sample for sample on
  both servers; AVFoundation's decode = ffmpeg's (tvOS + iOS sim); layouts
  `WAVE_7_1` / `MPEG_5_1_A` (FLAC order). ~1.8–3.1 Mbps against
  0.64–1 Mbps E-AC-3 (+3–5 % of a 4K copy remux).
- Trap: Plex converts the part's *selected* audio stream, not
  `audioStreamID`; Dusk's `selectStreams` PUT comes first, and the
  exact-channel check refuses a sibling swap (7.1 TrueHD answered as 6 ch).
- Trap: PMS 1.43.5 decodes DTS-HD MA losslessly but downmixes the 7.1
  DTS:X demo to 5.1 for FLAC (6 ch, `audio.channels ≤ 8` ignored); the
  channel check refuses it and the session gets E-AC-3. Jellyfin delivers
  it as FLAC 7.1, sample-identical to the lossless decode.
- 32-bit FLAC (Tenet, 2026-12-01): AVFoundation decodes 16/24-bit FLAC
  only. 32-bit fails in `AVAssetReader` (-11855, `'!dat'`); `AVPlayer`
  raises no item error, shows the picture in silence and loses about 1 s
  of clock per 30 s. On a device that is a 100–200 ms chop every ~2 s.
  jellyfin-ffmpeg 12.4 writes 32-bit FLAC from some DTS-HD MA tracks
  (Tenet's 5.1(side), `s32p` with 24 significant bits) and 24-bit from
  others (the Gravity DTS:X 7.1 demo); `MaxAudioBitDepth`/`AudioBitDepth`
  do not change its ffmpeg line. So only the init segment tells:
  `FLACStreamInfo` reads the `dfLa` STREAMINFO.
  - `RemuxHLSLoader` refuses an init over 24 bits: `unplayableAudio`
    records it first, then the load fails.
  - The Dolby Vision 7 proxy refuses it in preflight with
    `UnplayableRemuxAudio`, not as a conversion error.
  - `AVPlayerEngine` fails the attempt with `unplayableRemuxAudio` set.
  - `performDirectPlayServerStreamFallback` handles it before the DV7 and
    HDR rungs: it sets `isFLACRemuxAudioRefused` for the item and rebuilds
    the same remux at the same position (`retryRemuxWithoutFLAC`, analytics
    `lossless_audio_refused`) with **ALAC** for a source of up to 5.1
    (`AudioTarget.losslessALAC`), else E-AC-3. ffmpeg's ALAC encoder writes
    `s32p` input as 24-bit, so Tenet stays lossless: Jellyfin's ALAC is
    sample-identical to the source DTS-HD MA decode, and AVFoundation's
    decode (`MPEG_5_1_D`, ALAC order) is bit-exact with ffmpeg's. No ALAC
    for 7.1: its only 8-channel layout is 7.1 wide. A refused lossless
    sibling wider than 5.1 goes back to the lossy pick it replaced
    (`losslessSiblingReplacedAudioStreamID`); a 5.1 one stays and gets
    ALAC. When that rebuild is declined and the refusing engine is still
    in place, the HDR rungs (E-AC-3) and direct play follow as for any
    failed remux.
  - Jellyfin 12.4 ignores bit depth on this path: an `AudioBitDepth`
    condition in a flac or dts `CodecProfile` or in the `TranscodingProfile`,
    and `MaxAudioBitDepth`/`AudioBitDepth`/`flac-audiobitdepth` in the URL,
    all leave `-codec:a:0 flac -ac 6`. `AudioChannels=0` drops the `-ac`
    remap, and the output is still 32-bit.
  - Sim, jellyfin-demo Tenet at 600 s, muted: refused, ALAC 6 ch 0.2 s
    later, clock 10.0 s per 10 s over 50 s. The same file plays fine on Plex.
  - Cost: each start of such a file spends one FLAC ffmpeg start (~3 s);
    the suppression lasts for the item, not across items or launches.
  - Resume start (2026-12-06, sim at 1800 s): same ladder; Jellyfin's
    jobs were `-ss 00:29:54.876 … -codec:a:0 flac -ac 6` (`s32`, no
    24-bit mark) then `alac -ac 6` (`s32p (24 bit)`). The owner's Apple
    TV logged `lossless_audio_refused` on its own server twice that day,
    so it runs the same path.
- Playback Info (2026-12-06): "Source Audio" (was "Audio") is the file's
  track from metadata, never what plays; a converted Jellyfin remux read
  "DTS 6ch" there. "Delivered Audio" is `AVPlayerEngine`'s reading of the
  playing item's audio track (`PlaybackAudioDelivery`: Core Audio format
  id, channels, the source bit depth from the ALAC/FLAC format flags,
  sample rate), e.g. `ALAC · 6ch · 24-bit · 48 kHz`; VLCKit direct play
  shows the source track "decoded by VLCKit". The tvOS info panel's Audio
  row shows the delivered format with the source in brackets.
- Delivered Audio fallback (2026-12-12): a device read "Unknown" for a DV
  8.1 + FLAC 7.1 remux (cause not reproduced in the simulator). When the
  track read is empty, the row shows what Dusk holds, marked:
  `FLAC · 8ch · 24-bit · 48 kHz (stream header)` from the init segment's
  `STREAMINFO` (`FLACStreamInfo.header`, recorded by `RemuxHLSLoader` and
  the DV7 proxy) over the server's decision (`PlaybackSource.expectedAudio`,
  codec + channels via `RemuxAudioConversion.channels`), or
  `… (server decision)` without a FLAC header (`… (source track)` for
  AVPlayer direct play). The tvOS info panel's Audio row shows a fallback
  without the source bracket. The failing step
  (`AudioDeliveryReadFailure`: no audio track / no assetTrack / empty
  formatDescriptions / no ASBD) is logged once per step and item with the
  track counts and any `load` error. The first read before any segment is always empty.
- Audio Output (both engines since 2026-12-12, `AudioSessionOutputReading`):
  `HDMI · 6ch (max 8, preferred 8) · rendering Dolby Atmos · spatial off`
  — route, opened channels, ceiling, session request, `renderingMode`, the
  port's `isSpatialAudioEnabled`, then any active debug switch. 2ch with a
  higher max means a system downmix. VLCKit refreshes it on its 2 s
  quality tick and still lists its own policy (Audio Route, Output
  Channels) further down.
- tvOS route (2026-12-12, replaces the 2026-12-06 repair): libvlc 3
  (`audiounit_ios.m`, `avas_resetPreferredNumberOfChannels`) sets
  `preferredOutputNumberOfChannels` back to 2 on every audio-output stop
  of a title it raised the count for (every 5.1/7.1 VLCKit title on
  tvOS), and VLCKit asks for 2 itself for a stereo title. The old repair
  only undid Dusk's own recorded request, so after a multichannel VLCKit
  title every later AVPlayer title in the launch ran at "preferred 2".
  `AVPlayerEngine.restoreMultichannelAudioSession` now always raises the
  count to `maximumOutputNumberOfChannels` before an AVPlayer load
  (`AudioSessionChannelRepair`; at `load` and again before the item is
  created), whoever lowered it, a fresh launch's untouched default
  included. Nothing on a stereo route (max ≤ 2). Whether AVPlayer's
  output on tvOS follows the preferred count is not verified (the
  simulator route is stereo); read Audio Output on the device.
- AVPlayer audio output stage, hidden debug switches (2026-12-12,
  `AVPlayerAudioDebugSwitches`, read at every load, both off by default;
  `defaults write com.dusk-player.app <key> <value>` or the launch
  argument `-<key> <value>`):
  - `avPlayerChannelRequest explicit`: tvOS asks for the stream's own
    channel count (capped at the route maximum, only above 2) instead of
    the maximum. tvOS only. Audio Output shows
    `explicit channel request <n>`.
  - `avPlayerLosslessSpatialization off`:
    `AVPlayerItem.allowedAudioSpatializationFormats = []` when the
    expected audio is FLAC/ALAC/LPCM with more than 2 channels; E-AC-3
    Atmos is left alone. Audio Output shows `spatialisation off`.
  - Purpose: test whether either changes what reaches HDMI against
    Infuse (`~/dusk-qa/audio-infuse-vs-dusk/report.md`); make default only
    what a device reading supports.
- Not verified: devices (HDMI LPCM 5.1/7.1 and channel order, PQ/DV master
  start — the simulator refuses every PQ master, E-AC-3 too — AirPods
  spatial audio, seeking), DTS-HD MA 5.1 on Plex, older servers, the
  in-app flow (only a CLI AVFoundation probe ran).
- Track choice (owner decision 2026-12-01): a lossless sibling beats the
  lossy startup pick when the server delivers it as FLAC.
  `preferredRemuxAudioStream` still picks the copyable AC-3/E-AC-3 sibling;
  `requestStartupRemux` then tries
  `PlayerViewModel.losslessRemuxAudioAlternative` (TrueHD/DTS-HD MA in the
  pick's language, at least its channels, not commentary/described) with
  `requiresLosslessAudio` (FLAC only, no E-AC-3, no HDR rungs) and keeps
  that stream on success. Otherwise the lossy pick runs the usual ladder
  (Plex's 5.1 FLAC from 7.1 DTS-HD MA → the AC-3/E-AC-3 sibling). An
  E-AC-3 Atmos pick never gets the try (FLAC drops Atmos). Remembered
  tracks skip it. Only remuxes that convert audio ask (HDR picture first,
  DV5, hev1); copy-only remuxes such as SDR Atmos are unchanged.

## HDR Video and Dolby Vision 8 (HDR Remux)

- Why: VLCKit 3 renders into an untagged 8-bit RGBA surface on iOS/tvOS (see
  "Display Mode Matching"), so an HDR MKV never shows HDR there — not HDR10,
  not the "HDR10 base" of Dolby Vision 7/8, no HDR10+ dynamic metadata, no
  HLG. Only AVPlayer/VideoToolbox output real HDR on Apple devices.
- Eligibility (`StreamResolver.hdrVideoRemuxBlocker`, setting
  `hdrVideoRemuxEnabled`, default on): the resolver would pick VLCKit for
  direct play (not DV5, not forced engines), single part, all video HEVC,
  HDR video (`isRemuxableHDRVideo`: PQ or HLG `colorTrc`, or DV 7 / 8.1 /
  8.4 / 8.6 by base-layer compatibility ID when the TRC is missing; 8.2 has
  an SDR base and is not HDR), `AVPlayer.eligibleForHDRPlayback`, a text
  subtitle if any, and audio Plex can **copy** (E-AC-3/AC-3/AAC).
  **Picture first** (product decision, 1.9.1): HDR/DV with TrueHD/MLP or any
  DTS variant (`dca`: DTS, DTS-HD MA, DTS:X core) requests converted audio
  up front (`hdrAudioConversionRemuxBlocker`) and keeps the picture on
  AVPlayer (DV7 also → 8.1 on device). A lossless track asks for FLAC
  first, E-AC-3 otherwise (see "Lossless audio on the HDR remux"). VLCKit 3 shows no HDR, so local
  lossless audio would cost the picture. SDR files keep local TrueHD/DTS
  decoding. FLAC, PCM, Opus & co. with HDR still keep VLCKit. TrueHD with a
  copyable sibling plays the TrueHD as FLAC when the server can, else
  remuxes the sibling (see "Dolby TrueHD decoding").
- Delivery and acceptance are the Atmos remux's
  (`requestSpatialAudioRemux`, session type `.spatialAudio`, initially lossless;
  failed requests/decoder startup use the HDR server-remux rungs above). A file
  can qualify for Atmos, HDR or both; the session reason names what qualified, e.g. `Dolby Atmos + Dolby
  Vision 8.1 via lossless Plex remux`. A declined track change (e.g. DTS audio)
  keeps the working HDR remux and its previous tracks instead of moving to VLC.
- Formats:
  - **HDR10 / HLG**: no signaling needed; the copied HEVC carries its VUI.
  - **HDR10+**: the ST 2094-40 SEI rides the copied bitstream and AVPlayer
    forwards it (Apple TV 4K 3rd gen and later, HDR10+ TV). Plex metadata
    does not distinguish HDR10+, so these read as HDR10 everywhere in Dusk.
  - **Dolby Vision 8.1 / 8.4** (`DolbyVisionSignaling`, profile 8 path): the
    track stays `hvc1` (the base layer remains decodable everywhere) and
    gains a `dvvC` box built from Plex's `DOVIProfile`/`DOVILevel`/
    `DOVIBLCompatID`. The variant keeps its HEVC `CODECS` entry and gains
    `dvh1.08.LL/db1p` (`/db4h` for 8.4) in `SUPPLEMENTAL-CODECS` (merged:
    other supplemental codecs are kept, an existing DV entry is replaced),
    with `VIDEO-RANGE` set explicitly to `PQ` (8.1) or `HLG` (8.4) because
    Apple requires it to match the brand. Attributes are parsed by full
    name (`HLSAttributeList`), so `CODECS` never matches inside
    `SUPPLEMENTAL-CODECS`. This is Apple's backward-compatible packaging: a
    DV display gets real Dolby Vision, anything else the base layer. It
    applies to every remux session of an 8.1/8.4 file (HDR, Atmos,
    converted audio) while the HDR setting is on. Only `hvc1` is signalled:
    Apple requires it for 8.4, and a `hev1` entry (in-band parameter sets)
    cannot honestly be renamed, so a `hev1` variant and its init segment are
    left as plain HEVC. (DV5 renames `hev1` to `dvhe` and declares `dvhe.05.LL`
    to match.)
  - Missing `CODECS` (`RemuxVariantCodecs`): PMS serves remux masters with
    no `CODECS` at all (seen on plex-demo, copy and converted-audio alike:
    `#EXT-X-STREAM-INF:PROGRAM-ID=1,BANDWIDTH=…,RESOLUTION=…,FRAME-RATE=…,
    VIDEO-RANGE=PQ`). Without it neither DV5 nor 8.x could be declared and
    the DV7 rewriter refused every master. The coordinator now passes
    `PlaybackSource.remuxVariantCodecs` (only with DV signaling) to the
    loader and the DV7 proxy; a line without `CODECS` takes it before the
    DV rewrite. It is what Plex writes when it does write one: `hvc1`
    (`hev1` for a `hev1`/`dvhe` source), Main 10 `2.4` / Main `1.6`, Main
    tier, Plex's `level` (or the lowest level the picture size/rate fits),
    `b0`, plus the remux audio (`ec-3` when converting, else the copied
    stream's `ec-3`/`ac-3`/`mp4a.40.2`). Unknown video or audio → no
    fallback (a partial declaration would hide a track). Plex's own `CODECS`
    always wins. The level cap below then applies as usual.
  - Level cap: tvOS 27 refuses a DV master declaring level 5.2 (`L156`)
    with -11848 although the same 4K24 stream declared 5.1 plays with DV
    engaged (AetherEngine #674; encoders often over-declare). The declared
    level is lowered to `L153` only when Plex's metadata proves the content
    fits 5.1 for the declared tier (picture size, luma sample rate, average
    bitrate ≤ 40/160 Mbit/s Main/High); otherwise, or with metadata missing,
    the source's level stays. It is not OS-gated, because a declaration the
    content satisfies is truthful everywhere. A wrong guess (peaks above the
    average) costs one decoder error, which the failure watch takes through
    the HDR server-remux ladder before considering VLCKit direct play.
  - **Dolby Vision 7** (FEL/MEL, dual layer): converted to 8.1 on device
    while `dolbyVision7ConversionEnabled` is on — see "Dolby Vision 7
    (on-device 8.1 conversion)" below. With the setting off, or after a
    failed conversion, it rides the remux unsignalled and plays its HDR10
    base layer on AVPlayer (EL/RPU NALs are ignored).
- Turning `hdrVideoRemuxEnabled` off restores the previous behavior exactly:
  no HDR-only remux, and no profile 8 signaling on Atmos/converted-audio
  remuxes.
- Seen on plex-demo (2026-11): masters carry no `CODECS`/
  `SUPPLEMENTAL-CODECS`; a DV7 source's remux init already has a `dvcC`
  next to `hvcC` (Plex writes it; the profile 8 patch leaves an existing
  box alone); DV5 remuxes are refused server-side ("DoVi (Profile 5) color
  space is not supported"). Unverified without real hardware: whether Plex
  writes `dvvC` for a real 8.1/8.4 source (the patch then leaves them alone),
  whether Plex declares `VIDEO-RANGE=HLG` for plain HLG sources, that the
  RPU is actually applied (an L2-trim test clip pulses visibly), HDR10+ on
  an HDR10+ TV, and the level cap on 4K60 and high-bitrate sources.

### Remux keyframe timestamp repair (open GOP)
- Plex's fMP4 segmenter misstamps the first sample of every media segment
  when it copies an open-GOP video (UHD Blu-ray remuxes: each keyframe is
  followed in decode order by leading B-frames shown before it). The
  keyframe's composition offset comes out one frame past its decode time, so
  its presentation time equals its first leading frame's and its own slot
  stays empty. Measured on Oppenheimer 4K (DV 8.1, DTS-HD MA → E-AC-3,
  23.976): MKV keyframe 10.344 s, remux 10.260 s; mid-segment keyframes and
  every other frame are exact; ffmpeg decodes the PTS backwards at each cut.
  The same with the audio copied (DTS copy), so it predates the picture-first
  routing and hits every open-GOP copy remux. `copyts`, `fastSeek` and
  `X-Plex-Incomplete-Segments` do not change it; closed-GOP sources (El
  Camino 4K) are clean. Inferred on-screen effect (not captured on a device):
  the reported "picture jumps back" at a segment change, every ~10 s,
  noticed in motion every 30–90 s.
- Fix, `RemuxKeyframeTimestampRepair` (pure): sample 0 must be sync, a later
  sample of its GOP must share its presentation time (within a quarter frame:
  after a transcoder restart Plex's millisecond rounding leaves them 24 ticks
  apart), and the GOP's other
  times must leave exactly one hole (1.5–2.5 frames, within 4 frames after
  it); then only sample 0's `trun` composition offset moves into the hole.
  Anything else is left byte for byte (segment 0, the restart segment after a
  seek, closed GOP, audio `traf`s).
- Delivery: segments cannot go through `AVAssetResourceLoader`, so every
  `.spatialAudio` session (`PlaybackSource.repairsKeyframeTimestamps`, which
  puts plain HDR10 copies on `RemuxHLSLoader` too) points the fMP4 media
  playlist's segments at `RemuxSegmentRelay`, a loopback relay started with
  the first such playlist. It streams each segment: holds back only the bytes
  up to the first `moof` (a few KB after two `sidx`), patches, then passes
  everything through as received (upstream task suspended above 8 MiB
  queued), keeping the server's status, `Content-Length`/`Content-Range`
  (chunked when the server sends no length). WebVTT segments stay on the
  server. If the relay cannot start, segments load from the server as
  before. The Dolby Vision 7 proxy applies the same repair to each converted
  segment. Relay tests run in the simulator because only device builds add
  `requiredInterfaceType = .loopback` / `acceptLocalOnly` (the simulator
  resets inbound connections on such listeners). `start()` only reports
  success once a loopback ping answers (a listener can be `.ready` and still
  reset every connection). Verified in the simulator against real Plex: a
  77 MB segment relayed in 0.6 s with only the offset changed, and AVPlayer
  playing the Oppenheimer 4K remux through it (real time, no stalls or
  dropped frames, seek fine).

## Dolby Vision 7 (on-device 8.1 conversion)

- Why: profile 7 (UHD Blu-ray, base layer + MEL/FEL enhancement layer) has
  no Apple decoder, and its RPU is not valid as 8.1 without per-frame
  rewriting. Converting it the way dovi_tool mode 2 does (drop the EL, rewrite
  every RPU as 8.1) gives a single-layer stream Apple plays as real Dolby
  Vision. FEL detail is lost, as with every player that does this.
- Gate (one place: `PlaybackCoordinator.remuxDolbyVision7Conversion`): any
  `.spatialAudio` remux (HDR, Atmos or converted audio) of a file whose HEVC
  video is profile 7 (`StreamResolver.dolbyVision7ConversionStream` /
  `dolbyVision7ConversionTarget`), while `hdrVideoRemuxEnabled` and
  `dolbyVision7ConversionEnabled` are on and the conversion has not failed for
  this item (`isDolbyVision7ConversionSuppressed`, reset at the top of
  `startPlaybackSession`, never by replacement attempts). The result is
  `PlaybackSource.dolbyVision7Conversion` (8.1, compat ID 1, source level,
  `convertedFromProfile = 7`); `DisplayModeMatcher` gets it in place of
  `dolbyVisionRemux`. VLCKit taking over a remux URL never converts.
  `StreamResolver.dolbyVisionSignalingStream` still excludes profile 7.
- Picture-priority startup: when the remux audio pick is TrueHD/MLP or DTS,
  `hdrAudioConversionRemuxBlocker` qualifies any remuxable HDR video (DV7
  included) for AVPlayer, regardless of whether VLCKit can decode the audio. The demo clips `DV P7 MEL - Hybrid
  HDR10 TrueHD Atmos (2020)` (7.1/48 kHz) and `DV P7 MEL - Hybrid HDR10+
  TrueHD 5.1 (2020)` (5.1/96 kHz, forced SRT) have this combination. The
  request chooses audio conversion before contacting Plex: video copied,
  E-AC-3 surround, then DV7 → 8.1 on device. It never first loads TrueHD
  into AVPlayer or waits for a local decoder failure. Before loading the
  engine, acceptance requires MP4, copied H.264/HEVC, converted E-AC-3,
  and 6 or 8 output channels for a surround source. The profile allows 7.1;
  current PMS commonly encodes 5.1. Only output E-AC-3 Atmos metadata
  authorizes restoring JOC; a TrueHD Atmos input must not turn ordinary
  DD+ into falsely signalled Atmos. Existing JOC signaling is preserved.
  The HDR/display/subtitle gates still apply; turning conversion off keeps
  the HDR10 base-layer remux. DV7 with copyable AC-3/E-AC-3 stays lossless,
  and non-DV7 TrueHD-only files stay on local decoding.
- Proxy architecture: after Plex confirms the remux, `AVPlayerEngine`
  starts a `DolbyVision7HLSProxy` for the source instead of
  `RemuxHLSLoader` (`usesRemuxHLSLoader` is false with a conversion) and
  hands AVPlayer `http://127.0.0.1:<port>/<token>/master.m3u8`:
  - Proxy (`Playback/DolbyVision7/DolbyVision7HLSProxy.swift`,
    `HLSProxyHTTP.swift`): Network.framework listener bound to the loopback
    interface, local-only (device builds; on the simulator, which resets
    every connection on such a listener, only the 127.0.0.1 bind, like
    `RemuxSegmentRelay`, so the proxy plays and its tests run there), random
    128-bit path token (wrong token → 403),
    every relayed URL must share the master playlist's scheme/host/port
    (→ 403, never an open relay). GET/HEAD, single byte ranges (206/416),
    `Connection: close`, `Cache-Control: no-store`. Routes: `master.m3u8`
    (cached from preflight), `v/<b64url>.m3u8` video playlists,
    `p/<b64url>.m3u8` rendition (subtitle/audio) playlists, `i/<b64url>.mp4`
    init segments (converted once, cached with their `FMP4InitInfo`;
    concurrent first requests share one fetch), `s/<init id>/<b64url>.m4s`
    media segments (fetched, converted, never cached; at most two at once).
    Upstream non-2xx is forwarded, network errors are 502, and a player
    hanging up (seen as end of stream on a read kept pending after the
    request head) cancels the fetch and conversion behind it: the detached
    conversion task is cancelled with the request, `FMP4FragmentRewriter`
    stops between samples, and an abandoned request never runs the RPU
    check or reports a fatal error (a seek must not drop playback to
    HDR10). Logs never carry the token or upstream query strings.
  - Upstream (`URLSessionHLSUpstreamFetcher`, one shared delegate-based
    session): bodies are received incrementally against a per-kind limit —
    playlists 16 MiB, init segments 4 MiB, media segments 256 MiB (≥ 16 s
    at UHD Blu-ray's 128 Mbps ceiling; Plex cuts copied video at keyframes,
    so a segment is at least a GOP) — and a declared `Content-Length` over
    it fails before any byte. Redirects are followed only on the master
    playlist's origin; any other is refused (`HLSUpstreamFetchError`). For
    video (master/variant playlists, init, segments) either is fatal → the
    unconverted remux, which AVPlayer streams from the server itself; a
    rendition playlist only fails its own request (502).
  - Connections: a request head must arrive within 10 s of accept (no
    deadline after that, so a request waiting on a fetch or a segment slot
    is never cut), and at most 16 connections may wait for their head; a
    new one over the cap evicts the oldest waiting one, so a local client
    without the token cannot pile them up or lock AVPlayer out (its heads
    arrive immediately).
  - Playlists (`DolbyVision7PlaylistRewriter`): `SUPPLEMENTAL-CODECS=
    "dvh1.08.LL/db1p"`, `VIDEO-RANGE=PQ`, level cap as for DV8; I-frame
    playlists dropped; WebVTT renditions (no `EXT-X-MAP`) keep their segment
    URLs on the server. Video is strict: a variant playlist without
    `EXT-X-MAP`, a segment ahead of the first `EXT-X-MAP` of any fMP4
    playlist, or a variant/init/segment URI off the server's origin throws
    `.unsupportedPlaylist` (fatal → ladder) instead of passing through, so an
    unconverted profile 7 sample never plays behind 8.1 signaling.
  - Init (`DolbyVision7InitRewriter`): one `hvc1`/`dvh1` video track becomes
    `hvc1` + an 8.1 `dvvC`; the Atmos `dec3` patch (`EAC3JOCSignaling`) runs
    here too when `restoresDolbyAtmos`.
  - Segments (`FMP4FragmentRewriter` + `DoviBridgeSampleRewriter`): every
    video sample goes through the Rust bridge (`Native/DuskDovi`, libdovi
    `ConversionMode::To81`): NAL 63 (EL) dropped, NAL 62 (RPU) rewritten;
    `trun` sizes and data offsets are rebuilt, `sidx` dropped, audio bytes
    copied. Before anything is allocated, a fragment's runs share one
    budget: at most one sample per mdat byte and 2^20 samples in all, and
    sample bytes summing to no more than the mdat payload (runs never
    overlap), so a crafted `moof` cannot multiply memory or output.
    Zero-size samples stay legal (ISO BMFF allows them) and count against
    the sample budget.
- Preflight (`DolbyVision7HLSProxy.start()`): listener ready, master has a
  variant that takes 8.1 signaling, its media playlist passes the same strict
  video rewrite AVPlayer will get (fMP4 throughout, no byte ranges or
  encryption, everything on the server), and the init segment converts.
  Segment 0 is not prefetched.
- Fallback ladder:
  1. Preflight failure fails the load; a segment that cannot be converted, a
     video segment with samples but no RPU, or a listener that dies twice
     calls `onFatalError` (once), which sets the engine to `.error` for the
     same attempt; AVPlayer item failures (e.g. -11848) do the same.
  2. The failure watch (armed for `.spatialAudio`) runs
     `performDirectPlayServerStreamFallback`, whose first branch sets
     `isDolbyVision7ConversionSuppressed` and calls
     `retryRemuxWithoutDolbyVision7Conversion`, which queues
     `rebuildSpatialAudioSession(transitionLabel:declineReason:)` on
     `spatialAudioTransitionTask` (behind any track-change rebuild in flight;
     one that already replaced the failed engine counts as the retry): a
     fresh Plex remux (old transcode session stopped) at the live position,
     now without conversion — the HDR10 base layer through `RemuxHLSLoader`.
     When the rebuild cannot start at all (its guard fails), the branch falls
     through to the normal remux-failure rung below instead of leaving the
     error overlay up.
  3. Plex declining that keeps the failed session on the error overlay; the
     unconverted remux failing as well takes the normal remux-failure rung
     (see "Dolby Atmos and Spatial Audio" → Failure): direct play (VLCKit) only
     if nothing has played yet. The flag stops a loop.
- Setting: `dolbyVision7ConversionEnabled` ("Dolby Vision 7 → 8.1", default
  on, disabled while "HDR & Dolby Vision" is off). Off restores the HDR10
  base-layer remux exactly.
- AirPlay: a receiver cannot reach 127.0.0.1. Remux sessions already become
  Plex AirPlay HLS on a route change (see "AirPlay"), so the proxy is never
  handed to a receiver on purpose. tvOS has no background playback; on iOS
  the listener is re-created once (same port) if the system tears it down
  while backgrounded, then the ladder takes over.
- Unverified (no real PMS/hardware yet): that Plex copies NAL 62/63 into the
  fMP4 for single-track BL+EL MKVs (dual-track MKVs carry no EL at all —
  harmless), that Plex never writes its own `dvcC`/`dvvC`/`dvh1` for profile
  7, AVPlayer behaviour with a loopback HLS source on device, sustained CPU
  and memory on 4K FEL, and listener survival across iOS backgrounding.
- Manual hardware checklist (Apple TV 4K + a Dolby Vision TV; iPhone/iPad
  for the iOS parts). Log categories: `DolbyVision7` (proxy, init, first
  segment stats, fatal errors), `SpatialAudio` (remux request/acceptance),
  `PlaybackSession` (attempts, retry label), `AVPlayerEngine` (preflight,
  item failures), `DisplayMode`.
  - DV7 **FEL** MKV and DV7 **MEL** MKV: the TV shows its Dolby Vision badge;
    the session reason (Playback Info) names "Dolby Vision 7 → 8.1" and
    Display Mode reads "Dolby Vision 8.1 (from profile 7)"; the first-segment log shows RPUs ≈ samples
    and EL NALs dropped (FEL and MEL).
  - Audio: E-AC-3 Atmos (receiver shows Atmos), AC-3; DV7 + TrueHD/DTS-only
    starts on the converted-audio remux with real DV, on custom and stock
    VLCKit builds. Plain converted DD+ must not be labelled Atmos.
  - DV display mode switch on the TV (Match Content on).
  - Seeking: scrub forward/back, skip ±10 s, resume from a saved position.
  - WebVTT subtitles on and switching tracks (rebuilds the remux, conversion
    stays).
  - Setting off → the same file plays as HDR10 (no DV badge); "HDR & Dolby
    Vision" off disables the toggle.
  - Fallback: a file Plex delivers without RPUs (or a forced fatal error) →
    one retry log line "retrying the remux without Dolby Vision 7 conversion",
    playback continues as HDR10 at the same position.
  - iOS: AirPlay mid-session, background/foreground, Picture in Picture.

## AirPlay (iOS/iPadOS)

- Dusk is the AirPlay sender and remains the playback coordinator/remote. The
  receiver needs AirPlay support but never needs Dusk installed. This is native
  AVPlayer external playback, not screen mirroring and not a Dusk-to-Dusk sync
  protocol.
- **Only a receiver that shows video counts as AirPlay** (Apple TV, AirPlay
  TVs). With a HomePod or AirPlay speaker the system routes the audio there and
  the video stays on the device: direct play, VLCKit, downloads and the idle
  timer behave as on local output, with no remote screen and no HLS handoff.
- The audio session reports both kinds as the same `.airPlay` port and no public
  API exposes video capability. `AirPlayReceiverClassifier` goes by the only
  signal there is: whether a playing AVPlayer goes external
  (`isExternalPlaybackActive`). An AVPlayer session answers itself; a VLCKit
  session, or a start with no engine yet, plays the silent black
  `AirPlayProbe.mp4` on a player of its own. External for 1 s = video, 5 s
  without = audio only (later evidence for video still wins). The verdict holds
  through engine swaps and resets when the port changes. A start on an
  unclassified route waits up to 3 s, then plays locally and hands off if the
  receiver answers later.
- A HomePod picked mid-session keeps VLCKit playing, so
  `adaptBufferingToAudioRoute` reopens the input in place once when its caching
  is below what the route needs (see `PlaybackBufferPolicy`).
- `PlaybackAirPlayController` observes the system-owned long-form-video route.
  `PlayerAirPlayRoutePicker` wraps `AVRoutePickerView` and prioritizes video
  receivers. `Info-iOS.plist` declares `AVInitialRouteSharingPolicy =
  LongFormVideo`; the existing audio session, background mode, Now Playing
  metadata, and remote commands keep the phone useful while video is external.
- The route picker is rendered with clear tints and `PlayerAirPlayControl`
  draws the visible `airplayvideo` symbol on top of it. `AVRoutePickerView`
  positions its own glyph on its own metrics instead of centering it in the
  size it is given, so the system glyph sits high in Dusk's 44pt slot and
  never matches the weight of the buttons beside it. The picker stays the
  actual control — discovery, route naming, and connection UI remain Apple's —
  and it also reports the proposed size rather than its intrinsic one so it
  cannot grow the bar it sits in or take a touch target wider than the circle.
- `PlayerAirPlayRemoteBackground` is the phone's screen while video is on the
  receiver: a clamped, clipped, blurred wash of the item's backdrop, the poster
  in the half above the HUD's centered play/pause button, and a "Playing on
  <route>" pill in the half below it. Both halves are equally flexible, so the
  split stays on the transport button in any orientation; short layouts
  (iPhone landscape) drop the poster and title and keep the pill. **Any
  full-bleed artwork added here must keep the
  `.frame(maxWidth:.infinity, maxHeight:.infinity).clipped()` clamp**: a
  fill-scaled image reports its scaled size, which grows `PlayerSessionView`'s
  stack past the screen and drags the HUD's top bar and play bar off the edges
  (portrait lost the play bar entirely, landscape clipped the top bar).
  `PlayerLoadingView` and `PlayerUpNextOverlayView` clamp their washes the same
  way.
- Local output remains direct-play first. When a video receiver is selected for
  a direct-play or downloaded source, the coordinator snapshots position/state
  and asks `MediaService.airPlayStreamURL` for uncapped HLS. Plex may direct-stream
  compatible tracks but has an H.264/AAC target for receiver-incompatible media;
  Dusk then swaps to AVPlayer without finalizing timeline/scrobble state.
- Manual transcodes, automatic server streams, and Live TV are already HLS and
  hand off directly when they use AVPlayer. AirPlay overrides the debug-only
  Force VLCKit choice when a new library or Live TV session starts.
- AirPlay audio/subtitle pickers represent original Plex streams, not the
  rewritten HLS track list. A selection rebuilds the AirPlay stream at the same
  position; subtitles are burned by Plex so PGS/ASS and third-party receivers
  behave consistently.
- Disconnecting AirPlay keeps the prepared HLS source until the item ends. This
  avoids a second visible handoff back to direct play/VLCKit. The next item uses
  the currently selected route normally.
- Completed downloads require the matching Plex server to be connected for
  AirPlay. Dusk does not run an on-device transcoder or local HTTP server for
  offline VLC-only files.
- `PlaybackCoordinator` continues to own timeline, scrobble, markers, continuous
  playback, and Up Next. No state is synchronized from a Dusk receiver app.

## SharePlay (iOS/iPadOS and tvOS)

- SharePlay is coordinated playback, not screen mirroring. Every participant
  runs Dusk and resolves the shared Plex item with their own Plex account/token;
  Group Activities carries only the hosting server identifier, rating key, and
  display metadata. Playback URLs and Plex tokens are never shared.
- `DuskWatchTogetherActivity` identifies content by server identifier + rating
  key. That same stable value is the AVFoundation playback-item identifier, so
  participants may independently use AVPlayer, VLCKit, a completed download,
  direct play, or a per-user Plex HLS stream without breaking synchronization.
- `PlaybackSharePlayController` owns the `GroupSession` listener, activation,
  join/leave lifecycle, participant state, incoming activity handling, and
  engine attachment. An invitee who has the hosting server connected resolves the
  item on that server through `pool.connection(for:)`; nothing about the
  invitee's own session changes. The preparation plays with
  `restrictToItemServer: true` so the invitee's own server priority cannot move
  the session to another copy — the readiness check compares
  `activePlaybackServerID` against the activity and would otherwise tear the
  session down as if the item were unavailable. Missing authentication is retryable
  after sign-in; an account without server access gets a clear failure.
  Session/activity listeners stay responsive while a separate cancellable
  worker resolves Plex playback. It drains the latest activity, never republishes
  an incoming item's local metadata, and cannot commit an engine after its
  session is left/replaced. Repeated attachment of an unchanged session is ignored.
- The Mac app never offers SharePlay (no Group Activities entitlement).
- SharePlay lives in the player gear menu on iOS/iPadOS. The tvOS play bar has
  no SharePlay control; an Apple TV only joins a session started elsewhere.
  The action checks `GroupStateObserver`: an eligible
  conversation uses `activate()`, otherwise iOS/iPadOS presents Apple's
  `GroupActivitySharingController` to invite participants/start a call. tvOS
  explains how to start a call or continue from iPhone/iPad when ineligible.
  Activation errors and a result that creates no local session are surfaced.
  `PlayerSharePlayPresentation` hosts invitations/errors on `PlayerView` while
  its full-screen cover is open, and account-related errors on `ContentView`
  otherwise. Invitations are presented directly as UIKit modals from an anchor
  in the player. Never embed the self-dismissing system controller inside a
  SwiftUI `.sheet`: cancelling can dismiss the enclosing player cover too.
  System completion/interactive dismissal clears only the invitation request;
  receiving a session does not race the system by dismissing the picker again.
  Presenting errors from the covered root silently hides them.
- AVPlayer uses its native `AVPlayerPlaybackCoordinator` with an explicit item
  identifier delegate. VLCKit uses `AVDelegatingPlaybackCoordinator`; local UI
  play, pause, and seek requests go through the coordinator, while delegate
  commands apply directly to libvlc and honor the supplied host-clock start.
  This permits mixed AVPlayer/VLCKit groups.
- Engine attachment is idempotent for the same engine/item/session. Initial
  activity publication must not reattach an already connected engine: VLCKit's
  configuration resets pending coordinated transport commands.
- Engine replacements for Quality, AirPlay preparation, and automatic delivery
  fallback reconnect to the existing group without changing its activity.
  Normal library item changes and Up Next update `GroupSession.activity`, which
  makes every participant prepare the next server-scoped rating key before the
  playback coordinators match its group state.
- Dismissing playback or reaching the final item leaves the group locally.
  Leaving SharePlay does not stop local playback. Temporary iOS hold-to-2x is
  disabled while SharePlay is active because it is a local convenience rather
  than a group transport command.
- Plex Live TV is intentionally unavailable to SharePlay. Each independently
  tuned Plex session owns a different sliding DVR window, so equal engine times
  do not guarantee equal broadcast moments. A stable shared timeline would
  require a separate live-specific synchronization design.
- `Dusk.entitlements` declares `com.apple.developer.group-session`; the app ID
  and provisioning profiles used for device/archive builds must also have the
  Group Activities capability enabled in the Apple Developer portal.

## Manual Transcoding
- There is no quality setting. `maxResolution` only chooses among existing
  Plex media versions.
- `chooseQuality(_:)`, the menus' entry point, remembers the choice on the
  device (`RememberedPlaybackQuality`: preset and time) and new playbacks
  start in it for 24 hours. It is a limit: `startingPreset(for:now:)` converts
  only a source above 1.5 times the chosen bitrate, or, with the bitrate
  unknown, one of a higher resolution. Choosing Original forgets it. Automatic
  switches call `switchQuality(to:)` directly and are never remembered.
- `startPlaybackSession` asks for the remembered quality ahead of the remux
  ladder, never for downloads, Live TV or AirPlay. When the server declines it,
  the original starts as usual. The failure watch stays armed until the stream
  plays; an engine error before that restarts the item in the original.
- Quality is in the player gear menu on iOS and the Quality tab of the tvOS
  settings panel. `Original` means the
  stream a fresh start of the current media version gets; non-original presets
  manually request Plex HLS transcoding.
- Returning to Original stays in the session (position, pause state, track
  picks): `switchToOriginalServerStream` makes the startup remux decision
  (`requestStartupRemux`) and swaps to the HDR/Atmos remux, or to the server
  stream when the file needs one; otherwise `switchQuality` direct-plays.
- `PlaybackQualityMenu` builds the choices. The basic list names resolutions
  only: the original as the source's own ("4K", subtitle "Original"), then one
  preset per lower resolution (1080p 8, 720p 3, 480p 1.5 Mbps, or the highest
  smaller preset below the source's bitrate). Advanced lists every preset with
  its bitrate, also above the source: the server takes the size and bitrate as
  a limit. An Advanced choice marks its resolution's basic row; without one
  the picker opens on Advanced.
- `MediaVersion.resolutionHeight` is the resolution class, from width and
  height (1920×800 is 1080p, 3840×1600 is 4K, 1440×1080 is 1080p).
- `PlaybackQualityPreset.audioFallback(for:)` picks the preset for converting
  undecodable audio, never above the source's resolution. Don't take it from
  the basic list, which starts one resolution lower.
- `PlaybackCoordinator.switchQuality(to:)` snapshots the current engine time,
  asks `MediaService.transcodeURL(...)` for `/video/:/transcode/universal/decision`
  and `/video/:/transcode/universal/start.m3u8`, swaps the engine/source, and
  resumes from the same position without finalizing or scrobbling the session.
- What is playing right now is `PlaybackEngine.currentVideoQuality`, shown as
  one line (`PlaybackVideoQuality.summary`): tvOS panel Info and Quality tabs,
  iOS gear menu section title, Quality sheet header, and the Playing row of
  Get Info. AVPlayer re-reads it every 2 s from `presentationSize`, the access
  log's `indicatedBitrate` and the matching `AVAssetVariant`, then the video
  track; VLCKit re-reads on time ticks from `videoSize`, `tracksInformation` and
  demux statistics, so it rests while paused. Never trust `VLCMedia.statistics`
  unfiltered: VLCKit ignores a failed `libvlc_media_get_stats` and returns
  uninitialized memory, so the bitrate goes through
  `bitsPerSecond(fromVLCDemuxRate:)`, and measured floats become `Int` only via
  `Int(exactly:)`. `PlaybackDebugInfo.currentVideoQuality(live:)`
  fills gaps from Plex only for direct play, downloads and the remux, which copy
  the source; a transcode, server stream, AirPlay or live tune stays live-only,
  because Plex's metadata describes the source and not that stream. IPTV has no
  `debugInfo` and shows the engine's reading alone. A `~` bitrate is measured
  rather than declared.
- The dynamic range in that line is what is output, never the file's metadata:
  `Dolby Vision 8.1` / `8.4` / `profile 5`, `Dolby Vision 8.1 (from profile 7)`
  for the on-device conversion, `HDR10`, `HLG` or `SDR`. AVPlayer's comes from
  `PlaybackVideoQuality.dynamicRange(for:)` over `AVPlayerDynamicRangeSignals`.
  Once the video track's format description has loaded, it alone decides: the
  `dvvC`/`dvcC` record in its sample description atoms (8.1/8.4 keep `hvc1`,
  so the FourCC alone reads HDR10), else a DV FourCC, else its transfer
  function. Profile 7, 8.2 and 8.6 play their base layer. Before the track
  loads, the source's declared signaling (`SUPPLEMENTAL-CODECS`) stands in over
  a non-SDR `VIDEO-RANGE`. HDR without `AVPlayer.eligibleForHDRPlayback` reads
  `… (SDR output)`. VLCKit is always `SDR`, and its HDR reads
  `HDR10 (SDR output)` because libvlc draws into an 8-bit surface.
  Not detectable: HDR10+ (per-frame metadata only, so it reads HDR10), a TV
  without Dolby Vision (the deprecated `availableHDRModes` is the only API, so
  it is not used), and the Apple TV's active output mode (`AVDisplayManager`
  only reports the requested criteria, which the Display Mode row shows).
- iOS trap: every player sheet (Quality, Audio, Subtitles, Get Info) turns
  off the space-bar shortcut view (`PlayerKeyboardShortcutView`), which
  resigns first responder. That resign must stay deferred and change-only:
  done synchronously inside `updateUIView` it re-enters the SwiftUI
  transaction through `_UIHostingView.canBecomeFirstResponder` and froze the
  app on iOS 27 the moment a sheet opened (issue #25, "quality fails to set").
- Transcoded playback uses AVPlayer by default because the server emits HLS.
  `forceVLCKit` still forces VLCKit for debugging. Dusk currently advertises
  H.264/AAC for manual Plex HLS transcodes; direct-play HEVC remains supported,
  but HEVC HLS transcoding is not advertised until the app can request a proven
  Apple-compatible package.
- Video Enhancement is disabled for manual HLS transcodes so AVPlayer's native
  renderer remains the rendering path while the server owns the video pipeline.
- Completed downloads do not expose quality switching because offline playback
  must stay local and cannot ask Plex to transcode.
- Transcode failures keep the existing stream running and show an in-player
  message; they must not silently change to another quality.
- Selecting a subtitle stream can be carried into a server stream/transcode
  via `subtitleStreamID` + `subtitles=burn` (both delivery modes support it).
  Quality switches and direct-play fallback retain the selected audio and
  subtitle IDs. Manual transcodes and server-stream fallback list the original
  Plex tracks, just like remux sessions: their HLS only contains the selected
  audio and burned subtitle, so a new subtitle (including PGS), subtitle Off,
  or audio choice rebuilds the server session at the live position. Manual
  quality and paused state survive; a refused rebuild keeps the loaded stream.
  `PlaybackCoordinator+ServerTracks` owns this flow and AV1 conversion fallback.

## StreamResolver and Media Version Choice
- `StreamResolver.selectMediaVersion` filters out media versions with no
  parts, then prefers versions Plex still reports as present (`hasAvailablePart`,
  backed by per-part `accessible`/`exists`). This avoids picking a stale version
  Plex keeps after a file is deleted and re-added, which would 404 on direct play
  and surface as "not available". It falls back to all candidates when nothing is
  explicitly flagged available. With multiple candidates it first applies
  Settings › Playback › **Preferred Version** (`preferences.preferredVersion`,
  `PreferredMediaVersion`), then targets `preferences.maxResolution`.
- Preferred Version: Automatic (the Max Resolution target below), Highest
  Quality (tallest, then highest bitrate; ignores Max Resolution), 1080p (Plex's
  `videoResolution` "1080", else a 1700–2200 px width or 1000–1200 px height, so
  scope and 4:3 1080p count; best bitrate among them), Smallest File (sum of
  part `size`, else lowest bitrate). No match (no 1080p version, no size or
  bitrate) falls back to Automatic. Only the playback coordinator's
  `resolveMediaVersion` passes it; pre-rolls and downloads stay on their own
  targets, and Play Version (and the tvOS hero version dropdown) still picks an
  exact version per play. Online movies
  compare all copies on the selected server, including separate libraries;
  matching-duration copies carry the most advanced progress into the chosen file.
  Movie details list resolution, HDR/SDR (when known), total part size and library
  name for every copy. TV keeps its existing per-item version selection.
  `PreferredVersionSelectionTests` covers it.
- `MaxResolution.auto` targets 1080p on iOS/iPadOS and 4K on tvOS.
- The preferred resolution is a target, not a hard failure: choose the highest
  height at/below target, then closest above target, then unknown-height
  candidates by bitrate.
- Tie-breakers are higher bitrate, `optimizedForStreaming`, then Plex order.
- `playVersion(id:mediaID:)` bypasses automatic version choice but still
  requires that media version to have at least one part.
- `StreamResolver.evaluate` only decides engine type, reason, and the
  `requiresServerTranscode` flag. It does not build URLs, validate network
  access, or inspect local download availability.
- Evaluation is per-stream across ALL parts (media-level summary fields are
  the fallback when a part carries no stream metadata). Hi10P routes to VLC;
  Dolby Vision profile 5 requires a server remux/transcode. AV1 is evaluated
  **before** container and forced-engine preferences (see below).
- Force preferences override the other codec/container checks.

### AV1 (1.8)

`StreamResolver+AV1.swift` owns the AV1 policy. `AV1PlaybackCapabilities.current`
queries `VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)` and the loaded
VLCKit binary's dav1d symbols. Never infer hardware decode from platform or
simulator model names. A17 Pro/M3-class devices support it; older A12/A15
Apple TVs generally do not, while the announced A19 Apple TV does.

| Capability / source | Delivery | Engine |
| --- | --- | --- |
| Hardware AV1, compatible MP4/MOV/M4V tracks | Original file | AVPlayer |
| Hardware AV1, MKV or incompatible native tracks | Plex fMP4 video copy; audio copied or converted to E-AC-3 | AVPlayer |
| No hardware AV1, dav1d present, recent device, SDR ≤1920×1080, ≤30 fps, ≤20 Mbps | Original file | VLCKit |
| HDR without hardware decode, older device, missing decoder, unknown dimensions, above software budget, or failed local/remux playback | Uncapped Plex HEVC/H.264 conversion | AVPlayer |

The software budget starts at iPhone13,* (A14), iPad13,* (A14/M1), and
AppleTV11,* (A12). It is conservative policy, not an on-device benchmark.
Explicit SDR transfer metadata permits 10-bit SDR; missing color metadata on
10-bit media is treated conservatively. AV1 HDR/DV never enters VLC, including
forced engines, enhanced subtitles, sidecar mounts and remux failure recovery.
Unsupported AV1 downloads report that an online conversion is needed.

Hardware MKV delivery reuses `requestSpatialAudioRemux` and `.spatialAudio`:
AV1 is added to the fMP4 target only on a hardware-capable client, independently
of the Atmos/HDR preferences. Acceptance requires MP4, AV1 **video copy**, the
expected audio copy/conversion and segmented text subtitles. HDR10/HLG OBUs
and static HDR metadata remain in the copied AV1 bitstream; no HEVC Dolby Vision
patch is applied. A declined remux falls through to video conversion, never a
known-unplayable direct file. Bitmap/styled subtitle selections may require
video conversion. Playback Info identifies AV1 and distinguishes remux from
video conversion.

`StreamIntent.av1Fallback` disables direct stream, advertises only
HEVC/H.264 output and imposes no app bitrate/resolution cap. Plex picks the
codec its transcoder supports (including SDR tone mapping when required).
Decision validation rejects copied AV1 and incompatible containers. Track
pickers use Plex stream IDs for both remux and AV1 server-conversion sessions;
changes rebuild the session at the current position. Failed replacements keep
the current session and release the rejected server session.

Verification: `AV1RoutingTests` injects hardware, software-only, old-device and
missing-decoder capabilities, plus HDR, frame rate, size and selected-track
request cases. `scripts/create_av1_demo_samples.sh` creates silent 1080p MKV,
MP4 and 4K HDR10 MKV fixtures (two audio languages and an SRT sidecar for SDR).
Refresh/analyze the plex-demo Movies library after generating them. Simulator
playback validates software decode/server conversion; hardware AV1 and HDR
output fidelity require a physical capable device. Plex decision/master/init
inspection can separately confirm AV1 video copy and retained PQ/HLG metadata.

## PlaybackEngine Contract
- `PlaybackEngine` is `@MainActor` and implementations are `@Observable`.
- Required lifecycle: `load(source:)`, `play`, `pause`, `stop`, `seek`,
  `setPlaybackRate`, `recoverFromStall`, and `handleReturnToForeground`.
- Required state: `state`, `currentTime`, `duration`, `isBuffering`, `error`,
  audio/subtitle track arrays, and selected track IDs.
- `onPlaybackEnded` is owned by the coordinator. Engines call it once for a
  natural end; the coordinator clears it before teardown.
- `makePlayerView()` returns the rendering view. Player UI must not reach into
  engine internals.
- `applySubtitleFontSize(_:)` is called by the coordinator right after the
  engine is built and before `load(source:)`, so per-media options can carry the
  size, and again by `PlayerViewModel.selectSubtitleFontSize` when the in-player
  picker changes it. The protocol extension no-ops; both real engines implement
  it.
- `configureVideoEnhancement(_:)` is called before `makePlayerView()` for each
  session. Engines expose `videoEnhancementStatus` so the UI can report whether
  Metal enhancement is active, idle, disabled, or unavailable.
- `load(source:)` should reset per-attempt state, validate playback URLs, honor
  `source.startPosition`, and begin playback when ready.
- Until the start position is applied, `currentTime` is the start target and a
  `seek` moves that target instead of the player (VLCKit through
  `pendingSeekTarget`; AVPlayer through `pendingStartPosition` while
  `isAwaitingStartPosition`, applied after `readyToPlay`, newest target wins).
  On a slow remote link (a Plex relay is ~2 Mbps) the first load of a remux or
  server stream takes tens of seconds; a seek sent to the not-ready
  `AVPlayerItem` used to be lost or to interrupt the resume seek, and the
  position it published started stall recovery on the load. AVPlayer publishes
  `duration` from the item's KVO as soon as it is finite (HLS: once the media
  playlist is parsed), so the Mac HUD and `MacPlayerCommands.canSeek` work
  during that load instead of showing −00:00 with skips disabled.
  `PlayerViewModel` does not count a position as started playback while the
  engine is `.loading`.
- The play bar never shows an engine clock that is still on its way
  somewhere. `PlayerViewModel.currentTime` is the *shown* position:
  `PlaybackPositionHold` (pure, `PlaybackPositionHoldTests`) keeps it on the
  resume point or seek target until the engine reports a position that belongs
  to it. `seek(to:)` / `commitScrub` arm it and set `currentTime` in the same
  call (the tvOS bar drops its skip preview the moment the seek is issued, a
  quarter second before the next sync); `primeTimeline(for:)` arms it with the
  resume point before the first sync and takes the server's duration as
  `displayDuration` until the engine has measured its own (display only,
  `canSeek` still waits for the engine). The hold ignores the engines' own
  echo of the target, waits out the old clock (2 s while running, 12 s while
  loading/buffering), waits on the target when a skip lands a keyframe short
  instead of stepping back, and lets go at once for a position that is
  neither (system remote, SharePlay). `enginePosition` is the raw engine
  clock; stall tracking reads that, never the held value. Engine side:
  AVPlayer mutes its periodic observer while the newest seek is unresolved
  (`isSeekInFlight`, cleared by the seek's completion, which publishes where it
  landed), and VLCKit's `load` publishes the start position like AVPlayer
  instead of 0 and drops libvlc's times until the resume seek has been issued
  (`isAwaitingStartSeek`, also across a reopen in place). An `.idle` engine
  has no clock: the primed resume point stays and is not counted as started
  playback (`hasStartedPlayback` reads `enginePosition`). Symptoms this fixed: 0:00 → resume → 0:00 → resume while
  loading, and the bar jumping back to the pre-skip time after every skip.
- `stop()` should release observers/media and leave a reusable stopped state.
- Track IDs are engine-local. `PlayerViewModel` maps engine tracks to Plex
  stream metadata before presenting them. VLCKit 3 identifies player tracks by
  elementary-stream indexes (unique only per track kind, with a "Disable"
  pseudo-track at -1 that the engine filters out); `VLCKitEngine` keys them as
  "audio/<index>"/"spu/<index>" and mints a stable Int model id per key. Codec,
  channel, and language metadata comes from `VLCMedia.tracksInformation`.
- `supportsExternalSubtitles` / `attachExternalSubtitle(_:select:)` mount a Plex
  sidecar subtitle on the media that is already playing. VLCKit adds it as a
  libvlc playback slave and reports the resulting track back with its
  `externalURL` set; AVPlayer cannot attach one to a live item and keeps the
  protocol-extension defaults (`false` / no-op). See "External (sidecar)
  subtitles".
- Engine tracks carry `isDecodable`. A stock VLCKit build cannot decode
  TrueHD/MLP, and Dusk's TrueHD decoder can fail on a stream (see "Dolby
  TrueHD decoding" below).
  Automatic selection only considers decodable tracks; the pickers list all of
  them, and picking an undecodable one reroutes through
  `PlaybackCoordinator.transcodeForUndecodableAudio` (server transcode pinned
  to that stream) instead of silencing playback.
- Picture in Picture is optional, observable engine state: `isPictureInPicturePossible`,
  `isPictureInPictureActive`, `start/stopPictureInPicture()`, and
  `setPictureInPictureDelegate(_:)`. The protocol extension defaults everything
  to off, so tvOS engines get a safe no-op. AVPlayer PiP is always available;
  VLCKit PiP uses the sample-buffer output — immediately when Video
  Enhancement's raw frame tap is already running, otherwise via the on-demand
  PiP support mode (see the Picture in Picture section).
- `playerViewGeneration` is bumped when an engine replaces its rendering view
  mid-session (VLCKit entering PiP support mode); `PlayerViewModel.sync()`
  re-calls `makePlayerView()` when it changes.

## iOS/iPadOS Hold-to-Speed
- Holding the unobstructed player surface for 0.5 seconds temporarily switches
  active playback to 2x. Lifting the finger or cancelling the gesture restores
  1x; a short tap remains the normal controls gesture.
- `PlayerTapInteractionOverlay` owns the UIKit long-press recognizer so begin,
  end, movement cancellation, and competition with the existing single/double
  taps are explicit. tvOS does not install this interaction.
- `PlayerViewModel` owns the transient UI state and always restores 1x during
  cleanup or before a play/pause toggle. Concrete rate changes stay behind
  `PlaybackEngine`, with both AVPlayer and VLCKit resetting to 1x for a new or
  stopped session so the temporary rate cannot leak across playback sessions.

## AVPlayer and VLCKit Split
- On tvOS, `vlc-patches/0103` normalizes VLCKit's 5.1/7.1 PCM at the RemoteIO
  input: MPEG 5.1 A (`L R C LFE Ls Rs`) / MPEG 7.1 C, with
  `aout_CheckChannelReorder` and `ca_Play` moving the samples to match the tag.
  VLC's WG4 5.1 order (`L R Ls Rs C LFE`) must not be handed to a standard-order
  output with only a channel count. Both VLC 5.1 masks (side or rear surround
  pair) map to MPEG 5.1 A; 7.1 keeps separate side/rear pairs. Other
  layouts/platforms keep VLC's mapping.
  `:stereo-mode=0` means Original (`AOUT_VAR_CHAN_UNSET`) on libvlc 3.x; other
  values force a software downmix. Set it before play, never repeatedly on a
  live output. [Apple's MPEG 5.1 A order](https://developer.apple.com/documentation/coreaudiotypes/kaudiochannellayouttag_mpeg_5_1_a)
  defines the tag's sample order.
- Plex's stream key is `audioChannelLayout`; `MediaStream.channelLayout` decodes
  that and still accepts the old Dusk offline-cache key `channelLayout`.
  This is metadata, not an instruction to reorder an encoded Dolby bitstream:
  AVPlayer owns AC-3/E-AC-3 decoding and its log includes the decoded layout tag.
- Issue #30 probe (plex-demo, storage:10012): rating keys 11 (plain E-AC-3)
  and 10 (JOC) both returned video/audio `copy`, six channels, 48 kHz,
  `5.1(side)` in source MKV and the first fMP4 HLS fragment. `ffprobe` packet
  SHA-256 hashes matched across source/remux for the inspected 32 plain / 24
  JOC packets. Neither sample had a `chan` box; `dec3` described 3/2 + LFE.
  Do not add a speculative MP4 channel permutation to this verified copy path.
  These silent probes and compile checks do not verify a physical HDMI receiver.
  The tvOS Simulator cannot exercise 0103 either: its route mirrors the Mac's
  stereo output (`multichannel: source 6, route max 2`), so libvlc mixes to
  stereo before the reorder. On the Simulator, AVPlayer reports E-AC-3 5.1 as
  `layoutTag=8060934` (MPEG 5.1 C, the bitstream's native order), and manual
  audio picks hold on both engines with a different preferred language set.
- `AVPlayerEngine` is for MP4/MOV/M4V-style direct play with AV-compatible
  video, audio, and text subtitles. `VLCKitEngine` is the fallback for MKV,
  DTS/TrueHD audio (TrueHD with Dusk's own VLCKit build only), bitmap/complex
  subtitles, and other VLC-only combinations.
- Current AV-compatible sets live in `StreamResolver`: containers
  `mp4`, `mov`, `m4v`; video `h264` (8-bit only), `hevc`, `av1` (hardware
  decoders only); audio `aac`, `ac3`, `eac3`, `alac`, `mp3`, `flac`;
  subtitles `tx3g`, `mov_text`, `srt`, `subrip`, `vtt`, `webvtt`.
- AVPlayer uses `AVPlayerLayer`, KVO, media-selection groups, and text style
  rules. Its initial exact resume seek must finish before autoplay begins; do
  not clear the pending offset or call `play()` merely because the item became
  ready. VLCKit uses `VLCMediaPlayer`, delegate callbacks, track APIs, media
  options, and renderer hosts split by platform.
- Automatic audio selection keeps the user's preferred language (with no
  language preference configured it re-ranks only within the default track's
  language), then ranks tracks by Plex selected/default metadata, channel
  count, codec desirability, and non-commentary/non-descriptive titles. This
  prevents a matching-language commentary or stereo downmix from beating a
  theatrical 5.1/7.1/Atmos-style track.
- Language matching canonicalizes ISO 639-2 Plex/VLCKit codes onto the ISO 639-1
  values stored in Settings (`rum`/`ron` → `ro`, `eng` → `en`) via
  `PlayerViewModel.normalizedLanguageCode`. Do not compare raw stream codes to
  preference codes. Romanian audio and subtitle defaults live in `CommonLanguage`
  with the other picker languages.
- Subtitle engines retain the requested selection separately from the reported
  selection, including an explicit Off choice. Same-source stall recovery must
  restore that intent: the view model's one-shot automatic selection has already
  run and will not select again after the engine rebuilds its input/item. A new
  source or stop clears the intent.
- VLCKit reconciles subtitle selection on time ticks and track/state refreshes,
  even when track counts have not changed. Early choices wait for the resume
  seek to settle and advancing playback (or a paused player); dropped or
  overridden selections get at most five writes, at least 0.5 s apart, per
  request/input rebuild. Do not gate this on `isBuffering`, and do not assume
  the setter succeeded: VLCKit discards libvlc's selection error result.
- AVPlayer restores subtitles using the option's property-list identity in the
  replacement item's group, then reapplies after the initial resume seek.
  Audio choices use the same property-list identity on an in-place stall
  recovery, so rebuilding an item cannot restore its default language.
  Asynchronous track discovery must check the current item before publishing
  results, so an old item's groups cannot replace the live selection mapping.
- Local subtitle picker checkmarks come only from the engine's reported
  selection. Plex's saved `isSelected` flag must not imply a locally active
  subtitle or override Off. AirPlay keeps its server-owned selection path.
- `mergeSubtitleMetadata` merges from two disjoint pools. Embedded engine tracks
  are matched against the part's embedded streams (`key == nil`) by the fuzzy
  scorer; a sidecar stream (`key != nil`) only ever labels the track the engine
  says it mounted from that exact URL. The invariant is unchanged: an external
  stream must never relabel an embedded engine track with metadata the engine
  cannot render.
- Codec desirability is platform-aware (`platformAudioCodecAdjustment`): on
  tvOS lossless bitstreams (TrueHD/MLP, DTS-HD, PCM) rank top — they decode
  to multichannel LPCM over HDMI — while iPhone/iPad demote them below lossy
  surround (E-AC-3/AC-3/DTS), because the phone outputs a stereo/binaural
  downmix either way and lossless only costs decode CPU, battery, and
  streaming bandwidth. Ranking is relative, so a lossless-only file still
  plays natively, and the pickers can always select any track manually.
- Selection only considers `selectableAudioTracks` (decodable tracks): ranking
  by desirability used to steer playback onto a TrueHD track a stock VLCKit
  cannot decode, which is what actually broke Bluray-remux audio.
- The automatically preferred audio track is normally PRESELECTED before
  playback starts: `PlaybackCoordinator` computes it from Plex part metadata
  (`PlayerViewModel.preferredAudioStreamPosition`, the pre-start twin of the
  runtime policy sharing the same scorer), carries it in
  `PlaybackSource.preferredAudioTrackPosition`, and `VLCKitEngine` passes it
  as the `:audio-track=<position>` media option (0-based position among the
  audio ESes — verified against this libvlc build). libvlc then opens
  directly on the winning track: no post-start ES switch exists at all, the
  losing track's decoder is never created, and the audio output is brought
  up exactly once. Direct play / local downloads only — HLS transcodes
  rewrite the stream layout, so positions are not passed there.
- Why no-switch matters: switching the audio ES makes libvlc restart the
  audio output for the input format change (e.g. TrueHD 7.1 → AC-3 5.1);
  landing that restart inside the startup window (output bring-up,
  passthrough probing, session activation, resume-seek flush) risks a failed
  `aout_OutputNew` muting the stream until a manual pause/resume. The stable
  3.x line has not shown this failure class on device, but preselection still
  avoids provoking an ES switch during bring-up at all.
- The runtime auto-selection remains as a safety net for preselect mapping
  misses. It is deferred until steady-state playback
  (`PlaybackEngine.isReadyForAutomaticAudioSelection`; VLCKit: playing,
  start-position seek issued and settled, no revive in flight — trivially
  satisfied while the revive machinery is dormant — and ≥4 consecutive
  advancing time ticks; the counter resets on load/seek/pause). The counter and the gate
  are deliberately NOT tied to buffering state: libvlc emits buffering
  events continuously on network streams (cache-level churn), and the old
  reset-on-buffering/`!isBuffering` gate provably never opened on device —
  the safety net and the audio revive silently never ran. Advancing time is
  the real steadiness signal; a genuine refill freezes the clock and stops
  the counter on its own. Auto-selection is skipped entirely when the
  preferred track is already selected, which is the normal case with
  preselection in place. Steady-state switches use the
  same code path as manual picker changes, which are reliable. Verified in
  the C-API harness (throttled Range-HTTP + amem PCM tap + audiounit log
  tracing): ASAP switch interleaves the output restart with bring-up;
  `:audio-track` preselect yields a single bring-up with zero switches;
  post-settle switch restarts a live output with one ~30 ms flush.

### External (sidecar) subtitles
- Plex sidecars (`MediaStream.key != nil`, `/library/streams/{id}`) come either
  from the library itself or from the OpenSubtitles download the server performs
  (`MediaService+Subtitles.swift`). `MediaService.externalSubtitleURL(for:)` turns
  one into a token-bearing URL.
- Jellyfin sidecars are `/Videos/{id}/{source}/Subtitles/{index}/0/Stream.{ext}`
  in the track's own format (PGS as `sup`). VobSub has no servable file
  (every extension is `400` on 12.4), so it gets no URL and is not offered.
  An external subtitle takes `Index` 0 and shifts the embedded indexes; the
  pickers match engine tracks by position among embedded streams, so that is
  harmless (`JellyfinStreamPositions`).
- VLCKit mounts them: `attachExternalSubtitle(_:select:)` queues the URL and
  `addPlaybackSlave(_:type:enforce:)` adds it. libvlc returns 0 on success, not
  a track id, so slaves are added ONE AT A TIME and the newly appeared SPU
  elementary-stream index (anything outside the set captured before the first
  slave) is attributed to the slave currently in flight. That ordering is what
  makes the URL → track mapping work; do not parallelize it.
- Slaves live on the input, not on the media, so every in-place reopen (stall
  recovery, the subtitle size restyle, the PiP support-mode swap) drops
  them. `VLCKitEngine` re-queues its attachments on reopen, re-captures the
  container's own SPU indexes, and restores an active external selection once
  the slave is back (the stale ES index is cleared first — after a reopen it may
  belong to an embedded track).
- `PlayerViewModel.attachExternalSubtitlesIfNeeded` mounts the part's sidecars
  only once the engine reports `.playing`/`.paused`. Never before `load`:
  fetching a sidecar must not sit in front of playback starting.
- AVPlayer sessions list sidecars as `requiresEngineSwitch` placeholders
  ("External · switches to VLC engine", ids from
  `externalSubtitlePlaceholderIDBase`). Selecting one calls
  `PlaybackCoordinator.switchToVLCKitForExternalSubtitle(streamID:)`, which
  reuses `activateReplacementAttempt` with the same URL/media/decision and only
  swaps the engine, resuming at the live position. Local downloads switch too;
  their sidecars mount from the saved copies (see `downloads-and-offline.md`). Automatic selection never
  picks a placeholder — swapping engines is the viewer's call. It can pick a
  mounted sidecar: the one-shot automatic choice is re-evaluated exactly once
  after an external track appears, and never after the viewer has chosen.
- After a download, `PlaybackCoordinator.refreshSubtitleStreamsAfterDownload`
  refetches `getMediaDetails`, replaces `activeItemDetails` and the
  `debugInfo.part` snapshot the player configures from, diffs the subtitle
  stream ids to find the new one, and then either bumps
  `externalSubtitleRefreshToken` (VLCKit mounts it in place), restarts on VLCKit
  (AVPlayer), or hands the id to Plex (AirPlay burns it in).
- The user-facing flow is "Download Subtitles" (`SubtitleSearchView` /
  `SubtitleSearchViewModel`, `Features/Player/`): pick a language, the server
  searches OpenSubtitles (Plex itself, Jellyfin through its subtitle plugin),
  the chosen result is installed server-side. From the player it
  then calls `refreshSubtitleStreamsAfterDownload()` so the new sidecar reaches
  the live session; from a detail screen there is no session to refresh, so the
  detail model just re-reads the item and the next playback mounts it.
- AirPlay/server-rendered sessions need none of this: external streams are
  already listed by `syncTrackLists`'s server branch and selecting one just
  passes `subtitleStreamID` to the transcode decision, which burns it.

### Subtitle character sets, fonts, and direction
- Known text sidecars carry their Plex codec into `attachExternalSubtitle`.
  `SubtitleFileStore` downloads the original bytes asynchronously, then
  `SubtitleTextDecoder` recognizes Unicode BOMs/strict UTF-8 before using
  Foundation's whole-file legacy encoding detector without lossy conversion.
  A system Russian-language confidence check resolves the detector's observed
  KOI8-R → ISO-8859-5 ambiguity. Automatic legacy detection remains heuristic;
  short or ambiguous files can still require fixing the source encoding.
- VLC mounts a temporary UTF-8 file with a BOM and the correct format suffix.
  ASS/SSA headers, fonts, positioning, inline markup, logical RTL order, and cue
  timing are preserved. The original Plex URL remains the attachment identity
  used by track matching. Files survive media reopens and are removed when the
  session's store is released. Fetch/decode failures retain original VLC
  delivery; they never block video startup or log token-bearing errors.
- Text formats currently normalized: SRT/SubRip, ASS/SSA, WebVTT, MicroDVD,
  SubViewer, and SAMI. VobSub/PGS and unknown codecs bypass preparation entirely.
  Never classify `.sub` by extension: it can contain text **or** bitmap data.
- Do not force `subsdec-encoding=UTF-8` on the shared VLC library: that also
  affects unnormalized inputs. libvlc 3.x only auto-detects UTF-8, with a
  Windows-1252 fallback in this nonlocalized build. Container tracks declare
  their own encoding (including UTF-8 Matroska text and UTF-8/UTF-16 tx3g).
- Plex documents `/library/streams/{id}?encoding=utf-8`, but this is not a
  reliable replacement for source detection. On the demo server (2026-10-17),
  the generated Windows-1251, Windows-1256, and ISO-8859-2 samples returned
  valid UTF-8 containing wrong characters. KOI8-R, GB18030, Big5, Shift-JIS,
  Hebrew, Greek, Thai, and mixed UTF-8 converted correctly. Dusk deliberately
  fetches original sidecars instead.
- There is no Dusk text overlay. The vendored VLC frameworks include FreeType's
  CoreText family/fallback selectors, FriBidi and HarfBuzz; libass (0.17.3)
  uses the CoreText font provider and honors embedded fonts. Helvetica Neue
  stays the libvlc family for the system caption face (and libass's default
  family), with automatic paragraph direction. AVPlayer renders tx3g/WebVTT
  and Plex remux captions natively; its text style rules set only size,
  leaving style, font fallback and direction to Apple (see "System caption
  style" below). AirPlay/burned captions are rendered by Plex. Encoding
  correction needs no Latin typography changes.
- CJK fallback (issues #109, #85): both VLC renderers find a font for a glyph
  their font lacks by asking CoreText `CTFontCreateForString` and then opening
  the returned font's *file* with FreeType. For Han characters CoreText answers
  PingFang (SC/TC/HK by the user's languages), which iOS/tvOS/macOS ship in
  `FontServices.framework/…/PingFangUI.ttc` with `hvgl` outlines only (no
  `glyf`/`CFF`; checked on the tvOS 26.4, iOS 27.0/27.1 and tvOS 27.2
  simulator runtimes and the macOS host); on device the file may also be
  unreadable from the sandbox.
  FreeType cannot open it, so SRT and other text subtitles drew boxes (#109),
  and libass, which does not cache a failed fallback, repeated the whole
  search on every frame for every missing glyph (CoreText match plus opening
  each face of the 61 MB collection). On Apple TV that stalls the video while
  such an ASS line is up (#85). Kana and Hangul were never affected: Hiragino
  and Apple SD Gothic Neo are ordinary CFF fonts in `/System/Library/Fonts`.
  - Fix (`Playback/DuskVLCFontFallback.*`, installed by
    `VLCKitEngine.sharedLibrary` before the first player): the app bundles
    Noto Sans CJK 2.004 Regular as one OpenType collection
    (`Resources/Fonts/NotoSansCJK-Regular.ttc`, OFL 1.1, notice in
    `ThirdPartyNotices.txt`; 19.5 MB raw, about 15.6 MB compressed, in all
    three app targets, not the Top Shelf extension). It is registered with
    CoreText at process scope, and VLCKit's own `__got` slot for
    `CTFontCreateForString` is pointed at a wrapper: CoreText's answer is kept
    unless FreeType cannot draw it (unreadable file, or no
    `glyf`/`CFF `/`CFF2`/`sbix`/`CBDT`/`EBDT` table), in which case the Noto
    face for the same region is returned (PingFang SC → Noto Sans CJK SC, TC →
    TC, HK/MO → HK, Hiragino → JP, Apple SD Gothic Neo → KR; otherwise by
    script, then preferred languages). Both renderers then resolve that family
    by name to the bundled file. Only the VLCKit image is rebound; AVPlayer and
    the app's own text keep CoreText's normal fallback.
  - Primary fonts do not change: Latin, Greek and Cyrillic stay Helvetica
    Neue, ASS styles keep their embedded/named fonts, and Arabic/Hebrew/Thai
    keep their system fallbacks (Geeza Pro, Arial Hebrew, Thonburi).
    Only regular weight is bundled; libass synthesizes bold.
  - Why the collection and not one 16.4 MB region OTF: every region face
    covers all CJK code points, but the region decides glyph shapes (骨, 直,
    戶 differ between SC, TC and JP). The 8.3 MB region-subset OTFs lack the
    other regions' characters (Noto Sans SC has no Hangul).
  - Why not `freetype-font` = the CJK font (Swiftfin's fix): that replaces
    Helvetica Neue for Latin too. `ssa-fontsdir` only makes a font selectable
    by name, it is not a fallback, and libvlc has no fallback-list option on
    Darwin. The alternative to the import redirect is a `vlc-patches` change
    plus a VLCKit rebuild.
  - If `install()` fails (font missing, faces not resolving by PostScript
    name, no import slot after a VLCKit update), it logs
    `VLCKit CJK subtitle fallback unavailable` and subtitles behave as before.
    A VLCKit bump must keep `CTFontCreateForString` as an import (check with
    `otool -Iv`); a statically resolved call would bypass the wrapper.
  - Verification (2026-12-09, iOS 27.0 and tvOS 27.2 simulators, a scratch
    harness on the same VLCKit binaries and this source file; the simulator
    runtimes carry the same `hvgl` PingFang, so the bug reproduces there):
    before, Chinese lines and 日本語 were boxes, and the #85 ASS line logged
    22–37 failed libass fallback searches per second and dropped 102 (iOS) /
    130 (tvOS) frames in 11 s against 9 / 17 for the SRT clip; a full
    Chinese ASS line in a font the device lacks (`Microsoft YaHei`) or in
    `PingFang SC` played at 7–8 fps (tvOS). After, everything renders, libass
    resolves the fallback once to the bundled file, all three ASS cases hold
    30 fps, and frame drops match a Latin-only subtitle of the same size.
    `-AppleLanguages (zh-Hant)` switches to the TC forms. Not verified:
    a real device (where the PingFang file may be unreadable rather than
    unopenable; the wrapper's readability check covers that) and the Mac app,
    which is compile-only. `VLCKitFontFallbackTests` asserts in the hosted
    test process (iOS and tvOS) that the font registers and the import slot
    is rewritten.
- `scripts/generate-subtitle-fixtures.py <directory>` creates mixed-script
  SRT/ASS/WebVTT, legacy-encoded SRT/ASS/MicroDVD, and an expected-text manifest
  without contacting Plex or launching a player. `SubtitleTextDecoderTests`
  covers the legacy fixtures, Unicode BOMs, unchanged logical RTL/Latin text,
  ASS markup, and bitmap/unknown-codec passthrough. Compile checks do not verify
  actual glyph rasterization, shaping, or on-device playback.

### Dolby TrueHD decoding (TrueHD/MLP)
- Dusk ships its OWN MobileVLCKit/TVVLCKit 3.7.3 build
  (`ci_scripts/build_vlckit.sh`, see `development-workflow.md` → "VLCKit
  build"). VideoLAN's stock prebuilts disable ffmpeg's mlp
  decoder/demuxer/parser on iOS/tvOS (VLCKit patch 0003, "App Store ToS" —
  Dolby licensing), and ffmpeg's truehd decoder selects the mlp parser.
  `ci_scripts/vlc-patches/0100` drops that block, so libvlc decodes TrueHD and
  MLP losslessly to PCM, up to 8 discrete channels. For TrueHD Atmos that is
  the 7.1 bed: ffmpeg ignores the object substream, and no App Store player
  can bitstream TrueHD on Apple TV (tvOS has no MLP/MAT passthrough; Infuse
  does the same 7.1 decode).
- **Licensing — a deliberate decision by Marvin (2026-10-16):** Dolby TrueHD
  is patent-encumbered and Dusk holds no Dolby license. VideoLAN removed the
  decoder from its App Store builds for exactly this reason
  (videolan/vlc#25040); Infuse ships it under a license. Shipping the decoder
  is a known legal/App Review risk that rests with the maintainer, not a
  technical default. Reverting is one step: drop patch 0100, bump
  `DUSK_VLCKIT_BUILD`, rebuild and republish — the app then falls back to the
  Plex route below on its own (`VLCKitBuildInfo.decodesTrueHD` is false).
  The binaries are hosted only in the private repo `marvinvr/dusk-vlckit`,
  never as a public download; builds without access to it get VideoLAN's
  stock VLCKit and the Plex route (`development-workflow.md` → "VLCKit
  Bootstrap").
  Never add Atmos object rendering (TrueHD/DTS:X → APAC): it is lossy, needs a
  new audio path, and carries the object-audio patent risk Firecore declined.
- Capability gate: the build script stamps every framework slice's Info.plist
  (`DuskVLCKitBuild`, `DuskVLCKitTrueHD`). `VLCKitBuildInfo.decodesTrueHD`
  reads it from the loaded binary, so a stale stock framework in a local
  `Frameworks/` keeps the old routing instead of playing TrueHD silent.
  Playback Info's "VLCKit Build" row shows `Dusk VLCKit 3.7.3-dusk3 (…,
  TrueHD)`; "Stock VLCKit 3.x" means the frameworks are stale.
- libvlc 3.x tags TrueHD `trhd`, MLP `mlp `; `mlpa` was the 4.x alpha's
  TrueHD fourcc. `VLCKitEngine.trueHDAudioFourCCs` holds all three and only
  marks tracks undecodable on a stock build.
- Routing with the Dusk build:
  - Direct play: TrueHD is an ordinary decodable track. On tvOS it ranks top
    (lossless) and VLCKit opens straight on it via `:audio-track`; iPhone/iPad
    still prefer a lossy surround sibling (`platformAudioCodecAdjustment`).
  - Startup remux decisions (DV5, HDR video, Dolby Atmos / spatial audio) are
    made for `PlayerViewModel.preferredRemuxAudioStream`: the local pick with
    TrueHD treated as undecodable, i.e. the pre-Dusk-build policy. TrueHD
    cannot ride the lossless fMP4 remux, so letting it win there would turn a
    UHD remux with TrueHD Atmos + E-AC-3/AC-3 from HDR/Atmos on AVPlayer into
    VLCKit without HDR. Where the TrueHD track would take a converting remux (HDR picture
    first, DV5, hev1), the TrueHD sibling is tried as FLAC first ("Lossless
    audio on the HDR remux" → Track choice); only when no remux qualifies
    does direct play open on the TrueHD track.
  - TrueHD/DTS on HDR (`StreamResolver.hdrAudioConversionRemuxBlocker`):
    any HDR/DV file takes the converted-audio remux up front to preserve the
    picture. `requestSpatialAudioRemux` makes the choice before its first
    server request, also on stock builds and track changes. SDR TrueHD/DTS
    files retain local lossless decoding; spatial audio alone does not
    force an audio transcode.
  - In an HDR remux session, picking a TrueHD or DTS track keeps the
    picture by converting audio. In an SDR remux (Atmos), it moves to
    VLCKit direct play with that track (`leaveSpatialAudioRemux`).
  - A remux that converts its audio keeps converting when it is rebuilt
    around the same audio stream (subtitle change, the Dolby Vision 7
    retry): `PlaybackCoordinator.remuxAudioConversion` records the converted
    stream, because the codec no longer says so — TrueHD is decodable, and
    re-deriving it from decodability dropped the remux (and HDR) for VLCKit.
- Failure case (`VLCKitEngine.watchTrueHDDecoding`): the decoder is Dusk's
  addition. One that fails to open leaves the ES selected and silent; its
  only trace is libvlc's error "Codec `trhd' (…) is not supported."
  (`src/input/decoder.c`), which `VLCLibraryLogBridge` counts. A TrueHD/MLP
  track selected after such an error during the current load is reported in
  `failedAudioDecoderTrackID`, marked undecodable, and `PlayerViewModel`
  hands it to the Plex fallback below once per item. Missing audio blocks
  alone never trigger it: the decoded-audio counter cannot tell a broken
  decoder from a track that starts late or pauses, and ffmpeg's runtime
  decode errors never reach the libvlc log (VLC 3 installs no av_log
  callback). A TrueHD track whose counter stays flat for 10 s while video
  decodes is only logged as a warning — that is the device evidence to look
  for if TrueHD ever plays silent. Offline downloads have no fallback.
- Plex fallback (stock build, a failed decoder, or a viewer pick of a track
  marked undecodable): `PlayerViewModel.selectAudio` reroutes through
  `transcodeAudioFallbackHandler` → `PlaybackCoordinator.
  transcodeForUndecodableAudio(_:)`. A file with zero locally decodable audio
  tracks triggers it automatically instead of direct-playing silent. It first
  tries `playConvertedAudioRemux`: the Atmos-path fMP4 remux with
  `directStreamAudio=0`, so the video (4K/HDR) is copied and Plex converts only
  the chosen stream (`directStreamAudio=1` makes Plex silently substitute a
  copyable sibling instead). Converted-audio profiles request only fMP4/E-AC-3
  with up to 8 channels, and reject incompatible or stereo-surround decisions
  before an engine starts. PMS 1.43.4 caps conversion at 6 channels regardless
  of the advertised limit, so TrueHD 7.1 normally arrives as DD+ 5.1. Output
  JOC metadata is carried in `RemuxAudioConversion` across source rebuilds;
  no Atmos signaling is inferred from a TrueHD input. A bitmap subtitle
  cannot ride the remux and is dropped. Only when the
  remux is refused (e.g. HDR on an SDR display) does it fall back to the
  quality-preset transcode — which re-encodes the video and, on servers
  without HDR tone mapping, fails for HDR sources (Plex emits 8-bit H.264
  still tagged PQ, AVPlayer rejects it with CoreMedia -12927).
- Why the stock-build rules still matter (history): on a build without the
  decoder, Bluray remuxes (default TrueHD + companion AC-3) went silent in a
  cycle — libvlc fell back to AC-3, the app's auto-selection re-selected the
  "better" TrueHD, libvlc dropped the working ES, the TrueHD decoder failed to
  open and there was no second fallback. Hence: automatic selection only
  considers decodable tracks, the pre-start preselection applies the same rule
  from Plex metadata (`isLocallyUndecodableAudioCodec`), the metadata merge
  ANDs Plex's codec into `isDecodable`, and leaving a remux never preselects
  an undecodable position. AirPlay's `preferredAudioStreamID` opts out of the
  filter because the server decodes.
- Not yet verified on hardware: TrueHD 7.1 → 8-channel LPCM on an Apple TV +
  AVR ("Output Channels" should read `current=8`), 7.1 into a 5.1 receiver
  (patch 0101 mixes down to 5.1), TrueHD Atmos bed levels, no "decoded no
  audio for 10 s" warning on healthy files, a subtitle change in a
  converted TrueHD remux staying on the remux, and CPU on Apple TV HD.

### VLCKit audio output module
- `VLCKitEngine` runs its players on a single shared `VLCLibrary` with no
  custom options. On the stable 3.x line the iOS/tvOS audio output IS the
  classic pull-model AudioUnit module; the `avsamplebuffer` output that
  libvlc 4.0-dev defaulted to — and whose iOS-specific clock drift caused
  the cyclic audio dropouts chronicled in the postmortem — does not exist on
  this branch, so the old `--aout` pin and the Settings A/B toggle were
  removed with the migration.
- VLCKit keeps encoded passthrough off. `configureAudioOutputPolicy` is split by
  platform because the routes are fundamentally different, and it is idempotent
  (a signature of the resolved config gates every player/session write) and
  observes only `routeChangeNotification` — never the spatial- or
  rendering-capability notifications.
- libvlc caching (`PlaybackBufferPolicy.vlcCachingMilliseconds(for:)`) is the
  input's pts_delay, which IS the audio output's start deferral: every start
  and every seek renders video for ~the caching duration before sound joins.
  It is therefore tiered by `PlaybackSource.locality` (resolved by the
  coordinator: downloaded file 300 ms / LAN server 600 ms / remote 1500 ms)
  instead of a flat value — a flat 1500 ms opened every session with ~1.5 s
  of silent video. Playback Info shows the applied value ("VLC Caching").
  The tier is a floor under the audio route's latency: libvlc counts the
  route's `outputLatency` (capped at 1 s) in its output delay, and a block
  reaches the output only ~caching ahead of its due time, so a route slower
  than the caching makes every block late and libvlc flushes/resamples in a
  loop — garbled sound on a HomePod/AirPlay route over LAN while remote
  (1500 ms) played fine. `vlcCachingMilliseconds(for:outputLatency:isWirelessRoute:)`
  raises the tier to latency + 300 ms, and AirPlay/Bluetooth routes to 1500 ms.
  A route change mid-session keeps the caching the input opened with.
  Lowering a tier trades rebuffer risk for start latency; raise the LAN tier
  before suspecting playback code if LAN sessions start rebuffering.
- Pause/resume has a separate stock-VLC latency source: stable 3.x's Apple
  AudioUnit output flushes its queued audio when pausing because it cannot
  recover the previous output delay after `AudioOutputUnitStop`; the upstream
  source notes that this otherwise loses roughly 1–2 seconds of audio after
  resume. `VLCKitEngine.play()` therefore re-seeks to the paused timestamp
  before unpausing. That rebuilds the audio and video decoder queues together,
  making resume use the same locality-sized 300/600/1500 ms cache window as
  startup and seeks instead of waiting through the discarded audio window.
  A seek still pending when play() runs wins over libvlc's clock
  (`VLCKitEngine.pausedResumePosition`): the tvOS scrub commit seeks and
  resumes in the same turn, before a paused libvlc reports the new time, so
  re-seeking to the observed clock threw the chosen target away and playback
  jumped back to where it was paused (`VLCKitPausedResumeSeekTests`).

### VLCKit video watchdog (late frames / frozen picture)
- Field reports (Apple TV 4K, 1080p H.264 SDR MKV with DTS, VLCKit direct
  play): after ~8–30 minutes of clean playback the picture turns choppy or
  freezes while the audio carries on, and seeking back to the same spot plays
  smoothly again. Rybbit showed `dropped_frames` and `playback_stall_recovery`
  on exactly that profile. A synthetic repro (1080p23.976 25 Mbps H.264 with
  B-frames, DTS 5.1, three SRT tracks, MKV; mock PMS; iPad simulator; 16 min
  each on the native drawable with a subtitle and on the raw Metal path) stayed
  flat: no growth in lost pictures, renderer time or memory. Its only drop
  bursts lined up with host build load and cleared without a seek. The
  simulator decodes in software (I420 + swscale) on a stereo route, so the
  degrading state was not found; it needs the device (VideoToolbox, HDMI audio
  clock, display mode, thermals).
- `VLCVideoDegradationWatchdog` therefore does what the manual seek does. Every
  ~2 s (`refreshVideoQualityIfDue`) the engine feeds it libvlc's
  `displayedPictures` / `lostPictures` and, on the raw path, the enhancement
  renderer's never-reset `totalDroppedFrames`. Over a 10 s window it fires on
  **late frames** (≥ 48 dropped and ≥ 25 % of what should have shown) or a
  **frozen picture** (no picture displayed while the clock moved ≥ 6 s, once per
  item: still-image or sparse VFR tracks look the same). Late frames also need
  the clock to have advanced ≥ 80 % of the window's wall time, so a starving
  network stream is left to refill instead of losing its buffer. The
  engine then `seekLocally`s to the observed time (never a coordinated seek)
  and reports `dropped_frames` with reason `late_frames_reseek` (later firings
  on the same item `late_frames_reseek_repeat`) / `frozen_picture_reseek` and
  the position.
- It only judges eligible time: playing at rate 1, libvlc playing, start
  position applied, no seek in flight, ≥ 4 advancing ticks, a seekable input
  with a duration and a video output, not a live stream, outside SharePlay. Any ineligible sample
  restarts the window and a 15 s settle, so start-up, seeks and resumes never
  count. 120 s cooldown, at most 3 re-seeks per item (reset with the session
  diagnostics), so content that is simply too heavy for the device cannot loop.
- Each re-seek costs a caching-sized audio gap (300/600/1500 ms). Raise the
  thresholds before lowering them. `late_frames_reseek_repeat` in Rybbit means
  the in-place seek did not hold; a tvOS scrub also pauses/resumes (audio unit
  restart), so that is the next thing to try.

### VLCKit hardware decoder loss (VideoToolbox → software, reopen in place)
- 2.0.0 (387) still turned choppy after ~8–10 min on Apple TV 4K (8-bit
  1080p HEVC MKV, DTS-HD MA, forced PGS → native drawable), watchdog and all.
  One mechanism in libvlc 3 fits that build. It conflicts with the earlier
  report that a manual seek cured it, so it may not be the only cause. In
  `modules/codec/videotoolbox.m` (libvlc commit 79128878, VLCKit 3.7.3), one
  `kVTVideoDecoderBadDataErr`,
  an unknown status, `NotAvailableNow`, or two restarts without a good frame
  log `decoder failure, Abort.`. That sets `videotoolbox-failed` on the
  decoder object and reloads the ES onto `avcodec`. The variable lives as long
  as the decoder, so a seek or flush keeps software decoding for the rest of
  the input. Only a reopen creates a decoder that tries VideoToolbox again.
- Measured on the dusk3 macOS VLCKit (headless libvlc harness, dummy vout and
  aout, 1080p23.976 HEVC Main ~5 Mbit/s + DTS 5.1 MKV, M5 Max): VideoToolbox
  ~1 % CPU, avcodec ~27–32 % (~30×). A few corrupt 400-byte spans demoted VT
  to avcodec mid-play, a seek back into clean data stayed on avcodec, and stop
  + reopen brought VideoToolbox back. CPU-starved software decoding (E-core
  QoS) showed the field symptom exactly: audio counters steady, about half the
  pictures displayed, 40–45 % counted as `lostPictures`. The watchdog fires
  on that, but its re-seek cannot cure it.
- Simulator: `device doesn't support HEVC` (no hardware HEVC, so VT is never
  tried) and H.264 fails at open with `kVTCouldNotFindVideoDecoderErr`. The
  simulator always decodes in software and cannot reproduce this. The device
  trigger (which VT status, at 8–10 min) is unverified.
- `VLCHardwareDecoderRecovery`: `VLCLibraryLogBridge` counts the `decoder
  failure, Abort.` errors and remembers the last `using video decoder module
  "x"` (debug lines reach the bridge whatever the verbosity). On the 2 s
  quality tick the engine reports a mid-play loss as `decoder_failed` ·
  `videotoolbox`, plays on in software until the position is 12 s past it (the
  reopen seeks to the keyframe before its target and must not land in the
  same damaged GOP), then calls `recoverFromStall()`. Two reopens per item. A
  failure on an input that never displayed a picture counts as start-up
  (no hardware, unsupported stream) and is left alone. Outside SharePlay and
  live streams only, the same eligibility as the watchdog. The watchdog is
  held while a reopen is pending; it would otherwise re-seek into the same
  software decoder just before the reopen.
- Playback Info shows `Video Decoder` (`videotoolbox (hardware)` /
  `avcodec (software)`, plus the failure count) and `Thermal State`. When it
  turns choppy on device, these two rows separate a VT loss from a throttled
  hardware path.

### MPEG-TS over HTTP: no length, no time seek (position seek emulation)
- libvlc 3's TS demuxer seeks by time, and measures a file's length, only on
  a stream that can "fast seek" (`modules/demux/mpeg/ts.c`: `SeekToTime`,
  `ProbeEnd`). Its HTTP access never reports that
  (`modules/access/http/access.c`). So a TS file direct-played from Plex or
  Jellyfin has length 0 and every time seek fails ("INPUT_CONTROL_SET_TIME …
  failed or not possible"): a resume at 300 s played from the start, in the
  simulator and against plex-demo directly. Local files are not affected.
- A position seek still works there: the demuxer seeks to that fraction of
  the file's bytes, and the clock is right afterwards. The clock origin is
  the first PCR the demuxer reads, so a position seek issued before the
  input reported a time makes the whole session count from zero (measured
  both ways in the Mac harness).
- `VLCKitEngine.applySeek`: when the input has no length and the source
  carries the server's duration (`PlaybackSource.expectedDuration`), a seek
  goes out as `mediaPlayer.position = target / duration`, deferred until the
  input's first reported time. `VLCPositionSeekEmulation` (pure) checks the
  landing and corrects it up to twice when it is more than 3 s off, which
  an uneven bitrate can cause. The optimistic target is held meanwhile, like
  a network refill. The engine's `duration` falls back to the server's, so
  the watchdog, the hardware decoder reopen and the play bar work for such
  files. The early seek at open stays a time seek (it works for every
  other container); for TS the start position is applied on the first
  `.playing`, so the first frames of the file can show for a moment.
- Measured in the tvOS simulator with a 47 min 1080i TS, start at 300 s:
  landed at 300.3 s on plex-demo and jellyfin-demo, no correction needed.

### Stutter transcode fallback (interlaced video, VideoToolbox lost for good)
- Why: Apple's hardware H.264 decoder refuses interlaced streams. A
  VideoToolbox session that requires hardware fails at create with -12911
  (`kVTVideoDecoderMalfunctionErr`) for field pictures (PAFF) and MBAFF
  alike (Apple Silicon Mac, 1080i encodes and the H.264 conformance streams;
  the M1 iPad logs the same error through libvlc, which asks for hardware
  only). AVPlayer plays such a file through Apple's software decoder, so no
  client route puts interlaced H.264 on hardware. libvlc decodes it with
  avcodec plus a deinterlacer: about 50 % of a core against 5 % for
  progressive on the iPad. That ran 47 minutes clean there; an Apple TV is
  unmeasured, and the field symptom (choppy picture, audio fine) fits a
  device that cannot keep up.
- What: the server deinterlaces and re-encodes to progressive H.264, which
  every device decodes in hardware (`StreamIntent.stutterFallback`).
  Measured on PMS 1.43.5 and Jellyfin 12.4 with the 1080i test files (TS and
  MKV), as `duskcompare`: both answer with progressive 1080p H.264 in
  MPEG-TS HLS and need no deinterlace parameter; both servers' ffmpeg
  command lines show `yadif` on the interlaced source. The real answers are
  fixtures (`plex-decision-stutter-fallback-1080i`,
  `jellyfin-playback-info-device-test-1080i-stutter-fallback`). Plex: `directStream=0` with the H.264/MPEG-TS
  target; the provider refuses an answer whose video is not converted to
  H.264. Jellyfin: `AllowVideoStreamCopy=false`, H.264 in `ts`, SDR.
- When (`VLCStutterTranscodeFallback`, pure, fed from
  `VLCKitEngine.checkVideoPipeline`):
  - Interlaced video (the stream's `isInterlaced`, from Plex `scanType` or
    Jellyfin `IsInterlaced`, or libvlc's own "Detected interlaced video" /
    VideoToolbox interlace abort): the hardware decoder recovery never
    reopens (`allowsReopen: false` also drops a reopen scheduled before
    libvlc found the interlacing). The first watchdog symptom, or the
    thermal state rising to `serious` for three steady samples, asks for
    the transcode. A device already hot when the item started is not a rise.
  - Progressive video: the hardware decoder recovery keeps its two reopens.
    Once they are spent, the next watchdog symptom asks for the transcode.
  - The stutter signal is the watchdog's symptom, so start-up, seeks,
    pauses and a starving network never count. The request replaces that
    one re-seek.
  - While a transcode can still be asked for, the watchdog judges on steady
    playback alone and does not need a known duration or a seekable input
    (the re-seek still does). libvlc reports no duration for MPEG-TS over
    HTTP and cannot time-seek it (measured in the simulator and against
    plex-demo directly), and broadcast recordings are exactly such files.
- How: the engine sets `stutterTranscodeRequest`; the coordinator's
  direct-play watch calls `performStutterTranscodeFallback`, which asks for
  the stream while the direct play keeps running and swaps only when the
  server confirms a converted video (`.serverStream` on AVPlayer, same
  position, play/pause state kept). One attempt per item
  (`stutterTranscodeItemID`); a declined or failed request leaves the direct
  play and the engine's usual re-seeks in place. A track change on that
  stream rebuilds it as a stutter transcode again, not as a video copy.
- Scope: online library direct play on VLCKit only
  (`PlaybackSource.stutterTranscode`). Never at startup, never for
  downloads, Live TV, IPTV or SharePlay (the watchdog does not run there).
  Interlaced files still start as direct play.
- `transcodesWhenPlaybackStutters` (default on, "Transcode When Playback
  Stutters" under Playback › Advanced on every platform). Off leaves
  `stutterTranscode` nil: the watchdog and the hardware decoder recovery
  behave exactly as before.
- HDR and Dolby Vision never take it (`StutterTranscodeContext.make`, and
  again in `performStutterTranscodeFallback`): the transcode is H.264 SDR.
- Not covered: a file Plex reports as progressive that turns interlaced
  mid-file is transcoded, but Plex may not deinterlace that part.
- DEBUG: `-DuskDebugForceStutter <seconds>` fakes the watchdog's verdict
  that long after the item opened, to exercise the hand-over in the
  simulator, where nothing stutters.

### VLCKit vsync pacing (choppy for minutes, then fine again)
- 2.0.0 (388/389) on Apple TV 4K: plain 1080p H.264 MKV (a fresh Bluray
  remux, then also B99 S08E08) goes choppy after ~8–30 min while the audio
  keeps playing, and **clears by itself a few minutes later**. A seek or
  stop/resume cures it at once. Builds 388 = `d74bf00` and 389 = `548e5fa`
  had both the watchdog and the VideoToolbox recovery, yet Rybbit holds no
  `late_frames_reseek`, `frozen_picture_reseek` or `videotoolbox` from any
  device (11-27..29), while other errors arrive normally (54 reason-less
  lifetime `dropped_frames` came in, whose sources can't be told apart; the
  owner's own analytics toggle is unconfirmed). No watchdog or decoder
  recovery fired.
- Verified in libvlc 3.0.23 source and the shipped TVVLCKit binary:
  `ThreadDisplayRenderedPicture` waits until the picture's host-clock date
  (`mwait(todisplay->date)`) and presents straight away. The native view's
  `-[VLCOpenGLES2VideoView presentRenderbuffer]` is a bare
  `[_eaglContext presentRenderbuffer:GL_RENDERBUFFER]`, and our Metal renderer
  did `commandBuffer.present(drawable)`; neither names a vsync. For a file
  (`b_can_pace_control`) the clock runs at exactly the content rate in host
  time and the audio is resampled to follow it.
- Inferred, not reproduced: the panel's refresh (Match Frame Rate, e.g.
  23.976 Hz) and the host clock differ by tens of ppm, so the unpaced present
  walks slowly round the vsync grid (~35 min per refresh at 20 ppm). While it
  sits on an edge, ms of jitter decide frame by frame which refresh it makes
  (one frame shown twice, the next never) until the drift has crossed the
  jitter band. That fits the random 8–30 min onset, the self-cure after
  minutes, the seek cure (libvlc's clock gets a new random phase) and the clean
  libvlc counters. `DuskTests/VideoPresentationCadenceTests` models exactly
  this; at 60 Hz with 24 fps (3:2) it is mostly hidden.
- **Off by default since 2026-12-05.** At 24 Hz output (Match Frame Rate or
  a fixed 24 Hz mode) Apple TVs sometimes dropped to about 1 fps until the
  mode changed. 24 Hz is the one common case where 24p pacing engages, and
  there a paced target sits 18–59 ms ahead, beyond the 41.7 ms frame. The
  native view has no feedback or recovery, and the Metal monitor needs 30
  frames per window. `defaults write … videoPresentationPacing on` opts back
  in. The same change makes `estimateRefreshPeriod` require a median tick gap
  of one refresh. Without it, 24 Hz ticks with one stray tick, or a history
  spanning a 60 → 24 Hz switch, read as 120 Hz. A field report of
  `refresh_hz 120` at 23.976 fps fits that (inferred).
- **Fix** (`VideoPresentationCadence.swift`, opt-in via `defaults write …
  videoPresentationPacing on`): `VideoPresentationPacer`
  presents every frame at a chosen vsync, carrying the submit → vsync offset
  from frame to frame. It keeps the smoothed spare time (target minus
  "could be ready") between 0.1 and 1.25 refresh. It re-locks one refresh
  when the spare has been outside that band for 12 frames, or straight away
  after 3 frames that cannot make their slot; a single late frame goes out a
  refresh late without moving the lock. Drift costs one deliberate slip per
  walk-round (a repeated or dropped frame) instead of minutes of judder.
  `VideoDisplayGrid` gets the grid from a `CADisplayLink`, held by the engine
  through a lease. It refines the period over 120 ticks and returns no grid
  (plain presents) unless every tick sits within 1.5 ms of the fitted grid at
  a standard rate. A loaded simulator read 59.468 Hz without that check. Pacing only runs for
  a 1:1, 1:2… cadence (`isIntegralCadence`, from libvlc's track frame rate); 3:2
  stays unpaced. Metal: `present(drawable, atTime:)`, with presented-time
  feedback that adds 2 ms of lead per missed target (up to 0.4 refresh).
  Native: `DuskVLCNativePresentPacing` replaces that one libvlc method with
  `presentRenderbuffer:atTime:` and falls back to the original for anything
  unpaceable, for a missing class or ivar, or for an unexpected type encoding.
  The native path has no presented times, so it is paced but never measured.
- **Fast recovery** (Metal path only): `VideoCadenceRecoveryMonitor` judges
  6 s windows of presented frames after the watchdog's eligibility plus a 15 s
  settle, for a 1:1/1:2 cadence only (24 fps on 50 Hz or 50 on 60 holds frames
  a refresh longer by design, and a re-seek cannot change it). A window is bad with ≥ 10 off-cadence frames (never shown, or a gap
  more than ¾ refresh off libvlc's gap) that make up ≥ 8 % of the window. The
  engine then re-seeks in place. If pacing was on, it also turns pacing off for
  the item. 60 s cooldown, 3 per item. It is content-blind (low motion is
  presented like anything else) and ignores frames libvlc itself dropped.
  Simulator SDKs have no `presentedTime`, so this only runs on hardware.
- Telemetry `picture_cadence` (`docs/analytics.md`): `cadence_reseek`,
  `cadence_reseek_repeat`, `paced_cadence_reseek`. Pacer slips are only
  written to the device log; evenly spaced ones give the clock drift directly.
  Playback Info → `Video Presentation` shows the surface, the refresh, whether
  frames are paced and why not, slips, and the last window's off-cadence count.

### Audio revive machinery (dormant) and session ownership

> Full history, root-cause analysis, false leads, and diagnostic tooling for
> the 2026-07 silent-audio saga live in `docs/audio-silence-postmortem.md`.
> Read it before changing anything in this section.
- HISTORICAL CONTEXT: the machinery below was built against the retired
  VLCKit 4.0.0a19 (libvlc 4.0-dev) vendoring, whose rewritten iOS audio
  output could latch into rendering silence while reporting success. The
  local libvlc patch series that fixed the detectable latches (vlc-patches
  0013–0016) was retired together with that build; the patches live in git
  history. The stable 3.x line vendored now uses the field-proven audiounit
  output that has shown none of those states.
- The app-side revive is therefore DORMANT by default:
  `VLCKitEngine.isAudioReviveEnabled` reads the `vlcAudioReviveEnabled` user
  default (false unless set), which gates both the settle-revive arming and
  the interruption watchdog. It is deliberately kept compiled — it is the
  only proven cure for undetectable silent-render states, and re-arming it
  on device requires no rebuild. Do not delete it without device evidence
  that the 3.x stack never needs it.
- App-side seek/startup discipline (`VLCKitEngine`), because every libvlc
  seek flushes the decoders and the audio output, and a flush landing on an
  output mid-bring-up is what latched the remaining silent states:
  - The resume position is applied immediately after `play()`, while the
    input is still opening — the seek is queued on the input thread and
    processed before the audio output exists. The first `.playing` state
    keeps a fallback seek only when the early seek demonstrably did not land
    (observed player time far from the target). Deliberately NOT the
    `:start-time` media option: libvlc treats that as a virtual sub-clip
    (duration shrinks, later seeks become relative), which would corrupt
    Plex timeline reporting.
  - `applySeek` issues exactly one seek command (`time`). Setting `position`
    then `time` was two input seeks — double flush — per app seek; libvlc's
    input core already falls back to a position-seek internally when a
    demuxer cannot seek by time.
  - Seek verification retries are skipped while the player is buffering: a
    buffering player has accepted the seek and is refilling (far double-tap
    seeks over the network take longer than the retry delays), and
    re-seeking mid-refill just multiplied the flush storm. Retries only fire
    when playback runs on at the pre-seek position, i.e. the seek was truly
    ignored.
  - The seek target is published as `currentTime` immediately, and stale
    pre-seek time updates are rejected for `pendingSeekStaleUpdateWindow`
    (1.5 s) — extended to `pendingSeekRefillHoldWindow` (12 s) while the
    player is buffering, because a refilling player keeps reporting the old
    time until the new position decodes. Without the extension the play bar,
    the Skip Intro button, and Now Playing all snapped back to the pre-seek
    position mid-refill and forward again when it completed. The window is
    bounded so a seek that never lands cannot freeze the readout (stall
    recovery takes over at 12 s). `AVPlayerEngine.seek` publishes its target
    the same way; its periodic observer only reports once the seek resolves.
- App-side audio revive (`VLCKitEngine`, DORMANT unless `vlcAudioReviveEnabled`
  is set — everything below describes its behavior when armed): it exists for
  silent-render states where nothing observable fails — an interruption
  `began` whose `ended` never arrives (some Bluetooth handoffs never send
  it), and a started-but-dead render unit. Both are cured by exactly what a
  manual pause→play does
  (AudioOutputUnitStop → session reactivation → AudioOutputUnitStart →
  render unlatch, and a fresh render-callback timing report that re-syncs
  the master clock), so the engine automates that cure as a CLOSED-LOOP
  replica of the manual sequence. Every step waits for libvlc's own state
  confirmation instead of racing it with wall-clock timers — an open-loop
  pause → sleep → play provably lost that race on slow connections (the
  timed play was processed before the pause, which then confirmed
  afterwards and stranded the player paused). Phases: pause issued → wait
  for the `.paused` event → hold (1.2 s on initial warmup, 100 ms on seek
  revives; tunable via `vlcAudioWarmupReviveGapMs`/`vlcAudioReviveGapMs`)
  → play issued
  (plus the post-resume video-output refresh the manual path schedules) →
  wait for the `.playing` event; a stray late pause confirmation is
  re-played (bounded enforcer). The only timers are failsafes whose expiry
  action is safe and idempotent in every ordering (issue/repeat play, or
  surface reality and stop masking). Confirmed on device (2026-07-06) to
  restore audio exactly like the manual cure:
  - once per audio-output disturbance — media open, stall recovery, and
    each seek burst (every seek flushes the output) — on iOS/iPadOS only.
    Two independent triggers, first to succeed wins, and the arm survives
    until a revive actually starts (a deferred/rate-limited attempt
    retries), so the cure cannot be lost to a race:
    1. initial warmup (load/stall recovery): PRIMARY trigger is ≥4 accepted
       advancing time ticks (~1 s of confirmed rendering; ticks freeze
       during genuine refills, so the wait adapts to connection speed), and
       the pause holds 1.2 s (`vlcAudioWarmupReviveGapMs`, default 1200).
       This is the configuration confirmed on device to cure silent starts
       100% of the time. Firing earlier (first tick or the `.playing`
       event) provably cured seeks but NOT starts — the silent state forms
       during the first ~second of rendering, and a cure that runs before
       it exists cures nothing. The latency hides behind the loading mask.
    2. seek revives: the `.playing` transition after a refill (far seeks)
       or the first advancing tick (near/cached seeks that settle without a
       state transition), with a 100 ms hold (`vlcAudioReviveGapMs`) —
       confirmed sufficient for seek-induced silence.
    On initial bring-up (load and stall recovery, not seeks) the engine
    masks the whole warmup as `.loading`: the user-facing state first
    becomes `.playing` only when the revive has completed and audio is
    guaranteed, so the pause→resume is absorbed into perceived load time
    and the UI never sees a play→pause→play flap at any connection speed.
    User pause/stop/error/end always tear the machinery down (user intent
    and reality win; the mask can never stick). The revive is ordered
    before automatic track selection so an ES switch never interleaves
    with it. A real user pause→resume consumes a pending arm, since it
    already ran the same cure natively. Rate limit: 1.5 s between revives.
  - whenever an audio-session interruption `began` is not followed by an
    `ended` within 2.5 s while the engine still reports playing (nothing
    paused us, so the user expects sound). If `ended` does arrive, the
    patched libvlc revives itself and the watchdog is cancelled.
- Stale-embed guard: Xcode's framework-embed step can silently reuse an old
  cached VLCKit when the checked-in binary is replaced in-place — device
  builds have shipped outdated VLCKit while the repo contained a newer one,
  making every fix look ineffective. Two defenses:
  - Build time: `scripts/verify_embedded_vlckit.sh` (post-build phase on
    both targets) fails the build when the embedded
    MobileVLCKit/TVVLCKit binary's Mach-O UUID does not match the checked-in
    `Frameworks/` copy, with a "delete DerivedData" message.
  - Runtime: `VLCKitEngine.vendoredVLCKitAudit` reports the libvlc version
    actually loaded into the process, logs the verdict at engine init, and
    Playback Info shows it as the "VLCKit Build" row ("Stable VLCKit 3.x
    (libvlc 3.0.x)" vs "UNEXPECTED build"). When debugging audio on a
    device, check this row FIRST.
- On-device libvlc tracing: `VLCLibraryLogBridge` attaches to both shared
  `VLCLibrary` instances and forwards libvlc's internal messages into the
  unified log (subsystem = bundle id, category "libvlc") at `.notice`+ so
  they persist into Console.app captures and sysdiagnoses from TestFlight
  devices. Errors/warnings always pass; info/debug pass only for
  audio/clock/ES-selection emitters ("deferring start", "playback way too
  late", output restarts, session activation failures, interruptions). The
  `vlcVerboseLogging` user default opens the full firehose. VLCKit drops
  ALL libvlc messages when no logger is attached — never remove this bridge
  while any audio bug is open. Filter Console on category `libvlc` plus
  categories `VLCKitEngine`/`PlaybackSession` for the app-side breadcrumbs
  (seeks, revives, interruptions, audits).
- Session ownership: the app (`PlaybackNowPlayingController`) is the single
  owner of the `AVAudioSession` category/mode/policy on iOS. `beginSession`
  does not deactivate the previous session before activating the new one
  (the deactivate→activate whiplash was a proven failure generator on
  Bluetooth routes), session activation/deactivation failures log instead
  of asserting, and the interruption handler only pauses the engine when it
  was actually playing (never pokes a loading/buffering player mid-open).
  The same controller preserves playing transport intent across
  resign-active/background transitions: if iOS or an engine reports an
  unsolicited pause after Control Center or backgrounding, it reactivates the
  session and resumes. Explicit remote Pause commands, genuine audio-session
  interruptions, and headphone/route removal remain authoritative and are
  never auto-resumed by this recovery path.
  tvOS sets the `.playback`/`.moviePlayback` category at app launch
  (`DuskApp.configurePlaybackAudioSession`).
- tvOS drives true multichannel output to the connected receiver over
  HDMI/eARC at the session level, and **timing is the whole game**. libvlc 3's
  `avas_setPreferredNumberOfChannels` reads the route's
  `maximumOutputNumberOfChannels` exactly once while its audio output starts;
  if that reads 2 it pins `fmt->i_physical_channels` to stereo and folds
  5.1/7.1 down in libvlc's own channel mixer for the whole session — an
  unnormalized `L + 0.7071*(C + Ls)` fold with no headroom, which buries
  dialogue and clips loud scenes. So:
  - the multichannel opt-in is **unconditional** on tvOS. It is a capability
    declaration, not a statement about the current track. Making it
    conditional on the selected track is what regressed 5.1/7.1 during the
    VLCKit 4 → 3.7.3 migration: `selectedAudioTrackInfo()` is nil until
    `tracks-refreshed`, long after libvlc has already committed to stereo.
  - the expected layout comes from Plex metadata via
    `PlaybackSource.preferredAudioChannelCount`
    (`PlayerViewModel.preferredAudioStreamChannelCount`), because the
    `before-play` call is the only one that can still influence libvlc and the
    engine has no track list then.
  - the route ceiling is re-read *after* the opt-in. tvOS reports a
    stereo-only maximum while the session is declared stereo-only, so
    measuring first permanently justifies never asking for surround.
  - stock libvlc overwrote `supportsMultichannelContent` on every
    audio-output start (`avas_SetActive` passed its own spatial-audio flag,
    still false on first bring-up). Dusk's build (`vlc-patches/0101`) always
    opts in on tvOS, accepts any multichannel route instead of requiring the
    exact requested count, and when the route carries fewer channels than the
    source (7.1 TrueHD/DTS-HD into a 5.1 receiver) mixes down to 5.1 in
    libvlc instead of letting the AudioUnit drop the unlabelled channels.
    `AVPlayerEngine.load` still re-asserts the flag on tvOS (harmless, and it
    keeps a stock framework working). Without it, one VLCKit title on a stock
    build left every later AVPlayer title in stereo.
  - passthrough/bitstreaming is impossible on this stack regardless: libvlc 3
    returns `VLC_EGENERIC` for SPDIF/HDMI formats on Apple platforms. Dusk
    always software-decodes to PCM; the goal is only that the PCM is discrete
    multichannel rather than a fold-down.
  - Playback Info's "Output Channels" row reads
    `expected=… current=… preferred=… max=…`. `expected>2` with `current=2` is
    the signature of libvlc folding down in software. A TrueHD/DTS-HD 7.1
    title on a 7.1 receiver should read `expected=8 current=8` (unverified
    on hardware).
- iOS/iPadOS does NOT drive surround at all. The output route is effectively
  stereo (built-in speaker, wired, or Bluetooth/AirPods), so the policy lets
  VLCKit downmix to the route on its own; it sets no preferred output channel
  count and does not touch multichannel session content (the AVAudioSession is
  owned by `PlaybackNowPlayingController`). Keeping this policy idempotent
  matters: every re-poke of the live player's audio settings (passthrough,
  equalizer) restarts VLCKit's audio output, which is an audible gap. Historical note: the recurring "audio cuts in and out on this
  remux" bug was chased through several audio-session/mix-mode theories before
  the actual cause was found — the app steering playback onto an undecodable
  TrueHD track (see "Dolby TrueHD decoding" above). The idempotency and
  no-surround-on-iOS changes remain as valid hardening, but they were not the
  root cause. Playback Info still exposes the selected VLC audio track, mix
  mode, passthrough state, route, and channel counts.
- The AVAudioSession *mode* is engine-owned via `PlaybackEngine.prefersSpatializedAudioSession`
  (iOS, read by `PlaybackNowPlayingController`). AVPlayer keeps `.moviePlayback`,
  which lets iOS spatialize audio for AirPods and which AVPlayer feeds natively.
  VLCKit returns `false`: its raw audio output does not feed that spatializer
  cleanly, so on a Bluetooth route the audio kept underrunning and stuttering
  (worse with AirPods spatial audio; a pause/resume reset it until the next
  underrun). VLCKit therefore gets a plain `.default` session with no multichannel
  content and a slightly larger preferred IO buffer for slack against the jittery
  Bluetooth clock. This is separate from `configureAudioOutputPolicy` above, which
  governs the VLC player's own mix, not the session's signal processing.
- Video Enhancement is engine-owned and both engines must expose aligned status
  through `videoEnhancementStatus`; see the dedicated section below.
- Both engines perform preflight direct-play validation via
  `PlaybackError.validateDirectPlayURL`.
- Buffering defaults are centralized in `PlaybackBufferPolicy`: AVPlayer targets
  20 seconds of forward buffer, while VLCKit uses the locality-tiered network
  and file caching described above. Do NOT raise the VLC caching values casually: libvlc caching becomes
  the input's pts_delay, which scales every clock window in the pipeline — the
  initial dejitter, the audio output's start deferral after open/seek/flush,
  and the late/early drift thresholds. At the previous 8,000 ms those windows
  stretched to many seconds of silent-but-"healthy" audio after every start
  and seek (a manual pause→play "cured" it only because pausing shifts the
  clocks by the pause duration). VLC-iOS ships 999 ms on the same stack.
  Dusk does not configure an explicit back-buffer size.
- Both engines implement stall recovery by reloading/restarting near the
  observed position. Keep recovery behavior engine-specific.
- iOS VLCKit has extra drawable and video-output refresh behavior and hosts the
  native PiP pipeline (see Picture in Picture); tvOS uses a simpler drawable host.
- Subtitle sizing is centralized in `PlaybackSubtitleStyle`; avoid separate
  magic numbers per engine unless there is a platform reason. It holds the
  Medium baseline (`baseAVPlayerRelativeFontSize`, 75 on iPad/Mac, 100
  elsewhere) and multiplies it by `SubtitleFontSize.scale` (0.6 / 0.8 / 1.0 /
  1.25).
- Applying a size change mid-session differs by engine. `AVPlayerItem.textStyleRules`
  is settable on a playing item, so AVPlayer just rewrites the rules. VLCKit 3.x
  has no live setter: the text renderer reads `freetype-rel-fontsize` from the
  media player object when an input attaches. Per-media options such as
  `:sub-text-scale` never reach it (the vout does not inherit from the input),
  so the size is set through VLCKit's unexported `setTextRendererFontSize:`
  (`PlaybackSubtitleStyle.vlcRelativeFontSize`, 16 = 100%, smaller = larger) and
  `VLCKitEngine` reopens the media in place at the live position through
  `recoverFromStall()`, the same mechanic as stall recovery and the PiP
  support-mode swap. It only does so when the change would be visible: with a
  subtitle selected and playing. Paused sessions defer the reopen to the next
  `play()`, and with subtitles off the new size simply rides along on the next
  media load (`loadedSubtitleStyle` tracks what the open media was built with).
- System caption style (issue #18): with Settings › Audio & Subtitles ›
  Style = System (default, `UserPreferences.subtitleStyle`) subtitles follow
  Settings › Accessibility › Subtitles & Captioning › Style, read through
  MediaAccessibility in `SystemCaptionStyle` (user domain: foreground,
  character background or else the window, edge style, text size, font).
  Style = Dusk swaps in `SystemCaptionStyle.dusk` (white on 68% black, drop
  shadow, Helvetica Neue, size 1) for both engines; it is the hook for
  future Dusk-only styling. The coordinator pushes it with
  `applySubtitleStyle(_:)` next to the size; Settings-only, so next session.
  Dusk's Subtitle Size step multiplies onto the style's text size.
  - AVPlayer: with System, `textStyleRules` carry only `RelativeFontSize`
    (Dusk step × system size, because a size rule replaces the system's).
    AVFoundation applies everything else and restyles live; the engine re-sets
    the rule on `SystemCaptionStyle.didChangeNotification`. Colours, edge,
    background and font go into the rules only for Dusk: they override the
    user's style. Two AVFoundation limits (sim-verified): attributes a system
    profile locks (Outline Text: background and edge) win over the rules, and
    the Default profile's rounded window stays behind Dusk's text; and
    embedded tx3g/mov_text in a direct-played MP4 ignores `textStyleRules`
    entirely (size included), WebVTT in Plex HLS honours them.
  - VLCKit: `VLCTextRendererStyle` translates the style into libvlc
    `freetype-*` values (colour/opacity, background, outline thickness 4 for
    Outline, shadow angle/distance for drop shadow/raised/depressed).
    VLCKit's own setters only cover font/size/colour/bold, so
    `DuskVLCTextRenderer` (ObjC) creates inheritable variables on the libvlc
    player object through libvlccore's exported `var_Create`/`var_SetChecked`.
    A style change reuses the size-change reopen. Hidden system families
    (`.AppleSystemUIFont…`) map to Helvetica Neue / Menlo (monospaced,
    Classic) / Georgia (serif). Never pass an empty `freetype-font`: libvlc's
    live style update strdup()s it and crashes.
  - Not restylable: bitmap subtitles (PGS/VobSub), libass-styled ASS/SSA, and
    Plex-burned subtitles.
  - Sim verification: the simulator Settings app does not persist a style
    pick; switch profiles from a UI-test bundle through MediaAccessibility's
    private `MACaptionAppearanceSetActiveProfileID` (IDs from
    `MACaptionAppearanceCopyProfileIDs`, e.g. `MACaptionProfile-Classic`).
- Any in-place reopen rebuilds the input, so the audio choice would otherwise
  fall back to the automatic `:audio-track` preselect. `recoverFromStall`
  captures the playing audio ES position first (`currentAudioTrackPosition`,
  only when the media actually has more than one audio ES) and preselects it on
  the reopened media. Preselect, never a post-start ES switch — see
  "Dolby TrueHD decoding" and the audio-output warnings above.

## Picture in Picture
- iOS only, native. AVPlayer uses an `AVPictureInPictureController` built from
  the `AVPlayerLayer` and auto-starts PiP when the app is backgrounded during
  playback (`canStartPictureInPictureAutomaticallyFromInline`). VLCKit 3.x has
  no drawable-native PiP (that was a 4.x feature); all VLC PiP goes through
  the sample-buffer output. tvOS uses the protocol no-op defaults.
- VLCKit PiP support mode (plain sessions, button-triggered): libvlc has
  exactly one video output, so PiP needs the raw frame tap — which cannot
  coexist with the native drawable. When the user taps PiP on a session where
  the tap is not already running, `VLCKitEngine.enterPictureInPictureSupportMode`
  swaps the pipeline: it attaches the raw tap feeding a fresh
  `VLCKitEnhancedPictureInPictureOutput`, makes the sample-buffer layer the
  PRIMARY on-screen surface (`isPrimaryDisplaySurface`, full-rate intake, no
  Metal renderer involved), reloads the media in place at the live position
  (raw callbacks only bind on a fresh input — same mechanics as stall
  recovery, masked as loading), and asks the output to start PiP
  (`requestStart`, see "Starting PiP" below). The mode persists for
  the rest of the session — switching back would be another visible reload —
  and is torn down on `load`/`stop`/`configureVideoEnhancement`. Costs while
  active: vmem software rendering, the opt-in late-subtitle-blend resize and
  the per-frame BGRA channel swap. Ordinary enhancement avoids that resize;
  HDR content is rendered
  through the 8-bit conversion without libvlc's GL tone mapping, so it can
  look flatter in this mode.
- With Video Enhancement already on, the tap and output are already live and
  the button starts PiP directly (no reload).
- Starting PiP on the sample-buffer output (`requestStart`,
  `PictureInPictureStartRequest`): AVKit drops `startPictureInPicture()` with
  no callback while the controller is not possible, and a fresh sample-buffer
  controller reports possible before its layer shows a frame, then flaps
  possible / not possible for ~200 ms (and can answer "Failed to start picture
  in picture" to a start in that window). The old one-shot start on the first
  "possible" was lost that way, so the support-mode button did nothing. A
  request now waits until the controller is possible AND a frame has been
  enqueued, re-issues the start every 700 ms (also after a failed start) until
  `willStart`, and gives up after 8 s with an error log. The output also sets
  `canStartPictureInPictureAutomaticallyFromInline` like the AVPlayer engine
  (the sim's AVKit already auto-started without it; kept explicit).
- Plain VLC sessions have no PiP surface until the button is tapped, so
  backgrounding a plain VLC session cannot auto-start PiP — only AVPlayer,
  enhanced VLC and support-mode sessions can.
- Returning to the app: `PlaybackCoordinator.flushTimelineForScenePhase` only
  calls `engine.handleReturnToForeground()` after the scene really reached
  `.background`. Inactive-only trips (Control Center, Notification Center,
  alerts) used to detach/re-attach the `AVPlayerLayer` and exact-seek, which
  briefly made PiP impossible. AVPlayer also skips that refresh while PiP is
  active (the window renders from the same layer).
- Verification: PiP is unsupported in this Mac's iOS 27 iPhone simulators
  (AVKit logs `isPictureInPictureSupported NO`, even for Safari); iPad
  simulators support it and share the code path. Drive with XCUITest:
  `XCUIDevice.shared.press(.home)` for auto-PiP, the springboard window
  `PIP-SBInteractionPassThroughView` to detect / restore the floating window,
  and filter the sim log on `subsystem == "com.apple.avkit"` — AVKit logs why
  it is prohibited (`isPictureInPictureProhibited`) and every status change.
- Prerequisites already in place: the audio session is
  `.playback`/`.moviePlayback`/`.longFormVideo` (`DuskApp`) and `UIBackgroundModes`
  includes `audio` (`Info-iOS.plist`). PiP will not run without both.
- Availability: `isPictureInPicturePossible` is true for VLC sessions whenever
  media is loaded (the button may trigger the support-mode swap) and for the
  enhanced path once the system controller is ready. The player's top-right
  PiP button (in one glass capsule with AirPlay and aspect fill) (`PlayerControlsIOSOverlay`) only shows when possible
  and toggles via `PlayerViewModel.togglePictureInPicture()`.
- Enhanced-mode PiP (the part that makes the above work): the Metal upscaler
  takes over the full-screen surface, so each engine keeps a *separate* native
  layer alive behind it, occluded, purely to feed PiP.
  - AVPlayer keeps its real `AVPlayerLayer` mounted behind the Metal view
    (`makePlayerView()` returns a `ZStack`); the same native
    `AVPictureInPictureController` projects from it, no other change.
  - VLCKit: `VLCKitEnhancedPictureInPictureOutput` tees the same decoded
    frames into an `AVSampleBufferDisplayLayer` and drives a sample-buffer
    `AVPictureInPictureController`. The frames are RGBA-in-BGRA (see Video
    Enhancement), so it channel-swaps each frame to true BGRA (vImage) before
    display, coalescing to the latest frame on a serial queue like the Metal
    renderer. While the floating window is closed the intake is throttled to
    every 10th frame — enough to keep PiP startable on a current picture
    without paying the full-resolution CPU swap per decoded frame. A
    `CMTimebase` synced from the engine drives the PiP scrubber. The display
    layer is mounted (occluded) behind the Metal view to keep a native
    surface on screen.
  - Frames are enqueued through the layer's `sampleBufferRenderer`, never the
    layer's own `enqueue`/`flush`/`status`: `AVSampleBufferDisplayLayer` is
    `@MainActor` and that half of its API is deprecated, so feeding it from the
    render queue is a concurrency error. The renderer is the same pipeline and
    the documented way to enqueue off the main thread. The layer itself stays
    main-actor — it is the PiP content source and owns the control timebase.
- Lifecycle (the subtle part): starting PiP drops the full-screen cover
  (`showPlayer = false`) so the floating window is unobstructed. The engine must
  outlive that dismissal — `PlaybackCoordinator.onPlayerDismissed` and
  `PlayerViewModel.cleanup` both skip teardown while `isPictureInPictureActive`,
  and `startPlaybackIfNeeded` skips the reload (`engine.state == .idle` guard) so
  returning re-presents the player over the live engine instead of restarting.
- Restore vs. close is handled in `PlaybackCoordinator+PictureInPicture`. Both
  paths own a real `AVPictureInPictureControllerDelegate`: the restore button
  re-presents the player (completion fired from `notePlayerUIDidAppear`), the
  close button finalizes the session.

## Video Enhancement
- Video Enhancement is a local rendering preference, not a Plex playback-mode
  decision. `videoEnhancementMode` persists in `UserPreferences`; the
  coordinator creates a `VideoEnhancementRequest` from the selected Plex media
  part before `makePlayerView()` and before engine `load(source:)`.
- The feature must never request Plex transcoding, alter startup quality, or
  replace the direct-play-first rule. Manual Quality remains the only user path
  into Plex transcoding.
- Modes are `automatic`, `enabled`, and `disabled`. `automatic` skips HDR,
  skips streams above 50 fps, and skips sources that already match the output
  closely. `enabled` still hard-disables streams above 70 fps so high-frame-rate
  playback does not overload the renderer. `disabled` leaves the native engine
  view path in place.
- Merely containing embedded subtitle tracks never disables enhancement, for
  direct play or downloads. The actual engine selection determines rendering:
  - On tvOS, `StreamResolver.evaluateForDirectPlayback` prefers VLCKit for
    eligible SDR video when Auto/On and an embedded subtitle is selected.
    Startup uses the resolved per-show choice or the same forced/language
    subtitle rule as the player; returning
    to Original and leaving a remux use the current explicit choice when present.
    The view model also reports its actual automatic embedded-track choice,
    covering engine-discovered lists that differ from Plex's startup metadata.
    Explicit engine overrides and the frame-rate limits still win. Require
    positive SDR evidence (8-bit video or a known SDR transfer), with no HDR,
    PQ/ST2084, HLG, wide-color, or Dolby Vision flags. Missing range metadata
    keeps the normal engine; never select VLC for enhancement at the cost of HDR.
    The optional SDR Atmos copy-remux yields to this preference, at startup or
    when rebuilding it after a track change: play the original on VLC instead.
    The selected audio track is decoded to PCM (Atmos objects are not retained).
    HDR/DV and audio-conversion recovery remuxes, server streams, and transcodes
    keep their existing paths.
  - A tvOS embedded-subtitle selection during AVPlayer direct/local playback
    uses `switchToVLCKitForEnhancedSubtitlesIfNeeded` and the existing replacement
    attempt flow. It retains the source URL, live clock (even after seeking back
    before the original resume offset), playing/paused state, Plex session and
    scrobble state, downloaded-file identity, and explicit audio/subtitle IDs.
    The selected audio position is supplied before VLC opens the source, avoiding
    a startup audio-track switch. The handoff may briefly rebuffer. Keep VLC for
    the rest of that item, including subtitle Off, to avoid repeated reloads.
    This policy does not change iOS; AVPlayer still reveals its native layer
    while captions are selected. HDR/DV never gets this renderer handoff.
    This existing SDR engine-routing policy is retained, but its VLC renderer
    now falls back to native output as described below.
  - VLCKit enhancement keeps the decoder's coded dimensions unchanged. When
    an embedded or mounted sidecar subtitle is requested or observed (including
    automatic/default/forced selections), `VLCKitEngine` switches once to the
    **native VLC drawable for the rest of that item**, including subsequent
    subtitle Off. Playback Info reports `Native VLC renderer retained for
    subtitle playback until this item ends`. This sacrifices Metal enhancement
    for reliable captions and native output performance. A new item resets the
    fallback. Merely containing subtitle tracks does not activate it.
    The in-place reopen retains the live/pending-seek clock, audio selection,
    subtitle intent/slaves, paused state and existing playback attempt/session.
    It can briefly rebuffer. Media-level `:vout=vout_ios2` overrides the
    player-level `vmem` preference left by registered callbacks; detaching the
    callback consumer alone does **not** restore native output. Fresh enhanced
    inputs explicitly select `:vout=vmem`.
    Trap: `VLCMediaPlayer.stop()` is libvlc's `stop_async`, which keeps the
    video output and hands it to the next input whatever its `:vout` says. A
    raw → native reopen on it keeps feeding the dropped vmem consumer: black
    picture, running clock, no subtitles, no error logged (a mid-play pick;
    a swap before the first frame escaped it). So `finishValidatedLoad` compares the output
    kind with the last opened input and, when it changes, `replaceVideoOutput`
    runs the blocking `libvlc_media_player_stop` off the main thread. Order
    there matters: the swap waits for `hasVideoOut`, the old raw output stays
    attached and the drawable unset until that stop returns (else the closing
    input opens the native output on a zero-size view), subtitles are deselected
    first (a decoder holding a cue otherwise stalls the close for 6 s), and the
    native input opens only once the drawable has a window and a size.
  - Why: libVLC 3's same-size `vmem` path tries to blend SPU into opaque
    VideoToolbox/CVPX pictures before converting to writable RGBA, losing cues.
    f84a60c negotiated +1 pixel on both axes to force late blending. That also
    forced full-frame scaling/conversion **on every frame, even with subtitles
    Off**, before the Metal upscale. The raw path already required writable
    RGBA/copies before that commit; neither path was zero-copy. The regression
    does not demonstrate that hardware decoding itself was disabled. See
    [composition order](https://github.com/videolan/vlc/blob/3.0.x/src/video_output/video_output.c),
    [CVPX converter's same-size restriction](https://github.com/videolan/vlc/blob/3.0.x/modules/video_chroma/cvpx.c)
    and [software scaler](https://github.com/videolan/vlc/blob/3.0.x/modules/video_chroma/swscale.c).
    Gating that resize only on track selection would still burden every frame
    during dialogue; cue-by-cue switching would repeatedly reopen the output.
    A separate overlay needs a VLC subpicture API/output plugin beyond the raw
    video callback API. Native output is the conservative fallback.
  - Only explicit iOS sample-buffer **PiP support mode** opts into
    `requiresLateSubtitleBlending` (+1 on both axes): it has no native VLC
    drawable and needs composited captions. This exception retains the CPU cost
    of the previous implementation. Ordinary playback never enables it.
    `PGSRenderingTests` covers this opt-in with embedded PGS/text, Off and
    reselection after seek, original coded geometry with subtitles Off, and
    native fallback continuity/reset while playing and paused. Forced tracks
    contain only their own cues, often foreign dialogue/signs, rather than all
    dialogue.
  - AVPlayer's `AVPlayerItemVideoOutput` excludes native captions. While a
    legible option is selected, `AVPlayerEngine` removes the Metal view to
    reveal the existing `AVPlayerLayer` and skips enhancement frame submission.
    Turning subtitles off restores Metal without reloading or seeking; a forced
    frame refresh handles this while paused too. The cached engine view contains
    an observing SwiftUI wrapper, so changes apply immediately. Item media
    selection notifications cover automatic/system choices as well as Dusk's
    picker; observers are removed on load, stop, recovery, and deinit.
    Playback Info reports `Native AVPlayer renderer required while subtitles
    are selected` only while that selection is active (Off/HDR/fps reasons
    retain precedence). A general AVPlayer overlay is not implemented: copying
    plain text cues would lose native positioning/styling and bitmap support.
  - `VideoEnhancementSubtitleTests` covers metadata-only tracks, the preference,
    engine-specific selection eligibility, HDR/fps reason precedence, tvOS SDR
    routing with HDR/DV/HLG/unknown-range exclusions, 10-bit H.264 (Hi10P)
    staying on VLCKit without that handoff, and handoff continuity.
- AVPlayer attaches an `AVPlayerItemVideoOutput` and, from a display link,
  pulls the time-current pixel buffer (`itemTime(forHostTime:)` +
  `hasNewPixelBuffer`) into `VideoEnhancementRenderer.submit`. This path paces
  itself by time, so it drops to the current frame under load. VLCKit installs
  raw libvlc callbacks through `DuskVLCRawVideoOutput`, retains `CVPixelBuffer`
  frames, and pushes them through the Objective-C frame-consumer bridge into
  `VideoEnhancementRenderer.enqueue`. Keep both paths aligned when changing
  frame ownership, channel layout, or teardown.
- The push path (`enqueue`) must coalesce to the most recent frame and keep a
  single in-flight main-actor render. libvlc emits one display callback per
  decoded frame against its audio clock; rendering every one in order on a GPU
  that cannot sustain the source frame rate (notably 4K upscales on Apple TV)
  builds an unbounded backlog that plays the video back in slow motion and drifts
  it out of sync with audio. Dropping intermediate frames keeps the picture
  aligned with the audio clock instead. Do not reintroduce a per-frame task hop.
- `VideoEnhancementRenderer` owns the Metal view, texture cache, coalescing
  frame inbox, and shader pass. The shader currently uses separable Lanczos
  sampling for upscaling and adaptive sharpening. Runtime failures such as
  texture-cache or command-buffer creation should turn into an `.unavailable`
  status instead of crashing.
- All GPU work runs on a dedicated serial `renderQueue`, never the main thread,
  so the player's periodic main-thread work (time sync, SwiftUI diffing, HUD)
  cannot stall frames and a blocking `nextDrawable()` paces rendering without
  freezing the UI. Both producers funnel through `enqueue`; only `makeView`,
  `clear`, and the layout-driven `renderCurrentFrame` are called on the main
  actor. Render-queue-owned state is `nonisolated(unsafe)` and touched only on
  that queue; `status` is published back through a lock. Output size is taken
  from the drawable's texture, not the layer, to avoid a cross-thread read.
- Adaptive quality keeps playback smooth on GPU-bound hardware (4K Apple TV).
  Dropped frames on the push path are the load signal: a burst of drops steps
  the shader down (Lanczos -> bilinear -> bilinear without sharpening) so every
  frame is still drawn, and several fully clean windows step it back up. Probing
  backs off when an upgrade immediately fails, so heavy content settles instead
  of oscillating. The active tier shows up in the `Enhancement` reason
  (`Adaptive: bilinear ...`). Tunables live next to `performanceLevel`; dropping
  frames is the floor only when even bilinear cannot keep up.
- Playback Info is the user-visible diagnostic surface. It should show
  `Enhancement` as a state (`Off`, `Idle`, `Active`, `Unavailable`) and
  `Enhancement Detail` with the input/output size plus the technical reason
  (`Metal Lanczos + adaptive sharpening`, `Auto skips HDR`, texture failure,
  and similar). Keep these rows useful for both AVPlayer and VLCKit debugging.
- The drawable is sized from `UIScreen.nativeScale`, never `scale`. On an Apple
  TV 4K `scale` is 1.0 (UIKit lays out on a 1920x1080 point grid) while
  `nativeScale` is 2.0, so reading `scale` silently capped the upscaler's output
  at 1080p and handed tvOS an image to stretch. Apple's Metal Best Practices
  guide requires drawables be sized from `nativeScale`/`nativeBounds`.
- The scale that drives the enhancement decision is source -> *letterboxed
  viewport*, not source -> full drawable. Deciding from the drawable overstates
  it on scope content (2.39:1 in a 16:9 drawable reads as 1.35x when the real
  ratio is ~1.00). `renderToLayer` computes `displayRect` before calling
  `enhancementDecision` for this reason; keep that order.
- The Metal layer declares `colorspace` (BT.709 for SDR). A nil `colorspace`
  means "no colormatching occurs" per `CAMetalLayer`'s header: the rendered
  values reach the display's context untouched, which is wrong whenever that
  context is not the space the frames are in — notably an Apple TV pinned to a
  Dolby Vision/HDR output format, where BT.709 SDR values get consumed as HDR
  and the picture washes out. libvlc has already converted YUV to full-range
  BT.709 RGB (`matrix_bt709_tv2full`), so BT.709 is the accurate declaration.
  HDR sources stay untagged: this path is 8-bit BGRA, so claiming BT.709 for
  frames libvlc already flattened would be a second wrong answer.
- When changing this path, verify compile-only builds for iOS and tvOS, then
  manually check one AVPlayer stream, one VLCKit stream, the Off setting,
  Auto on a lower-resolution SDR stream, and player dismissal/teardown on
  device.

## Display Mode Matching (tvOS)
- `DisplayModeMatcher` asks tvOS to switch the Apple TV's output to the
  content's native frame rate and dynamic range for the duration of a session.
  It is renderer-independent and therefore applied for every engine — this is
  the only fix that reaches VLCKit's native drawable, which is what most of the
  library actually plays through.
- Why it matters: without it the box stays in the system UI's mode. 23.976 fps
  into 60 Hz needs 3:2 pulldown, so frames alternate 2 and 3 refreshes
  (41.7/83.3 ms) — the judder visible on slow pans. And when the box is pinned
  to an HDR format, SDR content is carried in an HDR container; AVPlayer's
  frames are tagged and survive it, but VLCKit renders into an untagged 8-bit
  RGBA UI-plane surface (libvlc 3.0.x `modules/video_output/ios.m` uses
  `kEAGLColorFormatRGBA8` and never tags the layer), so BT.709 is treated as
  sRGB and the picture flattens.
- `apply` runs *before* `engine = newEngine` at both session-start and
  replacement-attempt sites, so the mode switch's screen blank overlaps
  buffering rather than playback. `AVPlayerEngine` then waits
  (`waitUntilModeSwitchSettles`, at most 5 s) before handing AVPlayer the
  master while a switch `apply` asked for in the last 5 s is in progress (or
  may still start: 0.4 s grace, so a start right after a new mode request
  can take up to 0.4 s longer, Plex included). A master loaded mid-switch is
  judged against the old mode and refused (-11868, see the display refusal
  rung); that timing race is a candidate (not reproduced) for Dolby Vision
  engaging only some of the time (T-0596): the simulator's media-playlist
  fallback still reported the track as Dolby Vision 8.1. The other candidate
  is any engine error in a Dolby Vision 7 session, which suppresses the
  conversion for the item. The engine logs `plays <range>` when the playing
  dynamic range changes; on an HDR10 open, that line, "display refused the
  HLS master", "retrying the remux without Dolby Vision 7 conversion" and
  "Waited … for the display mode switch" tell the cases apart.
  Device-unverified (the simulator has no display manager). `reset` runs in `clearPlayerState`. A
  replacement attempt re-evaluates rather than inheriting, because a quality
  switch can change the delivered dynamic range.
- Refresh rate comes from the Plex video stream's `frameRate`, passed through
  unrounded: an exact 23.976 request is what lets a 24000/1001 file play with no
  cadence correction. NTSC rates are deliberately not snapped to integers. tvOS
  picks the closest mode the TV supports, so an unsupported request degrades
  rather than fails.
- Dolby Vision is requested (`dvh1` codec type; PQ, or HLG for 8.4) only
  for remux sessions that restore DV signaling
  (`PlaybackCoordinator.remuxDolbyVisionConfiguration`, passed to `apply`).
  Every other path shows a DV file's base layer, so it asks for that range
  and Playback Info reads `HDR10 (Dolby Vision base layer)`.
- Dynamic range is carried by the `CMVideoFormatDescription`'s color tags, read
  from the stream's own `colorTrc`/`colorPrimaries`/`colorSpace` (ffmpeg
  spellings) rather than the looser `isHDRVideo` heuristic, and defaulting to
  BT.709 so an unrecognized value is never reported as HDR.
- tvOS gates the switch behind Settings → Video and Audio → Match Content. When
  the user has it off, `displayCriteriaMatchingEnabled` is false and setting a
  criteria is a no-op; the matcher leaves any previous criteria alone and
  reports the reason. `AirPlay` decisions reset instead of applying, since the
  local box is not the renderer.
- Display matching is device-only because the simulator cannot switch the host
  Mac's display mode. `AVKit.framework` must remain an explicit tvOS target
  dependency: `UIWindow.avDisplayManager` is supplied by an Objective-C category
  in AVKit, and merely importing the module does not load that category into the
  app process. The lookup also checks the selector at runtime so a missing
  category skips matching instead of crashing playback.
- Playback Info shows a `Display Mode` row (tvOS only) with either the requested
  mode (`23.976 Hz SDR`) or why nothing was requested. Use it to confirm the
  feature before diagnosing anything else about picture quality.

## PlayerViewModel and Overlays
- `PlayerView` is the full-screen shell. It reads coordinator state and creates
  a per-session `PlayerSessionView` keyed by `playerPresentationID`.
- `PlayerViewModel` is UI state only: syncs from engine every 0.25s, drives
  controls visibility, scrubbing, seek feedback, buffering presentation,
  auto-skip markers, stall recovery, and track selection.
- `PlayerSessionView` loads scrub previews for online playback parts when
  available, through `media.scrubPreview(forPartID:serverID:)` (the marker
  facet; Plex serves a BIF file, Jellyfin trickplay sheets, which
  `JellyfinTrickplay` fetches whole and cuts into frames up front: about 1 MB
  per 100 thumbnails at 320 px). The controls still take Plex's frame set
  (`ScrubPreviewFrameSet`) and read it synchronously. Items without previews
  show none (the on-device generated fallback was removed in f450da82). iOS shows a thumbnail popup while dragging the seek
  bar; tvOS shows it above the grown playhead while scrubbing (see "tvOS Play
  Bar"). The playhead and thumbnail move during the swipe, but the video
  position keeps tracking actual playback until Select commits. If BIF loading
  or parsing fails, the controls keep their existing no-preview behavior.
- The Skip Intro chip always counts down for 5 seconds once saved settings
  have loaded (the countdown pauses while playback is paused). When it
  finishes, `AutoSkipIntroMode` is read again: off hides the chip and keeps
  playing; always, or always except episode 1 of a season, skips to just past
  the intro. The episode check uses `MediaDetails.index`, so a missing
  episode number is not treated as episode 1. Hiding lasts until the playhead
  leaves that marker; seeking back into the intro shows the chip again. A
  marker already auto-skipped this session does not count down again. Credits
  under the Up Next poster do not use this countdown — the poster only counts
  down when auto-skip credits is on, and that expiry plays the next episode. A
  Skip Credits chip (see "Marker skip buttons") uses it like Skip Intro, read
  against the Auto-Skip Credits setting. On tvOS, Back while the chip counts
  down (`PlayerViewModel.haltAutoSkipCountdown`, #76) stops the countdown and
  keeps the chip, without its fill, for a manual skip; the marker counts as
  spent. Back does the same for the Up Next poster's countdown
  (`PlaybackCoordinator.haltUpNextPosterCountdown`): the poster stays for a
  manual Play Next, without its sweep, and turns `autoAdvanceAtEnd`, so the
  next episode still follows when this one really ends. With no countdown
  running Back keeps its usual job. iOS has no equivalent: the chip is a plain
  tap target with no back gesture on it.
- **Subtitle placement (#111).** One rule for every engine and platform,
  `SubtitlePlacement` (`PlaybackEngine.swift`, tested in
  `SubtitlePlacementTests`): a text cue's bottom edge rests on the bottom of
  the *engine view*, not of the picture, at `max(safe-area bottom, 5% of the
  view height)` (the 60 pt overscan margin on tvOS, the home indicator on
  iPhone), so a letterboxed film's cues use the black bar. Very tall bars
  (iPhone portrait, a tall Mac window) cap the drop at 10% of the picture
  height below the picture. While the controls (`viewModel.showControls`) or
  the Up Next poster cover the bottom, the cue rises to `covered + spacing`
  (10 pt, 28 pt on tvOS), capped at 75% of the picture, and drops back when
  they go. `PlayerSessionView` / `MacPlayerSessionView` build it from the
  engine view's own global frame, the safe area's bottom edge and the HUD's
  reported top (`PlayerOverlayLayout.BottomControlsTopKey`, set by
  `reportsBottomControlsTop()` on the iOS bottom bar, the tvOS transport or
  settings panel, and the Mac play bar), and pass it to
  `PlaybackEngine.setSubtitlePlacement(_:)`; nil under AirPlay, Picture in
  Picture, an error or the Up Next screen, where each renderer keeps its own
  default. Measure the engine view itself: a `background` never extends past
  the safe area even with `ignoresSafeArea`, which once made the Up Next lift
  use a 626x382 pt "picture" for a 750x402 pt one.
  - **AVPlayer** cannot place cues outside the picture nor move one already on
    screen (a rule's line position only applies from the next cue, tx3g
    ignores rules), so whenever a placement is set Dusk draws the text cues
    itself: `CueOverlay` from the `AVPlayerItemLegibleOutput`, with
    `suppressesPlayerRendering` set when the output is attached (before the
    first cue, so nothing flashes), in the caption style's colours, keeping
    italic and bold (`SubtitleCueText`). Its bottom padding animates (0.3 s)
    with the placement. Handing back (nil) restores native rendering from the
    next cue; taking over with a native cue on screen drops the track for a
    second to clear it (`flushRenderedNativeCue`; HLS ignores anything
    shorter). Limits: per-cue WebVTT/tx3g positions and colours are not
    reproduced (every cue is bottom-centred), and a tall cue in a short
    picture stops at the picture's top edge.
  - **VLCKit** steps libvlc's live `sub-margin` on the vout
    (`DuskVLCTextRenderer`, `SubtitleLiftAnimator`; render pixels, so
    `max(video height, picture height on screen)`), re-applied whenever the
    placement, the drawn SPU track, the video size or the zoom changes (the
    time callbacks check). libvlc 3 draws cues only inside the picture (the
    SPU canvas is the placed picture and `SpuAreaFitInside` clamps to it), so
    a letterboxed film's cues come down to the picture's bottom edge
    (`SubtitlePlacement.vlcMargin`: at most libvlc's own 4% `margin_ratio`)
    but cannot reach the bar; drawing in the bar needs a libvlc patch. A
    full-height picture's cues are never raised at rest (libvlc's 4% already
    sits a little below the AVPlayer target). Only text codecs (`subt`, `srt`,
    `subrip`, `tx3g`, `mov_text`, `wvtt`/`webvtt`, `ttml`) move down at rest;
    image subtitles (PGS, VobSub, DVB) keep their authored place and only rise
    above the controls or the poster; ASS/SSA never move: libass hands libvlc
    bitmaps already placed on the frame and `sub-margin` moves every one of
    them, so typeset signs rode up into top-pinned lines (#84 follow-up).
  - There is deliberately no cue check: only drawn cues move, so subtitles
    off or a silent stretch show no change. Verified in the iOS and tvOS
    simulators (tvOS 27.2 shows a VLCKit picture), not on devices.
- **Auto-skip fires at most once per marker per playback session.** Skipping a
  marker — by countdown or by tapping Skip Intro — records its id in
  `PlaybackCoordinator.spentAutoSkipMarkerIDs`, and `updateAutoSkipState` never
  arms a countdown for a spent marker again. The button still appears, so the
  viewer can skip by hand as often as they like. Two failure modes this closes:
  a post-skip seek that is still buffering leaves the position inside the marker
  and used to re-arm the countdown immediately, and a deliberate rewind into the
  intro used to be yanked forward again. The record lives on the coordinator (not
  the view model) so it survives the engine swaps that rebuild the player —
  quality switch, delivery-ladder fallback, Picture in Picture restore — and is
  cleared when the next session commits or the player is torn down, so reopening
  an episode gets a fresh auto-skip. `PlayerViewModel` is seeded with it in
  `configureAutomaticTrackSelection` and reports new entries through
  `autoSkipSpentHandler`.
- Playback controls start visible for orientation, then `PlayerViewModel`
  owns one auto-hide deadline/task for the whole session. Sync arms it once
  playback has started, every user reveal resets it, and it keeps retrying
  while temporary blockers such as scrubbing or selection sheets are active.
- The HUD fades in and out on the same curve
  (`PlayerViewModel.controlsVisibilityAnimation`), applied by the `withAnimation`
  around every `showControls` mutation. **On iOS the overlay stays mounted for
  the whole session** and `PlayerSessionView.controlsOverlay` animates `opacity`
  (plus `allowsHitTesting` and `accessibilityHidden`). Do not turn this back into
  a `.transition(.opacity)` on an `if showControls` branch: a removal transition
  is re-decided on every render pass, and sync republishes `currentTime` 4x/sec —
  which `activeSkipMarker` derives from and `body` reads — so an unanimated pass
  lands mid-fade and finalizes the removal, making the HUD vanish instead of fade
  (fade-in is unaffected, which is what makes the bug look one-sided). **tvOS now
  stays mounted too**: nothing in its transport is focusable any more, so a HUD at
  zero opacity cannot capture the remote. Staying mounted is also load-bearing —
  it is what keeps `PlayerTVHUDController.actions` / `availablePanelTabs` populated
  while the HUD is hidden, so the press right after a reveal can already reach the
  action row or the settings panel.
- On iPad the whole player cover — `PlayerView`'s stack, the loading art, the
  shared spinner, and the session — extends through the top status-bar safe
  area (`PlayerOverlayLayout.ignoredStatusBarSafeAreaEdges`), while the HUD
  reserves the captured status-bar inset itself
  (`PlayerOverlayLayout.capturedStatusBarTopInset`). Keep this separation when
  changing system-overlay visibility: otherwise the status-bar fade changes the
  cover's proposed height and makes the video and centered overlays jump
  independently of the HUD fade. It is not enough for the session alone to
  ignore the inset — the spinner is centered in `PlayerView`'s stack, so it
  would still hop by half the status-bar height on every HUD toggle. iPhone is
  unaffected (its top inset comes from the sensor housing and does not move
  with the status bar), which is why the symptom is iPad-only.
- `PlayerViewModel.cleanup()` pauses the engine instead of stopping it so the
  coordinator can still read final time/duration before finalization.
- iOS uses touch overlays, a gear menu for playback info, quality, and track
  selection, sheets for quality/audio/subtitle choices, and double-tap seek
  zones when enabled. The HUD's center row holds the 72pt play/pause button,
  flanked by the optional skip and episode circles (56pt); with all five on, the
  row tightens its spacing (`ViewThatFits`) to fit an upright iPhone. The center
  play/pause button is replaced by the shared spinner for as long as that
  spinner is up (`PlaybackCoordinator.playerLoadingState.isVisible`): startup
  (engine `.idle`/`.loading`, which includes the VLCKit audio warmup, also
  covered same-frame by `PlayerViewModel.isAwaitingPlaybackStart`), mid-play
  buffering, and automatic direct-play recovery. So the two never stack in the
  center slot, and startup never flashes a play icon that immediately flips to
  pause. The button stays mounted at zero opacity instead of being removed, for
  the same reason the HUD does (see the fade note above) and so the HUD's layout
  does not change when buffering starts. There is no transient play/pause badge
  on pause/resume; the HUD itself stays up while paused.
- The iOS/iPadOS controls expose a round zoom button at the top-right that
  toggles `PlayerViewModel.aspectFillEnabled` and calls
  `PlaybackEngine.setVideoFillEnabled(_:)`. Fill zooms the picture to cover the
  drawable (cropping the overflow) instead of letterboxing it. Each rendering
  path applies it natively: AVPlayer flips `AVPlayerLayer.videoGravity`, VLCKit
  sets a crop ratio matching the drawable's aspect ratio (re-applied on layout
  so rotation stays correct, and once more when libvlc's video output comes up,
  because a crop set before the output exists can be replaced by an older one),
  and the Video Enhancement Metal renderer switches its viewport from
  aspect-fit to aspect-fill. tvOS does not expose the control.
- Fit keeps the picture inside the safe area (#90): `PlayerSessionView` pads the
  engine view by `PlayerOverlayLayout.videoInsets(safeArea:fillsScreen:isPad:)`,
  so a 2.39:1 film letterboxes clear of the Dynamic Island and the rounded
  corners. The insets are symmetric (the larger of leading/trailing, the top on
  iPhone) so the picture stays centred; the home indicator's bottom inset and
  iPad's status-bar top inset are left out. Zoom uses no insets and fills the
  whole screen. Subtitle placement measures the inset engine view itself. Cinema
  pre-rolls (`PlayerPrerollView`) have no zoom control and always fit this way.
- The choice is persisted **per orientation** and remembered across sessions via
  `UserPreferences.playerAspectFill(isLandscape:)` /
  `setPlayerAspectFill(_:isLandscape:)` (keys `playerAspectFillPortrait` /
  `playerAspectFillLandscape`, both default off). `PlayerSessionView` derives the
  orientation from the player's own layout size (so it also tracks iPad
  multitasking window shape) and feeds it to
  `PlayerViewModel.updateVideoOrientation(isLandscape:)`, which applies that
  orientation's saved value; `toggleAspectFill()` writes back only the current
  orientation. Portrait and landscape are fully independent — rotating swaps the
  framing to whatever that orientation was last left at.
- tvOS uses a bottom-anchored native-style play bar driven by one remote input
  bridge and one state machine; see "tvOS Play Bar" below.
- Engaging the iOS playback settings menu refreshes the auto-hide deadline with a
  longer window than a normal tap (`settingsControlsAutoHideDelay`, double the
  base delay) via `PlayerViewModel.noteSettingsMenuInteraction()`, so the HUD
  does not hide while the menu is open. iOS detects the gear's opening tap with
  a `simultaneousGesture` (a native `Menu` exposes no presentation callback).
- Controls auto-hide only while playing on every platform. Pausing reveals the
  full HUD (including pauses from system transport, AirPlay or SharePlay) and
  cancels its hide deadline. Resuming starts a fresh normal auto-hide window.
  There is no transient center play/pause badge on tvOS; the transport provides
  the feedback. Explicit HUD dismissal still works while paused.
- With a mouse/trackpad (Mac or iPad), the system pointer hides together with the
  controls and returns the moment the pointer moves. The non-tvOS
  `PlayerTapInteractionOverlay` owns this: a `UIPointerInteraction` returns
  `UIPointerStyle.hidden()` while `showControls` is false (re-queried via
  `UIPointerInteraction.invalidate()` on every visibility flip), and a
  `UIHoverGestureRecognizer` reveals the HUD on movement. Moving the pointer over
  the visible controls keeps them up via `onContinuousHover` →
  `noteControlsInteraction()`. Touch-only playback never triggers any of it.
- On tvOS, `PlaybackCoordinator.noteActivePlaybackState` owns the actual UIKit
  idle-timer flag: only a playing, unfinalized session under the visible player
  cover suppresses sleep. Pause, loading, stop, errors, Up Next (including
  passout protection or a failed next-episode start), finalization, and dismissal
  enable the screensaver. Every engine snapshot reconciles UIKit's actual value
  because VLCKit 3.x also writes it asynchronously; never capture and restore
  that engine-written `true` as a previous value. Finalization releases the flag
  immediately, and snapshots from replaced session views are ignored. tvOS
  AVPlayer disables its independent `preventsDisplaySleepDuringVideoPlayback`
  assertion so both engines follow this policy; actual playback resumes the
  suppression, not the HUD's optimistic play state.
- iOS keeps the cover-level idle-timer modifier: loading, playing, or buffering
  suppresses auto-lock (except AirPlay); pause, stop, error, and dismissal restore
  the prior value. The cover-level lifetime survives episode/engine swaps. This
  also covers Metal rendering instead of a native video surface.
  macOS ignores that flag for the iPad app on a Mac (`isiOSAppOnMac`), so the
  modifier also holds one `ProcessInfo` activity there (`PlayerDisplaySleepActivity`).
- `PlayerControlsOverlay` chooses iOS vs tvOS controls; shared controls live in
  `PlayerControlsSharedViews.swift`.
- `PlayerPlaybackInfoView` presents `PlaybackDebugInfo` from the iOS gear menu
  and from the tvOS panel's Info tab ("More…"); tvOS uses a custom full-screen
  diagnostic panel instead of the stock
  sheet/list presentation so long technical values stay readable. Its rows are
  focusable so remote up/down navigation scrolls the panel, and the back/menu
  command dismisses it. Expose resolver, stream, engine, and enhancement
  diagnostics there first.
- `PlayerSelectionSheet` is iOS-only presentation for track choices. tvOS uses
  the tabs of `PlayerTVInfoPanel`.
- Marker skip buttons come from `Marker.skipButtonTitle`, chosen by
  `PlayerViewModel.activeSkipMarker`. The intro always gets one. The last credits
  marker belongs to the bottom-right Up Next poster (see "Timeline, Scrobble, and
  Up Next") unless nothing follows the item (a film, a show's last episode, a
  queue's end), or Up Next During Credits is off while Auto-Skip Credits would
  have counted down on the poster (`presentUpNextPosterIfPossible` returns true
  for both); it then gets Skip Credits. Earlier credits markers always do, because a scene follows them. A
  credits skip that reaches the item's end goes through `handlePlaybackEnded`
  instead of a seek. Estimated credits never get a chip.

## tvOS Play Bar
- The tvOS HUD is a native-feeling, bottom-anchored play bar rather than a
  focusable control strip. Four files own it:
  - `PlayerTVHUDController` — the state machine. One `@Observable` object holding
    `mode` (`hidden` / `transport` / `scrubbing` / `panel`), `transportFocus`,
    the scrub target, the seek accumulator, and one `handle(_: PlayerTVRemoteInput)`
    entry point. Owned by `PlayerSessionView`, not by the overlay, so it survives
    the HUD being hidden.
  - `PlayerTVRemoteInputBridge` — the player's **single** remote-input owner: a
    `UIViewController` that becomes first responder while `isCaptureEnabled`,
    handles `pressesBegan/Ended/Cancelled` plus an indirect-touch pan and tap,
    and calls `super` for everything it does not understand. Its view is also
    the player's **focus sentinel** (`canBecomeFocused` while capturing, with a
    `UIFocusSystem.requestFocusUpdate(to:)` on every capture change). Nothing
    else in the HUD is focusable, and tvOS routes presses through the focused
    item's responder chain and delivers touch-surface (indirect) touches to the
    focused view — so a HUD with zero focusable items would leave both with
    nowhere to land. Making the input owner *be* the focused item converges the
    focus route and the first-responder route on one object and cannot start a
    focus fight, because while capture is on it is the only candidate. Do not
    drop the sentinel "because the first responder is enough": it is what makes
    the swipe scrub and the touch tap reachable too.
  - `PlayerControlsTVOverlay` + `PlayerTVActionRow` / `PlayerTVTransportBar` /
    `PlayerTVScrubOverlay` — the presentation.
  - `PlayerTVInfoPanel` — the settings sheet that replaced the three-level gear
    menu (tabs: Info, Chapters, Audio, Subtitles, Quality, Channel, Speed;
    a tab is omitted when it has nothing to show). Focus is the tvOS white
    platter with dark labels on rows, tabs and the offset buttons (a faint
    fill + outline was invisible over bright video).
- **Invariant: only one thing owns the remote at a time.** The transport is not
  focusable — the action row draws its own selection from
  `transportFocus`, never from `@FocusState`. `PlayerTVInfoPanel` is the sole
  exception and uses SwiftUI focus properly (`.focusSection()`, `@FocusState`,
  `.onExitCommand`); while it is up the bridge resigns capture. Capture is also
  resigned for the subtitle-search cover, the playback-info cover, the
  full-screen Up Next overlay, and a surfaced playback error
  (`PlayerSessionView.isTVRemoteCaptureEnabled`). Never add a tvOS
  `onExitCommand` / `onPlayPauseCommand` to the player: the bridge already owns
  Menu and Play/Pause and the two would double-fire.
- Back has a Menu-only tap recognizer on the bridge, allowed alongside its
  touch pan. Raw Menu press callbacks are swallowed, so one physical Back is
  delivered exactly once and cannot also dismiss the enclosing cover. Back
  rejects the remainder of an active touch pan until lift-off. Any pending
  scrub or debounced click-seek consumes Back before the mode's normal action;
  cancellation clears preview/repeat/commit state without seeking or changing
  play/pause. Scrubbing also rejects queued HUD hides, keeping the visible
  "Click to seek · Back to cancel" hint consistent with the pending target.
  `PlayerTVScrubCancellationTests` covers cancellation, playing/paused state,
  trailing pan updates, visibility races, and the debounced seek task. Physical
  Siri Remote gesture arbitration still needs an Apple TV.
- Mode transitions:
  - `hidden`: tap or Select or Up or Down → `transport`, always with the bar
    selected (as in AVKit; Down used to open the panel directly, which started
    the HUD on the panel's Info tab); Left/Right → accumulate a seek
    (see below) with a centred badge, stays hidden; horizontal swipe → `scrubbing`;
    Play/Pause → toggles and reveals `transport`;
    Menu → stop a running chip or Up Next poster countdown, else dismiss the player (in
    `transport`, the countdown also takes Menu before hiding). While a Skip Intro chip or an Up Next poster is on
    screen, Select activates it and Down dismisses it (the chip has nothing to
    dismiss, so Down falls through to revealing the transport).
  - `transport`: Menu or tap → `hidden`; Up → action row, Down from the row →
    the bar, Down from the bar → `panel`; Left/Right on the bar → seek, on the
    row → move the selection; Select on the bar → play/pause, on the row → run
    the action. Auto-hide is armed here only.
    A Skip Intro chip or Up Next poster on screen is the stop above the row
    (`PlayerTVTransportFocus.bottomTrailing`), as the focus engine would treat
    a button sitting there: Up from the row (or from the bar when the row is
    empty) selects it and draws it selected, Select runs it, Down returns to
    the button it came from, Left/Right and swipes do nothing there (never a
    seek). If it disappears while selected, the selection drops back onto the
    row. Revealing the HUD still starts on the bar.
    The row is Skip Back / Skip Forward (advanced playback controls), Go Live
    (live, behind the edge), Subtitles, Audio, Info, Speed (advanced playback
    controls), then Next Episode when there is one (left out while the Up Next
    poster is up: same action, right above the row, and its tooltip would run
    into the poster); a selected action may float a tooltip
    (`PlayerTVActionItem.tooltip`) above its button.
  - `scrubbing`: the swipe moves a preview target, Left/Right steps it; Select
    or Play/Pause commits a precise seek (resuming if the session was paused);
    Menu or Up cancels back to wherever the scrub started.
  - `panel`: Menu closes it back to `transport`.
- **Seeks never go to the engine one press at a time.** A held (or repeatedly
  clicked) Left/Right accumulates into an offset previewed on the bar and the
  badge; one `seek(precise: false)` is issued once the button is released plus a
  short debounce. The hold ramps through `PlayerTVHUDLayout.seekHoldRampMultipliers`
  applied to the user's configured skip interval
  (`UserPreferences.playerDoubleTap{Backward,Forward}Interval`) — tvOS no longer
  has a hardcoded 10 s remote interval.
- Swipe scrubbing is direction-locked in the pan handler: tvOS delivers a
  touch-surface flick as *both* a pan and an arrow press, so a vertical flick is
  dropped by the pan (it is the panel gesture) and arrow presses are ignored
  while a horizontal pan is live. Mapping is relative and in fixed seconds per
  point, independent of runtime: each pan update moves the cursor by
  `deltaX * secondsPerPoint`, which is `swipeSlowSecondsPerPoint` plus a share of
  `swipeFastSecondsPerPoint` that needs both finger speed and same-direction
  travel built up over `swipeRampDistance` (reversing drains it faster). A slow
  drag therefore stays fine, one flick can't jump far, and repeated flicks still
  cross a film. A second swipe that starts before the first is committed
  continues from the cursor and keeps the ramp (`translation` restarts at zero
  for every new gesture). An arrow press arriving within `flickEchoWindow`
  after a scrub swipe lifts is that flick's echo and does not step the cursor
  another interval. The pan's
  `ended/cancelled/failed` branch is deliberately outside the capture guard: the
  controller drops arrow presses until the pan it believes is live has ended, so
  a swipe interrupted by capture going away (an Up Next overlay, a surfaced
  error) would otherwise leave the remote dead.
- A horizontal swipe scrubs only from the hidden state or with the bar selected.
  One that begins on the action row (or on the chip / poster above it) is
  navigation and stays so for the whole touch, even if the HUD hides under the
  finger. On the row the system's own left/right arrow presses are the
  navigation and stay live during the touch; the pan is only a fallback for a
  touch that brings no arrow (1st-gen remote, an unhurried drag) and moves at
  most one button per touch after `actionRowSwipeFirstStep`. One flick can
  report as both pan and arrow, in either order; `flickEchoWindow` drops the
  second report. (A pan-driven multi-step per touch used to run on top of the
  system arrows, so one flick could move two buttons or none.)
- The action row and the title block fade out while scrubbing: the scrub
  thumbnail (`PlayerScrubPreviewPopup`, 240x135 on tvOS) is positioned above the
  bar row and would otherwise land on top of the title. Fading rather than
  removing keeps the bottom-anchored stack from jumping as it appears.
- **All tunables live in `PlayerTVHUDLayout`** (insets, bar/head sizes, swipe
  gains and velocities, hold delays and ramp, auto-hide delay, panel
  height). They are a simulator-tuned first pass and are expected to be adjusted
  on a real Apple TV with a real Siri Remote.
- HUD visibility is mirrored in both directions: the controller writes
  `PlayerViewModel.showControls` (which the status bar, the skip chip's inset and
  the Up Next poster all read), and `PlayerSessionView` feeds changes back through
  `syncControlsVisibility(_:)` so a reveal that came from playback code (an
  auto-skip, a marker jump) still lands in a coherent mode.
  `PlayerViewModel.suppressControlsReveal` is the tvOS-only escape hatch for the
  Skip Intro activation from `hidden`, which must not raise the HUD.
  The panel and an in-flight scrub hold the HUD up via the existing
  `beginControlsInteractionHold()` / `endControlsInteractionHold()` pair.
- Chapters are marker-backed only. Plex exposes no chapter list through the
  endpoints Dusk uses, so `PlayerViewModel.chapterMarkers` (intro + credits) drives
  both the bar's ticks and the Chapters tab, and the tab is hidden when it is empty.
- Playback speed is `PlayerViewModel.playbackRate` / `setPlaybackRate(_:)`,
  offered only with advanced playback controls on (see below). It is refused
  for Live TV, hidden while SharePlay is active, and the iOS press-and-hold 2x
  boost overrides it transiently — `endSpeedBoost()` restores the chosen rate
  rather than 1x. The rate is per session: every new engine gets a new
  `playerPresentationID` (fresh `PlayerViewModel`) and both engines reset to 1x
  in `load(source:)`.

## Advanced Playback Controls
- `playerAdvancedControlsEnabled` (Settings › Playback Advanced, "Advanced
  Playback Controls", default off, iOS and tvOS). Off, the player is unchanged
  and has no speed control anywhere. On, outside Live TV:
  - iOS: skip back / forward circles beside Play (inside the Episode Buttons)
    and a speed `Menu` beside the gear (`PlayerSpeedMenu`, gauge glyph at 1x,
    the rate as text otherwise).
  - tvOS: `PlayerTVActionItem.skipBackward` / `.skipForward` lead the action
    row and a Speed shortcut (`.panel(.speed)`) follows Info; the panel gets
    its Speed tab. A skip press feeds the same debounced seek accumulator as
    Left/Right, so a burst of presses is one seek. Left/Right, Up/Down and the
    hidden-state gestures are unchanged.
- Skip intervals are the double-tap seek intervals
  (`playerDoubleTapBackwardInterval` / `ForwardInterval`, default 15 s), the
  same values the tvOS Left/Right clicks and the Now Playing skip commands use.
  tvOS Settings › Playback Behavior exposes them as Back Jump and Forward Jump,
  the same names and UserDefaults keys as iOS. The HUD's unset fallback is
  that 15 s default.
- `PlayerControlsContext.speedControl` decides availability. On tvOS an
  AVPlayer session whose active audio is Dolby Atmos is
  `.unavailableWithDolbyAtmos`: Atmos goes to the receiver/TV as a bitstream
  that only plays at 1x, so the control stays but shows "Not available with
  Dolby Atmos" instead of rates, and the rate drops to 1x if a mid-session
  audio switch lands on Atmos. VLCKit always decodes to PCM (passthrough is
  forced off), and iOS renders Atmos on device, so both keep the rates. This
  is a conservative call that has not been checked on hardware.

## Manual Audio Offset (#67)

- Audio options in the player (iOS: a `Stepper` section under the Audio
  sheet's tracks, `PlayerAudioOffsetSection`; tvOS: an Audio Offset group of
  −/+/Reset buttons at the end of the panel's Audio tab, one shared height).
  Steps of 50 ms, clamped to ±2000 ms. When the offset can be applied, the
  hint is "Adjusts audio timing. Positive values delay audio; negative values
  advance it." Per item: the value lives on
  `PlaybackCoordinator.audioOffsetMilliseconds` and `resetAudioOffset()` runs
  when the next item's (or live channel's) engine commits and in
  `clearPlayerState`. Not remembered per item, no global setting.
- Rules are in `AudioOffsetPolicy` (pure, tested in `AudioOffsetTests`):
  - VLCKit applies it live: `setAudioDelay(milliseconds:)` →
    `currentAudioPlaybackDelay` (µs). libvlc keeps the delay on the input, so
    a new or reopened input starts at zero; `VLCKitEngine` re-applies it on
    `.playing` (only when it differs).
  - AVPlayer cannot delay audio. A non-zero offset restarts the item on
    VLCKit at the live position (`switchToVLCKitForAudioOffset`, same URL /
    media / decision / tracks, like the external-subtitle switch) and sets
    `isAudioOffsetPinnedToVLCKit`: `activateReplacementAttempt` then turns any
    later AVPlayer replacement of that item (quality switch, fallback, remux
    rebuild) into VLCKit, except AirPlay, live TV and HDR. Going back to 0
    never switches back.
  - HDR/Dolby Vision on AVPlayer is never moved to VLCKit (SDR-only output,
    DV5 pink): the control stays, dimmed, with "Not available for HDR video".
    AirPlay, live TV on AVPlayer, IPTV and AV1 without VLCKit's AV1 decoder
    are likewise unavailable. A replacement that lands on AVPlayer (AirPlay)
    drops the offset to 0.
- The switch rebuilds the player view (`playerPresentationID`), which closes
  the sheet/panel; `reopensAudioOptionsAfterEngineSwitch` reopens it once the
  new player's tracks are in.

## Subtitle Delay

- One "Subtitle Delay" control in the existing subtitle UI, only while a
  subtitle the device renders is selected (`PlaybackCoordinator.canAdjustSubtitleDelay`
  → `SubtitleDelayPolicy.isAvailable`): iOS a `Stepper` section under the
  Subtitles sheet's tracks (`PlayerSubtitleDelaySection`), tvOS −/value/+/Reset
  after the panel's subtitle tracks, Mac a "Subtitle Delay…" item in the
  Subtitles menu opening `MacPlayerSubtitleDelaySheet`. 0.1 s steps, ±10 s,
  positive = later, shown as "+0.5 s"/"−1.2 s" (whole milliseconds, no drift).
- Per item: `SubtitleDelayStore` (UserDefaults `subtitleDelays`, keyed server +
  item, capped at 100, oldest dropped, zero not stored). The new item's value is
  restored where its session commits (`restoreSubtitleDelay`), other items start
  at 0; replacements of the same item (track/remux rebuilds, fallbacks, the
  VLCKit switches) push `subtitleDelayMilliseconds` into the new engine. Live
  TV/IPTV get a session-only value.
- VLCKit: `currentVideoSubTitleDelay` (µs), re-applied on `.playing` like the
  audio delay (a new input starts at 0). Works for every subtitle libvlc
  renders (embedded, sidecar, PGS/ASS), so `canDelaySelectedSubtitle` is true.
- AVPlayer (direct play mov_text/tx3g, remux and Jellyfin WebVTT renditions):
  `canDelaySelectedSubtitle` = a legible option is selected. A non-zero delay
  adds a second `AVPlayerItemLegibleOutput` with
  `advanceIntervalForDelegateInvocation` = range + 0.5 s (negative delays need
  cues early) and `suppressesPlayerRendering`; its cues go into
  `SubtitleCueTimeline` and a 20 Hz tick draws the shifted cue through
  `CueOverlay` (the same overlay that draws every cue while a
  `SubtitlePlacement` is set; it measures its own view). Flushed on seek, `outputSequenceWasFlushed` and track change.
  The output stays for the rest of the item, also back at 0: removing a legible
  output mid-item stalled the other output's cues and stranded the overlay in
  the simulator.
- Hidden, not dimmed, where it cannot work: Off, Plex server streams/transcodes
  (subtitle burned in, no legible option), AirPlay. Limits: right after a seek a
  positive delay shows nothing until the first cue after the seek point plus the
  delay; in Picture in Picture an AVPlayer session with a non-zero delay shows
  no subtitles (the overlay is not in the PiP window).
- Verification: `SubtitleDelayTests` (policy, timeline, store). Sim recipe: a
  wrapper around the dusk-screenshots mock serving a clip with a burned-in
  timecode and cues that read their own start time, so one screenshot shows the
  shift; ffmpeg here has no `drawtext`, render the timecode frames with
  ImageMagick.

## Timeline, Scrobble, and Up Next
- `PlaybackCoordinator.startTimelineReporting` sends progress every 10 seconds,
  carrying `X-Plex-Session-Identifier` (the per-session UUID) so the server can
  correlate the session. Every 6th tick pings the active transcode session.
- Timeline maps `.playing` and `.paused` to Plex; `.loading`/buffering reports
  `"buffering"` with the last known position (online sessions only — the
  offline sync manager has no buffering concept).
- `flushTimelineForScenePhase` reports on inactive/background and asks engines
  to refresh rendering when the app becomes active.
- Finalization sends a stopped timeline, updates now-playing, stops the engine,
  and ends the now-playing session.
- Live TV finalization sends stopped but never marks a program watched or
  scrobbles it; its HLS clock is a sliding window rather than item progress.
- Scrobble happens once when progress exceeds 90 percent of duration, either
  during periodic reporting or during finalization.
- The same scrobble moment hands the item to `TraktService`
  (`reportFinishedToTrakt`) when the profile linked Trakt; fire and forget,
  see `docs/trakt.md`.
- Local-download playback does not call Plex directly. It records progress or
  watch state in `OfflinePlaybackSyncManager`, which syncs pending actions when
  the matching server is available.
- There are two Up Next surfaces: the small bottom-right **poster**
  (`upNextPoster`, `PlayerUpNextPosterView`) shown during the credits, and the
  full-screen **overlay** (`upNextPresentation`, `PlayerUpNextOverlayView`).
  They are mutually exclusive; the poster yields to the overlay.
- When an intro chip expires with auto-skip off, revealing the HUD while still
  inside that marker restores the chip for manual skipping on iOS and tvOS.
  It spends the marker’s one-shot countdown, so HUD reveals never re-arm it.
- The poster and the Skip Intro button share
  `PlayerOverlayLayout.skipMarkerBottomInset(controlsVisible:)`: they rest near
  the bottom edge while the HUD is hidden and animate up above the play bar when
  the controls come up. On iOS the raised inset is measured, not fixed: 8 pt
  above the HUD's reported top edge (`PlayerOverlayLayout.raisedBottomInset`),
  so it follows the safe area and the bar in every orientation and window. On
  tvOS both insets, the trailing gutter and the
  transition come from `PlayerTVHUDLayout` (`bottomTrailing*`): the overlays
  share the bar's trailing edge and clear the action row, like AVKit's
  contextual actions. AVKit's own `contextualActions` / content proposals are
  not an option — they need `AVPlayerViewController`, which the custom HUD
  replaced (VLCKit sessions have no `AVPlayerItem`).
- tvOS look (no coral, matching the monochrome play bar): the Skip chip is
  `PlayerTVSkipChip`, a text-only capsule that is a white platter with a dark
  label while it owns Select (HUD hidden) and dark glass while the HUD is up;
  the auto-skip countdown sweeps across it. The poster lifts (scale + dark drop
  shadow, brighter platter) instead of glowing. The full-screen overlay uses the
  system `.bordered` buttons and puts Close in the action row beside Play,
  because tvOS has no pointer to reach a top-trailing corner button.
- Poster layout: concentric corners (the still's radius is
  `cardCornerRadius - cardPadding`) and a fixed three-row text column — eyebrow,
  title, metadata — so the card keeps one height for its whole lifetime. The
  countdown occupies the eyebrow's trailing slot (`8s`, or `Playing…` once
  starting) plus a bar spanning the card's full inner width beneath both
  columns (explicitly sized — its `GeometryReader` otherwise stretches the card
  across the screen); it is never an extra text row. The column width is clamped against
  the player's own width so the card still fits a narrow viewport.
- Overlay layout: one vertically centered content block sized from **both** axes
  (`UpNextLayoutMetrics.previewSize`). The still is the smaller of a share of the
  width and a share of the height, because the player is watched in landscape as
  often as portrait; a width-only rule pushed the details off the bottom of an
  iPhone in landscape. Narrow portrait containers stack the still over the
  details; anything wide, and every landscape box however narrow (iPhone Duo's
  678×466 pt cover display clipped a stacked card), puts them side by side, and
  tvOS is always side by side. On
  iOS the close button anchors to the screen's top-trailing safe area, not to the
  content block (tvOS puts it beside Play). The next episode's artwork also backs the screen as a blurred wash.
- The overlay's forward action is a labeled capsule ("Play Now" while a countdown
  is running, "Keep Watching" otherwise), not an icon over the still: white glass
  with a dark label on iOS, because the screen is near-black whatever the app's
  appearance mode is. tvOS uses the system `.glass` with no tint, like the
  detail hero buttons: an explicit tint goes white-on-white on focus.
- Both Up Next countdown sweeps are `UpNextCountdownSweep`: one linear Core
  Animation move over the remaining time, driven by an `UpNextCountdownClock`
  (or the overlay's `countdownStartedAt`), so it runs on the render server and
  cannot stutter with the main thread. The countdown tasks still poll every
  100 ms to see a pause and to fire on time, but only publish when the whole
  seconds or the clock change; publishing per tick re-renders `PlayerSessionView`.
  Do not go back to animating a laid-out width. The sweep re-applies its clock on
  size, window and foreground changes because the system drops running animations.
  The tvOS Skip chip uses the same sweep from `autoSkipCountdownClock`; the iOS
  skip button still draws from the 50 ms `autoSkipCountdownProgress`.
- Up Next poster (replaces the old Skip Credits button for items with a
  successor): when the last credits marker is reached,
  `PlayerViewModel.reachedCreditsMarker` changes and the player calls
  `presentUpNextPosterIfPossible`, which resolves the next episode and raises the
  poster. `reachedCreditsMarker` stays set from the marker start through the end
  of the episode (based on actual playback time), and clears if the user seeks
  back before the credits, which dismisses the poster. Once raised, only a seek
  the player asked for (`PlayerViewModel.seek` / `commitScrub`, counted in
  `requestedSeekCount`) or a position more than `creditsExitTolerance` (10 s)
  before the marker takes it down (#92): the engine landing a little before the
  credits on its own (a keyframe snap after a reopen or re-seek in place, a
  reload reading duration 0) used to dismiss it, replay the seconds, cross the
  marker and raise it again, in an endless loop. Tests:
  `DuskTests/UpNextCreditsLatchTests.swift`. The poster's `mode` is
  computed once from preferences:
  - `timedAutoplay` (continuous play + auto-skip credits on): a pause-aware
    countdown of `continuousPlayCountdown` runs; on expiry the next episode plays
    immediately with no full-screen overlay. The countdown freezes while the user
    pauses, driven by `noteActivePlaybackState` from the player snapshot handler.
  - `autoAdvanceAtEnd` (continuous play on, auto-skip credits off): no countdown;
    the credits play out and the next episode starts at the natural end with no
    overlay.
  - `manual` (continuous play off, the passout-protection streak was hit, or the
    credits auto-advance was already spent this session): no countdown and no
    automatic advance; the natural end shows the full-screen overlay ("Are You
    Still Watching?" / "Autoplay Paused").
  - Like intro auto-skip, the credits auto-advance gets one turn per session:
    arming a `timedAutoplay` poster, or dismissing a poster by hand, records the
    credits marker in `spentAutoSkipMarkerIDs`. Seeking back before the credits
    and reaching them again therefore raises a `manual` poster instead of
    restarting a countdown the viewer already saw or waved off.
- **Up Next During Credits** (`UserPreferences.upNextDuringCreditsEnabled`,
  default on; Settings › Playback › Behavior on all three platforms, #84) turns
  the poster off without changing how the episode ends.
  `presentUpNextPosterIfPossible` raises nothing and, when the hidden poster's
  mode would advance on its own (`timedAutoplay` / `autoAdvanceAtEnd`), keeps
  the candidate in `hiddenUpNextAdvance`; `handlePlaybackEnded` then starts it
  straight away (`startHiddenUpNextAdvance`, the overlay only as loading
  state). For `timedAutoplay` it also returns true, so the credits get the Skip
  Credits chip like a film and Auto-Skip Credits keeps a visible countdown; the
  chip's skip reaches the end and advances. Manual modes and estimated credits
  show nothing and end on the full-screen overlay as today. Seeking back before
  the credits (`dismissUpNextPoster`) and every new session clear the candidate.
- No Plex credits marker: `PlayerViewModel.estimatedCreditsMarker` synthesizes
  one (`isEstimated`) spanning `duration − clamp(4 %, 45 s, 2 min)` to the end
  (~50 s on a 22 min sitcom, 2 min on an hour drama), so the poster still shows.
  It never auto-skips or auto-advances on its own and never counts as "past
  credits" for marking watched.
- Poster interactions: tapping it plays the next episode now
  (`playUpNextPosterNow`); dragging it down dismisses the poster and cancels any
  pending auto-advance. On tvOS the card is **not** focusable (that would take
  the remote away from `PlayerTVRemoteInputBridge`): it is drawn as selected
  while the HUD is hidden and `PlayerTVHUDController` routes Select and Down to
  it, which is the same treatment the Skip Intro chip gets. Dismissing cancels
  any pending auto-advance
  (`dismissUpNextPoster(userInitiated: true)` — the flag is what marks the
  auto-advance spent; the seek-back-out-of-credits path dismisses without it), so the
  current episode plays out to its end — the full-screen overlay only appears
  when it actually finishes (via `handlePlaybackEnded`). `startUpNextPosterPlayback`
  finalizes the still-playing session first (the poster shows over live
  playback), then starts the next episode; on failure it surfaces the full-screen
  overlay with an error.
- On natural episode end, `handlePlaybackEnded` branches on the poster: an
  auto-advancing poster continues straight into the next episode, a `manual`
  poster falls back to the full-screen overlay, and with no poster (no credits
  marker, or the user dragged the poster away) it keeps the legacy behavior of
  finalizing and showing `PlayerUpNextOverlayView`.
- Starting the next episode from the full-screen overlay keeps the cover up and
  the overlay visible as its own loading state (the Play button shows a spinner
  while `isStarting`); the old, already-finalized engine stays until the new one
  commits, and `startPlaybackSession` clears both `upNextPresentation` and
  `upNextPoster` at commit. A failed start restores the overlay with an error
  message instead of the generic "Couldn’t Play" alert.
- Continuous play uses `continuousPlayEnabled`, `continuousPlayCountdown`, and
  optional passout protection. A fresh session counts the current item; any
  explicit playback interaction resets the inactivity run count to **0** (#78):
  transport, seeks/scrubs, marker/chapter/episode skips, HUD/panel/menu input,
  and manual track changes. `PlayerViewModel.userInteractionHandler` forwards
  iOS/tvOS/macOS input to `PlaybackCoordinator.noteUserInteraction`; system
  Now Playing commands report through the same coordinator hook for both engines.
  Automatic skips, track selection, engine/lifecycle callbacks and HUD
  reconciliation never report activity. Volume is ignored. Thresholds and
  running countdowns keep their existing behavior.
- Previous / Next Episode (issue #8, for credits Plex detects late): iOS shows
  `backward.end` / `forward.end` circles beside Play, opt-in via
  `playerEpisodeButtonsEnabled` ("Episode Buttons", default off); tvOS always
  appends a Next Episode button to the trailing end of the action row
  (`PlayerTVActionItem.nextEpisode`, tooltip `Next: S2 · E8`) and has no
  Previous (the Siri Remote has no spare button and the row is kept short).
  - Neighbours are resolved once per item at session commit
    (`refreshAdjacentEpisodesIfNeeded` → `adjacentEpisodes`); a Quality switch
    or delivery fallback of the same item keeps them. Online uses
    `MediaService.getAdjacentEpisodes` (current season fetched once for both
    sides; Previous never steps from a regular season into Specials), download
    sessions and failed online lookups use
    `DownloadManager.cachedAdjacentDownloadedEpisodes` (downloaded neighbours
    only). `adjacentEpisodes` is nil for movies, clips, trailers and Live TV, so
    no buttons appear there.
  - iOS keeps both buttons mounted and dims them while the lookup runs, at the
    first / last episode, and during SharePlay (`canStepEpisodes`), so Play never
    shifts. tvOS instead omits the Next button in those cases: a disabled
    control should not be a stop on the row, and Go Live already comes and goes.
  - `playAdjacentEpisode` always plays the other episode (Previous never
    restarts the current one) through the normal `play` flow: loading cover on
    the target's artwork, its resume offset, server fallback, and a reset of
    the Pause After count. It finalizes first with `markCompleted` only when
    Plex's own credits marker has been reached (`isPastCreditsMarker`; the
    estimated marker does not count); past 90 % the normal finalize scrobble
    marks it watched anyway, and anything earlier just reports progress.
- `PlaybackNowPlayingController` owns system Now Playing for **iOS and tvOS**,
  across AVPlayer and VLCKit. It publishes video metadata (an episode title as
  `<title> (SxxEyy)`, the show name in the artist field, a movie title
  unchanged, artwork, duration), the engine's elapsed time and actual
  transport rate, and playback state. Episode artwork is the show poster
  (`grandparentThumb`), then the season poster (`parentThumb`), then the
  episode still (`thumb`). Movies keep the movie poster (`thumb`). A session-owned 0.25 s snapshot timer
  follows playback even without the HUD (PiP/background/SharePlay); publication
  compares with the system's extrapolated clock to catch seeks and rate changes
  promptly without publishing every normal time tick. HUD scrub previews never
  become system playback positions.
- Both engines use custom rendering views; AVPlayer uses `AVPlayerLayer`, not
  `AVPlayerViewController`, so there is no automatic AVKit Now Playing publisher.
  Keep this controller the sole owner. If `AVPlayerViewController` is introduced,
  set `updatesNowPlayingInfoCenter = false` before attaching the player.
- Play, pause, toggle, interval skip, continuous seek begin/end, and absolute
  position commands route through `PlaybackEngine`. Seeks clamp to the Live TV
  seekable window or file duration, and preserve paused playback. Continuous
  seeking uses repeated bounded jumps so it also works on VLCKit. Command tasks
  and artwork completions are scoped to the session; an outgoing episode cannot
  alter its Up Next replacement. Stop clears metadata, and session teardown
  cancels artwork/seeking/timer work and removes only Dusk's command targets.
- The existing iOS audio-session, route/interruption, and background recovery
  policy remains in this controller. tvOS keeps its app/engine-owned audio
  policy described above; Now Playing does not change multichannel setup.
- `PlaybackNowPlayingTests` covers metadata, rate/position updates, commands,
  seek bounds, replacement items, warm engine reuse, and stop cleanup on both
  targets. System discovery on iPhone/Apple TV and automation delivery require
  real devices; compile checks cannot establish those behaviors.
- tvOS Control Centre draws its Now Playing tile without the system's "To open
  player, hold TV" banner because of two things that only work together (#47):
  `MPMediaItemPropertyMediaType = .videoPodcast` next to
  `MPNowPlayingInfoPropertyMediaType = .video`, published through
  `publishNowPlayingInfo()` with the Now Playing media type enumerated last
  (`NowPlayingMediaTypeLastDictionary`). iOS sets neither. Read from the tvOS 27.2
  sim runtime and measured there. Two system gates read different fields:
  - **Tile** (`-[TVSSAudioNowPlayingController _handleMediaRemoteNowPlayingPlayerResponse:playerResponse:]`
    in `TVSystemUIService`) reads the media subtype. Music, Podcast or Unknown
    pass whatever the type. Movie, TVShow and HomeMedia are rejected. None or
    Audiobook pass only with type Audio.
  - **Banner** (`-[PBMediaRemoteObserver _updateWithNowPlayingInfoDictionary:...]`
    in `PineBoard`, log "Presenting track change bulletin") reads the legacy
    `kMRMediaRemoteNowPlayingInfoMediaType`. It fires on playback or a track change
    when that is Audio, AudioBook, ITunesRadio, ITunesU, Music or Podcast.
    `PBSAssertionDomainSuppressNowPlayingBulletin` also suppresses it, but needs a
    system entitlement.
  - **The trap:** both media type keys write that legacy field and the last key
    read wins. Swift's `[String: Any]` order is random per instance, so with a
    plain dictionary every publish rerolls it: `.video` + `.videoPodcast` measured
    Podcast 24/40 and `.video` + `.podcast` 24/40, with banners on 4 of 6 real Dusk
    launches. One clean run proves nothing, so count over many publishes or
    launches. Forcing the order makes it fixed: media type key last was Video 40/40
    with no banner, the item key last was Podcast 40/40 with a banner.
  - **Why this item type:** `.videoPodcast` gets the Podcast subtype (15/30 skip
    buttons) and keeps the item typed as video. Do not use `.audio` or drop the
    Now Playing type, which reports Audio to every consumer and brings the banner.
  - **Limits:** the enumeration order and both gates are undocumented, so a tvOS
    update can break this. If the order stops being honoured the banner returns at
    random. If that happens, delete `publishNowPlayingInfo()`'s tvOS branch, which
    gives up the tile (`.video` alone: no tile, no banner). On the tvOS 26.4 runtime
    the subtype stays None, so there is no tile, and no banner either. Real Apple TV
    hardware and the iPhone Remote display are unverified.
  - The tile's buttons send skip commands with intervals of exactly 15 and 30 and
    ignore `preferredIntervals`. The command handler uses `event.interval`, so they
    skip what they show.
  - To check: `simctl spawn <sim> log config --mode level:debug --subsystem
    com.apple.TVSystemUIService`, then `log show --info --debug` for "confirmed as"
    (tile, logs mediaType and mediaSubType) and "Presenting track change bulletin"
    (banner). XCUIRemote `press(.home, forDuration: 2)` or Indigo HID target 21,
    page 0x0c, usage 0x40 opens Control Centre. The banner does reproduce on the
    27.2 sim. MediaRemote's `MRMediaRemoteGetNowPlayingInfo` from inside the app
    shows the legacy field. PineBoard cannot be attached with lldb.

### Playback queue (playlists and lists)
- `PlaybackQueue` (`Features/Player/PlaybackQueue.swift`) is a fixed list of
  `PlaybackQueueItem`s plus the position of the one playing; the source is a
  Plex playlist or an on-screen list (`PlaybackListContext`: Videos library or
  folder grid/row, collection, or a server folder in the Folders view, the only
  list that episodes join). `PlaybackCoordinator.playbackQueue` holds it
  only for those sessions: `playQueue` (or `play(…, queue:)`) sets it after
  `enterLoadingState`, every other Play drops it, the cover closing clears it.
  Ordinary playback has **no queue** and behaves as before.
- `resolveUpNext(after:prefersDownloadCache:)` is the one Up Next decision,
  used by the credits poster and by `handlePlaybackEnded`:
  - queue session → `queue.next(isPlayable:)`, synchronous, no request. The
    playlist wins over the show's next episode, and its end ends playback.
    Watched items are **not** skipped; a finished one starts over because the
    session reads fresh details (Plex clears a watched item's offset). Queue
    starts never force a position (only Play from Beginning / Shuffle do): a
    watched item just hands no stale list offset over
    (`queueResumeFallbackOffset`), so pending offline progress and a rewatch
    begun elsewhere still resume. Unplayable kinds are dropped when the queue
    is built (the start position is counted per occurrence, so a duplicate
    entry starts where it was chosen); items whose server is not connected
    (and not downloaded) and items found gone from the server are skipped.
  - episode → the next episode `refreshAdjacentEpisodesIfNeeded` already
    resolved at session commit when that online lookup succeeded and found one
    (`PlaybackAdjacentEpisodes.isOnlineEpisodeLookup`; same rules as
    `getNextEpisode`), so the credits poster no longer asks the server again.
    Otherwise — still running, offline, failed, or **no** next episode —
    exactly the old path: the download cache for a download session (poster)
    or `nextEpisode(after:)`, which re-asks the server and falls back to a
    downloaded next episode the server no longer lists.
- Up Next presentations carry the generic item plus `queueIndex`/`queueTitle`;
  the eyebrow reads "NEXT IN <PLAYLIST>" and queue episodes name their show.
  Starting the item moves the queue first (`moveQueue`), so the commit already
  sees the new position, and restores it if the start fails.
- At each queue commit the neighbours come from the queue (Previous/Next and
  the tvOS Next button step through the playlist, movies included; they are
  keyed by item **and** queue position, so `[A, A, B]` still moves on) and
  `prefetchNextQueueItem` fetches the next item's metadata in the background
  (`queueItemLookup`): fresh watch state replaces the list's copy; a 404 marks
  it unavailable and the following one is tried, for any run of removed
  entries. `noteQueueItemUnavailable` also moves a poster/screen already
  offering that item on, and every queued start revalidates its candidate
  (`revalidatedQueueCandidate`). A queued start that fails because the item is
  gone (404) offers the next item instead of an error. Downloaded items are not
  fetched.
- Passout protection counts every queue item, not just episodes. Pre-rolls
  still only run for the first item (only `beginPlayback` passes a
  `prerollFeature`). Shuffle is a permutation fixed for the session, started
  from the beginning of its first item.
- `UpNext` log category: "Up Next poster ready N ms after the credits marker".
  Measured 2026-10-22 against plex-demo (iPhone sim, 3-min episode,
  credits poster): before 9–10 ms LAN / 162–167 ms with 150 ms added latency
  (one season `/children` request at the credits); after 0 ms in both.
- Tests: `DuskTests/PlaybackQueueTests.swift` (queue rules and Up Next
  resolution with a request-counting stub).

## Cinema Pre-rolls
Dusk plays the pre-roll videos a server owner set up in Plex (Settings →
Extras → "Cinema Trailer pre-roll video") in front of a movie, the way official
Plex clients do. There is no app setting: the server decides.

- Request: `MediaService.cinemaPrerolls` creates a play queue
  (`POST /playQueues?type=video&uri=server://<machineID>/com.plexapp.plugins.library/library/metadata/<ratingKey>&extrasPrefixCount=0&repeat=0&own=1`).
  The server puts its extras in front of the movie; everything ahead of the
  movie's rating key that is a `clip` plays, in order. Comma vs. semicolon in
  the server preference (play all vs. pick one at random) is resolved by the
  server. A server with no pre-roll answers with the movie alone and playback
  carries on unchanged after that one request.
- `extrasPrefixCount` is the number of cinema *trailers* ahead of the
  pre-roll, and in Plex it is a per-client setting, not a server one (no
  server preference holds a count). Dusk sends
  0 ("pre-roll only"). Any positive count would start playing library trailers
  for most servers, because "trailers from library" is on by default — that
  is a client option Dusk deliberately does not have. Leaving the parameter
  out returns no extras at all.
- Gate (in `startPlaybackSession`, after the details fetch, only when
  `beginPlayback` passed a `prerollFeature`): a `movie` that is not a Videos
  clip (`subtype == "clip"`), starting from the beginning (Play with no
  detail/initiating offset, or Play From Start), online (no local download), no
  AirPlay route, no SharePlay. Up Next, quality switches, delivery fallbacks and
  every other replay never pass `prerollFeature`. A failed lookup is logged
  and ignored.
- Playback (`PlaybackCoordinator+Prerolls`): pre-rolls are a phase *before*
  the movie's session. Each plays by direct play from its part URL on the
  engine `StreamResolver.evaluate` picks, with `ratingKey == nil`, so no
  timeline, scrobble, resume or scene-phase report ever names a pre-roll; only
  the movie carries watch state. Now Playing (iOS) shows the pre-roll and the
  audio session stays up across the hand-off. After the last one,
  `startFeatureAfterPrerolls` drops back to the movie's loading placeholder and
  replays the original request through `runPlaybackAttempt` (server walk,
  resume rules and all).
- UI (`PlayerPrerollView`, chosen by `PlayerView` while `prerollPlayback` is
  set): the video, a Skip chip where Skip Intro sits (tvOS `PlayerTVSkipChip`,
  drawn selected) and the way out (iOS close button, tvOS Menu). Skip — iOS tap,
  tvOS Select or right — goes to the next pre-roll, or to the movie after the
  last. iOS tap on the video and tvOS Play/Pause toggle pause. A pre-roll whose
  engine errors is skipped the same way; there is no transcode fallback for
  pre-rolls. `advancePreroll(from:)` is pinned to the pre-roll's
  `playerPresentationID`, so an end-of-file callback racing a Skip or an error
  cannot skip two.
- Jellyfin (`JellyfinPrerolls`): `GET /Items/{id}/Intros?userId=`, what the
  server's intros plugin puts in front of the film (`{Items: []}` without one).
  Its items carry media sources without probed streams, so each is read again
  as a full item (`/Items/{id}`) for the engine pick; one that cannot be read is
  left out. Same gate and playback as above.
- Verification: a scratch copy of the screenshot mock (`dusk-screenshots`)
  answering `/playQueues` with clips is enough to exercise the whole flow in
  the simulator via `-DuskScreenshotScreen player` (which goes through
  `beginPlayback`); the stock mock answers it with an empty container, which
  means "no pre-roll".

## Settings and Preferences
- Playback preferences live in `UserPreferences` and persist to UserDefaults.
- Session-start defaults: `maxResolution`, `videoEnhancementMode`, forced
  engines, subtitle defaults (language, forced-only, `subtitleFontSize`), and
  default audio language.
- `subtitleFontSize` is also editable from the in-player gear menu. The player
  writes the same `UserPreferences` value and calls
  `engine.applySubtitleFontSize(_:)`; there is no per-session override.
- Active UI defaults: intro auto-skip mode, credits auto-skip, double-tap seek,
  continuous play, the iOS Episode Buttons (`playerEpisodeButtonsEnabled`,
  default off; no tvOS toggle) and advanced playback controls
  (`playerAdvancedControlsEnabled`, default off, both platforms).
- `alwaysPlayInLandscape` (default on; "Always Play in Landscape" under
  Playback Behavior, iPhone only). While that cover is up, the player's
  hosting controller reports `.landscape` and the window scene requests the
  landscape side that matches the phone's physical orientation
  (`PlayerLandscapeOrientation`), including with Portrait Orientation Lock on.
  Turning the phone flips between landscape left and right. Off leaves rotation
  to the system while the cover is up. iPad and tvOS do not show the setting and
  do not force one.
- A plain iPhone's navigation UI is portrait only, whatever the setting says:
  `AppOrientationPolicy` returns `.portrait` from the app delegate unless the
  player cover has opened up its own mask. iPad and the Duo layout
  (`DuskDuoDisplay.isActive`) keep rotating, so Info-iOS.plist still lists
  landscape for iPhone. On the Duo, closing the player restores the orientation
  from before it opened.
- Closing the cover on a plain iPhone rotates first. UIKit holds a rotation
  requested during a dismissal until the transition ends, which would show Home
  in landscape for about half a second. `MainTabView` therefore keeps the cover
  up for the 350 ms rotation after `showPlayer` turns false
  (`PlayerCoverCloseRotation`), with no wait if the interface is already
  portrait. Every close path goes through `showPlayer`. The photo viewer is not
  a player, so it stays portrait on a plain iPhone.
  The preference default is `PlayerLandscapePreferenceTests`. A silent
  simulator check (no playback) is `PlayerLandscapeOrientationTests`.
- iPhone Duo: the player cover disables the vertical bar
  (`playerHorizontalSystemBars()`, iOS 27.1+). With it on, the cover display's
  84 pt bar sat on the left in landscape and pushed the HUD off the centered
  video; disabled, the reserved strip moves to the top (82 pt) and the HUD is
  symmetric. The launch argument `-alwaysPlayInLandscape NO` is read as a string
  and ignored (the preference reads `object(forKey:) as? Bool`); use
  `-alwaysPlayInLandscape '<false/>'`.
- New installs default intro auto-skip to always except episode 1 of each
  season; existing stored intro-skip preferences are preserved.
- `forceAVPlayer` and `forceVLCKit` are mutually exclusive in their setters.
- `spatialAudioRemuxEnabled` (default on; "Dolby Atmos" on tvOS, "Dolby Atmos &
  Spatial Audio" on iOS, under Playback Advanced) gates the Atmos remux.
  `hdrVideoRemuxEnabled` (default on; "HDR & Dolby Vision" on both) gates
  the HDR remux and profile 8 Dolby Vision signaling. Either forced engine
  also disables both. `dolbyVision7ConversionEnabled` (default on; "Dolby
  Vision 7 → 8.1" on both, disabled while HDR is off) gates the on-device
  profile 7 conversion.
- `transcodesWhenPlaybackStutters` (default on; "Transcode When Playback
  Stutters" under Playback Advanced on every platform) gates the stutter
  transcode fallback.
- Settings UI is split by platform; shared labels/options live in
  `SettingsSupport`.
- Adding a playback preference usually requires edits in `UserPreferences`,
  both settings views, and the consumer in `PlaybackCoordinator` or
  `PlayerViewModel`.

## Where to Edit
- Engine choice: `Playback/StreamResolver.swift`.
- Engine contract: `Playback/PlaybackEngine.swift`, both engines,
  `PlayerViewModel`.
- External subtitles: `MediaService+Subtitles.swift`, `attachExternalSubtitle` in
  `VLCKitEngine`, `attachExternalSubtitlesIfNeeded`/`mergeSubtitleMetadata` in
  `PlayerViewModel+TrackSelection`, and
  `refreshSubtitleStreamsAfterDownload`/`switchToVLCKitForExternalSubtitle` in
  `PlaybackCoordinator+Session.swift`.
- Subtitle size and style: `SubtitleFontSize` + `PlaybackSubtitleStyle` in
  `Playback/PlaybackEngine.swift`, `Playback/SystemCaptionStyle.swift`,
  `Playback/DuskVLCTextRenderer.*`, `applySubtitleFontSize` in both engines,
  `UserPreferences.subtitleFontSize`, both settings views, and
  `PlayerViewModel.selectSubtitleFontSize` with the pickers in
  `PlayerControlsSharedViews`/`PlayerView`.
- VLCKit CJK subtitle fallback: `Playback/DuskVLCFontFallback.*` and
  `Resources/Fonts/NotoSansCJK-Regular.ttc` (see "Subtitle character sets,
  fonts, and direction").
- Video enhancement: `Playback/VideoEnhancement*.swift`,
  `Playback/VideoEnhancementShaders.metal`, and
  `Playback/DuskVLCRawVideoOutput.*`.
- Concrete playback: `AVPlayerEngine.swift`, `VLCKitEngine.swift`, and the
  platform `VLCKitRenderer*.swift` files.
- Plex playback calls: `MediaService+Streams.swift` (routes) over
  `Providers/Plex/PlexPlayback.swift` (URLs, decisions, query items) and
  `MediaService+WatchState.swift` (reports, watched; routed to
  `Providers/Plex/PlexUserData.swift`); metadata shape/fetching:
  `MediaService+Library.swift` and `MediaDetails.swift`.
- Dolby Atmos / spatial audio, HDR and Dolby Vision remux: eligibility in
  `StreamResolver` (`spatialAudioRemuxBlocker`, `hdrVideoRemuxBlocker`,
  `dolbyVisionRemuxBlocker`), Plex request in `PlexPlayback.swift`,
  session logic in `PlaybackCoordinator+SpatialAudio.swift`, Atmos and Dolby
  Vision init-segment/playlist fixes in `Playback/RemuxHLSLoader.swift`
  (tests: `DuskTests/HDRVideoRemuxTests.swift`); segment keyframe repair in
  `Playback/RemuxKeyframeTimestampRepair.swift` + `RemuxSegmentRelay.swift`
  (tests: `DuskTests/RemuxKeyframeTimestampRepairTests.swift`,
  `RemuxSegmentRelayTests.swift`).
- Dolby Vision 7 → 8.1: gate in `remuxDolbyVision7Conversion`
  (`PlaybackCoordinator+SpatialAudio.swift`) and
  `StreamResolver.dolbyVision7ConversionTarget`, retry branch in
  `performDirectPlayServerStreamFallback`, proxy lifecycle in
  `AVPlayerEngine`, proxy/fMP4/playlist rewriting in
  `Playback/DolbyVision7/`, RPU conversion in `Native/DuskDovi` (Rust,
  libdovi) behind `DoviBridge.swift` (tests:
  `DuskTests/DolbyVision7*Tests.swift`, `DuskTests/DoviBridgeTests.swift`).
  The proxy tests that accept loopback connections skip on the iOS Simulator,
  where the simulator resets them, and run on device.
- Session orchestration: `PlaybackCoordinator+Session.swift`; timeline:
  `PlaybackCoordinator+Timeline.swift`; Up Next: `PlaybackCoordinator+UpNext.swift`.
- Cinema pre-rolls: `MediaService+PlayQueue.swift`, `PlaybackCoordinator+Prerolls.swift`,
  `PlayerPrerollView.swift`, gate in `startPlaybackSession`.
- Display mode matching (tvOS): `Features/Player/DisplayModeMatcher.swift`,
  applied and reset from `PlaybackCoordinator+Session.swift`.
- Player UI: `Features/Player/`; keep platform differences in platform overlays.
- Preferences: `UserPreferences.swift`, `SettingsSupport.swift`,
  `SettingsIOSView.swift`, and `SettingsTVView.swift`.

## Pitfalls
- Do not log raw playback URLs with tokens. Use sanitized URL strings.
- Do not stop the engine from `PlayerViewModel.cleanup()` before the
  coordinator snapshots the final timeline.
- Do not assume `details.media.first` is chosen; the coordinator may select
  another version or a specific `mediaID`.
- Do not assume media parts have streams; tolerate empty stream arrays.
- Do not treat forced engine preferences as proof of playability.
- Do not duplicate track metadata logic in views; merge Plex stream metadata in
  `PlayerViewModel+TrackSelection`.
- Do not make views call Plex APIs directly.
- Source-file changes under `Dusk/Sources` require `xcodegen generate`; this
  doc-only file does not.

## Safe-Change Checklist
- Identify whether the change belongs to Plex service, resolver, engine,
  coordinator, view model, overlay, settings, or downloads/offline sync.
- Preserve `PlaybackEngine` unless the contract must change; then update both
  engines and call sites together.
- Keep AVPlayer/VLCKit user-visible state aligned, but keep renderer and
  recovery details engine-specific.
- Verify timeline finalization still reports stopped state and still scrobbles
  only once after 90 percent progress.
- Check local-download behavior when touching resume, timeline, scrobble, or Up Next.
- Check both iOS and tvOS presentation paths for control or settings changes.
- For code changes, run the repo's compile-only `xcodebuild` command from
  `AGENTS.md`. Do not run tests or launch the app unless explicitly asked.
