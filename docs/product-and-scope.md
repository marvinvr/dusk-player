# Product And Scope

This is the long-lived product context for Dusk. Keep implementation details in
the focused topic docs and keep this file to intent, constraints, and non-goals.

## Product Shape

Dusk is a native Swift/SwiftUI Plex client for Apple platforms. It is built for
people who run their own Plex servers and want a focused client for browsing and
playing their libraries without promoted content or extra service layers.

This is a personal/small-audience project. Favor straightforward, maintainable
code over enterprise abstractions, broad plugin systems, or premature provider
boundaries.

## Core Principles

- Plex is the source of truth for metadata, watch state, library contents, and
  server identity.
- Persistence is limited to auth tokens, user preferences, explicit
  downloads/offline state, and caches that are documented in the relevant topic
  doc. Cross-device settings that Plex itself models (library order) are stored
  in the Plex account, not in a Dusk-private sync store.
- Playback starts direct when using Plex-hosted media. Manual transcoding is a
  per-session player Quality action only; no stored quality setting may start
  video transcoding automatically. An explicitly selected AirPlay route may use
  Plex HLS to satisfy the receiver's format constraints; this is an output-route
  requirement, not a persisted playback-quality default.
- SwiftUI UI should be shared where practical and platform-aware where needed.
- Plex-specific service code is acceptable. Do not introduce generic provider
  abstractions until a second backend is actually being implemented.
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

- Plex sign-in, server discovery, and server switching.
- Home hubs, library browsing, genre filtering, search, and detail screens.
- Plex Live TV discovery, program guide browsing, and time-shifted playback.
- Hybrid playback through AVPlayer and VLCKit.
- Subtitle and audio track selection.
- Manual player Quality selection for Plex transcoding.
- Timeline reporting, scrobble/unscrobble, resume, skip intro/credits,
  continuous playback, and passout protection.
- Offline downloads and delayed watch-state sync.
- Native AirPlay from iPhone/iPad to AirPlay-enabled receivers, with Dusk
  retaining playback control, Plex timeline reporting, and continuous playback.
- SharePlay watch-together sessions on iPhone, iPad, and Apple TV for Plex
  library video, with per-participant local streaming and synchronized transport.
- Plex video playlists (1.8): a Playlists destination, play/resume/shuffle with
  play-through and Up Next, Add to Playlist everywhere, remove/reorder (iOS),
  rename/delete; smart playlists are play/shuffle/delete only. Videos libraries,
  their folders and collections play through their list the same way.
  Later: Download Playlist and offline playlists, an in-player queue view,
  tvOS reorder, photo playlists, a Home row, repeat.

Future ideas such as Jellyfin, DVR scheduling, or
broader provider abstractions are not current architecture
requirements. Do not shape today's code around them without an explicit task.

## Dependency And Licensing Decisions

- VLCKit is fetched as ignored dynamic xcframeworks under `Frameworks/` and
  linked dynamically for LGPL compliance; only its license/version are tracked.
- XcodeGen owns the generated Xcode project; edit `project.yml`, then regenerate
  when project structure changes.
- Image loading uses the app's Plex-aware image pipeline and URL caching rather
  than a third-party image dependency.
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
APIs, selected Plex servers, artwork and media URLs derived from Plex,
explicitly initiated Apple Group Activities sessions (which share only the
selected item's server-scoped identity and display metadata with participants),
explicitly opted-in Trakt authentication and finished-item history sync (see
`trakt.md`), and explicitly requested external links such as project/license pages.

Do not log raw token-bearing URLs. Playback and image URLs often include
`X-Plex-Token` because AVPlayer and VLCKit load media directly.
