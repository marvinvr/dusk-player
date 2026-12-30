# Product And Scope

This is the long-lived product context for Dusk. Keep implementation details in
the focused topic docs and keep this file to intent, constraints, and non-goals.

## Product Shape

Dusk is a native Swift/SwiftUI Plex and Jellyfin client for Apple platforms. It
is built for people who run their own Plex or Jellyfin servers and want a
focused client for browsing and playing their libraries without promoted content or extra service layers.

This is a personal/small-audience project. Favor straightforward, maintainable
code over enterprise abstractions, broad plugin systems, or premature provider
boundaries.

## Core Principles

- The media server (Plex or Jellyfin) is the source of truth for metadata, watch
  state, library contents, and server identity.
- Persistence is limited to auth tokens, user preferences, explicit
  downloads/offline state, and caches that are documented in the relevant topic
  doc. Cross-device settings that the server itself models (library order) are
  stored in the Plex account or the Jellyfin user, not in a Dusk-private sync
  store.
- Playback starts direct when using server-hosted media. Manual transcoding is a
  player Quality action; there is no quality setting. The last choice caps new
  playbacks on the device for 24 hours, then they start direct again. An explicitly selected AirPlay route may use
  Plex HLS to satisfy the receiver's format constraints; this is an output-route
  requirement, not a persisted playback-quality default.
- SwiftUI UI should be shared where practical and platform-aware where needed.
- Provider-specific code lives in that provider's facets under `Providers/`;
  code outside `Providers/` and the sign-in flow never names a provider type
  (`data-layer.md` → Provider Layering).
- Dependencies should stay minimal. VLCKit is vendored manually; system
  frameworks and URLSession are preferred elsewhere.

## Platform Targets

`project.yml` is authoritative for build targets and deployment versions:

- `Dusk`: iOS/iPadOS app target, currently iOS 18.0 minimum.
- `Dusk-tvOS`: tvOS app target, currently tvOS 26.0 minimum.

- `Dusk-macOS`: native macOS app target. See `macos.md` for platform-specific
  behavior, dependencies and build verification.

## Feature Scope

Current product pillars:

- Plex and Jellyfin sign-in, server discovery, and server switching.
- Home hubs, library browsing, genre filtering, search, and detail screens.
- Plex and Jellyfin Live TV discovery and program guide browsing; Plex
  time-shifted playback.
- Hybrid playback through AVPlayer and VLCKit.
- Subtitle and audio track selection.
- Manual player Quality selection for Plex transcoding.
- Timeline reporting, scrobble/unscrobble, resume, skip intro/credits,
  continuous playback, and passout protection.
- Offline downloads and delayed watch-state sync.
- Native AirPlay from iPhone/iPad to AirPlay-enabled receivers, with Dusk
  retaining playback control, Plex timeline reporting, and continuous playback.
- SharePlay watch-together sessions on iPhone, iPad, and Apple TV for Plex and
  Jellyfin library video, with per-participant local streaming and synchronized
  transport.
- Plex and Jellyfin video playlists (Plex 1.8, Jellyfin 2.0): a Playlists
  destination, play/resume/shuffle with play-through and Up Next, Add to
  Playlist everywhere, remove/reorder (iOS), rename/delete; smart playlists are play/shuffle/delete only. Videos libraries,
  their folders and collections play through their list the same way.
  Later: Download Playlist and offline playlists, an in-player queue view,
  tvOS reorder, photo playlists, a Home row, repeat.

Jellyfin support landed in 2.0, visible to everyone (no launch flag). Future
ideas such as DVR scheduling or broader provider abstractions are not current
architecture requirements. Do not shape today's code around them without an
explicit task.

## Dependency And Licensing Decisions

- VLCKit is fetched as ignored dynamic xcframeworks under `Frameworks/` and
  linked dynamically for LGPL compliance; only its license/version are tracked.
- XcodeGen owns the generated Xcode project; edit `project.yml`, then regenerate
  when project structure changes.
- Image loading uses the app's provider-aware image pipeline and URL caching
  rather than a third-party image dependency.
- Networking uses async/await and URLSession. Avoid Combine unless wrapping
  callback-driven APIs such as player engines.

## Privacy And Network Boundaries

Dusk must never track users. No advertising identifiers, no third-party
analytics or crash-reporting SDKs, no profiles, and nothing shared with anyone.

The one exception is the anonymous event reporting described in `analytics.md`,
sent to our own self-hosted Rybbit instance. It is opt-out in Settings and bound
by hard rules: a closed event and error vocabulary, no Plex-derived data beyond
the allowlisted technical profile on error reports (codec, container, HDR
format, resolution bucket, Plex server version, connection type classes, and
the whole-minute playback position on dropped-frame and stall reports),
error codes but never error messages, an
app-generated random identifier rather than anything device- or account-derived,
and no retry queue on device. Those rules are what keep the published privacy
policy accurate — treat a change that breaks one of them as a policy change, not
a code change.

Beyond that endpoint, network traffic should be limited to Plex account/server
APIs, selected Plex and Jellyfin servers, artwork and media URLs derived from
them, explicitly initiated Apple Group Activities sessions (which share only the
selected item's server-scoped identity and display metadata with participants),
explicitly opted-in Trakt authentication and finished-item history sync (see
`trakt.md`), and explicitly requested external links such as project/license pages.

Do not log raw token-bearing URLs. Playback and image URLs often include
`X-Plex-Token` because AVPlayer and VLCKit load media directly.
