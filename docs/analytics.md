# Analytics

Dusk reports a short, fixed list of anonymous events to the **self-hosted Rybbit
instance at `stats.marvinvr.ch`** — the same instance getdusk.app already uses,
under a separate Rybbit "site" so app and web numbers never mix.

It exists to answer two classes of question — *does this feature actually work
for anyone?* and *what failed on a tester's device?* — and nothing else.

The published privacy policy at getdusk.app/privacy describes this behaviour to
users. Anything in this document that changes needs the policy changed with it.

## Rules

These are not style preferences. Each one is load-bearing for a claim the
privacy policy makes:

- **Closed vocabulary.** Only `AnalyticsEventName` cases can be reported.
  `AnalyticsEvent` cannot be constructed from a free-form string, so the set of
  things Dusk *can* say is reviewable in one file.
- **Nothing server-derived, ever.** No titles, ratings keys, library names, server
  identifiers, search terms, playback positions, or download state. This is the
  rule most likely to be broken by accident when adding an event. The single
  carve-out is the technical profile on error reports (container, codecs, HDR
  format, resolution bucket, media server `major.minor.patch`, connection
  candidate classes such as `lan_https`, Plex's numeric decision code for a failed
  download conversion, and on `dropped_frames` /
  `playback_stall_recovery` / `picture_cadence` / `decoder_failed` · `videotoolbox` the playback
  position in whole minutes, and only
  from debug and TestFlight builds), and it
  only passes through allowlists — see
  [Error reports](#error-reports).
- **Errors carry codes, never messages.** An error is reduced to its domain and
  code (plus its underlying error's), or an HTTP status. `localizedDescription`, `userInfo`,
  libvlc messages, AVPlayer error-log comments and URIs are never read for
  reporting: they carry URLs, hostnames, tokens and file names.
- **Errors are rate limited.** In memory only (no disk): the same error at most
  once per 10 minutes, and at most 20 errors per hour in total.
- **No retry, no queue, no disk buffer.** A failed send is dropped. A persistent
  outbox would gradually become a device history on disk.
- **Nothing is ever shown to the user.** No error state, no spinner, no toast,
  no log. A failure to report is invisible by design.
- **Debug builds report nothing**, so development never pollutes counters.
- **Opt-out is real.** With the Settings toggle off, nothing is sent at all, and
  the install identifier is deleted.

## Where things live

```text
Dusk/Sources/Analytics/
  AnalyticsEvent.swift        Event vocabulary, pageview/path mapping, property values
  AnalyticsErrorReport.swift  Error vocabulary, sanitizer/allowlists, rate limiter,
                              dropped-frame threshold, ErrorReporter (the global door)
  AnalyticsClient.swift       Install identifier, daily gating, Rybbit payload, transport
```

`AnalyticsClient` is constructed in `DuskApp.init` and injected into the
environment. Views read it as an **optional** environment value
(`@Environment(AnalyticsClient.self) private var analytics: AnalyticsClient?`)
so a view rendered without it in scope silently skips reporting instead of
trapping. Keep it optional at every view call site.

`SupporterStore` takes it as an optional initializer dependency, because
purchase outcomes are known there rather than in the view.

Error reports come from code with no environment (engines, the coordinator,
`DownloadManager`, `ServerPool`), so they go through `ErrorReporter`, a
`@MainActor` static door that `DuskApp.init` points at the client. It also
holds `playbackProfile`, a closure into
`PlaybackCoordinator.errorReportingProfile`, read when a playback report is
made so engines never need to know what is playing.

## The Rybbit wire format

`POST https://stats.marvinvr.ch/api/track`, site `e76b9d7b1558`. Traps worth
knowing, all of them things Rybbit does differently from a normal JSON API:

- **`properties` is a JSON-encoded *string*, not an object.** Nesting is not
  supported, values may only be strings or numbers (no booleans — hence
  `AnalyticsValue` has no bool case), and the whole bag is capped at 2 KB.
- **Event names cap at 256 characters.**
- **`user_id` is supplied by us.** Left unset, Rybbit derives identity by
  hashing IP + User-Agent; passing our own random install identifier means it
  never has to. `app_version`, `platform` and `language` ride along as
  properties on every event.
- **`user_agent` is sent explicitly** (`Dusk/1.6.0 (iOS 18.0)`) rather than
  letting URLSession's CFNetwork default through, which reads as neither a
  browser nor a known client.
- **An API key is optional.** Rybbit accepts events from any origin without one.
  `Configuration.apiKey` exists for the case where bot detection starts eating
  events — generate one in the Rybbit site's Settings → API Key and it is sent
  as `Authorization: Bearer`.

Rybbit uses the request IP transiently to resolve country/region and does not
store the raw address. That coarse geolocation is the one thing the app reports
without meaning to, and the privacy policy says so.

## Events

`app_opened` is sent as a **pageview** so Rybbit's built-in users, sessions,
retention and countries dashboards are driven by it. Everything else is a
**custom event**. Paths are synthetic — the app has no URLs.

| Event | Type | Path | Properties |
|---|---|---|---|
| `app_opened` | pageview | `/app` | `provider` (while signed in) |
| `supporter_prompt_triggered` | custom | `/supporter` | `milestone` |
| `supporter_sheet_shown` | custom | `/supporter` | `source`, `milestone` |
| `supporter_dismissed` | custom | `/supporter` | `control`, `source` |
| `supporter_purchase_tapped` | custom | `/supporter` | `product`, `source` |
| `supporter_purchase_completed` | custom | `/supporter` | `product` |
| `supporter_purchase_cancelled` | custom | `/supporter` | `product` |
| `supporter_purchase_failed` | custom | `/supporter` | `product` |
| `supporter_restore_tapped` | custom | `/supporter` | `source` |
| `supporter_manage_subscription_tapped` | custom | `/supporter` | `source` |
| `supporter_link_tapped` | custom | `/supporter` | `link`, `source` |
| `supporter_products_unavailable` | custom | `/supporter` | `source` |
| `supporter_products_retry_tapped` | custom | `/supporter` | `source` |
| `supporter_icon_picker_opened` | custom | `/supporter/icons` | — |
| `supporter_icon_applied` | custom | `/supporter/icons` | `icon` |

Every event also carries `app_version`, `platform` (`ios`/`ipados`/`tvos`) and
`language`.

`provider` (`AnalyticsProvider`: `plex`, `jellyfin`, `both`) is the one
closed, server-derived value outside error reports (docs/jellyfin/04 §18). It
says which kind of media server the install uses, never which server. The
mapping from the signed-in accounts lives in `Providers/MediaService+AnalyticsProvider.swift`;
`DuskApp` hands it to `AnalyticsClient.provider` and `ErrorReporter`. The
published privacy policy (website repo) still says "Plex" and needs the
matching "your media server" edit. Descriptions live as doc comments on the `AnalyticsEventName` cases.

### The two questions this set was built to answer

1. **Is the supporter prompt reaching anyone?** `supporter_prompt_triggered` vs
   `supporter_sheet_shown` with `source=prompt`. A gap means the schedule is
   burning prompts without the sheet ever appearing.
2. **Can people actually buy?** `supporter_products_unavailable` against
   `supporter_sheet_shown`. A steady stream means the App Store products are
   not resolving in production — which local Xcode runs cannot catch, because
   both schemes attach `Dusk/Support/Dusk.storekit` and serve products from that
   file instead of App Store Connect.

Conversion is `App Store Connect units ÷ supporter_sheet_shown`. Revenue itself
is never reported; ASC is the source of truth for that.

## Error reports

Sent as Rybbit **`error`** events (its Errors view groups them by name and
`message`), only when the toggle is on and only in release builds. The event
name is an `AnalyticsErrorCategory`; the path is `/player`, `/downloads`,
`/sign-in` or `/connection`.

| Category | Reported from | `reason` |
|---|---|---|
| `playback_start_failed` | `runPlaybackAttempt`, once when every server failed | `remote_refused`, `all_candidates_failed` |
| `playback_engine_failed` | AVPlayer item `.failed` / `failLoad`; VLCKit `.error` / `failLoad` | `item_failed`, `load_failed`, `engine_error` |
| `playback_stream_error` | AVPlayer error-log entry (`observeItemLogs`, ef49e42), sent once its `outcome` is known (`enqueueStreamErrorReport`) | — |
| `playback_stalled` | AVPlayer `playbackStalled` while playing | — |
| `playback_stall_recovery` | `PlayerViewModel` 12 s no-progress reload | — (`count` = attempt, `position_min`) |
| `decoder_failed` | VLCKit TrueHD decoder; AVPlayer DV7 → 8.1 conversion; libvlc's VideoToolbox decoder gave up mid-play (`VLCHardwareDecoderRecovery`, the engine reopens in place) | `truehd`, `dv7_conversion`, `videotoolbox` (`count` = failures on the item, `position_min`) |
| `dropped_frames` | AVPlayer access log; VLCKit `lostPictures`; VLCKit video watchdog re-seek (`VLCVideoDegradationWatchdog`) | — (`count` = dropped, `position_min`); watchdog: `late_frames_reseek` (`count` = dropped in its 10 s window), `late_frames_reseek_repeat` (a later firing on the same item), `frozen_picture_reseek` |
| `picture_cadence` | VLCKit presentation (`VideoPresentationCadence.swift`): the Metal path's presented frames went off cadence and `VideoCadenceRecoveryMonitor` re-seeked in place; the vsync pacer slipped one refresh | `cadence_reseek`, `cadence_reseek_repeat`, `paced_cadence_reseek` (pacing was on; now off for the item) (`count` = off-cadence frames in the 6 s window, `cadence`); `pacer_slip` (TestFlight/debug only, `count` = slips on the item); all with `surface`, `refresh_hz`, `position_min` |
| `engine_fallback` | `performDirectPlayServerStreamFallback` rungs, remote-refusal retry | `av1_server_stream`, `dv7_conversion_retry`, `lossless_audio_refused`, `hdr_remux_recovery`, `remux_to_direct_play`, `media_playlist`, `direct_play_to_server_stream`, `remote_refusal_to_local`, `interlaced_stutter_transcode`, `interlaced_thermal_transcode`, `decoder_stutter_transcode` (a stuttering VLCKit direct play moved to a server transcode, `performStutterTranscodeFallback`; the report carries the stuttering engine's `decoder`, `thermal`, `lost_1m`) |
| `engine_fallback_failed` | the ladder's last rung failed, or the server could not deliver a stutter transcode | `server_stream_unavailable`, `server_stream_request_failed`, the three stutter transcode reasons |
| `transcode_failed` | quality switch, AirPlay HLS, start-time server stream; Jellyfin `PlaybackInfo` with an error code (`JellyfinPlayback`) | `quality_switch`, `airplay`, `server_stream_request_failed`, `playback_info` |
| `download_failed` | `DownloadManager` failure states | `prepare`, `transfer`, `finalize`, `validate` |
| `sign_in_failed` | `SignInPlexFlowView`; `SignInJellyfinFlowView` (not for a malformed address or a wrong password) | `pin_request`, `timeout`; `jf_signin`, `jf_quick_connect` |
| `connection_failed` | `ServerPool.commit` via `ConnectionReport.errorReport` | `unreachable`, `unauthorized` (`count` = candidates) |

Properties — the complete list:

| Property | Values |
|---|---|
| `message` | Required by Rybbit. Built only from the fields below, e.g. `item_failed · AVFoundationErrorDomain -11800 · ← NSOSStatusErrorDomain -12938` |
| `reason` | From the table above |
| `kind` | `AnalyticsErrorKind`: the `PlaybackError` case (`unsupported_format`, `source_unavailable`, `network`, `server_unreachable`, `unauthorized`, `unknown`); an `unknown` case is refined from the cause when it says more — the failing path's own kind (`drm`, `dv7_conversion`, `channel_unresponsive`, `catch_up`, `resume_failed`), the HTTP status (`http_4xx`, `http_5xx`, `http_other`), or a well-known URL/AVFoundation code (`timeout`, `tls`, `transport_policy`, `invalid_response`, `decode`, `unsupported_media`, `media_services_reset`); connection probes add `redirect`, `wrong_server`; `local_network_denied` when a LAN server failed because Dusk has no Local Network access (`LocalNetworkAccess`: the request's path said so, or `LocalNetworkGate` found access denied), on `sign_in_failed` and `connection_failed`, keeping the transport domain/code; Jellyfin sign-in reports send the `JellyfinSignInFlow.Failure` case (`unreachable`, `not_jellyfin`, `user_unavailable`, `wrong_password`, …) with the transport error's domain/code or `http_status` alongside; `download_failed` sends the `DownloadManagerError` case, without domain/code: `insufficient_storage`, `wrong_content_type`, `empty_file`, `incomplete_file`, `unexpected_payload`, or `http_4xx` / `http_5xx` / `http_other` with `http_status` for a bad status (never the content type or sizes); a converted download that failed while the server prepared it (`prepare`) sends the `DownloadPreparationError` case the same way: `server_too_old` (Plex before 1.41.9, no download queue), `conversion_failed` (Plex reported the job as failed, with `decision_code` when it gave one), `wrong_output` (Plex's copy is not H.264/AAC MKV), `conversion_unavailable` (Jellyfin refuses to convert the item), `conversion_expired`, `wrong_profile`, `invalid_response` (never the server's text) |
| `domain`, `code`, `underlying_domain`, `underlying_code` | `NSError` domain and code. A domain passes only if it is a known framework domain or an identifier ending in `Error`/`ErrorDomain`; anything else (a host name, a path) becomes `other`. Failing paths hand these over as an `AnalyticsErrorCause` next to the `PlaybackError` (whose own text is never read): `failLoad(_:cause:)` in both engines, `PlaybackError.validateDirectPlay` |
| `http_status` | The HTTP status of a direct-play validation, connection probe, Jellyfin request or finished download transfer that answered non-2xx |
| `decision_code` | `download_failed` · `conversion_failed` only: Plex's `transcodeDecisionCode`, else `generalDecisionCode`, from the failed queue item (e.g. `4005`). Success codes (1000, 1001) and anything but four digits are left out. Part of the signature |
| `outcome` | `playback_stream_error` only, `AnalyticsStreamOutcome`: 10 s after the entry `recovered` (time moved ≥ 1 s), `stalled` (wants to play, time stuck), `paused`; sooner `fatal` (item/load failed) or `ended` (item replaced or stopped first: a fallback rung, the next item, the viewer left). Entries within one window share the check; part of the signature |
| `server_version` | `major.minor.patch` of the media server (Plex `productVersion` `1.43.0.10162-abc`, Jellyfin `10.11.2`; build number and hash dropped, anything else `other`): the playing server on playback categories, the probed server on `connection_failed`, the download's server on `download_failed` · `prepare` when the cause is a `DownloadPreparationError` |
| `provider` | `plex`, `jellyfin`: the playing server's provider on playback categories; else the install's signed-in accounts, `both` when accounts of both kinds are |
| `tried`, `failed` | `connection_failed` only: sorted distinct candidate classes, `<lan\|tailscale\|remote\|relay>[_plex_direct]_<http\|https>`, e.g. `lan_plex_direct_https,relay_https`. Domain/code or `http_status` (or `kind`) on this category describe the best-ranked failed candidate |
| `target_private` | `sign_in_failed` only: `true` when the server address is a LAN one that needs Local Network access (`LocalNetworkAccess.requiresPermission`: private, link-local, `.local`, single-label), else `false` (always for Plex's plex.tv PIN). Never the address |
| `count` | Bucketed (exact to 10, then tens, hundreds, thousands) |
| `position_min` | `dropped_frames`, `playback_stall_recovery`, `picture_cadence` and `decoder_failed` · `videotoolbox`: playback position in whole minutes (capped at 600), to see whether they cluster in time. Not part of the signature. Sent only when `BuildChannel.isTestFlight` (debug and TestFlight); App Store builds omit it |
| `surface`, `refresh_hz`, `cadence` | `picture_cadence` (`surface` is also on every VLCKit playback report, see the diagnostics row below): `metal` / `native` (libvlc's own view, while a subtitle is drawn); the panel refresh in whole Hz from the display link (24, 25, 30, 48, 50, 60, 100, 120, else omitted); `straddle` / `unpresented` / `irregular` |
| `engine` | `avplayer`, `vlckit` |
| `delivery` | `direct_play`, `download`, `transcode`, `server_stream`, `remux`, `airplay`, `live_tv` |
| `network` | `file`, `lan`, `remote` |
| `container`, `video_codec`, `audio_codec` | Allowlisted tokens (`mkv`, `hevc`, `eac3`, …), otherwise `other` |
| `hdr` | `sdr`, `hdr10`, `hlg`, `hdr`, `dv<profile>[.<compat>]` |
| `resolution` | `sd`, `720p`, `1080p`, `1440p`, `4k`, `8k` from the height |
| `decoder`, `vt_failures`, `thermal`, `surface`, `scan`, `fps`, `open_min`, `lost_1m` | The playing engine's own state on every playback report (`AnalyticsPlaybackDiagnostics`, from `PlaybackEngine.errorReportingDiagnostics`), so a degrading picture names its cause. `decoder`: libvlc's video decoder module (`videotoolbox`, `avcodec`, …, else `other`). `vt_failures`: mid-play VideoToolbox give-ups on the item, bucketed, only when > 0. `thermal`: `nominal`, `fair`, `serious`, `critical`. `surface`: `metal` (Dusk's renderer) or `native` (libvlc's view). `scan`: `interlaced` once libvlc saw interlaced pictures on the item, else `progressive`. `fps`: a standard rate (`23.976`, `25`, `59.94`) or a whole number. `open_min`: whole minutes since the item was opened (wall clock, capped at 600; not the position, so sent by every build). `lost_1m`: pictures libvlc lost in the last minute (`LostFrameWindow`), bucketed. `thermal` and `fps` come from both engines, the rest from VLCKit only. Not part of the signature |
| `app_version`, `platform`, `os_version`, `device_model` | e.g. `1.8.0`, `tvos`, `27.0`, `AppleTV14,1` (hardware model identifier, not a device identifier) |

Media fields and the server version are attached to playback categories only
(captured when the error happens, so a stream outcome sent later keeps them).
Rate-limit signatures leave media, server version and connection classes out, so a loop on one file collapses to one report, and the hourly
cap stops a loop that varies its code.

Dropped frames count when at least 120 frames were lost **and** at least 5 %
of what should have shown; AVPlayer has no displayed-frame count, so its share
is estimated from `durationWatched` at 24 fps. One report per item.

To add an error: a case on `AnalyticsErrorCategory` (or a reason on
`AnalyticsErrorReason`), a call to `ErrorReporter.report`, a row above, and a
check that you passed an `Error` or nothing — never a string.

## Adding an event

1. Add a case to `AnalyticsEventName` with a doc comment explaining it, and give
   it a `path` if `/supporter` is wrong for it.
2. Report it with `analytics?.record(AnalyticsEvent(.case, [...]))`.
3. Check it against the rules above — particularly "nothing server-derived".
4. If it reports something the privacy policy does not already cover, update the
   policy and `product-and-scope.md` in the same change.

## Verification

Reporting is compiled out of debug builds, so a simulator run proves only that
the call sites compile. `AnalyticsErrorReportTests` covers the sanitizer, the
Rybbit error schema (`message` string, flat values, ≤ 4 KB) and the rate limit. To see real traffic, build for Release, or temporarily
flip `isActive` and watch the Rybbit live view for site `e76b9d7b1558`.
