# Dusk Engine: one playback engine for every file

Specification of the target picture. Docs only: no app code exists for this
yet, and nothing here changes how Dusk plays today (`docs/playback.md`
describes that).

Decided by Marvin on 2026-12-12: Dusk gets its own playback engine for all
media (Plex, Jellyfin, downloads, plain IPTV). It replaces VLCKit entirely and
AVPlayer almost entirely. Three players side by side is not an end state.

Inputs: `~/dusk-qa/audio-infuse-vs-dusk/report.md` (how Infuse is built, what
FFmpeg Dusk already ships), `docs/playback.md`, `docs/iptv.md`,
`docs/jellyfin/04-architecture.md` and the current engine code. The report
recommended against a new engine and weighed a hybrid; that recommendation is
superseded by the decision above, and the hybrid stays rejected. Only its
measurements are used here.

How to read it:

- A line starting with **Decision:** is settled. There is one target, no
  alternatives to choose from.
- Platform behaviour is marked **verified** (measured, read in the SDK headers
  or in a primary source), **likely** (follows from verified facts) or
  **unverified** (nobody has seen it on a device). Unverified points that can
  change the design are collected in §16.

## 1. Scope

**Decision: one engine, working name `DuskEngine`, plays every stream Dusk can
reach as bytes:** library files from Plex and Jellyfin by direct play,
completed downloads, server transcodes, Plex Live TV, and unencrypted IPTV. It
runs on iOS, iPadOS, tvOS and macOS from the same code.

**Decision: `AVPlayerEngine` stays for exactly two cases.**

| Case | Why it stays on AVPlayer |
| --- | --- |
| FairPlay streams (F1 live through the IPTV relay) | Marvin's decision. Protected samples have to be decoded by the system, and `DuskEngine` decodes frames itself (§6.1), so FairPlay would need a second video path inside the engine. The SDK does allow a content key on a sample buffer (`AVSampleBufferAttachContentKey`, **verified** in the header); Dusk does not use that. AVPlayer plays these streams today and keeps doing so. |
| AirPlay video to an Apple TV or AirPlay TV | The sample-buffer renderers have no external-playback API (**verified** in the iOS and tvOS 27.2 SDK headers). AVPlayer is the only public way to hand video to a receiver. |

The second row widens Marvin's rule ("AVPlayer only for FairPlay"). It is not a
third player: it is the same shrunken `AVPlayerEngine` class, fed the same
server HLS stream AirPlay uses today. The only other way to honour the rule to
the letter is to remove AirPlay video. That is a product call (§16.3).

VLCKit, its frameworks, its patches and its build scripts are removed.

Out of scope, and staying out:

- Rendering Atmos or DTS:X objects from TrueHD or DTS (the existing rule in
  `docs/playback.md` → "Dolby TrueHD decoding" stands).
- Bitstream passthrough of TrueHD or DTS-HD. tvOS has no such output path
  (**verified**, Firecore and Plex staff statements in the report).
- Any DRM other than FairPlay. Widevine and PlayReady stay refused.
- The Dolby Vision 7 enhancement layer (FEL). Profile 7 plays as 8.1.
- An on-device transcoder or local HTTP server for AirPlay.

## 2. What changes for the viewer

| Situation | Today | With `DuskEngine` |
| --- | --- | --- |
| HDR or Dolby Vision MKV with TrueHD / DTS-HD MA | Server remux; the server converts audio to FLAC, ALAC or E-AC-3 | Direct play; audio decoded on the device to multichannel PCM |
| 7.1 DTS-HD MA on Plex | Plex downmixes to 5.1, so Dusk falls back to E-AC-3 | Direct play, 7.1 PCM |
| HDR or DV with PGS, VobSub or styled ASS subtitles | Image subtitle replaced by a text one, or declined | Rendered on the device above the HDR picture |
| Dolby Vision 7 | Server remux through a loopback HLS proxy | Converted to 8.1 in the engine, per frame |
| Audio or subtitle track change on HDR | New server session, or refused | Instant, local |
| Audio offset on HDR / Dolby Vision | Not available | Available |
| SDR MKV (most of a library) | VLCKit: untagged 8-bit surface, unpaced presents, no Atmos | System presentation, tagged colour, Atmos from E-AC-3 |
| Sidecar subtitle on an MP4 | Restart on VLCKit | Mounted on the running title |
| Picture in Picture on an MKV | Reload into a support mode | Available at once |
| IPTV channel served as raw MPEG-TS | Fails unless rewritten to HLS | Plays |
| Remote playback of an HDR MKV | Server must remux every start and every far seek | Byte-range read of the file |

## 3. Architecture

### 3.1 Pipeline

```text
PlaybackSource (URL or file, headers, credential policy, start position, track choice)
      │
      ▼
ByteSource ─────────── file │ HTTP range reader + block cache │ HLS reader
      │  custom AVIO (read, seek)
      ▼
Demuxer ────────────── libavformat: Matroska, MP4/MOV, MPEG-TS/PS, AVI, …
      │  packets, tagged with a seek epoch
      ├──────────────► video packets ──► NAL layer (parameter sets, DV7 → 8.1 via DuskDovi)
      │                                   ├─► VideoToolbox session (hardware)
      │                                   └─► libavcodec / dav1d (software) ─► deinterlace
      │                                              │ CVPixelBuffer, presentation order
      │                                              ▼
      │                                   AVSampleBufferVideoRenderer (the display layer's)
      ├──────────────► audio packets ──┬─► AC-3 / E-AC-3: compressed, to Apple's decoder
      │                                └─► everything else: libavcodec ─► LPCM
      │                                              ▼
      │                                   AVSampleBufferAudioRenderer
      └──────────────► subtitle packets ─► text cues │ libass │ bitmap decoders
                                                     ▼
                                          subtitle overlay above the video layer

AVSampleBufferRenderSynchronizer: the only clock. Video and audio renderers are
attached to it; the subtitle overlay and `currentTime` read its timebase.
```

### 3.2 Code layout and threading

- `Dusk/Sources/Playback/Engine/`: `IO/`, `HLS/`, `Demux/`, `Video/`, `Audio/`,
  `Subtitles/`, `Clock/`, and `DuskEngine.swift`.
- `DuskEngine` is the `@MainActor @Observable` class that conforms to
  `PlaybackEngine`. It is a thin front: it owns no media work.
- The engine core runs off the main actor: one IO task per connection, one
  demux thread, one decode queue per active stream, and the renderers' own
  `requestMediaDataWhenReady` queues. The main actor receives published state
  only (position at 4 Hz, state changes, track lists, diagnostics).
- Every packet and frame carries a **seek epoch**. A seek, track change or
  reopen bumps the epoch; anything from an older epoch is dropped where it
  surfaces. This replaces the stale-update windows both current engines need.
- The core (IO, demux, decode, clock arithmetic) has no UIKit or AVKit
  dependency, so it runs headless in tests on macOS with null renderers (§14).
- FFmpeg and libass are called through one small Swift wrapper per library.
  No FFmpeg type appears outside `Engine/`.

### 3.3 Third-party code

**Decision: Dusk builds and ships its own FFmpeg and its own libass, as
dynamic frameworks, independent of VLCKit.** The FFmpeg 4.4.5 that today's
`dusk-vlckit` binary exports (**verified** with `nm` in the report) shows that
the demuxers and decoders needed already ship in Dusk, but it is VLCKit's
private build, it goes away with VLCKit, and it has no Matroska Dolby Vision
parser.

| Framework | Contents | Linking |
| --- | --- | --- |
| `DuskFFmpeg.xcframework` | libavformat, libavcodec, libavutil, libswresample, libswscale, libavfilter (deinterlacer only), dav1d | dynamic, embedded and signed |
| `DuskSubtitles.xcframework` | libass, FreeType, HarfBuzz, FriBidi | dynamic, embedded and signed |
| `DuskDovi.xcframework` | unchanged (`Native/DuskDovi`, libdovi) | static, as today |

Build configuration, licences and the source offer are in §15. Build scripts
live in `ci_scripts/` next to today's, pin the upstream release by checksum,
stamp each slice's `Info.plist`, and a post-build script checks the embedded
binary against the checked-in pin, as `verify_embedded_vlckit.sh` does for
VLCKit. Slices: iOS, iOS simulator, tvOS, tvOS simulator (arm64), macOS
(arm64 and x86_64).

## 4. Input: bytes and buffering

**Decision: every byte goes through Dusk's own IO. FFmpeg is built without
network protocols.** One place then applies `CredentialTransportPolicy`, the
source's headers, URL redaction in logs, App Transport Security and the
system's proxy and VPN settings. FFmpeg never sees a URL: it reads through a
custom `AVIOContext` whose callbacks call a `ByteSource`.

- `FileByteSource`: downloads and saved sidecars.
- `HTTPRangeByteSource`: one `URLSession` request with `Range: bytes=N-`, read
  sequentially into a block cache. A read inside the cache costs nothing. A
  seek outside it cancels the request and opens a new one at that offset.
  A second short-lived request serves the index at the far end of a file
  (Matroska Cues, an MP4 `moov` at the end, the last timestamps of a
  transport stream) so the main read is not torn down for it.
- A server that ignores `Range` or sends no length (raw IPTV transport
  streams) is a forward-only stream: it plays, it cannot seek.
- Redirects are followed only where the credential policy lets the credential
  travel. Each request is checked, not just the first URL.
- A dropped connection is reopened at the same byte offset with backoff. The
  demuxer does not notice. Only when that fails for longer than the stall
  limit does the engine report an error and the coordinator's ladder take
  over.
- `HLSByteSource` is the HLS reader (§5.2).

Buffering:

- The demuxer runs ahead of playback and fills per-stream packet queues. The
  forward target is measured in seconds of media and capped in bytes, from
  `PlaybackSource.locality` (`PlaybackBufferPolicy` gains the engine's
  values). Working values to be confirmed on the rigs in §14: 20 s for a
  local file or LAN server, 30 s remote, capped at 256 MiB on Apple TV, iPad
  and Mac and 128 MiB on iPhone. A 100 Mbit/s UHD remux reaches the byte cap
  before the time target; that is intended.
- Buffer depth does not delay the start. Playback starts as soon as the first
  video frame at the start position is decoded and the audio renderer has
  media. (In libvlc the caching value is also the start delay; that link is
  gone.)
- All audio and subtitle streams of the file are demuxed into the buffer, not
  only the selected ones. They are small next to the video, and it is what
  makes a track change instant (§7.4).
- When the queues run dry the clock stops, `isBuffering` turns true and the
  state stays `.playing`. Playback resumes when a refill threshold is reached.

## 5. Demux

### 5.1 Containers

libavformat demuxes Matroska/WebM, MP4/MOV/M4V, MPEG-TS and M2TS, MPEG-PS/VOB,
AVI, ASF/WMV, FLV and Ogg, plus the subtitle file formats in §9. Disc
structures (BDMV folders, ISO images) are not supported.

- The engine reads everything it needs from the file itself: codec
  parameters, colour tags, mastering metadata, the Dolby Vision configuration
  record, interlacing, channel layouts, languages, dispositions (default,
  forced, hearing impaired, commentary), attachments (fonts) and chapters.
  Server metadata is a hint that lets work start before the probe ends (the
  display mode request, §10.3). IPTV has no server metadata at all, so
  nothing may depend on it.
- Probing is bounded in bytes and time, so a slow remote file does not sit in
  analysis.
- Timeline: positions are container timestamps minus the file's start time.
  Timestamp wraps and discontinuities in transport streams are mapped onto
  one continuous timeline.
- Duration comes from the container. For a transport stream libavformat reads
  the last timestamps from the end of the file, which works over HTTP ranges
  (libvlc could not: `docs/playback.md` → "MPEG-TS over HTTP").
  `PlaybackSource.expectedDuration` stays as the fallback for a forward-only
  stream.
- Tracks: the engine publishes one `AudioTrack` / `SubtitleTrack` per stream,
  with the stream index as its stable id. Order is file order, so
  `PlayerViewModel`'s merge with server stream metadata is by position, as
  today.
- `hev1` MP4 files (parameter sets in the bitstream) need no special route:
  the NAL layer builds the decoder configuration from the in-band sets.
- Multi-part items play one part at a time, as today.

### 5.2 HLS

**Decision: Dusk reads HLS playlists itself and hands the segments to
libavformat's transport-stream and MP4 demuxers.** libavformat's own HLS
demuxer is not used: Dusk needs the playlist window (`seekableTimeRange`, Go
Live), variant choice, per-request headers and credential checks, the Jellyfin
segment-request behaviour, and control over retries. The playlist parsing
Dusk already has (`HLSAttributeList`, `HLSVariantFilter`) moves here.

- Sources: Plex and Jellyfin transcodes, Plex Live TV, IPTV channels and IPTV
  catch-up.
- Segments: MPEG-TS and fragmented MP4 (`EXT-X-MAP`), byte-range segments,
  discontinuities, separate audio renditions, WebVTT subtitle renditions
  (`X-TIMESTAMP-MAP`).
- Variants: a server transcode has one usable variant; where a server lists
  more (Jellyfin's tone-mapped extra), the reader takes the one Dusk asked
  for. An IPTV master with several variants is chosen by measured throughput,
  capped by what the device decodes and by the screen, and switched at
  segment boundaries only.
- Live: the reader reloads the media playlist on the target duration, starts
  three target durations behind the edge, and publishes the playlist window
  as `seekableTimeRange`. A seek inside the window maps time to a segment.
  Low-latency parts are ignored. `LiveEdgeClock` keeps deriving the live edge
  from the playhead.
- Encryption: `AES-128` whole-segment encryption is decrypted with
  CommonCrypto. A FairPlay key (`KEYFORMAT="com.apple.streamingkeydelivery"`
  or an `skd://` URI) is never handled here (§5.3). Any other key format is
  refused with a readable error.
- Jellyfin starts one ffmpeg job per run of segment requests
  (`PlaybackTraits.remuxTranscodeFollowsSegmentRequests`): the reader asks
  for segments in order from the start offset and never probes ahead.
- The Plex Live TV workarounds that exist because of AVPlayer (no
  `X-Plex-Incomplete-Segments`, `play()` before ready) become plain reader
  rules: a playlist with no complete segment is reloaded, not played.
- A raw transport stream over HTTP is not HLS. It goes through
  `HTTPRangeByteSource` as a forward-only stream, so the Xtream `.ts` →
  `.m3u8` rewrite is no longer needed.

### 5.3 FairPlay hand-over

Today every IPTV asset gets a key session because the M3U often does not say
that a channel is FairPlay. With two engines the rule is:

1. The M3U entry declares a FairPlay licence (`KODIPROP` licence type):
   `playIPTV` builds `AVPlayerEngine` with the key session, as today.
2. Otherwise `DuskEngine` opens the channel. If a playlist carries a FairPlay
   key, the engine stops before requesting a segment and reports
   `PlaybackError.requiresSystemPlayer`. `playIPTV` restarts that channel on
   `AVPlayerEngine`, and remembers the channel URL for the rest of the launch
   so the next tune goes there directly. The cost is one playlist request.

Retune (`IPTVRetunePolicy`) works on both engines from their reported errors.

## 6. Video

### 6.1 Decoder choice

**Decision: the engine owns its VideoToolbox sessions and enqueues decoded
frames. It does not hand compressed video to the display layer.** One
presentation path then serves hardware and software decoding, the engine sees
every frame (statistics, Video Enhancement, late-frame detection) and every
decoder error, and this is the arrangement the public references use for
Dolby Vision (MPVUI and VLC 4, **verified** in their source per the report).

| Video | Decoder |
| --- | --- |
| H.264 8-bit progressive, HEVC Main / Main 10, AV1 where VideoToolbox reports a hardware decoder | VideoToolbox, hardware required |
| AV1 without a hardware decoder | dav1d |
| H.264 interlaced, Hi10P, 4:2:2 and 4:4:4; HEVC outside what the device's hardware takes; MPEG-2; VC-1; MPEG-4 ASP; VP8/VP9; WMV, Theora and other legacy codecs | libavcodec, software |

- Capability is asked of the system, never inferred from a model name: the
  engine creates the session for the real format description and falls to
  software when the system refuses it.
- A decoder error drops to the next keyframe with a fresh session. The
  current group of pictures stays in the packet queue so it can be fed again.
  Several errors in a short window move the title to software decoding. One
  bad status never demotes a whole title (libvlc's rule, which caused the
  field stutter in `docs/playback.md` → "VLCKit hardware decoder loss").
- Returning from the background invalidates VideoToolbox sessions. The engine
  rebuilds the session, feeds from the keyframe before the current position
  and discards frames up to it (`handleReturnToForeground`).
- VideoToolbox outputs in decode order. The engine keeps a small queue sorted
  by presentation time, as deep as the stream's reorder depth, and enqueues
  in presentation order.
- Software frames are copied into pool-backed `CVPixelBuffer`s (8-bit or
  10-bit biplanar) carrying the same colour attachments as hardware frames.

### 6.2 Format descriptions, HDR and Dolby Vision

The engine builds each `CMVideoFormatDescription` from the bitstream and the
container: parameter sets, colour primaries, transfer function and matrix,
range, pixel aspect ratio, mastering display colour volume and content light
level, and the Dolby Vision configuration record.

| Content | Handling |
| --- | --- |
| HDR10 | PQ tags and static metadata on the format description. |
| HDR10+ | The ST 2094-40 SEI stays in the bitstream; VideoToolbox propagates per-frame HDR metadata to the decoded buffers (`PropagatePerFrameHDRDisplayMetadata`, **verified** to exist; that a TV receives it is **unverified**). |
| HLG | HLG tags. |
| Dolby Vision 5 | `dvh1` decoder session with the configuration record. No base layer exists, so a device without a Dolby Vision decoder cannot play it and the server transcodes (§12). |
| Dolby Vision 8.1 / 8.4 | `dvh1` decoder session with the configuration record. On a device or display without Dolby Vision it is decoded as its HDR10 or HLG base layer. |
| Dolby Vision 7 | Converted to 8.1 in the pipeline (below), then as 8.1. |
| Dolby Vision 8.2, 8.6 and unknown variants | Base layer only. |

**Decision: Dolby Vision 7 is converted per access unit inside the engine.**
The NAL layer passes each video sample through DuskDovi
(`ConversionMode::To81`): the enhancement-layer NAL units (type 63) are
dropped and the RPU (type 62) is rewritten. This is the conversion
`DoviBridgeSampleRewriter` performs today, without the loopback HLS proxy,
the playlist and init rewriters and the fMP4 fragment rewriter around it.

- A sample without an RPU, or a conversion error, switches the title to its
  HDR10 base layer in place: the session is rebuilt as plain HEVC at the next
  keyframe. No reload, no new request, and Playback Info says so.
- A file whose enhancement layer is a separate track plays that way from the
  start when the base track carries no RPU.
- The "Dolby Vision 7 → 8.1" setting stays. Off plays the base layer.

Everything Dusk does today to make a server remux look right to AVPlayer has
no counterpart here: `dvcC`/`dvvC` box patching, `CODECS` and
`SUPPLEMENTAL-CODECS` rewriting, the level cap, the `hev1` retag, the
keyframe timestamp repair, the display refusal of a PQ master and the
media-playlist fallback.

### 6.3 Deinterlacing

**Decision: interlaced video is decoded in software and deinterlaced with
libavfilter's `bwdif` at field rate (50 or 60 frames per second).** Apple's
hardware H.264 decoder refuses interlaced streams (**verified**,
`docs/playback.md` → "Stutter transcode fallback"), so there is no hardware
path to prefer. The filter runs on frames the decoder flags as interlaced,
not on container metadata. Film material flagged as soft telecine is shown by
its timestamps and is not deinterlaced. The display mode request uses the
output rate.

A device that cannot keep up asks for the server transcode (§11.4). That is
the same outcome as today's stutter fallback, reached by measurement instead
of by a watchdog on libvlc counters.

### 6.4 Presentation

- Frames go to the `AVSampleBufferVideoRenderer` of one
  `AVSampleBufferDisplayLayer`, which is the only video surface on every
  platform and in every mode. The renderer is attached to the synchronizer,
  so the system presents each frame on a display refresh. The pacing work in
  `VideoPresentationCadence` and the method replacement in
  `DuskVLCNativePresentPacing` exist only because libvlc presents without
  naming a refresh; both go.
- The layer's colour handling is the system's: frames are tagged, so SDR on
  an HDR output mode and HDR on an SDR display are converted by the system
  (the SDR-display case is **unverified** for Dolby Vision 5, §16.2).
- Dropped and corrupted frame counts come from the renderer's performance
  metrics; late frames (a frame decoded after its presentation time) are
  counted by the engine.
- Zoom to fill is the layer's `videoGravity`.

### 6.5 Video Enhancement

The Metal upscaler stays an SDR-only local preference with the same Auto
rules. It becomes a step between decoder and renderer: it reads the decoded
pixel buffer, renders into a pool buffer and enqueues that on the same
renderer. Subtitles are a separate layer (§9), so the rules "native renderer
retained while subtitles are selected" and the tvOS engine switch for
enhanced subtitles disappear, and Picture in Picture needs no second surface.

## 7. Audio

### 7.1 Who decodes what

**Decision: AC-3 and E-AC-3 go to Apple's decoder as compressed sample
buffers. Every other codec is decoded by FFmpeg to PCM. FFmpeg is built
without AC-3 and E-AC-3 decoders.**

- This is the only way to keep Dolby Atmos: Apple's decoder renders E-AC-3
  with Atmos (JOC) to an Atmos-capable route and to spatial audio on AirPods.
  It is what Infuse does (**verified**, report §7a).
- It is what the request calls "passthrough". There is no bitstream output on
  tvOS; what leaves HDMI (multichannel PCM or Dolby MAT) is decided by tvOS
  and its Audio Format setting.
- The engine builds the audio format description from the bitstream,
  including the Atmos extension fields AVFoundation needs to recognise JOC
  (the fields `EAC3JOCSignaling` restores in a Plex remux today). That a
  compressed E-AC-3 sample buffer reaches the receiver as Atmos is **likely**
  and **unverified** (§16.2).
- Dolby Digital is then never decoded by Dusk's own code.

FFmpeg decodes: TrueHD and MLP (the 7.1 bed; the Atmos substream is ignored),
DTS, DTS-HD High Resolution, DTS-HD Master Audio and DTS:X (the bed; objects
ignored), FLAC at any bit depth, ALAC, PCM in its container variants
(Blu-ray and DVD LPCM included), AAC, MP3, MP2, Opus, Vorbis, WMA and the
legacy rest.

### 7.2 PCM format

- Lossless integer sources stay integer: 16-bit, or 24 bits in a 32-bit
  sample. Lossy and floating-point decoders output 32-bit float. The source
  sample rate is kept; the system resamples for the route.
- Dusk adds no dynamic range compression, no loudness normalisation and no
  gain.
- No samples are reordered. FFmpeg's native channel order is the WAVE order,
  and the engine describes it with an `AudioChannelLayout` built from the
  decoder's layout (a WAVE layout tag where one matches, channel descriptions
  otherwise). The VLCKit patches for tvOS channel order (0101, 0103) have no
  counterpart.
- A lossless track must come out sample-identical to the reference decode.
  The audio goldens in §14.1 check it.

### 7.3 Renderer, session and route

**Decision: audio is rendered by `AVSampleBufferAudioRenderer` on the
synchronizer.** It takes PCM and compressed buffers, follows the route,
supports AirPlay audio and spatial audio, and lets the synchronizer account
for route latency. Whether its multichannel PCM leaves HDMI as discrete
channels is the second blocking question in §16.1.

- Session ownership does not change: `PlaybackNowPlayingController` on iOS,
  `DuskApp` on tvOS. The engine never sets a category or mode.
- tvOS: the session declares multichannel content at launch, and the engine
  sets the preferred output channel count to the stream's count, capped at
  the route maximum, before the first audio buffer is enqueued. Nothing else
  in the app touches that value. The reset-to-2 that libvlc performs on every
  stop, and `AudioSessionChannelRepair`, disappear with VLCKit.
- iOS and Mac: no channel request. The renderer keeps its default of
  allowing spatialisation for multichannel content, so a decoded TrueHD or
  DTS track is spatialised on AirPods like any other multichannel audio
  (**likely**).
- A route with fewer channels than the track gets the system's mapping, which
  is what AVPlayer titles get today. The engine does not fold channels down
  itself (§16.2 names the check).
- When the renderer flushes itself (route change, session interruption) it
  says from which time; the engine enqueues again from there out of its
  packet queue. That replaces the dormant audio revive machinery.
- Mac volume and mute are the renderer's own properties.

### 7.4 Track changes

A change of audio track flushes the audio renderer only and decodes the new
track from the packets already buffered at the current position. The picture
does not stop. The same holds for subtitles. There is no pre-selection
trick, no steady-state gate (`isReadyForAutomaticAudioSelection` is always
true) and no server session rebuild for a direct-play title.

A decoder that fails to open or produces no samples marks its track
undecodable and reports `failedAudioDecoderTrackID`; automatic selection
moves to the next decodable track.

## 8. Clock, sync, seeking, rate

**Decision: the `AVSampleBufferRenderSynchronizer` is the only clock.** Audio
drives it when there is audio; without audio it runs on the host clock.
`currentTime`, the subtitle overlay, markers and Now Playing all read its
timebase.

- **Audio offset** is added to audio timestamps at enqueue. **Subtitle
  delay** is added where the overlay reads the clock. Both work for every
  title, HDR and Dolby Vision included. `supportsAudioDelay` and
  `canDelaySelectedSubtitle` are true, and the "pin the item to VLCKit" rule
  and "Not available for HDR video" go.
- **Start**: the engine publishes the start position as `currentTime` from
  `load`, opens the file, seeks, and starts the clock at that position when
  the first frame is enqueued and audio is ready. The clock never shows 0 or
  an old position on the way.
- **Seek**: stop the clock, bump the epoch, flush both renderers and the
  decoders, seek the demuxer to the keyframe at or before the target.
  `precise: true` decodes and discards up to the target (audio to the sample);
  `precise: false` starts at the keyframe. The engine publishes the target at
  once and publishes nothing else until the seek has landed, then the
  position it landed on. A burst of seeks collapses to the newest target.
- **Seek while paused** shows the target frame and stays paused.
- `PlaybackPositionHold` stays in `PlayerViewModel` unchanged. The engine
  meets the contract it guards (target echoed, no old-clock readings, a
  keyframe landing reported as such), so the hold rarely has anything to
  hide.
- **Rate**: the synchronizer's rate, with the audio renderer's time-pitch
  algorithm. The existing rule stands that speed control is unavailable on
  tvOS while Atmos plays.
- **End**: `onPlaybackEnded` fires once, when the demuxer has ended and the
  clock has passed the last frame.
- **Stall recovery**: `recoverFromStall()` reopens the byte source at the
  current offset and seeks in place. The 12 s rule in `PlayerViewModel`
  stays.
- **SharePlay**: `AVDelegatingPlaybackCoordinator`, as VLCKit uses today.
  Group commands with a host time map directly onto the synchronizer's
  `setRate(_:time:atHostTime:)`.

## 9. Subtitles

**Decision: every subtitle is drawn by Dusk in one overlay layer above the
video layer, never into the picture.** That is the only arrangement that
works with native Dolby Vision frames, and it makes all formats available on
all content.

| Format | Renderer |
| --- | --- |
| SRT, WebVTT, `mov_text`/`tx3g`, MicroDVD, SubViewer, SAMI, Matroska plain text | Dusk's cue overlay (`CueOverlay`, CoreText), styled by `SystemCaptionStyle` or the Dusk style, sized by Subtitle Size, placed by `SubtitlePlacement` |
| ASS / SSA | libass, with the file's styles and the fonts attached to the Matroska file |
| PGS, VobSub, DVB, XSUB | libavcodec's subtitle decoders; the decoded images are scaled into the picture rectangle |

- Sources: embedded streams, sidecar files, and WebVTT renditions of a server
  stream. Sidecars are fetched by `SubtitleFileStore`, brought to UTF-8 by
  `SubtitleTextDecoder` and parsed through an in-memory byte source. A
  sidecar can be mounted on a running title at any time
  (`supportsExternalSubtitles` is true), so the "switches to VLC engine"
  rows disappear.
- The overlay is driven by a display link while a subtitle is selected and
  reads the synchronizer's time plus the subtitle delay. libass redraws only
  when it reports a change.
- Plain text goes through CoreText, which resolves CJK and right-to-left
  fallback itself.
- libass rasterises with FreeType, which cannot read the `hvgl` PingFang the
  system offers for Han characters (#109, #85). That bug belongs to
  libass and FreeType, not to VLC, so the bundled Noto Sans CJK stays. Dusk's
  libass build takes it as the fallback inside its CoreText font provider;
  the import-slot rebind in `DuskVLCFontFallback` goes.
- ASS and image subtitles keep their own look. Subtitle Size scales ASS
  through libass's font scale; image subtitles are not scaled.
- Forced-only display follows the stream's forced flags, PGS's per-cue flag
  included.
- With no rule left that an HDR remux can only carry text, the startup swap
  of an image subtitle for a text one (`textSubtitleFallback`) goes.

Picture in Picture shows only the sample-buffer layer, not the overlay.
**Decision: while Picture in Picture is active, SDR titles get the current
subtitle image composited into the frame through the Metal step of §6.5. HDR
and Dolby Vision titles show no subtitles in the PiP window.** Compositing
into Dolby Vision frames would break the picture.

A server stream gets a text subtitle as a mounted file when the provider can
serve that stream as a file (`sidecarSubtitle(for:of:format:)`: every text
track on Jellyfin, sidecars on Plex), which makes the change instant. Where
it cannot, the server delivers it as today: a WebVTT rendition, or burned in
for image subtitles.

## 10. System integration

### 10.1 Picture in Picture

`AVPictureInPictureController` with the sample-buffer content source on the
engine's display layer (iOS, iPadOS, macOS). Dusk already runs this source
for VLCKit (`VLCKitEnhancedPictureInPictureOutput`), so its traps are known
and `PictureInPictureStartRequest` stays. Because the layer is the primary
surface for every title, PiP is possible for every title, starts
automatically from inline on backgrounding, and needs no support mode, no
reload and no channel swap. The playback delegate answers play, pause, skip
and the time range from the engine; a live stream reports an indefinite
range.

### 10.2 Now Playing and remote commands

`PlaybackNowPlayingController` is engine-neutral today and does not change.
It reads position, duration and rate from the `PlaybackEngine` contract.

### 10.3 Display mode (tvOS)

`DisplayModeMatcher` keeps its place and its rules; its input changes. The
engine supplies the real format description and frame rate after the probe,
so the criteria describe what will be decoded (a `dvh1` description for
Dolby Vision, the field rate for deinterlaced video). Server metadata still
produces an early request so the screen blank overlaps loading; the request
is corrected if the bitstream disagrees. The engine waits for the mode switch
to finish, with the existing bound, before it enqueues the first frame.
IPTV channels get mode matching from the bitstream alone.

What stays impossible: reading the mode the Apple TV actually outputs.
`AVDisplayManager` reports the requested criteria only.

### 10.4 AirPlay

- **Audio-only receivers** (HomePod, AirPlay speakers): playback stays on
  `DuskEngine`. The audio renderer plays to the route and the synchronizer
  holds the picture back by the route's latency. `adaptBufferingToAudioRoute`
  and the libvlc caching floor go.
- **Video receivers**: unchanged from today. `AirPlayReceiverClassifier`
  decides with its probe player, and the coordinator swaps to
  `AVPlayerEngine` on the server's AirPlay stream (`StreamIntent.airPlay`).
  Downloads still need their server for this.

### 10.5 Everything else

- Siri (App Intents) and Top Shelf start playback through
  `PlaybackCoordinator` and deep links. They name no engine and are
  unaffected.
- Timeline reports, scrobbling, Trakt, markers, Up Next, the playback queue
  and pre-rolls are the coordinator's and are unaffected.
- macOS uses the same engine in an `NSView`. The macOS VLCKit framework goes.
- Downloads play through `FileByteSource`. A download in any container the
  engine reads plays locally, with its saved sidecars.
- Background audio on iOS: without PiP the engine stops decoding video in the
  background and keeps audio running.

## 11. Fit into the app

### 11.1 The `PlaybackEngine` contract

The protocol stays the boundary `Features/Player/` depends on. Member by
member:

| Member | `DuskEngine` |
| --- | --- |
| `load`, `play`, `pause`, `stop`, `seek(to:)`, `seek(to:precise:)` | §8. `stop()` releases IO, decoders and renderers and leaves a reusable engine. |
| `setPlaybackRate`, `playbackRate` | Synchronizer rate. |
| `playbackCoordinator`, `configureCoordinatedPlayback` | Delegating coordinator (§8). |
| `recoverFromStall`, `handleReturnToForeground` | §8, §6.1. |
| `configureVideoEnhancement`, `videoEnhancementStatus` | §6.5. |
| `setVideoFillEnabled` | Layer gravity. |
| `applySubtitleFontSize`, `applySubtitleStyle`, `setSubtitlePlacement` | Applied live by the overlay; no reopen. |
| `supportsAudioDelay`, `setAudioDelay`, `canDelaySelectedSubtitle`, `setSubtitleDelay` | Always available (§8). |
| `state`, `currentTime`, `duration`, `seekableTimeRange`, `isBuffering`, `error`, `onPlaybackEnded` | §4, §5, §8. |
| `playbackDiagnostics`, `currentVideoQuality`, `currentAudioDelivery`, `errorReportingDiagnostics` | §13. |
| Track lists, selection, `selectAudioTrack`, `selectSubtitleTrack` | §5.1, §7.4. |
| `supportsExternalSubtitles`, `attachExternalSubtitle` | True; §9. |
| `isReadyForAutomaticAudioSelection` | Always true. |
| `failedAudioDecoderTrackID` | §7.4. |
| `prefersSpatializedAudioSession` | True. |
| `supportsExternalPlayback`, `isExternalPlaybackActive` | False; AirPlay video is `AVPlayerEngine`'s. |
| `adaptBufferingToAudioRoute` | No-op (§10.4). |
| `makePlayerView`, `playerViewGeneration` | One stable view: display layer plus overlay. Generation stays 0. |
| Picture in Picture members | §10.1. |
| `setVolume` (macOS) | Audio renderer. |
| `stutterTranscodeRequest` | Renamed `performanceFallbackRequest`; §11.4. |
| `unplayableRemuxAudio` | Removed from the protocol. |

`PlaybackEngineType` becomes `.dusk` and `.system`.

### 11.2 `PlaybackSource`

Stays: `url`, `startPosition`, `shouldAutoPlay`, `context`, `locality`,
`credentialPolicy`, `expectedDuration`, the live and IPTV contexts, and the
explicit track selection, which the engine opens on directly.

Removed, because each describes a workaround that no longer exists:
`preferredAudioTrackPosition`, `preferredAudioChannelCount`,
`restoresDolbyAtmos`, `dolbyVisionRemux`, `dolbyVision7Conversion`,
`remuxVariantCodecs`, `hdrRemuxFallback`, `retagsHEV1SampleEntry`,
`repairsKeyframeTimestamps`, `filtersServerVariants`, `expectedAudio`, and
the remux flags of `PlaybackTraits`. `stutterTranscode` becomes the context
of the performance fallback.

### 11.3 Resolver

`StreamResolver.selectMediaVersion` is unchanged. `StreamResolver.evaluate`
shrinks to two questions:

1. **Which engine?** `.system` for a FairPlay IPTV channel and for an AirPlay
   video route. `.dusk` for everything else. Container, codec, subtitle
   format and audio format no longer choose an engine.
2. **Can this device play the video in real time?** Answered from
   `EngineCapabilities`, one table the engine publishes: hardware decoders
   the system reports, and a software budget per codec (resolution, frame
   rate, bit rate), measured on the rigs rather than guessed. "No" sets
   `requiresServerTranscode`: Dolby Vision 5 without a Dolby Vision decoder,
   AV1 without hardware above the dav1d budget, and video above the software
   budget for its codec.

The remux blockers (`spatialAudioRemuxBlocker`, `hdrVideoRemuxBlocker`,
`dolbyVisionRemuxBlocker`, `hdrAudioConversionRemuxBlocker`), the lossless
sibling choice, `preferredRemuxAudioStream`, the `hev1` probe and the
`forceAVPlayer` / `forceVLCKit` preferences are removed. Audio track ranking
(`platformAudioCodecAdjustment`) and the subtitle selection policy stay.

The same `EngineCapabilities` table builds the client profile each provider
sends (Plex's profile-extra string, Jellyfin's `DeviceProfile`), so what the
server is told and what the engine does cannot drift apart.

### 11.4 Delivery ladder

```text
direct play (DuskEngine reads the file)
   └─ engine error ─► server stream (video copied when the profile allows) ─► error surface
performance fallback: a running direct play asks for a server transcode
```

- Direct play first stays the rule, and now holds for every online library
  file.
- The server-stream rung (`StreamIntent.videoCopyFallback`) stays for a file
  the engine cannot read from where it is: a refused direct URL, a container
  outside §5.1, a damaged file the server can still repackage. It plays on
  `DuskEngine` through the HLS reader.
- **Performance fallback**: the engine measures decode time against frame
  duration and counts late frames. Sustained lateness on a running title, or
  a rising thermal state while decoding in software, sets
  `performanceFallbackRequest`. The coordinator asks the server for a
  progressive H.264 or HEVC transcode while the direct play keeps running,
  and swaps only when the server confirms. One attempt per item, never at
  startup, never for downloads, Live TV, IPTV or SharePlay. This is today's
  stutter fallback with its setting ("Transcode When Playback Stutters"),
  without the VLC-specific triggers.
- The candidate walk across servers, the one-shot failure watch, the session
  hygiene (ping, stop) and the loading presentation are unchanged.
- Removed rungs: the Atmos, HDR, Dolby Vision 5, AV1 and `hev1` remuxes, the
  converted-audio remux with its FLAC → ALAC → E-AC-3 ladder, the Dolby
  Vision 7 retry, the HDR recovery rungs and the live HDR remux recovery.

### 11.5 Providers

The provider line does not move, and the engine names no provider
(`scripts/parity/check_provider_boundary.sh` keeps passing).

- `PlaybackProviding` keeps `directPlayURL`, `checkAccess`,
  `openServerStream`, `confirm`, `keepAlive`, `close`, `sidecarSubtitle` and
  `prerolls`.
- `prepareTrackSelection` stops gating playback. A direct-play track choice
  is local; the Plex part selection is still written in the background so
  other clients see it, and Jellyfin still learns it from reports.
- `StreamIntent` keeps `videoCopyFallback`, `quality`, `airPlay` and `live`,
  and gains `performanceFallback` (which absorbs `stutterFallback` and
  `av1Fallback`). `losslessRemux` and `convertedAudioRemux` are removed.
- `PlaybackTraits` keeps `serverAppliesWatchedThreshold`,
  `persistsTrackChoiceFromReports` and
  `remuxTranscodeFollowsSegmentRequests`; the three remux patch flags are
  removed.
- Reports carry play method "direct play" for nearly every session.

### 11.6 What is removed and what stays

| Removed | Why |
| --- | --- |
| `VLCKitEngine.swift`, `VLCKitRenderer*.swift`, `VLCKitBuildInfo.swift`, `VLCKitEnhancedPictureInPicture.swift`, `VLCHardwareDecoderRecovery.swift`, `VLCPositionSeekEmulation.swift`, `VLCPresentationPacing.swift`, `VLCStutterTranscodeFallback.swift`, `VLCVideoDegradationWatchdog.swift`, `DuskVLC*.{h,m}` | VLCKit is gone |
| `VideoPresentationCadence.swift` | The system paces frames (§6.4) |
| `RemuxHLSLoader.swift`, `RemuxSegmentRelay.swift`, `RemuxKeyframeTimestampRepair.swift`, `RemuxAudioDecodability.swift`, `HEVCSampleEntryProbe.swift` | No remux for AVPlayer |
| `DolbyVision7/` except `DoviBridge.swift` | Conversion moves into the pipeline (§6.2) |
| `PlaybackCoordinator+SpatialAudio.swift`, the AV1 remux half of `StreamResolver+AV1.swift` | No remux sessions |
| `Frameworks/*VLCKit.xcframework`, `ci_scripts/build_vlckit.sh`, `install_vlckit.sh`, `vlc-patches/`, `vlckit-patches/`, `scripts/verify_embedded_vlckit.sh` | Replaced by the builds in §3.3 |

| Stays | Note |
| --- | --- |
| `PlaybackEngine.swift`, `PlaybackEngineFactory.swift`, `StreamResolver.swift` | Smaller (§11.1, §11.3) |
| `AVPlayerEngine.swift`, `FairPlay/` | FairPlay IPTV and AirPlay video only. It loses the remux loader, the Dolby Vision 7 proxy, Video Enhancement, the delayed-cue output, the channel repair and the debug switches. |
| `DoviBridge.swift`, `Native/DuskDovi` | Called per access unit |
| `SubtitleCueTimeline.swift`, `SubtitleTextDecoder.swift`, `SystemCaptionStyle.swift`, the cue overlay | Text renderer of §9 |
| `VideoEnhancement*.swift`, shaders | Re-targeted (§6.5) |
| `HLSVariantFilter.swift` | Parsing moves into the HLS reader |
| `PictureInPictureStartRequest.swift`, `PlaybackVideoQuality.swift` | As is |
| `PlaybackPositionHold`, `DisplayModeMatcher`, `PlaybackNowPlayingController`, `AirPlayReceiverClassifier`, `LiveEdgeClock`, `IPTVRetunePolicy` | As is |
| `Resources/Fonts/NotoSansCJK-Regular.ttc` | libass fallback (§9) |

Settings removed: Force AVPlayer, Force VLCKit, "Dolby Atmos" / "Dolby Atmos &
Spatial Audio", "HDR & Dolby Vision", and the hidden defaults
(`videoPresentationPacing`, `vlcAudioRevive*`, `vlcVerboseLogging`,
`avPlayerChannelRequest`, `avPlayerLosslessSpatialization`). The first four
gated delivery workarounds, not output. Settings kept: "Dolby Vision 7 →
8.1", "Transcode When Playback Stutters", Video Enhancement, all subtitle and
audio language settings, Preferred Version and Max Resolution.

`AGENTS.md` ("Hybrid playback engine", "Direct play first"),
`docs/playback.md`, `docs/iptv.md`, `docs/macos.md`,
`docs/development-workflow.md` and `ThirdPartyNotices.txt` describe the
current engines and are rewritten in the same changes that make them false.

## 12. What the server is still for

| Need | Server's part |
| --- | --- |
| Library, metadata, watch state, markers, scrub previews, subtitle search | Unchanged |
| Direct play | Serves the file's bytes with HTTP ranges. No session, no decision, no conversion. |
| Quality preset picked by the viewer (a slow or metered link) | Transcode at the chosen bitrate. Manual, per session, as today. |
| A device that cannot decode the video in real time (§11.3, §11.4) | Transcode to progressive H.264 or HEVC |
| AirPlay video | The AirPlay stream, as today |
| Plex Live TV | The tuner session as HLS. That is Plex's delivery, not a workaround. |
| A file the engine cannot read from where it is | Server stream rung (§11.4) |
| Converted-quality downloads | Unchanged |

The server never again converts audio, repackages a container, or burns in a
subtitle because of what a player on the device cannot do. Bandwidth and
decoding power are the only reasons to transcode for local playback.

## 13. Playback Info and telemetry

Playback Info stays the diagnostic surface. Rows for a `DuskEngine` session:

| Row | Content |
| --- | --- |
| Playing | The one-line quality summary, as today |
| Engine | `Dusk Engine` or `AVPlayer (FairPlay)` / `AVPlayer (AirPlay)` |
| Mode | Direct Play, Download, Server Transcode (with the reason), Live |
| Container | What the demuxer opened, e.g. `Matroska` |
| Source Video / Source Audio | The file's tracks, read from the bitstream |
| Video Decoder | `VideoToolbox (hardware)`, `libavcodec mpeg2video (software)`, `dav1d (software)`, plus decoder errors and session rebuilds |
| Video Output | Output dynamic range as today (`Dolby Vision 8.1 (from profile 7)`, `HDR10`, `HLG`, `SDR`), with the reason when a Dolby Vision file plays its base layer |
| Deinterlace | `bwdif 50p`, or absent |
| Video Presentation | Frames shown, dropped, corrupted and late; decode time against frame duration |
| Display Mode | Requested criteria, or why none (tvOS) |
| Audio Decoder | `Apple E-AC-3 (Atmos)`, `FFmpeg TrueHD → PCM`, `FFmpeg DTS-HD MA → PCM` |
| Delivered Audio | What is enqueued: `PCM · 8ch · 24-bit · 48 kHz` or `E-AC-3 · 6ch · Atmos` |
| Audio Output | The existing `AudioSessionOutputReading` line: route, opened channels, maximum, preferred, rendering mode, spatial flag |
| A/V Sync | Measured video lead or lag against the clock, audio offset, subtitle delay |
| Subtitles | Track, format and renderer (`PGS · image`, `ASS · libass`, `SRT · text`) |
| Buffer | Seconds and bytes ahead, cache size, refills |
| Network | Throughput, range requests, reconnects (HLS: variant, segment, playlist reloads) |
| Enhancement / Enhancement Detail | As today |
| Thermal State | As today |
| Engine Build | FFmpeg and libass versions, the build stamp, and the licence string the loaded FFmpeg reports about itself |
| State, File, URL | As today; URLs redacted |

"Delivered Audio" is always known, because Dusk enqueues it. The "Unknown"
reading and its fallbacks go.

Telemetry follows `docs/analytics.md` without exception: no URL, no title, no
file name. Existing event names keep their meaning with new reasons:
`dropped_frames` (late frames, engine counted), `decoder_failed` (codec and
decoder), `engine_fallback` (to software, to base layer, to AVPlayer for
FairPlay), `playback_stall_recovery`. New: `performance_fallback` (codec,
resolution, reason) and `engine_open_failed` (container, the failing step).
`lossless_audio_refused`, `picture_cadence` and the VLC reasons are retired.

Logging: FFmpeg's and libass's log callbacks feed the unified log under one
category. FFmpeg never holds a URL (§4), and the engine's own lines go
through `PlaybackURLRedaction`.

## 14. Testing

Rules that already hold apply: test media is silent or muted, nothing is
launched on the owner's Mac as a GUI app, no test runs against a real
library server, and device-only facts are written down as unverified until a
device shows them.

### 14.1 Golden files

A fixture corpus, generated by scripts where possible (as
`create_av1_demo_samples.sh` and `generate-subtitle-fixtures.py` do) and
completed with short real samples for what cannot be synthesised (Dolby
Vision 5, 7 FEL and MEL, 8.1, 8.4; HDR10+; TrueHD Atmos; DTS:X; interlaced
broadcast recordings; an MKV with zlib-compressed subtitle tracks; damaged
files).

- **Demux**: per fixture, the track list, timestamps and packet hashes equal
  a stored reference produced by the pinned FFmpeg command-line build.
- **Audio**: decoded PCM hash equals the reference. Lossless codecs must
  match sample for sample on every channel; the channel layout tag is part of
  the golden.
- **Video**: the format description (codec type, colour tags, mastering
  metadata, Dolby Vision record) equals the golden; frame count and
  presentation timestamps match; software-decoded frames match by hash.
- **Dolby Vision 7**: converted access units equal the `DoviBridge` goldens
  that exist.
- **Subtitles**: cue timing lists for text; rendered image hashes for ASS,
  PGS and VobSub at a fixed size.
- **Seeking**: for a list of targets, the landing position and the first
  presented timestamp, precise and tolerant.
- **Containers × transport**: each container opened from a file, over ranges,
  and over a forward-only stream.

### 14.2 Rigs

- **Headless engine harness**: the core with null renderers, run as unit
  tests on macOS. It covers the goldens above, the seek epoch, end of stream
  and error paths without a simulator.
- **Range server**: a local HTTP server with throttling, latency, drops
  mid-body, missing `Range` support and redirects. It proves reconnect at
  offset, buffer thresholds, credential checks on redirects, and gives the
  working values in §4 their measurements.
- **HLS rig**: live playlists with sliding windows, discontinuities, an
  ending slate, key tags (AES-128, FairPlay, unknown), several variants.
  The existing IPTV test sources extend to this.
- **Mock servers**: the existing mock Plex server and the Jellyfin
  record/replay mock drive the coordinator's ladder with fake engines
  (`PlaybackFallbackTests` style) and the real engine in the simulator.
- **Simulator**: sync, track changes, subtitles, PiP on iPad, the player UI.
  The simulator decodes in software, has a stereo route and no display
  manager, so it proves none of §14.3.
- **Fuzzing**: the demuxers and subtitle parsers read files from servers Dusk
  does not control. Malformed input must end in an error, not a crash; the
  NAL layer and the HLS reader get fuzz targets of their own.

### 14.3 Device checks

Only hardware answers these. Each has a named reading:

- Apple TV 4K on a Dolby Vision TV: the TV's own badge for Dolby Vision 5,
  8.1, 8.4 and converted 7; an L2-trim test clip visibly pulsing; HDR10+ on
  an HDR10+ TV; Match Content on and off; an SDR-only TV.
- Apple TV into a receiver or soundbar: the receiver's incoming format and
  channel count for PCM 5.1 and 7.1 and for E-AC-3 Atmos, next to Dusk's
  Audio Output row; a channel-identification clip for order; a 7.1 track into
  a 5.1 receiver.
- 23.976 fps on a 23.976 Hz mode over a full film: dropped and late frame
  counts flat.
- A 100 Mbit/s UHD remux over LAN and a remote link: memory, thermal state,
  seek times.
- 1080i broadcast files and software-only codecs on the slowest supported
  Apple TV and iPhone: decode time against frame duration; the performance
  fallback.
- AirPods: spatial audio for E-AC-3 Atmos and for decoded multichannel PCM;
  lip sync on Bluetooth and on a HomePod route.
- iPhone and iPad: PiP start, restore and background; return from background
  after a long pause.
- A FairPlay channel and an AirPlay hand-off, to prove the two AVPlayer paths
  still work beside the new engine.
- A/V sync: a flash-and-beep clip measured at the screen, per route.

## 15. Licensing and App Store

### 15.1 FFmpeg build

**Decision: LGPL 2.1 or later, nothing else.** The build is configured
without `--enable-gpl`, `--enable-version3` and `--enable-nonfree`. With none
of them FFmpeg's `configure` sets the licence to "LGPL version 2.1 or later"
(**verified** in upstream `configure`) and leaves out every component that
depends on `gpl` (**likely**; the build script's licence check below is the
guard).

- Linked dynamically, as an embedded framework, never statically into the
  app binary.
- Only what the engine uses is enabled: the demuxers and parsers of §5.1, the
  video and subtitle decoders of §6 and §9, the audio decoders of §7.1, the
  `bwdif` filter (its source file is LGPL 2.1 or later, **verified**), and
  the software resampler and scaler.
- Disabled: all encoders and muxers, all network protocols, all programs,
  all devices, automatic detection of system libraries, the AC-3 and E-AC-3
  decoders, libpostproc, and every external library except dav1d (BSD
  2-clause) and the operating system's own zlib and bzip2.
- zlib is required, not optional: Matroska tracks can be stored compressed,
  and mkvmerge does that for PGS and VobSub subtitle tracks (**likely**; a
  compressed-track MKV is in the corpus of §14.1). Without it those
  subtitles would not decode.
- No GPL parts anywhere in the app: no x264, x265, GPL filters or GPL
  libraries.
- The build script fails when the configured licence string is not LGPL 2.1
  or later, and the string the loaded library reports is shown in Playback
  Info (§13).

Other licences: libass ISC, FreeType FTL, HarfBuzz MIT-style, FriBidi LGPL
2.1 (which is why `DuskSubtitles` is dynamic too), dav1d BSD 2-clause,
libdovi MIT, Noto Sans CJK OFL 1.1. FriBidi and HarfBuzz are required by
libass (**likely**, from its `configure.ac`).

LGPL obligations Dusk meets: the notices in `ThirdPartyNotices.txt` and in
the app, and the corresponding source: the exact upstream release, Dusk's
patches and the build scripts, published where anyone who has the app can get
them. A private repository does not satisfy that. Today's VLCKit binaries sit
in a private repository with the patches in this one; for these frameworks
the source location is public and linked from the notices.

### 15.2 Dolby and DTS

- Dusk decodes TrueHD, MLP and the DTS family to PCM and holds no Dolby or
  DTS licence. That is the same deliberate, accepted risk as the 2026-10-16
  TrueHD decision in `docs/playback.md`; it rests with the maintainer and
  this spec extends it to DTS decoding in Dusk's own build. Dropping those
  decoders from the build configuration is the one-step way back: such
  tracks then report as undecodable and selection moves to another track.
- AC-3 and E-AC-3, Atmos included, are decoded by the operating system.
- Dusk makes no licensing claim: no Dolby or DTS logos, no "certified" or
  "licensed" wording, in the app or in App Store copy. Codec names appear as
  plain text describing the file.
- Dolby Vision is displayed by Apple's decoder. The profile 7 conversion
  rewrites metadata with libdovi (MIT) and decodes nothing.
- No object rendering for TrueHD Atmos or DTS:X.

### 15.3 App Store safety

- Public API only: AVFoundation, VideoToolbox, CoreMedia, AVKit, Metal. The
  private-API touches VLCKit needs today all go: the unexported text renderer
  setters, the `__got` rebind for font fallback, and the replaced present
  method.
- No downloaded or generated code. The frameworks are signed and embedded.
- No listening sockets. The loopback proxy and the segment relay go, and with
  them the last local servers in the app.
- No DRM circumvention. FairPlay is Apple's flow; other DRM is refused;
  AES-128 HLS is the standard's own clear-key mode.
- All traffic is `URLSession` under the existing transport policy. FFmpeg is
  built without TLS. libavutil still contains AES and hash routines, as the
  FFmpeg inside today's VLCKit does, so the export compliance answers do not
  change (**likely**; confirm when the build exists).
- Each framework ships a privacy manifest for the required-reason APIs it
  uses.
- The risk that remains is the one in §15.2, plus the general question of
  LGPL libraries in App Store apps, where dynamic linking with published
  source is the common practice and what Dusk already does for VLCKit.

## 16. Risks and open questions

### 16.1 Blocking

These two decide whether the target picture holds as written. Both need a
device.

1. **Does Dolby Vision engage on the TV through the sample-buffer path on
   Apple TV, for profiles 5 and 8.1?** Apple documents this path for 8.4
   only. MPVUI and VLC 4 implement 5, 8.1 and 8.4 this way, and no
   independent report confirms the TV's mode (report §7c). Check: the same
   files in Swiftfin's MPV engine and in a bench build of this pipeline, on
   the Dolby Vision TV, reading the TV's badge and the L2-trim clip. If
   decoded frames do not carry Dolby Vision to the display, Dolby Vision
   titles enqueue compressed samples on the same renderer and let it decode;
   the rest of the design stands, and Video Enhancement and frame statistics
   are unavailable for those titles.
2. **Does multichannel PCM from `AVSampleBufferAudioRenderer` leave HDMI as
   discrete 5.1 and 7.1?** The renderer may share AVPlayer's output path,
   whose behaviour on tvOS is itself unverified (report §3). Check: the
   receiver's incoming format and channel count, with a channel
   identification clip. If it does not, the audio sink becomes an audio unit
   fed by the engine, with the engine keeping video in step with the audio
   unit's clock. Decoding, the PCM format and everything upstream stay. The
   compressed E-AC-3 path keeps the system renderer either way, because only
   it renders Atmos.

### 16.2 Not blocking

| Question | State | Check |
| --- | --- | --- |
| E-AC-3 Atmos through compressed sample buffers reaches the receiver as Atmos, and AirPods as spatial audio | likely | Receiver display, AirPods, the session's rendering mode |
| The exact Dolby Vision format description for 8.1 and 8.4 (`dvh1`, as MPVUI, against `hvc1` with a `dvvC` record) | unverified | Same check as §16.1 item 1 |
| HDR10+ metadata reaches an HDR10+ TV | unverified | TV info panel |
| HDR and Dolby Vision 5 on an SDR output mode (Match Dynamic Range off, SDR TV) look right | unverified | Device; if Dolby Vision 5 is wrong there, it joins the "cannot decode" list in §11.3 |
| Which FFmpeg release first reads the Matroska Dolby Vision record | not found in the upstream changelog | Pin a current release; the Dolby Vision MKV goldens in §14.1 prove it |
| The system's mapping of 7.1 onto a 5.1 route keeps the rear channels | unverified | Channel identification clip; if rears are dropped, the engine folds 7.1 to 5.1 before enqueue |
| Brightness of the SDR subtitle overlay over an HDR or Dolby Vision picture | unverified | Device; a dimming factor for white if needed |
| The `hvgl` PingFang fallback inside Dusk's libass build | known bug, fix designed (§9) | The #85 and #109 clips |
| Seeking back inside a live HLS window (Plex Live TV, IPTV timeshift) | designed (§5.2) | HLS rig, real tuner |
| Memory for a 100 Mbit/s title on Apple TV | working values in §4 | Device, range server rig |
| Software decoding and `bwdif` on the slowest supported devices | unverified | Device; feeds the budgets in §11.3 |
| AV1 through dav1d: the budget table | today's conservative policy | Device |

Standing risks, with no check that closes them:

- **Ownership.** Dusk now owns demuxing, sync and decoding errors that
  AVPlayer and libvlc absorbed. Odd files that played by luck will surface as
  bugs. The corpus in §14.1 grows with every report.
- **Security.** The demuxers and decoders parse untrusted files. The pinned
  FFmpeg, libass and FreeType releases need updating when upstream fixes
  security bugs, on Dusk's own initiative.
- **Licensing.** §15.2.
- **Two engines remain.** `AVPlayerEngine` is small but it is still a second
  code path with its own failure modes, exercised rarely. The device checks
  in §14.3 cover both of its cases.

### 16.3 Product questions for Marvin

1. **AirPlay video.** This spec keeps it on `AVPlayerEngine`, which widens
   "AVPlayer only for FairPlay" by one case. The alternative is to remove
   AirPlay video. Confirm.
2. **A link too slow for the file.** This spec keeps Quality manual, as the
   rule in `AGENTS.md` demands: a starving direct play stalls and recovers,
   and the viewer picks a preset. "Transcode only when bandwidth requires"
   can also be read as an automatic switch after sustained starvation. That
   would be a new product rule.
3. **An HDR off switch.** "HDR & Dolby Vision" disappears as a setting
   because it gated a remux. Whether Dusk should offer a plain "play
   everything as SDR" output preference is open; nothing in the engine
   depends on the answer.
4. **Subtitles in Picture in Picture for HDR titles.** None, by §9. Confirm
   that this is acceptable on iPhone and iPad.

## 17. Sources

- `~/dusk-qa/audio-infuse-vs-dusk/report.md`: Infuse's architecture and audio
  path, the FFmpeg symbols in today's VLCKit binary, VLC 4 and MPVUI as
  public references, the rejected hybrid, and the open device readings.
- `docs/playback.md`: every current workaround this spec removes, with the
  measurements behind them.
- `docs/iptv.md`, `docs/jellyfin/04-architecture.md` (§12),
  `docs/analytics.md`.
- tvOS and iOS 27.2 SDK headers, read for this spec:
  `AVSampleBufferVideoRenderer` (tvOS 17+, performance metrics 17.4+),
  `AVSampleBufferAudioRenderer` (spatialisation formats, time pitch),
  `AVSampleBufferRenderSynchronizer` (`setRate:time:atHostTime:`), the
  sample-buffer PiP content source, `kCMVideoCodecType_DolbyVisionHEVC`, the
  mastering display and content light level extensions, and the VideoToolbox
  decoder specification keys. No external-playback API on the sample-buffer
  renderers.
- Upstream, read 2026-12-12: FFmpeg `configure` (default licence), FFmpeg
  `libavfilter/vf_bwdif.c` (licence header), libass `configure.ac` and
  `COPYING`.
- Deployment targets (`project.yml`): iOS 18.0, tvOS 26.0, macOS 26.0. Every
  API named here is available on all three.
