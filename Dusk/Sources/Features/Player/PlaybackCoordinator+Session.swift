import AVFoundation
import Foundation
import OSLog

private let playbackSessionLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Dusk",
    category: "PlaybackSession"
)

/// How one attempt on one server ended.
enum PlaybackSessionOutcome {
    case started
    /// This server can't deliver the item, but another one might: the details
    /// fetch failed, the server is gone, there is no playable part, the
    /// transcode decision failed, or no URL could be built.
    case hardFailure(String)
    /// The server refused the stream over a connection that leaves its local
    /// network: Plex's remote-streaming rule (see `RemotePlaybackRefusal`).
    case refusedRemotely
    /// A newer attempt or a dismissal took over while this one loaded.
    case superseded
}

extension PlaybackCoordinator {
    /// How long one candidate server gets to answer before the walk moves on.
    /// The session's own 15 s request timeout is the right ceiling for the last
    /// candidate, but waiting it out on each of them would turn a fallback into
    /// half a minute of spinner. Generous enough for a sleeping NAS to spin its
    /// disks up and answer a `checkFiles` metadata request.
    static let candidateFetchDeadline: Duration = .seconds(10)

    /// Plays `id`, walking the item's other servers when one of them fails
    /// hard. Sets `loadError` when nothing could be started.
    ///
    /// `resumeOffsetMilliseconds` is the offset of the instance the user
    /// actually picked, so that instance plays first even when a
    /// higher-priority server also has the item: the progress belongs to this
    /// copy, and splitting it across two servers is what makes a series resume
    /// in two places. A fallback server only inherits the offset when its own
    /// copy is the same length (`resumeOffsetDurationMilliseconds`, within 2 %)
    /// — otherwise it starts from whatever position that server itself knows.
    @discardableResult
    func runPlaybackAttempt(
        id: MediaItemID,
        startPositionOverride: TimeInterval?,
        resumeOffsetMilliseconds: Int?,
        resumeOffsetDurationMilliseconds: Int? = nil,
        selectedMediaID: String?,
        restrictToItemServer: Bool = false,
        prerollFeature: PrerollPlayback.Feature? = nil,
        attemptID: UUID
    ) async -> Bool {
        let isPlayableOffline = downloadManager?.isPlayableOffline(id: id) == true
        let resolution = PlaybackSourceResolver(media: self.media).resolve(
            for: id,
            // An explicitly chosen media version only exists on its own server.
            restrictToItemServer: restrictToItemServer || selectedMediaID != nil,
            prefersRequestedInstance: (resumeOffsetMilliseconds ?? 0) > 0
        )

        var candidates = resolution.identifiers
        if isPlayableOffline {
            // The downloaded file belongs to the server it came from and plays
            // with no connection, so it always goes first.
            candidates = [id] + candidates.filter { $0 != id }
        }
        if candidates.isEmpty {
            // Nothing connected. Try the item as asked anyway: this is the
            // offline path, and it surfaces the normal error when it is not.
            candidates = [id]
        }

        var firstFailureMessage: String?
        var wasRefusedRemotely = false
        lastStartFailureError = nil

        for (index, candidate) in candidates.enumerated() {
            let isLastCandidate = index == candidates.index(before: candidates.endIndex)
            func start() async -> PlaybackSessionOutcome {
                await startPlaybackSession(
                    id: candidate,
                    startPositionOverride: startPositionOverride,
                    resumeOffsetMilliseconds: resumeOffsetMilliseconds,
                    resumeOffsetDurationMilliseconds: resumeOffsetDurationMilliseconds,
                    // Only the copy the offset was measured on may use it blindly.
                    // Both spellings count: the resolver fills in a missing server.
                    carriesRequestedOffset: candidate == id || candidate == resolution.requestedID,
                    selectedMediaID: selectedMediaID,
                    prerollFeature: prerollFeature,
                    attemptID: attemptID,
                    allowsMovieCopySelection: !restrictToItemServer && selectedMediaID == nil,
                    fetchDeadline: isLastCandidate ? nil : Self.candidateFetchDeadline
                )
            }

            var outcome = await start()
            // A LAN address can lose the connection race (a slow wake-up, a
            // network change the session has not caught up with); Plex then
            // judges the stream remote. Re-race once and retry over the LAN.
            if case .refusedRemotely = outcome,
               await self.media.reconnectOverLocalNetwork(serverID: candidate.serverID) {
                guard !Task.isCancelled, currentPlaybackAttemptID == attemptID else { return false }
                playbackSessionLogger.notice(
                    "Plex refused \(candidate.storageKey, privacy: .public) as remote playback; retrying over the local network"
                )
                outcome = await start()
            }

            switch outcome {
            case .started:
                return true
            case .superseded:
                return false
            case .refusedRemotely, .hardFailure:
                var message = "Plex refused remote playback"
                if case let .hardFailure(failure) = outcome {
                    message = failure
                } else {
                    wasRefusedRemotely = true
                }
                firstFailureMessage = firstFailureMessage ?? message
                guard !Task.isCancelled, currentPlaybackAttemptID == attemptID else { return false }
                if !isLastCandidate {
                    playbackSessionLogger.notice(
                        "Playback candidate \(candidate.storageKey, privacy: .public) failed (\(message, privacy: .public)); trying the next server"
                    )
                }
            }
        }

        // A server that refused the stream as remote has the one answer the
        // viewer can act on (be home, or get a pass); it beats another
        // server's generic error.
        ErrorReporter.report(
            .playbackStartFailed,
            reason: wasRefusedRemotely ? .remoteRefused : .allCandidatesFailed,
            error: lastStartFailureError,
            count: candidates.count
        )
        lastStartFailureError = nil

        if wasRefusedRemotely {
            loadError = RemotePlaybackRefusal.message
            return false
        }

        loadError = firstFailureMessage ?? "Could not play this item."
        return false
    }

    /// One attempt on one server.
    ///
    /// - Parameters:
    ///   - carriesRequestedOffset: true when this candidate is the very copy
    ///     `resumeOffsetMilliseconds` was measured on.
    ///   - suppressLocalDownload: ignore the completed download for this item
    ///     and stream from the server instead. Set when the file on disk turned
    ///     out to be unusable.
    ///   - prerollFeature: set only for a fresh Play from the UI. A movie
    ///     starting from the beginning then plays the server's pre-rolls first
    ///     and replays this request once they are done.
    ///   - ignoresRememberedQuality: start in the original even when a quality
    ///     chosen in the last day would apply. Set when that quality failed.
    ///   - fetchDeadline: bounds the metadata fetch so a dead server does not
    ///     hold the candidate walk for the full request timeout. nil leaves the
    ///     session's own timeout in charge (the last candidate).
    func startPlaybackSession(
        id: MediaItemID,
        startPositionOverride: TimeInterval?,
        resumeOffsetMilliseconds: Int?,
        resumeOffsetDurationMilliseconds: Int? = nil,
        carriesRequestedOffset: Bool = true,
        selectedMediaID: String?,
        prerollFeature: PrerollPlayback.Feature? = nil,
        attemptID: UUID,
        suppressLocalDownload: Bool = false,
        allowsMovieCopySelection: Bool = false,
        preparedDetails: MediaDetails? = nil,
        prefersMergedMovieProgress: Bool = false,
        ignoresRememberedQuality: Bool = false,
        fetchDeadline: Duration? = nil
    ) async -> PlaybackSessionOutcome {
        let itemID = id.itemID
        let itemServerID = id.serverID
        let profileSession = self.media.serverSessionToken
        loadError = nil
        qualitySwitchError = nil
        cancelUpNextCountdown()
        cancelDirectPlayFallbackWatch()
        // A new item gets the Dolby Vision 7 conversion back. Reset here, not
        // at the commit below: the remux request labels its session with it.
        isDolbyVision7ConversionSuppressed = false
        isFLACRemuxAudioRefused = false
        losslessSiblingReplacedAudioStreamID = nil
        didRemuxReachPlayback = false
        liveRemuxRecoveryAttempts = 0
        // Any Up Next overlay stays visible as the loading state for the next
        // episode; it's cleared when the new engine commits below.
        // Plex session hygiene: a replaced session that was never finalized
        // (e.g. direct restart) must not leave its server transcoder running.
        if let staleTranscodeSessionID = activeTranscodeSessionID {
            stopTranscodeSessionInBackground(staleTranscodeSessionID, serverID: activePlaybackServerID)
            activeTranscodeSessionID = nil
        }

        // Plex enforces its remote-streaming rule on the stream, not on the
        // metadata: a refused details fetch is some other problem.
        var didFetchDetails = false
        var movieResumeSource: MediaDetails?
        do {
            var details: MediaDetails
            if let preparedDetails {
                details = preparedDetails
            } else if !suppressLocalDownload,
               downloadManager?.isPlayableOffline(id: id) == true,
               let cachedDetails = downloadManager?.cachedMediaDetails(for: id) {
                details = cachedDetails
            } else {
                do {
                    details = try await fetchPlaybackDetails(
                        itemID: itemID,
                        serverID: itemServerID,
                        deadline: fetchDeadline
                    )
                } catch {
                    if let cachedDetails = downloadManager?.cachedMediaDetails(for: id) {
                        details = cachedDetails
                    } else {
                        throw error
                    }
                }
            }

            didFetchDetails = true

            // A newer attempt or a dismissal can supersede this one during the
            // metadata fetch; bail before building any playback state.
            guard !Task.isCancelled, currentPlaybackAttemptID == attemptID, profileSession == self.media.serverSessionToken else { return .superseded }

            let wantsAirPlay = await airPlayController.resolveVideoReceiver()
            guard !Task.isCancelled, currentPlaybackAttemptID == attemptID, profileSession == self.media.serverSessionToken else { return .superseded }
            let downloadedURL = downloadManager?.localPlaybackURL(
                for: id,
                selectedMediaID: selectedMediaID
            )
            // AirPlay receivers cannot consume Dusk's private app-container URL.
            // When the matching Plex server is reachable, ask it for HLS even if
            // this item also has a completed local download.
            let localURL = (wantsAirPlay || suppressLocalDownload) ? nil : downloadedURL
            if allowsMovieCopySelection, localURL == nil, !details.movieContentKeys.isEmpty {
                let copies = await self.media.movieCopies(for: details, includeOtherServers: false, checkFiles: true)
                    .filter { $0.serverID == details.serverID }
                guard !Task.isCancelled, currentPlaybackAttemptID == attemptID,
                      profileSession == self.media.serverSessionToken else { return .superseded }
                movieResumeSource = MoviePlaybackVersion.mostAdvancedCopy(in: copies)
                if let version = MoviePlaybackVersion.preferred(
                    in: copies, maxResolution: preferences.maxResolution, preference: preferences.preferredVersion
                ), version.details.id != details.id {
                    let outcome = await startPlaybackSession(
                        id: version.details.id,
                        startPositionOverride: startPositionOverride,
                        resumeOffsetMilliseconds: movieResumeSource?.resumeOffsetMs ?? resumeOffsetMilliseconds,
                        resumeOffsetDurationMilliseconds: movieResumeSource?.duration ?? resumeOffsetDurationMilliseconds,
                        carriesRequestedOffset: movieResumeSource?.id == version.details.id,
                        selectedMediaID: version.media.id,
                        prerollFeature: prerollFeature,
                        attemptID: attemptID,
                        suppressLocalDownload: suppressLocalDownload,
                        preparedDetails: version.details,
                        prefersMergedMovieProgress: true,
                        fetchDeadline: fetchDeadline
                    )
                    switch outcome {
                    case .started, .superseded: return outcome
                    case .hardFailure, .refusedRemotely: break // Try the requested copy before leaving this server.
                    }
                }
            }
            if let prerollFeature,
               localURL == nil, !wantsAirPlay,
               startPositionOverride == 0 || (startPositionOverride == nil && !resumesMidway(
                   details: details,
                   resumeOffsetMilliseconds: resumeOffsetMilliseconds,
                   resumeOffsetDurationMilliseconds: resumeOffsetDurationMilliseconds,
                   carriesRequestedOffset: carriesRequestedOffset
               )) {
                if await startPrerollsIfConfigured(
                    for: details,
                    serverID: itemServerID,
                    feature: prerollFeature,
                    attemptID: attemptID
                ) {
                    return .started
                }
                guard !Task.isCancelled, currentPlaybackAttemptID == attemptID, profileSession == self.media.serverSessionToken else { return .superseded }
            }
            let localMediaVersion = localURL.flatMap { _ in
                downloadManager?.downloadedMediaVersion(
                    for: id,
                    in: details,
                    selectedMediaID: selectedMediaID
                )
            }
            if localURL != nil && localMediaVersion == nil {
                playbackSessionLogger.error(
                    "Playback attempt failed before engine selection for ratingKey \(itemID, privacy: .public): local download metadata did not match the downloaded media version"
                )
                // The file on disk is unusable, but the server it came from can
                // still stream the item. Retry this same candidate online rather
                // than ending the walk on a download error.
                return await startPlaybackSession(
                    id: id,
                    startPositionOverride: startPositionOverride,
                    resumeOffsetMilliseconds: resumeOffsetMilliseconds,
                    resumeOffsetDurationMilliseconds: resumeOffsetDurationMilliseconds,
                    carriesRequestedOffset: carriesRequestedOffset,
                    selectedMediaID: selectedMediaID,
                    prerollFeature: prerollFeature,
                    attemptID: attemptID,
                    suppressLocalDownload: true,
                    allowsMovieCopySelection: allowsMovieCopySelection,
                    fetchDeadline: fetchDeadline
                )
            }
            let media = localMediaVersion?.media ?? resolveMediaVersion(
                in: details,
                selectedMediaID: selectedMediaID
            )
            let part = localMediaVersion?.part ?? media?.firstAvailablePart

            guard var media,
                  var part else {
                playbackSessionLogger.error(
                    "Playback attempt failed before engine selection for ratingKey \(itemID, privacy: .public): no playable media version was available"
                )
                return .hardFailure("No playable media found.")
            }

            // Plex reports hvc1 and hev1 alike as "hevc"; AVPlayer shows no
            // picture for hev1. Probe the file before handing an HEVC MP4 to
            // AVPlayer and stamp the answer on the details, so every engine
            // decision of this session (remux, fallbacks) sees it.
            if !wantsAirPlay,
               StreamResolver.needsHEVCSampleEntryProbe(
                   media: media,
                   forceAVPlayer: preferences.forceAVPlayer,
                   forceVLCKit: preferences.forceVLCKit
               ),
               let probeURL = localURL ?? self.media.directPlayURL(for: part, serverID: itemServerID),
               let sampleEntry = await HEVCSampleEntryProbe.sampleEntry(
                   of: probeURL,
                   cacheKey: localURL.map { "file:\($0.path)" } ?? "\(itemServerID ?? "-")/\(part.id)/\(part.key)"
               ) {
                guard !Task.isCancelled, currentPlaybackAttemptID == attemptID,
                      profileSession == self.media.serverSessionToken else { return .superseded }
                let stamped = details.stampingVideoSampleEntry(sampleEntry, mediaID: media.id, partID: part.id)
                if let stampedMedia = stamped.media.first(where: { $0.id == media.id }),
                   let stampedPart = stampedMedia.parts.first(where: { $0.id == part.id }) {
                    details = stamped
                    media = stampedMedia
                    part = stampedPart
                }
            }

            // The session's server, in this order: the one the candidate names,
            // the one the downloaded record belongs to, then the primary for an
            // unstamped item. Everything the session reports goes here only.
            let serverID = itemServerID
                ?? downloadManager?.serverID(for: id)
                ?? self.media.pool.primary?.serverID
            let showScope = ShowTrackPreferenceStore.Scope(
                profileID: profileSession.profileID, serverID: serverID, details: details
            )
            let rememberedTracks = showScope.flatMap { showTrackPreferenceStore.preferences(for: $0) }
            let rememberedAudio = rememberedTracks?.audioStream(in: part)
            let hasRememberedMatch = rememberedTracks?.hasMatch(in: part) == true
            let defaultSubtitleID = PlayerViewModel.preferredSubtitleStreamID(
                inPart: part,
                policy: SubtitleSelectionPolicy(preferences: preferences),
                audioStream: rememberedAudio
            )
            let startupSubtitleID = rememberedTracks.map {
                $0.subtitleStreamID(in: part, fallback: defaultSubtitleID)
            } ?? defaultSubtitleID
            let hasHDRVideo = ShowTrackPreferences.hasHDRVideo(in: part)
            // Picture first: a PGS/VobSub/ASS pick (automatic or remembered)
            // must not veto the HDR/DV remux and send the video into VLC.
            // The remux starts with a same-language text subtitle, or none;
            // a remembered preference is kept for compatible episodes, and
            // direct play (no remux possible) still opens on the original.
            let remuxSubtitleID = ShowTrackPreferences.remuxSubtitleStreamID(startupSubtitleID, in: part)
            let convertsRememberedAudio = rememberedAudio.map {
                (StreamResolver.containsAV1(media)
                    ? !StreamResolver.canCopyAV1Audio($0)
                    : !StreamResolver.canCopyIntoRemux(audio: $0)) &&
                    (hasHDRVideo || PlayerViewModel.isLocallyUndecodableAudioCodec($0.codec))
            } == true

            let resolverDecision = StreamResolver.evaluate(
                media: media,
                forceAVPlayer: preferences.forceAVPlayer,
                forceVLCKit: preferences.forceVLCKit
            )

            let sessionIdentifier = UUID().uuidString
            var playbackURL: URL
            var sanitizedURL: String
            var playbackDecision: PlaybackDecision
            let usesLocalDownload: Bool
            var engineType = resolverDecision.engine
            var resolverReason = resolverDecision.reason
            var transcodeSessionID: String?
            var hdrRemuxFallback: HDRRemuxFallback?
            var spatialAudioStreamIDs: (audio: String?, subtitle: String?, convertsAudio: Bool, restoresDolbyAtmos: Bool, convertedAudioCodec: String?, convertedAudioChannels: Int?)?

            if let localURL {
                if StreamResolver.containsAV1(media), resolverDecision.requiresServerTranscode {
                    return .hardFailure("This AV1 download needs a compatible device or an online Plex conversion.")
                }
                playbackURL = localURL
                sanitizedURL = localURL.path
                playbackDecision = .localDownload
                usesLocalDownload = true
            } else {
                if wantsAirPlay, self.media.pool.connection(for: itemServerID) == nil {
                    return .hardFailure("Connect to the matching Plex server to AirPlay this item.")
                }

                guard let directPlayURL = self.media.directPlayURL(for: part, serverID: itemServerID) else {
                    playbackSessionLogger.error(
                        "Playback attempt failed before engine selection for ratingKey \(itemID, privacy: .public): could not construct direct play URL for media \(media.id, privacy: .public), part \(part.id, privacy: .public)"
                    )
                    return .hardFailure("Could not construct playback URL.")
                }
                playbackURL = directPlayURL
                sanitizedURL = self.media.sanitizedPlaybackURLString(for: directPlayURL)
                playbackDecision = .directPlay
                usesLocalDownload = false
                if !wantsAirPlay {
                    try await self.media.checkRemoteDirectPlayAccess(directPlayURL, serverID: itemServerID)
                }

                if wantsAirPlay {
                    let mediaIndex = details.media.firstIndex { $0.id == media.id } ?? 0
                    let airPlaySessionID = UUID().uuidString
                    let audioStreamID = rememberedAudio?.id ?? PlayerViewModel.preferredAudioStreamID(
                        inPart: part,
                        preferredLanguage: preferences.defaultAudioLanguage
                    )
                    let subtitleStreamID = startupSubtitleID
                    let result = try await self.media.airPlayStreamURL(
                        itemID: itemID,
                        mediaIndex: mediaIndex,
                        sessionIdentifier: sessionIdentifier,
                        transcodeSessionID: airPlaySessionID,
                        audioStreamID: audioStreamID,
                        subtitleStreamID: subtitleStreamID,
                        serverID: itemServerID
                    )
                    guard case .transcodeAvailable = result.outcome else {
                        stopTranscodeSessionInBackground(airPlaySessionID, serverID: itemServerID)
                        return .hardFailure(airPlayUnavailableMessage(for: result.outcome))
                    }

                    playbackURL = result.url
                    sanitizedURL = self.media.sanitizedPlaybackURLString(for: result.url)
                    playbackDecision = .airPlay
                    transcodeSessionID = airPlaySessionID
                    engineType = .avPlayer
                    resolverReason = "AirPlay route selected; Plex receiver-compatible HLS"
                    activeAudioStreamID = audioStreamID
                    activeSubtitleStreamID = subtitleStreamID
                } else if !ignoresRememberedQuality,
                          let preset = rememberedQualityStore.quality?.startingPreset(for: media, now: .now),
                          let stream = await requestRememberedQuality(
                              preset,
                              itemID: itemID,
                              mediaIndex: details.media.firstIndex { $0.id == media.id } ?? 0,
                              sessionIdentifier: sessionIdentifier,
                              audioStreamID: rememberedAudio?.id ?? PlayerViewModel.preferredAudioStreamID(
                                  inPart: part,
                                  preferredLanguage: preferences.defaultAudioLanguage
                              ),
                              subtitleStreamID: startupSubtitleID,
                              serverID: itemServerID
                          ) {
                    playbackURL = stream.url
                    sanitizedURL = self.media.sanitizedPlaybackURLString(for: stream.url)
                    playbackDecision = .transcode(preset)
                    transcodeSessionID = stream.sessionID
                    engineType = preferences.forceVLCKit ? .vlcKit : .avPlayer
                    resolverReason = "Quality chosen in the last day: \(preset.displayName)"
                } else if resolverDecision.requiresServerTranscode {
                    // Delivery ladder: direct play cannot render this media
                    // correctly (Dolby Vision profile 5 or AV1 capability /
                    // packaging). Try video copy first, then a compatible
                    // server stream. AV1 never falls back to a known-unplayable
                    // file when the server cannot prepare either path.
                    let mediaIndex = details.media.firstIndex { $0.id == media.id } ?? 0
                    let remuxAudioPick = rememberedAudio ?? PlayerViewModel.preferredRemuxAudioStream(
                        inPart: part,
                        preferredLanguage: preferences.defaultAudioLanguage
                    )
                    // A bitmap subtitle would force a video re-encode; start
                    // without it rather than lose Dolby Vision.
                    let requestedSubtitleID = StreamResolver.containsAV1(media) ? startupSubtitleID : remuxSubtitleID
                    let subtitleStreamID = requestedSubtitleID.flatMap { id -> String? in
                        guard let stream = part.streams.first(where: { $0.kind == .subtitle && $0.id == id }) else {
                            return nil
                        }
                        return StreamResolver.containsAV1(media) || StreamResolver.canRideRemux(subtitle: stream) ? id : nil
                    }
                    let (dolbyVisionRemux, audioStreamID) = await requestStartupRemux(
                        itemID: itemID,
                        mediaIndex: mediaIndex,
                        media: media,
                        part: part,
                        audioPick: remuxAudioPick,
                        triesLosslessSibling: rememberedAudio == nil,
                        subtitleStreamID: subtitleStreamID,
                        convertsAudio: convertsRememberedAudio,
                        restoresServerSelection: !hasRememberedMatch,
                        sessionIdentifier: sessionIdentifier,
                        serverID: itemServerID
                    )
                    if let dolbyVisionRemux {
                        playbackURL = dolbyVisionRemux.url
                        sanitizedURL = self.media.sanitizedPlaybackURLString(for: dolbyVisionRemux.url)
                        playbackDecision = .spatialAudio
                        transcodeSessionID = dolbyVisionRemux.transcodeSessionID
                        hdrRemuxFallback = dolbyVisionRemux.fallback
                        engineType = .avPlayer
                        resolverReason = dolbyVisionRemux.reason
                        spatialAudioStreamIDs = (
                            audioStreamID, subtitleStreamID,
                            dolbyVisionRemux.convertsAudio, dolbyVisionRemux.restoresDolbyAtmos,
                            dolbyVisionRemux.convertedAudioCodec, dolbyVisionRemux.convertedAudioChannels
                        )
                    } else if StreamResolver.containsHEV1Video(media) {
                        // A server stream would copy the hev1 video again and
                        // stay black on AVPlayer; VLCKit decodes the file.
                        playbackSessionLogger.notice(
                            "No hev1 remux for ratingKey \(itemID, privacy: .public); direct play on VLCKit"
                        )
                    } else {
                        let serverStreamSessionID = UUID().uuidString
                        do {
                            let result = try await self.media.serverStreamURL(
                                itemID: itemID,
                                mediaIndex: mediaIndex,
                                sessionIdentifier: sessionIdentifier,
                                transcodeSessionID: serverStreamSessionID,
                                audioStreamID: StreamResolver.containsAV1(media) || hasRememberedMatch ? audioStreamID : nil,
                                subtitleStreamID: StreamResolver.containsAV1(media) || hasRememberedMatch ? (subtitleStreamID ?? "0") : nil,
                                forceVideoTranscode: StreamResolver.containsAV1(media),
                                serverID: itemServerID
                            )
                            if case .transcodeAvailable = result.outcome {
                                confirmServerStreamOnFirstFrame(result, serverID: itemServerID)
                                playbackURL = result.url
                                sanitizedURL = self.media.sanitizedPlaybackURLString(for: result.url)
                                playbackDecision = .serverStream
                                transcodeSessionID = serverStreamSessionID
                                engineType = !StreamResolver.containsAV1(media) && preferences.forceVLCKit ? .vlcKit : .avPlayer
                                resolverReason = "Server stream: \(resolverDecision.reason)"
                                if StreamResolver.containsAV1(media) {
                                    activeAudioStreamID = audioStreamID
                                    activeSubtitleStreamID = subtitleStreamID
                                }
                            } else {
                                stopTranscodeSessionInBackground(serverStreamSessionID, serverID: itemServerID)
                                if StreamResolver.containsAV1(media) {
                                    return .hardFailure("Plex could not prepare a compatible AV1 stream.")
                                }
                                playbackSessionLogger.notice(
                                    "Server stream unavailable for ratingKey \(itemID, privacy: .public) (outcome \(String(describing: result.outcome), privacy: .public)); proceeding with direct play"
                                )
                            }
                        } catch {
                            stopTranscodeSessionInBackground(serverStreamSessionID, serverID: itemServerID)
                            if StreamResolver.containsAV1(media) {
                                return .hardFailure(error.localizedDescription)
                            }
                            ErrorReporter.report(.transcodeFailed, reason: .serverStreamRequestFailed, error: error)
                            playbackSessionLogger.error(
                                "Server stream request failed for ratingKey \(itemID, privacy: .public): \(error.localizedDescription, privacy: .public); proceeding with direct play"
                            )
                        }
                    }
                } else {
                    // Dolby Atmos / spatial audio and HDR video: a VLCKit-only
                    // file whose audio is Dolby, or whose video is HDR (HDR10,
                    // HDR10+, HLG, Dolby Vision 7/8), goes to AVPlayer through
                    // a lossless Plex remux. Anything short of a confirmed
                    // copy-remux keeps plain direct play.
                    let remuxAudioStream = rememberedAudio ?? PlayerViewModel.preferredRemuxAudioStream(
                        inPart: part,
                        preferredLanguage: preferences.defaultAudioLanguage
                    )
                    let subtitleStreamID = remuxSubtitleID
                    let mediaIndex = details.media.firstIndex { $0.id == media.id } ?? 0
                    // The request decides conversion before contacting Plex:
                    // HDR/DV + TrueHD/DTS starts on AVPlayer with FLAC (or
                    // E-AC-3) audio.
                    let (remux, audioStreamID) = await requestStartupRemux(
                        itemID: itemID,
                        mediaIndex: mediaIndex,
                        media: media,
                        part: part,
                        audioPick: remuxAudioStream,
                        triesLosslessSibling: rememberedAudio == nil,
                        subtitleStreamID: subtitleStreamID,
                        convertsAudio: convertsRememberedAudio,
                        restoresServerSelection: !hasRememberedMatch,
                        sessionIdentifier: sessionIdentifier,
                        serverID: itemServerID
                    )
                    if let remux {
                        playbackURL = remux.url
                        sanitizedURL = self.media.sanitizedPlaybackURLString(for: remux.url)
                        playbackDecision = .spatialAudio
                        transcodeSessionID = remux.transcodeSessionID
                        hdrRemuxFallback = remux.fallback
                        engineType = .avPlayer
                        resolverReason = remux.reason
                        spatialAudioStreamIDs = (
                            audioStreamID, subtitleStreamID, remux.convertsAudio, remux.restoresDolbyAtmos,
                            remux.convertedAudioCodec, remux.convertedAudioChannels
                        )
                    }
                }
            }

            // The attempt may have been superseded while resolving the stream
            // (metadata fetch or server-stream decision). Abort and release any
            // transcode session we started so it doesn't linger on the server.
            guard !Task.isCancelled, currentPlaybackAttemptID == attemptID, profileSession == self.media.serverSessionToken else {
                if let transcodeSessionID {
                    stopTranscodeSessionInBackground(transcodeSessionID, serverID: itemServerID)
                }
                return .superseded
            }

            switch playbackDecision {
            case .directPlay, .localDownload:
                let directDecision = StreamResolver.evaluateForDirectPlayback(
                    media: media,
                    part: part,
                    enhancementMode: preferences.videoEnhancementMode,
                    selectedSubtitleStreamID: startupSubtitleID,
                    forceAVPlayer: preferences.forceAVPlayer,
                    forceVLCKit: preferences.forceVLCKit
                )
                engineType = directDecision.engine
                resolverReason = directDecision.reason
                if hasRememberedMatch,
                   !hasHDRVideo, !StreamResolver.containsAV1(media), !preferences.forceAVPlayer,
                   let subtitleID = startupSubtitleID,
                   part.streams.contains(where: { $0.id == subtitleID && $0.key != nil }),
                   !usesLocalDownload || downloadManager?.localSubtitleURL(for: id, streamID: subtitleID) != nil {
                    engineType = .vlcKit
                    resolverReason = "Remembered show subtitle; VLCKit mounts Plex sidecar files"
                }
            default:
                break
            }
            // Hub/list responses can carry the current Plex resumeOffsetMs even when
            // the item-detail response omits it. Keep that initiating offset as
            // a fallback so tapping a visible "Resume" item cannot silently
            // become playback from zero. Merged movies carry their most advanced
            // offset across matching runtimes; other sessions prefer the copy's
            // own detail offset. The explicit startPositionOverride used by
            // "Play From Start" wins below.
            let detailViewOffset = details.resumeOffsetMs.flatMap { $0 > 0 ? $0 : nil }
            let initiatingViewOffset = carriedResumeOffsetMs(
                movieResumeSource?.resumeOffsetMs ?? resumeOffsetMilliseconds,
                referenceDurationMs: movieResumeSource?.duration ?? resumeOffsetDurationMilliseconds,
                candidateDurationMs: details.duration,
                carriesRequestedOffset: movieResumeSource.map { $0.id == details.id } ?? carriesRequestedOffset
            )
            let serverViewOffset = (movieResumeSource != nil || prefersMergedMovieProgress)
                ? (initiatingViewOffset ?? detailViewOffset)
                : (detailViewOffset ?? initiatingViewOffset)
            let effectiveViewOffset = usesLocalDownload
                ? offlinePlaybackSyncManager?.effectiveViewOffsetMs(
                    serverID: serverID,
                    itemID: itemID,
                    fallback: serverViewOffset
                  )
                : serverViewOffset
            let startPosition = startPositionOverride ?? effectiveViewOffset.map { TimeInterval($0) / 1000.0 }
            let attemptContext = PlaybackAttemptContext(
                attemptID: attemptID,
                title: details.title,
                itemID: itemID,
                engine: engineType,
                resolverReason: resolverReason,
                mediaID: media.id,
                partID: part.id,
                sanitizedPlaybackURL: sanitizedURL
            )

            playbackSessionLogger.notice(
                "Playback attempt \(attemptContext.attemptLabel, privacy: .public) prepared for ratingKey \(itemID, privacy: .public), title \(details.title, privacy: .public), engine \(String(describing: engineType), privacy: .public), media \(media.id, privacy: .public), part \(part.id, privacy: .public), startPosition=\(String(describing: startPosition), privacy: .public), reason \(resolverReason, privacy: .public), URL \(sanitizedURL, privacy: .public)"
            )

            let newEngine = PlaybackEngineFactory.makeEngine(type: engineType)
            // Server streams are HLS from the Plex transcoder; like manual
            // transcodes they keep the native renderer as the video path.
            let videoEnhancementRequest: VideoEnhancementRequest
            if playbackDecision.isServerHLSStream {
                videoEnhancementRequest = .disabled
            } else if case .airPlay = playbackDecision {
                videoEnhancementRequest = .disabled
            } else {
                videoEnhancementRequest = VideoEnhancementRequest.make(
                    mode: preferences.videoEnhancementMode,
                    media: media,
                    part: part
                )
            }
            newEngine.configureVideoEnhancement(videoEnhancementRequest)
            newEngine.applySubtitleFontSize(preferences.subtitleFontSize)
            newEngine.applySubtitleStyle(preferences.subtitleStyle)
            newEngine.onPlaybackEnded = { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.handlePlaybackEnded()
                }
            }
            newEngine.setPictureInPictureDelegate(self)

            isPictureInPictureActive = false
            pendingPictureInPictureRestoreCompletion = nil
            hasScrobbled = false
            // The next attempt is now live: tear down the Up Next overlay (kept
            // visible during the load so it doubled as the loading state) and
            // the credits poster.
            upNextPresentation = nil
            upNextPoster = nil
            hiddenUpNextAdvance = nil
            // A new item gets its own one-shot auto-skips.
            spentAutoSkipMarkerIDs = []
            stutterTranscodeItemID = nil
            stutterTranscodeAttemptID = nil
            manuallySelectedAudioStreamID = nil
            manuallySelectedSubtitleStreamID = nil
            didFinalizeCurrentSession = false
            lastReportedTimeMs = 0
            lastReportedDurationMs = 0
            self.itemID = itemID
            if let spatialAudioStreamIDs {
                // The remux is built around exactly these streams; the player
                // lists and changes them through Plex (server track selection).
                activeAudioStreamID = spatialAudioStreamIDs.audio
                activeSubtitleStreamID = spatialAudioStreamIDs.subtitle
                remuxAudioConversion = spatialAudioStreamIDs.convertsAudio
                    ? RemuxAudioConversion(
                        audioStreamID: spatialAudioStreamIDs.audio,
                        restoresDolbyAtmos: spatialAudioStreamIDs.restoresDolbyAtmos,
                        codec: spatialAudioStreamIDs.convertedAudioCodec ?? AudioTarget.surroundEAC3.codec,
                        channels: spatialAudioStreamIDs.convertedAudioChannels
                    )
                    : nil
            } else if case .serverStream = playbackDecision, StreamResolver.containsAV1(media) {
                // Keep the exact streams used to build the AV1 conversion.
                remuxAudioConversion = nil
            } else if !wantsAirPlay {
                remuxAudioConversion = nil
                activeAudioStreamID = rememberedAudio?.id ?? PlayerViewModel.preferredAudioStreamID(
                    inPart: part, preferredLanguage: preferences.defaultAudioLanguage
                )
                activeSubtitleStreamID = startupSubtitleID
            }
            activePlaybackServerID = serverID
            activeShowTrackScope = showScope
            pendingExplicitTrackSelection = hasRememberedMatch
                ? ExplicitTrackSelection(audioStreamID: activeAudioStreamID, subtitleStreamID: activeSubtitleStreamID)
                : nil
            if let showScope, hasRememberedMatch,
               !usesLocalDownload, !playbackDecision.isSpatialAudio {
                syncShowStreamsToPlex(
                    partID: part.id,
                    audioStreamID: activeAudioStreamID,
                    subtitleStreamID: activeSubtitleStreamID ?? "0",
                    serverID: showScope.serverID
                )
            }
            remuxTrackSelection = playbackDecision.isSpatialAudio
                ? ExplicitTrackSelection(audioStreamID: activeAudioStreamID, subtitleStreamID: activeSubtitleStreamID)
                : nil
            if playbackDecision.isServerHLSStream, !playbackDecision.isSpatialAudio {
                remuxTrackSelection = ExplicitTrackSelection(audioStreamID: activeAudioStreamID, subtitleStreamID: activeSubtitleStreamID)
            }
            activePlaybackUsesLocalDownload = usesLocalDownload
            activePlaybackSessionIdentifier = sessionIdentifier
            activeTranscodeSessionID = transcodeSessionID
            activeItemDetails = details
            if coverFirstCommittedItem == nil {
                coverFirstCommittedItem = details
            }
            coverLastCommittedItem = details
            refreshAdjacentEpisodesIfNeeded()
            // Ahead of the engine so the display's mode switch (which blanks the
            // screen briefly) overlaps buffering instead of playback.
            let dolbyVisionRemux = remuxDolbyVisionConfiguration(for: media, decision: playbackDecision)
            let dolbyVision7Conversion = remuxDolbyVision7Conversion(for: media, decision: playbackDecision)
            DisplayModeMatcher.apply(
                media: media,
                part: part,
                decision: playbackDecision,
                dolbyVision: dolbyVision7Conversion ?? dolbyVisionRemux
            )
            resetAudioOffset()
            restoreSubtitleDelay(serverID: serverID, itemID: itemID, on: newEngine)
            engine = newEngine
            let preferredAudioTrackPosition: Int? = switch playbackDecision {
            case .directPlay, .localDownload:
                // Chosen pre-start so VLCKit opens on the winning track and
                // never has to switch (and restart the audio output) mid-start.
                rememberedAudio.flatMap { stream -> Int? in
                    guard !PlayerViewModel.isLocallyUndecodableAudioCodec(stream.codec) else { return nil }
                    return part.streams.filter { $0.kind == .audio }.firstIndex { $0.id == stream.id }
                } ?? PlayerViewModel.preferredAudioStreamPosition(
                    inPart: part,
                    preferredLanguage: preferences.defaultAudioLanguage
                )
            case .transcode, .serverStream, .spatialAudio, .airPlay, .liveTV:
                // HLS rewrites the stream layout; positions no longer apply.
                nil
            }
            let audioStreamSummary = part.streams
                .filter { $0.kind == .audio }
                .map { stream in
                    "[\(stream.displayTitle ?? stream.codec ?? "?") lang=\(stream.languageCode ?? stream.languageTag ?? "nil") ch=\(stream.channels.map(String.init) ?? "?") default=\(stream.isDefault ?? false) selected=\(stream.isServerSelected ?? false)]"
                }
                .joined(separator: " ")
            let preferredLanguageLabel = preferences.defaultAudioLanguage
            playbackSessionLogger.notice(
                "Audio preselect position=\(preferredAudioTrackPosition.map(String.init) ?? "none", privacy: .public) preferredLanguage=\(preferredLanguageLabel, privacy: .public) streams=\(audioStreamSummary, privacy: .public)"
            )
            playbackSource = PlaybackSource(
                url: playbackURL,
                startPosition: startPosition,
                context: attemptContext,
                preferredAudioTrackPosition: preferredAudioTrackPosition,
                preferredAudioChannelCount: rememberedAudio?.channels ?? PlayerViewModel.preferredAudioStreamChannelCount(
                    inPart: part,
                    preferredLanguage: preferences.defaultAudioLanguage
                ),
                locality: sourceLocality(for: playbackURL, serverID: serverID),
                restoresDolbyAtmos: hdrRemuxFallback == nil && playbackDecision.isSpatialAudio && activeAudioStreamIsDolbyAtmos(in: part),
                dolbyVisionRemux: dolbyVisionRemux,
                dolbyVision7Conversion: dolbyVision7Conversion,
                remuxVariantCodecs: (dolbyVision7Conversion ?? dolbyVisionRemux) == nil
                    ? nil : remuxVariantCodecs(in: part),
                hdrRemuxFallback: hdrRemuxFallback,
                retagsHEV1SampleEntry: playbackDecision.isSpatialAudio && dolbyVisionRemux == nil
                    && StreamResolver.containsHEV1Video(media),
                repairsKeyframeTimestamps: playbackDecision.isSpatialAudio,
                credentialPolicy: self.media.playback(for: serverID).credentialPolicy,
                traits: self.media.playback(for: serverID).traits,
                filtersServerVariants: playbackDecision.isServerHLSStream
                    && self.media.playback(for: serverID).traits.remuxNeedsVariantFilter,
                expectedDuration: (media.duration ?? details.duration).map { TimeInterval($0) / 1000 },
                stutterTranscode: stutterTranscodeContext(decision: playbackDecision, part: part),
                expectedAudio: expectedAudioDelivery(decision: playbackDecision, part: part)
            )
            debugInfo = PlaybackDebugInfo(
                title: details.title,
                engine: engineType,
                decision: playbackDecision,
                media: media,
                part: part,
                attemptID: attemptID,
                resolverReason: resolverReason,
                sanitizedPlaybackURL: sanitizedURL
            )
            playerPresentationID = UUID()
            nowPlayingController.beginSession(
                details: details,
                engine: newEngine,
                media: self.media,
                skipBackwardInterval: preferences.playerDoubleTapBackwardInterval.timeInterval,
                skipForwardInterval: preferences.playerDoubleTapForwardInterval.timeInterval
            )
            startTimelineReporting()
            sharePlayController.playbackItemDidChange(
                activity: currentSharePlayActivity,
                engine: newEngine
            )

            if playbackDecision.isDirectPlay || playbackDecision.isSpatialAudio || playbackDecision.qualityPreset != nil {
                // Online direct play gets the automatic delivery-ladder watch:
                // if the engine dies, the session swaps to a server stream.
                // A failed Atmos remux falls back to plain direct play, a
                // remembered quality that never plays to the original.
                startDirectPlayFallbackWatch()
            }

            return .started
        } catch {
            // Don't surface an error for a superseded/dismissed attempt.
            guard !Task.isCancelled, currentPlaybackAttemptID == attemptID, profileSession == self.media.serverSessionToken else { return .superseded }
            lastStartFailureError = error
            playbackSessionLogger.error(
                "Playback attempt failed for ratingKey \(itemID, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            if didFetchDetails, self.media.isRemotePlaybackRefusal(error, serverID: itemServerID) {
                return .refusedRemotely
            }
            return .hardFailure(error.localizedDescription)
        }
    }

    /// Whether this candidate would start part-way in: the same offsets the
    /// start position is built from below. Pre-rolls only play from the top.
    private func resumesMidway(
        details: MediaDetails,
        resumeOffsetMilliseconds: Int?,
        resumeOffsetDurationMilliseconds: Int?,
        carriesRequestedOffset: Bool
    ) -> Bool {
        (details.resumeOffsetMs ?? 0) > 0 || carriedResumeOffsetMs(
            resumeOffsetMilliseconds,
            referenceDurationMs: resumeOffsetDurationMilliseconds,
            candidateDurationMs: details.duration,
            carriesRequestedOffset: carriesRequestedOffset
        ) != nil
    }

    /// How much of the initiating offset a candidate may use.
    ///
    /// The copy the user picked keeps its own offset unconditionally. Another
    /// server's copy is a different file — a different cut, a different edition,
    /// or a whole other title behind a weak content key — so it only inherits
    /// the position when both copies run for (very nearly) the same length.
    /// Otherwise the fallback server's own `resumeOffsetMs` decides where to start.
    private func carriedResumeOffsetMs(
        _ resumeOffsetMilliseconds: Int?,
        referenceDurationMs: Int?,
        candidateDurationMs: Int?,
        carriesRequestedOffset: Bool
    ) -> Int? {
        guard let offset = resumeOffsetMilliseconds, offset > 0 else { return nil }
        guard !carriesRequestedOffset else { return offset }
        guard let referenceDurationMs, referenceDurationMs > 0,
              let candidateDurationMs, candidateDurationMs > 0 else {
            return nil
        }
        let tolerance = Double(referenceDurationMs) * Self.resumeOffsetDurationTolerance
        guard Double(abs(candidateDurationMs - referenceDurationMs)) <= tolerance else {
            return nil
        }
        return offset
    }

    /// How far two copies' runtimes may differ before a carried resume position
    /// stops being meaningful.
    static let resumeOffsetDurationTolerance = 0.02

    /// Fetches the item's details from one server, optionally giving up early
    /// so the candidate walk can move on. The bound is a race rather than a
    /// request timeout because `getMediaDetails` may also answer from the
    /// offline cache, which must not be penalized.
    private func fetchPlaybackDetails(
        itemID: String,
        serverID: String?,
        deadline: Duration?
    ) async throws -> MediaDetails {
        guard let deadline else {
            return try await self.media.getMediaDetails(
                itemID: itemID,
                checkFiles: true,
                serverID: serverID
            )
        }

        // The fetch child is deliberately *not* annotated `@MainActor`:
        // `getMediaDetails` hops there itself, and an explicitly isolated child
        // closure trips the region-based isolation checker (Swift 6).
        return try await withThrowingTaskGroup(of: MediaDetails.self) { group in
            group.addTask { [media] in
                try await media.getMediaDetails(
                    itemID: itemID,
                    checkFiles: true,
                    serverID: serverID
                )
            }
            group.addTask {
                try await Task.sleep(for: deadline)
                throw MediaServiceError.networkError("The server did not answer in time.")
            }

            defer { group.cancelAll() }
            guard let details = try await group.next() else {
                throw MediaServiceError.networkError("The server did not answer in time.")
            }
            return details
        }
    }

    /// A choice made in the Quality menu: plays the current title in it and
    /// remembers it for the playbacks of the next day. Choosing the quality
    /// that already plays still counts, so Original always forgets.
    func chooseQuality(_ preset: PlaybackQualityPreset) async {
        if !isSwitchingQuality, !isAirPlayPlaybackActive, debugInfo?.canSelectPlaybackQuality == true {
            rememberedQualityStore.remember(preset)
        }
        await switchQuality(to: preset)
    }

    /// The server stream for a new playback in the remembered quality. Nil
    /// when the server declines, so the caller starts the original as usual.
    private func requestRememberedQuality(
        _ preset: PlaybackQualityPreset,
        itemID: String,
        mediaIndex: Int,
        sessionIdentifier: String,
        audioStreamID: String?,
        subtitleStreamID: String?,
        serverID: String?
    ) async -> (url: URL, sessionID: String)? {
        let sessionID = UUID().uuidString
        do {
            let result = try await self.media.transcodeURL(
                itemID: itemID,
                mediaIndex: mediaIndex,
                preset: preset,
                sessionIdentifier: sessionIdentifier,
                transcodeSessionID: sessionID,
                audioStreamID: audioStreamID,
                subtitleStreamID: subtitleStreamID,
                serverID: serverID
            )
            if case .transcodeAvailable = result.outcome { return (result.url, sessionID) }
            ErrorReporter.report(.transcodeFailed, reason: .qualitySwitch)
        } catch {
            if !Task.isCancelled { ErrorReporter.report(.transcodeFailed, reason: .qualitySwitch, error: error) }
        }
        stopTranscodeSessionInBackground(sessionID, serverID: serverID)
        playbackSessionLogger.error(
            "Remembered quality \(preset.displayName, privacy: .public) unavailable for ratingKey \(itemID, privacy: .public); starting the original"
        )
        return nil
    }

    /// The remembered quality failed before it played: starts the same item
    /// again from the same position the way it starts without one.
    private func restartInOriginalQuality() async {
        guard !didFinalizeCurrentSession, let details = activeItemDetails, let itemID, let debugInfo,
              let attemptID = currentPlaybackAttemptID else { return }
        let position = max(engine?.currentTime ?? 0, playbackSource?.startPosition ?? 0)
        engine?.onPlaybackEnded = nil
        engine?.setPictureInPictureDelegate(nil)
        engine?.stop()
        engine = nil
        playbackSource = nil
        // After an Up Next start the placeholder is still the earlier item's.
        loadingPlaceholder = PlaybackPlaceholder(details: details)
        let outcome = await startPlaybackSession(
            id: MediaItemID(serverID: activePlaybackServerID, itemID: itemID),
            startPositionOverride: position,
            resumeOffsetMilliseconds: nil,
            selectedMediaID: debugInfo.media.id,
            attemptID: attemptID,
            preparedDetails: details,
            ignoresRememberedQuality: true
        )
        switch outcome {
        case .started, .superseded: break
        case .refusedRemotely: loadError = RemotePlaybackRefusal.message
        case let .hardFailure(message): loadError = message
        }
    }

    func switchQuality(to preset: PlaybackQualityPreset, audioStreamID: String? = nil) async {
        guard !isSwitchingQuality else { return }
        guard !isAirPlayPlaybackActive else {
            presentQualitySwitchError("Quality changes are unavailable while AirPlay is active.")
            return
        }
        guard let details = activeItemDetails,
              let itemID,
              let debugInfo,
              debugInfo.canSelectPlaybackQuality else {
            presentQualitySwitchError("Quality changes are unavailable for this playback.")
            return
        }
        guard preset != debugInfo.qualityPreset || audioStreamID != nil else { return }

        isSwitchingQuality = true
        qualitySwitchError = nil
        defer { isSwitchingQuality = false }

        guard let mediaIndex = details.media.firstIndex(where: { $0.id == debugInfo.media.id }),
              mediaIndex < details.media.count,
              let part = details.media[mediaIndex].parts.first else {
            presentQualitySwitchError("Could not resolve the current media version.")
            return
        }

        let media = details.media[mediaIndex]
        let attemptID = UUID()

        do {
            let playbackURL: URL
            let sanitizedURL: String
            let playbackDecision: PlaybackDecision
            let engineType: PlaybackEngineType
            let resolverReason: String
            let videoEnhancementRequest: VideoEnhancementRequest

            if preset.isOriginal {
                if await switchToOriginalServerStream(
                    details: details, itemID: itemID, mediaIndex: mediaIndex, media: media, part: part
                ) { return }
                guard let directPlayURL = self.media.directPlayURL(
                    for: part,
                    serverID: activePlaybackServerID
                ) else {
                    presentQualitySwitchError("Could not construct direct-play URL.")
                    return
                }

                let resolverDecision = StreamResolver.evaluateForDirectPlayback(
                    media: media,
                    part: part,
                    enhancementMode: preferences.videoEnhancementMode,
                    selectedSubtitleStreamID: activeSubtitleStreamID,
                    forceAVPlayer: preferences.forceAVPlayer,
                    forceVLCKit: preferences.forceVLCKit
                )
                playbackURL = directPlayURL
                sanitizedURL = self.media.sanitizedPlaybackURLString(for: directPlayURL)
                playbackDecision = .directPlay
                engineType = resolverDecision.engine
                resolverReason = resolverDecision.reason
                videoEnhancementRequest = VideoEnhancementRequest.make(
                    mode: preferences.videoEnhancementMode,
                    media: media,
                    part: part
                )
                #if os(tvOS)
                // Original restarts a local engine too; retain the choices
                // used above instead of re-running language preferences.
                if resolverDecision.usesEnhancedSubtitleRenderer {
                    pendingExplicitTrackSelection = ExplicitTrackSelection(
                        audioStreamID: activeAudioStreamID,
                        subtitleStreamID: activeSubtitleStreamID
                    )
                }
                #endif
                // Plex session hygiene: returning to Original releases the
                // server transcoder that fed the previous quality.
                if let oldTranscodeSessionID = activeTranscodeSessionID {
                    stopTranscodeSessionInBackground(
                        oldTranscodeSessionID,
                        serverID: activePlaybackServerID
                    )
                }
                activeTranscodeSessionID = nil
            } else {
                let playbackSessionID = activePlaybackSessionIdentifier ?? UUID().uuidString
                activePlaybackSessionIdentifier = playbackSessionID
                let newTranscodeSessionID = UUID().uuidString

                let result = try await self.media.transcodeURL(
                    itemID: itemID,
                    mediaIndex: mediaIndex,
                    preset: preset,
                    sessionIdentifier: playbackSessionID,
                    transcodeSessionID: newTranscodeSessionID,
                    audioStreamID: audioStreamID ?? activeAudioStreamID,
                    subtitleStreamID: activeSubtitleStreamID,
                    serverID: activePlaybackServerID
                )

                switch result.outcome {
                case .transcodeAvailable:
                    // Plex session hygiene: stop the previous transcoder only
                    // after the new session is confirmed, so a failed switch
                    // keeps the current stream running (doc invariant).
                    if let oldTranscodeSessionID = activeTranscodeSessionID {
                        stopTranscodeSessionInBackground(
                            oldTranscodeSessionID,
                            serverID: activePlaybackServerID
                        )
                    }
                    activeTranscodeSessionID = newTranscodeSessionID
                    playbackURL = result.url
                case .directPlayOnly:
                    ErrorReporter.report(.transcodeFailed, reason: .qualitySwitch)
                    presentQualitySwitchError("Plex reported that this item can only direct play.")
                    return
                case let .failed(message):
                    ErrorReporter.report(.transcodeFailed, reason: .qualitySwitch)
                    presentQualitySwitchError(message ?? "Plex could not start a transcode session.")
                    return
                }

                sanitizedURL = self.media.sanitizedPlaybackURLString(for: playbackURL)
                playbackDecision = .transcode(preset)
                engineType = preferences.forceVLCKit ? .vlcKit : .avPlayer
                resolverReason = audioStreamID != nil
                    ? "Server transcode for locally undecodable audio stream (quality \(preset.displayName))"
                    : "User selected Plex HLS transcode quality \(preset.displayName)"
                videoEnhancementRequest = .disabled
            }

            // Read after the server answered: the old stream played on meanwhile.
            let currentTime = engine?.currentTime ?? playbackSource?.startPosition ?? 0
            let shouldAutoPlay = engine?.state != .paused
            activateReplacementAttempt(
                transitionLabel: "switching quality",
                attemptID: attemptID,
                details: details,
                itemID: itemID,
                media: media,
                part: part,
                playbackURL: playbackURL,
                sanitizedURL: sanitizedURL,
                playbackDecision: playbackDecision,
                engineType: engineType,
                resolverReason: resolverReason,
                videoEnhancementRequest: videoEnhancementRequest,
                startPosition: currentTime,
                shouldAutoPlay: shouldAutoPlay
            )
        } catch {
            playbackSessionLogger.error(
                "Quality switch failed for ratingKey \(itemID, privacy: .public), preset \(preset.displayName, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            ErrorReporter.report(.transcodeFailed, reason: .qualitySwitch, error: error)
            presentQualitySwitchError(error.localizedDescription)
        }
    }

    /// Restarts the current session as a server transcode pinned to the given
    /// audio stream (nil = the part's default audio stream). Used when the
    /// local engine cannot decode a track (TrueHD on a stock VLCKit build, or
    /// Dusk's TrueHD decoder failing to open): the server decodes it to an
    /// AVPlayer-friendly stream, so the user's choice produces sound instead
    /// of a dead local decoder.
    func transcodeForUndecodableAudio(_ track: AudioTrack?) async {
        guard let debugInfo else {
            presentQualitySwitchError("Audio transcoding is unavailable for this playback.")
            return
        }

        let audioStreams = debugInfo.part.streams.filter { $0.kind == .audio }
        let fallbackStream = audioStreams.first { $0.isServerSelected ?? false }
            ?? audioStreams.first { $0.isDefault ?? false }
            ?? audioStreams.first
        let streamID = track?.plexStreamID ?? fallbackStream?.id

        // Preferred: keep the original video (copied, HDR intact) and have
        // Plex convert only the audio. The quality-preset transcode below
        // re-encodes the video and is the last resort — on servers without
        // HDR tone mapping it also fails outright for HDR sources (Plex tags
        // the 8-bit H.264 output PQ, which AVPlayer rejects with -12927).
        if await playConvertedAudioRemux(audioStreamID: streamID) {
            return
        }

        let preset = PlaybackQualityPreset.audioFallback(for: debugInfo.media)
        playbackSessionLogger.notice(
            "Switching to server transcode for locally undecodable audio (streamID \(streamID ?? "default", privacy: .public), preset \(preset.displayName, privacy: .public))"
        )
        await switchQuality(to: preset, audioStreamID: streamID)
    }

    // MARK: - AirPlay delivery

    /// Called when the route turns out to be an AirPlay receiver that shows
    /// video, or stops being one. Never called for a HomePod. Disconnecting intentionally keeps the prepared
    /// HLS source for the rest of the item; reconnecting a direct/local source
    /// replaces it with receiver-compatible HLS at the same position.
    func airPlayRouteSelectionDidChange(_ isSelected: Bool) {
        noteActivePlaybackState(latestActivePlaybackState)
        guard isSelected else { return }
        guard engine != nil, playbackSource != nil, !didFinalizeCurrentSession else { return }

        switch debugInfo?.decision {
        case .airPlay, .transcode, .serverStream, .liveTV:
            // These are already AVPlayer-compatible HLS unless a debug-only
            // force-VLCKit preference is active. Ordinary sessions can hand off
            // immediately without rebuilding the Plex source.
            if engine?.supportsExternalPlayback == true { return }
        case .directPlay, .localDownload, .spatialAudio:
            // A spatial-audio remux is fMP4/HEVC HLS built for this device,
            // not for an arbitrary receiver: rebuild it as AirPlay HLS.
            break
        case nil:
            return
        }

        scheduleAirPlayTransition()
    }

    /// Records original Plex stream selections made in the player. While an
    /// AirPlay HLS session is active, a change requires a new server stream so
    /// unsupported subtitle formats can remain burned and audio is deterministic
    /// across third-party receivers.
    func selectPlexStreamsForPlayback(audioStreamID: String?, subtitleStreamID: String?) {
        let didChange = activeAudioStreamID != audioStreamID ||
            activeSubtitleStreamID != subtitleStreamID
        activeAudioStreamID = audioStreamID
        activeSubtitleStreamID = subtitleStreamID

        guard didChange else { return }
        if isPlexServerStreamSession {
            scheduleServerStreamTrackChange()
            return
        }
        if isSpatialAudioSession {
            scheduleSpatialAudioTrackChange()
            return
        }
        #if os(tvOS)
        switchToVLCKitForEnhancedSubtitlesIfNeeded()
        #endif
        guard isAirPlaySession else { return }
        scheduleAirPlayTransition(isTrackChange: true)
    }

    /// Serializes route and track transitions. A rapid second selection cancels
    /// the in-flight request, waits for its cleanup, then prepares only the most
    /// recent stream selection.
    func scheduleAirPlayTransition(isTrackChange: Bool = false) {
        let previousTask = airPlayTransitionTask
        previousTask?.cancel()
        airPlayTransitionTask = Task { @MainActor [weak self] in
            if let previousTask {
                await previousTask.value
            }
            guard !Task.isCancelled else { return }
            await self?.prepareCurrentSessionForAirPlay(isTrackChange: isTrackChange)
        }
    }

    func prepareCurrentSessionForAirPlay(isTrackChange: Bool = false) async {
        guard !isPreparingAirPlay, !isSwitchingQuality,
              let details = activeItemDetails,
              let itemID,
              let debugInfo,
              activeLiveTVContext == nil else {
            if activeLiveTVContext != nil, engine?.supportsExternalPlayback != true {
                engine?.pause()
                presentQualitySwitchError("AirPlay requires AVPlayer for Live TV. Disable Force VLCKit and retune the channel.")
            }
            return
        }

        guard self.media.pool.connection(for: activePlaybackServerID) != nil else {
            engine?.pause()
            presentQualitySwitchError("Connect to the matching Plex server to AirPlay this item.")
            return
        }

        guard let mediaIndex = details.media.firstIndex(where: { $0.id == debugInfo.media.id }),
              let part = details.media[mediaIndex].parts.first else {
            presentQualitySwitchError("Could not resolve the current media version for AirPlay.")
            return
        }

        isPreparingAirPlay = true
        defer { isPreparingAirPlay = false }

        let oldEngine = engine
        let wasPlaying = oldEngine?.state != .paused
        let resumePosition = max(
            oldEngine?.currentTime ?? 0,
            TimeInterval(lastReportedTimeMs) / 1000.0,
            playbackSource?.startPosition ?? 0
        )
        let playbackSessionID = activePlaybackSessionIdentifier ?? UUID().uuidString
        activePlaybackSessionIdentifier = playbackSessionID
        let newTranscodeSessionID = UUID().uuidString
        let expectedPresentationID = playerPresentationID

        do {
            let result = try await self.media.airPlayStreamURL(
                itemID: itemID,
                mediaIndex: mediaIndex,
                sessionIdentifier: playbackSessionID,
                transcodeSessionID: newTranscodeSessionID,
                audioStreamID: activeAudioStreamID,
                subtitleStreamID: activeSubtitleStreamID,
                serverID: activePlaybackServerID
            )

            guard !Task.isCancelled,
                  !didFinalizeCurrentSession,
                  playerPresentationID == expectedPresentationID,
                  self.itemID == itemID else {
                stopTranscodeSessionInBackground(newTranscodeSessionID, serverID: activePlaybackServerID)
                return
            }
            guard case .transcodeAvailable = result.outcome else {
                stopTranscodeSessionInBackground(newTranscodeSessionID, serverID: activePlaybackServerID)
                ErrorReporter.report(.transcodeFailed, reason: .airPlay)
                presentQualitySwitchError(airPlayUnavailableMessage(for: result.outcome))
                return
            }

            if let oldTranscodeSessionID = activeTranscodeSessionID {
                stopTranscodeSessionInBackground(
                    oldTranscodeSessionID,
                    serverID: activePlaybackServerID
                )
            }
            activeTranscodeSessionID = newTranscodeSessionID
            activateReplacementAttempt(
                transitionLabel: isTrackChange
                    ? "changing AirPlay tracks"
                    : "moving playback to AirPlay",
                attemptID: UUID(),
                details: details,
                itemID: itemID,
                media: details.media[mediaIndex],
                part: part,
                playbackURL: result.url,
                sanitizedURL: self.media.sanitizedPlaybackURLString(for: result.url),
                playbackDecision: .airPlay,
                engineType: .avPlayer,
                resolverReason: isTrackChange
                    ? "AirPlay HLS rebuilt for selected Plex tracks"
                    : "AirPlay route selected; Plex receiver-compatible HLS",
                videoEnhancementRequest: .disabled,
                startPosition: resumePosition,
                shouldAutoPlay: wasPlaying
            )
        } catch {
            stopTranscodeSessionInBackground(newTranscodeSessionID, serverID: activePlaybackServerID)
            guard !Task.isCancelled else { return }
            playbackSessionLogger.error(
                "AirPlay preparation failed for ratingKey \(itemID, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            ErrorReporter.report(.transcodeFailed, reason: .airPlay, error: error)
            presentQualitySwitchError("Couldn’t prepare AirPlay: \(error.localizedDescription)")
        }
    }

    func airPlayUnavailableMessage(for outcome: ServerStreamOutcome) -> String {
        switch outcome {
        case .transcodeAvailable:
            "AirPlay is available."
        case .directPlayOnly:
            "Plex could not prepare a TV-compatible AirPlay stream for this item."
        case let .failed(message):
            message ?? "Plex could not prepare this item for AirPlay."
        }
    }

    /// Swaps the live session onto a new engine/source without finalizing it:
    /// shared mechanics for quality switches and the automatic direct-play →
    /// server-stream fallback. Keeps timeline reporting, scrobble state, and
    /// the Plex session identifier intact; the new `playerPresentationID`
    /// rebuilds the player view, which loads the new source.
    func activateReplacementAttempt(
        transitionLabel: String,
        attemptID: UUID,
        details: MediaDetails,
        itemID: String,
        media: MediaVersion,
        part: MediaPart,
        playbackURL: URL,
        sanitizedURL: String,
        playbackDecision: PlaybackDecision,
        engineType requestedEngineType: PlaybackEngineType,
        resolverReason: String,
        videoEnhancementRequest: VideoEnhancementRequest,
        startPosition: TimeInterval?,
        shouldAutoPlay: Bool = true,
        audioTrackPositionOverride: Int? = nil,
        audioChannelCountOverride: Int? = nil,
        hdrRemuxFallback: HDRRemuxFallback? = nil
    ) {
        // Once the audio offset moved this item to VLCKit, it stays there.
        let engineType = AudioOffsetPolicy.replacementEngine(
            requested: requestedEngineType,
            isPinnedToVLCKit: isAudioOffsetPinnedToVLCKit,
            decision: playbackDecision,
            containsHDRVideo: StreamResolver.containsHDRVideo(inPart: part)
        )
        let attemptContext = PlaybackAttemptContext(
            attemptID: attemptID,
            title: details.title,
            itemID: itemID,
            engine: engineType,
            resolverReason: resolverReason,
            mediaID: media.id,
            partID: part.id,
            sanitizedPlaybackURL: sanitizedURL
        )

        playbackSessionLogger.notice(
            "Playback attempt \(attemptContext.attemptLabel, privacy: .public) \(transitionLabel, privacy: .public) for ratingKey \(itemID, privacy: .public), title \(details.title, privacy: .public), engine \(String(describing: engineType), privacy: .public), media \(media.id, privacy: .public), part \(part.id, privacy: .public), startPosition=\(String(describing: startPosition), privacy: .public), reason \(resolverReason, privacy: .public), URL \(sanitizedURL, privacy: .public)"
        )

        let newEngine = PlaybackEngineFactory.makeEngine(type: engineType)
        newEngine.configureVideoEnhancement(videoEnhancementRequest)
        newEngine.applySubtitleFontSize(preferences.subtitleFontSize)
        newEngine.applySubtitleStyle(preferences.subtitleStyle)
        if newEngine.supportsAudioDelay {
            newEngine.setAudioDelay(milliseconds: audioOffsetMilliseconds)
        } else {
            // AirPlay / live TV land on AVPlayer, which cannot delay audio.
            audioOffsetMilliseconds = 0
        }
        // Same item: the subtitle delay carries over to the new engine.
        newEngine.setSubtitleDelay(milliseconds: subtitleDelayMilliseconds)
        newEngine.onPlaybackEnded = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.handlePlaybackEnded()
            }
        }

        cancelDirectPlayFallbackWatch()
        engine?.onPlaybackEnded = nil
        engine?.setPictureInPictureDelegate(nil)
        engine?.stop()
        newEngine.setPictureInPictureDelegate(self)
        isPictureInPictureActive = false
        pendingPictureInPictureRestoreCompletion = nil
        // A quality/fallback switch can change the delivered dynamic range (a
        // server transcode of an HDR source lands as SDR), so the criteria is
        // re-evaluated rather than carried over from the previous attempt.
        let dolbyVisionRemux = remuxDolbyVisionConfiguration(for: media, decision: playbackDecision)
        // VLCKit can take over a remux URL (external subtitle mount); it
        // plays the copy as is, so there is nothing to convert.
        let dolbyVision7Conversion = engineType == .avPlayer
            ? remuxDolbyVision7Conversion(for: media, decision: playbackDecision)
            : nil
        DisplayModeMatcher.apply(
            media: media,
            part: part,
            decision: playbackDecision,
            dolbyVision: dolbyVision7Conversion ?? dolbyVisionRemux
        )
        engine = newEngine
        remuxTrackSelection = playbackDecision.isSpatialAudio
            ? ExplicitTrackSelection(audioStreamID: activeAudioStreamID, subtitleStreamID: activeSubtitleStreamID)
            : nil
        switch playbackDecision {
        case .serverStream, .transcode:
            remuxTrackSelection = ExplicitTrackSelection(audioStreamID: activeAudioStreamID, subtitleStreamID: activeSubtitleStreamID)
        default: break
        }
        // Engine swaps belong to the same item. A manual pick must also be
        // the new engine's startup choice, before automatic selection runs.
        let manualAudio = part.streams.first {
            $0.kind == .audio && $0.id == manuallySelectedAudioStreamID
        }
        if let manualAudio, !usesServerTrackSelection {
            pendingExplicitTrackSelection = ExplicitTrackSelection(
                audioStreamID: manualAudio.id, subtitleStreamID: activeSubtitleStreamID
            )
        }
        let preferredAudioTrackPosition: Int? = switch playbackDecision {
        case .directPlay, .localDownload:
            audioTrackPositionOverride ?? part.streams.filter { $0.kind == .audio }
                .firstIndex { $0.id == manualAudio?.id }
                ?? PlayerViewModel.preferredAudioStreamPosition(
                inPart: part,
                preferredLanguage: preferences.defaultAudioLanguage
            )
        case .transcode, .serverStream, .spatialAudio, .airPlay, .liveTV:
            // HLS rewrites the stream layout; positions no longer apply.
            nil
        }
        playbackSource = PlaybackSource(
            url: playbackURL,
            startPosition: startPosition,
            shouldAutoPlay: shouldAutoPlay,
            context: attemptContext,
            preferredAudioTrackPosition: preferredAudioTrackPosition,
            preferredAudioChannelCount: audioChannelCountOverride ?? manualAudio?.channels ?? PlayerViewModel.preferredAudioStreamChannelCount(
                inPart: part,
                preferredLanguage: preferences.defaultAudioLanguage
            ),
            locality: sourceLocality(for: playbackURL, serverID: activePlaybackServerID),
            restoresDolbyAtmos: hdrRemuxFallback == nil && playbackDecision.isSpatialAudio && activeAudioStreamIsDolbyAtmos(in: part),
            dolbyVisionRemux: dolbyVisionRemux,
            dolbyVision7Conversion: dolbyVision7Conversion,
            remuxVariantCodecs: (dolbyVision7Conversion ?? dolbyVisionRemux) == nil
                ? nil : remuxVariantCodecs(in: part),
            hdrRemuxFallback: hdrRemuxFallback,
            retagsHEV1SampleEntry: playbackDecision.isSpatialAudio && dolbyVisionRemux == nil
                && StreamResolver.containsHEV1Video(media),
            repairsKeyframeTimestamps: playbackDecision.isSpatialAudio,
            credentialPolicy: self.media.playback(for: activePlaybackServerID).credentialPolicy,
            traits: self.media.playback(for: activePlaybackServerID).traits,
            filtersServerVariants: playbackDecision.isServerHLSStream
                && self.media.playback(for: activePlaybackServerID).traits.remuxNeedsVariantFilter,
            expectedDuration: (media.duration ?? details.duration).map { TimeInterval($0) / 1000 },
            stutterTranscode: stutterTranscodeContext(decision: playbackDecision, part: part),
            expectedAudio: expectedAudioDelivery(decision: playbackDecision, part: part)
        )
        debugInfo = PlaybackDebugInfo(
            title: details.title,
            engine: engineType,
            decision: playbackDecision,
            media: media,
            part: part,
            attemptID: attemptID,
            resolverReason: resolverReason,
            sanitizedPlaybackURL: sanitizedURL
        )
        if case .localDownload = playbackDecision {
            activePlaybackUsesLocalDownload = true
        } else {
            activePlaybackUsesLocalDownload = false
        }
        playerPresentationID = UUID()
        nowPlayingController.beginSession(
            details: details,
            engine: newEngine,
            media: self.media,
            skipBackwardInterval: preferences.playerDoubleTapBackwardInterval.timeInterval,
            skipForwardInterval: preferences.playerDoubleTapForwardInterval.timeInterval
        )
        sharePlayController.playbackItemDidChange(
            activity: currentSharePlayActivity,
            engine: newEngine
        )

        if playbackDecision.isDirectPlay || playbackDecision.isSpatialAudio {
            // Returning to Original direct play re-arms the ladder watch; a
            // rebuilt Atmos remux re-arms its fallback to direct play.
            startDirectPlayFallbackWatch()
        }
    }

    #if os(tvOS)
    /// Reuses the same source/session; only the renderer changes. Once on VLC,
    /// leave it there for the item so subtitle Off/On never causes more reloads.
    func switchToVLCKitForEnhancedSubtitlesIfNeeded() {
        guard !didFinalizeCurrentSession, !isSwitchingQuality, !isPreparingAirPlay,
              activeLiveTVContext == nil,
              let details = activeItemDetails, let itemID, let debugInfo,
              debugInfo.engine == .avPlayer,
              let playbackSource, let currentEngine = engine else { return }
        switch debugInfo.decision {
        case .directPlay, .localDownload: break
        default: return
        }
        let decision = StreamResolver.evaluateForDirectPlayback(
            media: debugInfo.media,
            part: debugInfo.part,
            enhancementMode: preferences.videoEnhancementMode,
            selectedSubtitleStreamID: activeSubtitleStreamID,
            forceAVPlayer: preferences.forceAVPlayer,
            forceVLCKit: preferences.forceVLCKit
        )
        guard decision.usesEnhancedSubtitleRenderer else { return }

        let audioStreams = debugInfo.part.streams.filter { $0.kind == .audio }
        let audioPosition = audioStreams.firstIndex { $0.id == activeAudioStreamID }
        pendingExplicitTrackSelection = ExplicitTrackSelection(
            audioStreamID: activeAudioStreamID,
            subtitleStreamID: activeSubtitleStreamID
        )
        // Prefer the live clock, including seeks behind the original resume
        // offset. A not-yet-ready engine still needs its pending resume offset.
        let resumePosition = currentEngine.state == .playing || currentEngine.state == .paused
            ? currentEngine.currentTime
            : max(currentEngine.currentTime, playbackSource.startPosition ?? 0)
        let shouldAutoPlay: Bool = switch currentEngine.state {
        case .playing: true
        case .paused: false
        default: playbackSource.shouldAutoPlay
        }
        activateReplacementAttempt(
            transitionLabel: "switching to VLCKit for enhanced SDR subtitles",
            attemptID: UUID(),
            details: details,
            itemID: itemID,
            media: debugInfo.media,
            part: debugInfo.part,
            playbackURL: playbackSource.url,
            sanitizedURL: debugInfo.sanitizedPlaybackURL,
            playbackDecision: debugInfo.decision,
            engineType: .vlcKit,
            resolverReason: decision.reason,
            videoEnhancementRequest: VideoEnhancementRequest.make(
                mode: preferences.videoEnhancementMode, media: debugInfo.media, part: debugInfo.part
            ),
            startPosition: resumePosition,
            shouldAutoPlay: shouldAutoPlay,
            audioTrackPositionOverride: audioPosition,
            audioChannelCountOverride: audioPosition.flatMap { audioStreams[$0].channels }
        )
    }
    #endif

    // MARK: - External (sidecar) subtitles

    /// Where a Plex sidecar subtitle mounts from: a local download's saved copy
    /// when there is one (the only copy reachable offline), else the server.
    func externalSubtitleURL(for stream: MediaStream) -> URL? {
        if activePlaybackUsesLocalDownload, let itemID,
           let localURL = downloadManager?.localSubtitleURL(
               for: MediaItemID(serverID: activePlaybackServerID, itemID: itemID),
               streamID: stream.id
           ) {
            return localURL
        }
        return self.media.externalSubtitleURL(for: stream, serverID: activePlaybackServerID)
    }

    /// Re-reads the playing item after Plex installed a sidecar subtitle, so
    /// the new stream reaches the player's subtitle picker and gets selected.
    ///
    /// The active part snapshot (`debugInfo.part`, what the player hands to
    /// `PlayerViewModel.configureAutomaticTrackSelection`) is replaced with the
    /// refetched one; the newly appeared stream is then either mounted on the
    /// live VLCKit engine, handed to Plex for a server-rendered session, or
    /// reached by restarting the session on VLCKit. Returns the stream id it
    /// settled on, or nil when nothing new appeared (or nothing is playing).
    ///
    /// Plex keeps one downloaded subtitle per language: a second download in
    /// the same language overwrites the sidecar in place, so the stream keeps
    /// its id and no new one appears. `downloaded` lets that case fall back to
    /// the sidecar in the downloaded language, which is then re-mounted.
    @discardableResult
    func refreshSubtitleStreamsAfterDownload(
        selectingStreamID: String? = nil,
        downloaded: SubtitleSearchResult? = nil
    ) async -> String? {
        guard !didFinalizeCurrentSession,
              let itemID,
              let debugInfo else {
            return nil
        }

        let expectedPresentationID = playerPresentationID
        let previousSubtitleStreamIDs = Set(
            debugInfo.part.streams.filter { $0.kind == .subtitle }.map(\.id)
        )

        let details: MediaDetails
        do {
            details = try await fetchDetailsAfterSubtitleDownload(
                itemID: itemID,
                partID: debugInfo.part.id,
                previousStreams: debugInfo.part.streams,
                downloaded: selectingStreamID == nil ? downloaded : nil
            )
        } catch {
            playbackSessionLogger.error(
                "Subtitle refresh failed for ratingKey \(itemID, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }

        // The session may have been torn down or replaced while awaiting Plex.
        guard !didFinalizeCurrentSession,
              self.itemID == itemID,
              playerPresentationID == expectedPresentationID else {
            return nil
        }

        guard var media = details.media.first(where: { $0.id == debugInfo.media.id }) ?? details.media.first,
              var part = media.parts.first(where: { $0.id == debugInfo.part.id }) ?? media.parts.first else {
            return nil
        }

        if activePlaybackUsesLocalDownload,
           let converted = downloadManager?.record(
               for: MediaItemID(serverID: activePlaybackServerID, itemID: itemID)
           )?.convertedMediaVersion(sourcePart: part),
           converted.part.id == debugInfo.part.id {
            // The server still describes the original file; only its sidecars
            // carry over to the local conversion (see convertedMediaVersion).
            media = converted.media
            part = converted.part
        }

        activeItemDetails = details
        self.debugInfo = PlaybackDebugInfo(
            title: debugInfo.title,
            engine: debugInfo.engine,
            decision: debugInfo.decision,
            media: media,
            part: part,
            attemptID: debugInfo.attemptID,
            resolverReason: debugInfo.resolverReason,
            sanitizedPlaybackURL: debugInfo.sanitizedPlaybackURL
        )

        let subtitleStreams = part.streams.filter { $0.kind == .subtitle }
        let addedStreamID = selectingStreamID
            ?? subtitleStreams.first(where: { $0.key != nil && !previousSubtitleStreamIDs.contains($0.id) })?.id
            ?? subtitleStreams.first(where: { !previousSubtitleStreamIDs.contains($0.id) })?.id
            ?? replacedSubtitleStreamID(in: subtitleStreams, downloaded: downloaded)

        guard let addedStreamID else {
            // Still republish the part so the picker reflects the refetch.
            externalSubtitleRefreshToken = UUID()
            return nil
        }

        playbackSessionLogger.notice(
            "Subtitle refresh for ratingKey \(itemID, privacy: .public) picked up stream \(addedStreamID, privacy: .public)"
        )

        rememberShowTrackChoice(type: .subtitle, streamID: addedStreamID)
        if usesServerTrackSelection {
            // Server-rendered sessions (AirPlay burns subtitles in, the Atmos
            // remux carries them as WebVTT), so the id goes to Plex and the
            // HLS session is rebuilt around it.
            pendingExternalSubtitleStreamID = nil
            // Same id when the sidecar was replaced in place: clear it so the
            // session is still rebuilt around the new file.
            if previousSubtitleStreamIDs.contains(addedStreamID) {
                activeSubtitleStreamID = nil
            }
            selectPlexStreamsForPlayback(
                audioStreamID: activeAudioStreamID,
                subtitleStreamID: addedStreamID
            )
            return addedStreamID
        }

        activeSubtitleStreamID = addedStreamID
        pendingExternalSubtitleStreamID = addedStreamID
        if engine?.supportsExternalSubtitles == true {
            externalSubtitleRefreshToken = UUID()
        } else {
            switchToVLCKitForExternalSubtitle(streamID: addedStreamID)
        }
        return addedStreamID
    }

    /// Notes the contents of the sidecar a download is about to overwrite, so
    /// the refresh afterwards can tell Plex's new file from the old one even
    /// when Plex keeps the stream's id, key and titles.
    func prepareSubtitleDownload(_ result: SubtitleSearchResult) async {
        subtitleDownloadBaselineDigest = nil
        guard let debugInfo,
              let streamID = replacedSubtitleStreamID(in: debugInfo.part.streams, downloaded: result),
              let stream = debugInfo.part.streams.first(where: { $0.id == streamID }) else { return }
        subtitleDownloadBaselineDigest = await sidecarDigest(of: stream)
    }

    /// Refetches the item until Plex has applied the download: the PUT returns
    /// before Plex refreshed the item, so the first refetch can still list (and
    /// serve) the previous sidecar. Stops at a new or changed sidecar in the
    /// downloaded language, or a same-language file whose contents changed;
    /// after ~6 s it settles for the latest refetch (the old behaviour).
    private func fetchDetailsAfterSubtitleDownload(
        itemID: String,
        partID: String,
        previousStreams: [MediaStream],
        downloaded: SubtitleSearchResult?
    ) async throws -> MediaDetails {
        let baselineDigest = subtitleDownloadBaselineDigest
        subtitleDownloadBaselineDigest = nil
        let language = PlayerViewModel.normalizedLanguageCode(downloaded?.languageCode ?? downloaded?.language)
        let presentationID = playerPresentationID

        var latest: MediaDetails?
        for delay in SubtitleDownloadApplication.pollDelays {
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            if let latest, Task.isCancelled || didFinalizeCurrentSession
                || self.itemID != itemID || playerPresentationID != presentationID {
                return latest
            }

            let details: MediaDetails
            do {
                details = try await self.media.getMediaDetails(itemID: itemID, serverID: activePlaybackServerID)
            } catch {
                guard let latest else { throw error }
                return latest
            }
            latest = details
            // An explicit selection has nothing to wait for.
            guard downloaded != nil else { return details }

            let streams = details.media.flatMap(\.parts).first(where: { $0.id == partID })?.streams
                ?? details.media.first?.parts.first?.streams
                ?? []
            if SubtitleDownloadApplication.hasNewSidecar(before: previousStreams, after: streams, language: language) {
                return details
            }
            if let baselineDigest,
               let streamID = replacedSubtitleStreamID(in: streams, downloaded: downloaded),
               let stream = streams.first(where: { $0.id == streamID }),
               let digest = await sidecarDigest(of: stream),
               digest != baselineDigest {
                return details
            }
        }

        playbackSessionLogger.notice(
            "Subtitle refresh for ratingKey \(itemID, privacy: .public) saw no applied download; using the latest refetch"
        )
        // Non-nil: the loop either returned, threw, or stored a refetch.
        return latest!
    }

    /// SHA-256 of a sidecar's contents as Plex serves them right now, or nil
    /// when it cannot be fetched quickly.
    private func sidecarDigest(of stream: MediaStream) async -> Data? {
        guard let key = stream.key?.nilIfEmpty else { return nil }
        let data = try? await self.media.rawServerRequest(
            path: key.hasPrefix("/") ? key : "/\(key)",
            timeoutInterval: 4,
            serverID: activePlaybackServerID
        )
        return data.map(SubtitleDownloadApplication.digest(of:))
    }

    /// The sidecar a same-language download overwrote: the one in the
    /// downloaded language, preferring the active one, else the newest.
    private func replacedSubtitleStreamID(
        in subtitleStreams: [MediaStream],
        downloaded: SubtitleSearchResult?
    ) -> String? {
        guard let language = PlayerViewModel.normalizedLanguageCode(
            downloaded?.languageCode ?? downloaded?.language
        ) else { return nil }
        let candidates = subtitleStreams.filter {
            $0.key != nil && PlayerViewModel.normalizedLanguageCode($0.languageCode ?? $0.language) == language
        }
        return candidates.first(where: { $0.id == activeSubtitleStreamID })?.id
            ?? candidates.max(by: { mediaIDPrecedes($0.id, $1.id) })?.id
    }

    /// Restarts the live session on VLCKit at the current position so a Plex
    /// sidecar subtitle can be mounted. AVPlayer cannot attach one to an
    /// existing item, so the engine — not the delivery rung — is what changes:
    /// the same URL, media version, and decision are carried over.
    func switchToVLCKitForExternalSubtitle(streamID: String) {
        guard !didFinalizeCurrentSession,
              !isSwitchingQuality,
              !isPreparingAirPlay,
              !isAirPlaySession,
              activeLiveTVContext == nil,
              let details = activeItemDetails,
              let itemID,
              let debugInfo,
              let playbackSource,
              engine?.supportsExternalSubtitles != true else {
            return
        }

        if StreamResolver.containsAV1(debugInfo.media) {
            activeSubtitleStreamID = streamID
            Task { await rebuildServerStreamSession(reason: "AV1 external subtitle selected") }
            return
        }

        // The engine's clock may not have passed its resume seek yet, so keep
        // the best position any of the three sources knows about.
        let resumePosition = max(
            engine?.currentTime ?? 0,
            TimeInterval(lastReportedTimeMs) / 1000.0,
            playbackSource.startPosition ?? 0
        )
        let wasPlaying = engine?.state != .paused

        pendingExternalSubtitleStreamID = streamID
        activeSubtitleStreamID = streamID

        activateReplacementAttempt(
            transitionLabel: "switching to VLCKit to mount an external subtitle",
            attemptID: UUID(),
            details: details,
            itemID: itemID,
            media: debugInfo.media,
            part: debugInfo.part,
            playbackURL: playbackSource.url,
            sanitizedURL: debugInfo.sanitizedPlaybackURL,
            playbackDecision: debugInfo.decision,
            engineType: .vlcKit,
            resolverReason: "External subtitle selected; VLCKit mounts Plex sidecar files",
            videoEnhancementRequest: .disabled,
            startPosition: resumePosition,
            shouldAutoPlay: wasPlaying
        )
    }

    /// Downloads play from disk; everything else inherits the locality of the
    /// session's server connection (LAN vs remote/relay). VLCKit sizes its
    /// protective caching — and with it the silent stretch before audio joins
    /// at start and after seeks — from this.
    func sourceLocality(for url: URL, serverID: String?) -> PlaybackSourceLocality {
        if url.isFileURL { return .localFile }
        let connection = self.media.pool.connection(for: serverID)
        return connection?.isLocal == true ? .localNetwork : .remoteNetwork
    }

    // MARK: - Automatic delivery-ladder fallback

    /// Arms the one-shot direct-play failure watch for the current attempt.
    /// While an online direct-play session is live, a ~500 ms cadence loop
    /// observes the engine; when it reports a terminal error the session is
    /// swapped to the server-stream ladder rung instead of dying on the error
    /// overlay. A start in the remembered quality is watched until it plays.
    /// Cancelled by finalize/clear and by every engine swap; never armed for
    /// local downloads, server streams or transcodes chosen by hand.
    func startDirectPlayFallbackWatch() {
        cancelDirectPlayFallbackWatch()
        isAutomaticDirectPlayFallbackAvailable = true

        let expectedPresentationID = playerPresentationID
        directPlayFallbackWatchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
                guard let self else { return }
                guard self.playerPresentationID == expectedPresentationID,
                      !self.didFinalizeCurrentSession,
                      let engine = self.engine else {
                    return
                }
                if let reason = engine.stutterTranscodeRequest,
                   self.debugInfo?.decision.isDirectPlay == true,
                   let itemID = self.itemID, self.stutterTranscodeItemID != itemID {
                    // One attempt per item. The watch stays armed: a declined
                    // transcode leaves the direct play running.
                    self.stutterTranscodeItemID = itemID
                    await self.performStutterTranscodeFallback(reason: reason)
                    if Task.isCancelled { return }
                    continue
                }
                if self.debugInfo?.decision.qualityPreset != nil, engine.state == .playing {
                    // The remembered quality plays: from here on it is kept
                    // like one chosen by hand.
                    self.cancelDirectPlayFallbackWatch()
                    return
                }
                guard engine.state == .error || engine.error != nil else { continue }

                // One-shot: consume the watch before attempting the swap so a
                // failed fallback leaves the normal error surface alone.
                self.directPlayFallbackWatchTask = nil
                self.isAutomaticDirectPlayFallbackActive = true
                await self.performDirectPlayServerStreamFallback()
                return
            }
        }
    }

    func cancelDirectPlayFallbackWatch() {
        directPlayFallbackWatchTask?.cancel()
        directPlayFallbackWatchTask = nil
        isAutomaticDirectPlayFallbackAvailable = false
        isAutomaticDirectPlayFallbackActive = false
    }

    /// One-shot fallback for a Plex Live TV direct play (the tuner stream
    /// as it is): when the engine fails on it, the channel is tuned again
    /// through the Plex transcoder, which normalises whatever the tuner
    /// sends. Shares the direct-play watch's task, so finalize, clear and
    /// engine swaps cancel it.
    func startLiveDirectPlayFallbackWatch(
        channel: LiveChannel,
        program: LiveProgram?,
        lineup: LiveTVLineup
    ) {
        cancelDirectPlayFallbackWatch()
        let expectedPresentationID = playerPresentationID
        directPlayFallbackWatchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self,
                      self.playerPresentationID == expectedPresentationID,
                      !self.didFinalizeCurrentSession,
                      let engine = self.engine else {
                    return
                }
                guard engine.state == .error || engine.error != nil else { continue }
                self.directPlayFallbackWatchTask = nil
                playbackSessionLogger.error(
                    "Live TV direct play failed (\(engine.error?.errorDescription ?? "engine error", privacy: .public)); tuning again through the Plex transcoder"
                )
                ErrorReporter.report(.engineFallback, reason: .liveTVTranscode, error: engine.error)
                await self.playLiveTV(
                    channel: channel,
                    program: program ?? self.activeLiveTVContext?.program(at: .now),
                    lineup: lineup,
                    allowsDirectPlay: false
                )
                return
            }
        }
    }

    /// What lets a direct play ask for a stutter transcode, or nil: the
    /// setting is on, the session is an online library direct play and the
    /// video is not HDR or Dolby Vision.
    func stutterTranscodeContext(decision: PlaybackDecision, part: MediaPart) -> StutterTranscodeContext? {
        StutterTranscodeContext.make(
            enabled: preferences.transcodesWhenPlaybackStutters, decision: decision, part: part
        )
    }

    /// The engine reported a picture it cannot keep smooth
    /// (`VLCStutterTranscodeFallback`): reopen at the same position on a
    /// server transcode to progressive H.264. The direct play keeps running
    /// until the server has answered; when it declines, nothing changes.
    func performStutterTranscodeFallback(reason: VLCStutterTranscodeFallback.Reason) async {
        guard !didFinalizeCurrentSession,
              !activePlaybackUsesLocalDownload,
              !isSwitchingQuality,
              let details = activeItemDetails,
              let itemID,
              let debugInfo,
              debugInfo.decision.isDirectPlay,
              let engine,
              let mediaIndex = details.media.firstIndex(where: { $0.id == debugInfo.media.id }),
              let part = details.media[mediaIndex].parts.first,
              // Never HDR or Dolby Vision: the transcode is H.264 SDR.
              !StreamResolver.containsHDRVideo(inPart: part) else {
            return
        }
        let media = details.media[mediaIndex]
        let analyticsReason: AnalyticsErrorReason = switch reason {
        case .interlacedStutter: .interlacedStutterTranscode
        case .interlacedThermal: .interlacedThermalTranscode
        case .stutterAfterDecoderRecovery: .decoderStutterTranscode
        }
        let playbackSessionID = activePlaybackSessionIdentifier ?? UUID().uuidString
        activePlaybackSessionIdentifier = playbackSessionID
        let transcodeSessionID = UUID().uuidString
        let expectedPresentationID = playerPresentationID
        let serverID = activePlaybackServerID

        playbackSessionLogger.notice(
            "Playback attempt \(debugInfo.attemptLabel, privacy: .public) stutters on direct play for ratingKey \(itemID, privacy: .public) (\(reason.rawValue, privacy: .public)); asking for a server transcode"
        )

        do {
            let result = try await self.media.serverStreamURL(
                itemID: itemID,
                mediaIndex: mediaIndex,
                sessionIdentifier: playbackSessionID,
                transcodeSessionID: transcodeSessionID,
                audioStreamID: activeAudioStreamID,
                subtitleStreamID: activeSubtitleStreamID,
                stutterFallback: true,
                serverID: serverID
            )

            guard !didFinalizeCurrentSession,
                  playerPresentationID == expectedPresentationID,
                  self.itemID == itemID,
                  self.debugInfo?.decision.isDirectPlay == true,
                  !isSwitchingQuality else {
                stopTranscodeSessionInBackground(transcodeSessionID, serverID: serverID)
                return
            }

            // Only a converted video helps: a copy is the same stream again.
            guard case .transcodeAvailable = result.outcome, result.decisions.video == .convert else {
                stopTranscodeSessionInBackground(transcodeSessionID, serverID: serverID)
                ErrorReporter.report(.engineFallbackFailed, reason: analyticsReason)
                playbackSessionLogger.error(
                    "Stutter transcode unavailable for ratingKey \(itemID, privacy: .public) (outcome \(String(describing: result.outcome), privacy: .public), \(result.decisions.logDescription, privacy: .public)); staying on direct play"
                )
                return
            }

            let resumePosition = max(0, engine.currentTime)
            let wasPlaying = engine.state != .paused
            // Reported before the swap so it carries the stuttering engine's
            // decoder, thermal state and lost frames.
            ErrorReporter.report(.engineFallback, reason: analyticsReason, engine: .vlcKit)
            activeTranscodeSessionID = transcodeSessionID
            confirmServerStreamOnFirstFrame(result, serverID: serverID)
            let cause = switch reason {
            case .interlacedStutter: "interlaced video stuttered in software decode"
            case .interlacedThermal: "interlaced video heated the device"
            case .stutterAfterDecoderRecovery: "video stuttered after the hardware decoder was lost"
            }
            let attemptID = UUID()
            stutterTranscodeAttemptID = attemptID
            activateReplacementAttempt(
                transitionLabel: "moving to a server transcode after stutter",
                attemptID: attemptID,
                details: details,
                itemID: itemID,
                media: media,
                part: part,
                playbackURL: result.url,
                sanitizedURL: self.media.sanitizedPlaybackURLString(for: result.url),
                playbackDecision: .serverStream,
                engineType: preferences.forceVLCKit ? .vlcKit : .avPlayer,
                resolverReason: "Server transcode to progressive H.264: \(cause)",
                videoEnhancementRequest: .disabled,
                startPosition: resumePosition,
                shouldAutoPlay: wasPlaying
            )
        } catch {
            stopTranscodeSessionInBackground(transcodeSessionID, serverID: serverID)
            ErrorReporter.report(.engineFallbackFailed, reason: analyticsReason, error: error)
            playbackSessionLogger.error(
                "Stutter transcode request failed for ratingKey \(itemID, privacy: .public): \(error.localizedDescription, privacy: .public); staying on direct play"
            )
        }
    }

    /// One-shot delivery-ladder fallback: an online direct-play attempt died
    /// with an engine error, so restart at the same position as a server HLS
    /// stream (direct-stream/remux). If this attempt itself fails, the normal
    /// error surface stays in place — there is no rung below this one.
    func performDirectPlayServerStreamFallback() async {
        let failedPresentationID = playerPresentationID
        defer {
            // A replacement remux/direct-play attempt arms its own watch.
            // The outgoing attempt must not clear its successor's flags and
            // expose an intermediate decoder error during the next recovery.
            if playerPresentationID == failedPresentationID {
                isAutomaticDirectPlayFallbackAvailable = false
                isAutomaticDirectPlayFallbackActive = false
            }
        }

        // What the engine died of, reported once per rung taken below.
        let engineError = engine?.error
        func reportFallback(_ reason: AnalyticsErrorReason) {
            ErrorReporter.report(.engineFallback, reason: reason, error: engineError)
        }

        if debugInfo?.decision.qualityPreset != nil {
            reportFallback(.qualitySwitch)
            await restartInOriginalQuality()
            return
        }

        if let debugInfo, StreamResolver.containsAV1(debugInfo.media) {
            reportFallback(.av1ServerStream)
            await rebuildServerStreamSession(reason: "AV1 local decode or remux failed")
            return
        }

        // The server's FLAC is undecodable (32-bit, Jellyfin from some
        // DTS-HD MA): rebuild the same remux at the same position with ALAC
        // (up to 5.1, written 24-bit) or E-AC-3. A lossless sibling wider than
        // 5.1 goes back to the lossy track it replaced. Before the DV7 and HDR
        // rungs, which would blame the picture.
        if debugInfo?.decision.isSpatialAudio == true,
           let unplayable = engine?.unplayableRemuxAudio,
           !isFLACRemuxAudioRefused {
            isFLACRemuxAudioRefused = true
            reportFallback(.losslessAudioRefused)
            if let replaced = losslessSiblingReplacedAudioStreamID {
                losslessSiblingReplacedAudioStreamID = nil
                let siblingChannels = debugInfo?.part.streams
                    .first { $0.kind == .audio && $0.id == activeAudioStreamID }?.channels ?? 0
                if siblingChannels > (AudioTarget.losslessALAC.channels ?? 6) {
                    activeAudioStreamID = replaced
                }
            }
            let refusingEngine = engine
            let didRebuild = await retryRemuxWithoutFLAC(failureDescription: unplayable.description)
            // A declined rebuild leaves the refusing engine in place: the
            // HDR rungs (E-AC-3) and direct play are still ahead.
            if didRebuild, engine !== refusingEngine || playerPresentationID != failedPresentationID {
                return
            }
            playbackSessionLogger.error(
                "Could not rebuild the remux without FLAC for ratingKey \(self.itemID ?? "unknown", privacy: .public); continuing down the fallback ladder"
            )
        }

        // A failed Dolby Vision 7 → 8.1 conversion first retries the same
        // remux without it (the HDR10 base layer). If that fails too, the
        // suppressed conversion lets the branch below leave for direct play.
        // When the retry cannot even start, that branch runs right away.
        if debugInfo?.decision.isSpatialAudio == true, playbackSource?.dolbyVision7Conversion != nil {
            let failureDescription = engine?.error?.errorDescription ?? "engine reported state .error"
            isDolbyVision7ConversionSuppressed = true
            reportFallback(.dolbyVision7ConversionRetry)
            if await retryRemuxWithoutDolbyVision7Conversion(failureDescription: failureDescription) {
                return
            }
            playbackSessionLogger.error(
                "Could not retry the remux without Dolby Vision 7 conversion for ratingKey \(self.itemID ?? "unknown", privacy: .public); continuing down the fallback ladder"
            )
        }

        if let debugInfo, debugInfo.decision.isSpatialAudio {
            let failureDescription = engine?.error?.errorDescription ?? "engine reported state .error"
            if StreamResolver.containsHDRVideo(inPart: debugInfo.part) {
                // Once HDR has played, every recovery stays on AVPlayer (#59).
                if didRemuxReachPlayback {
                    reportFallback(.hdrRemuxRecovery)
                    await recoverLiveHDRRemux(failureDescription: failureDescription)
                    return
                }
                // A signaling-loader failure must not send a watchable HDR
                // MKV straight to VLC's SDR renderer (#75). Try plain Plex
                // fMP4, then copied video with E-AC-3, before direct play.
                if await retryHDRRemuxOnServer(failureDescription: failureDescription) {
                    return
                }
            }
            reportFallback(.remuxToDirectPlay)
            await leaveSpatialAudioRemux(
                reason: "Remux recovery exhausted (\(failureDescription)); automatic direct-play fallback",
                keepsExplicitTracks: false
            )
            return
        }

        guard !didFinalizeCurrentSession,
              !activePlaybackUsesLocalDownload,
              !isSwitchingQuality,
              let details = activeItemDetails,
              let itemID,
              let debugInfo,
              debugInfo.decision.isDirectPlay,
              let engine else {
            return
        }

        let failureDescription = engine.error?.errorDescription ?? "engine reported state .error"
        // The engine's clock may die before its initial resume seek lands and
        // before the first timeline tick. Preserve the source's saved Plex
        // offset as well as any position the engine or timeline reached.
        let resumePosition = max(
            engine.currentTime,
            TimeInterval(lastReportedTimeMs) / 1000.0,
            playbackSource?.startPosition ?? 0
        )

        playbackSessionLogger.error(
            "Playback attempt \(debugInfo.attemptLabel, privacy: .public) direct play failed for ratingKey \(itemID, privacy: .public): \(failureDescription, privacy: .public); attempting server-stream fallback from \(resumePosition, privacy: .public)s"
        )

        guard let mediaIndex = details.media.firstIndex(where: { $0.id == debugInfo.media.id }),
              let part = details.media[mediaIndex].parts.first else {
            playbackSessionLogger.error(
                "Server-stream fallback aborted for ratingKey \(itemID, privacy: .public): could not resolve the active media version"
            )
            return
        }
        let media = details.media[mediaIndex]

        let playbackSessionID = activePlaybackSessionIdentifier ?? UUID().uuidString
        activePlaybackSessionIdentifier = playbackSessionID
        let transcodeSessionID = UUID().uuidString
        let expectedPresentationID = playerPresentationID

        do {
            let result = try await self.media.serverStreamURL(
                itemID: itemID,
                mediaIndex: mediaIndex,
                sessionIdentifier: playbackSessionID,
                transcodeSessionID: transcodeSessionID,
                audioStreamID: activeAudioStreamID,
                subtitleStreamID: activeSubtitleStreamID,
                serverID: activePlaybackServerID
            )

            // The session may have been torn down or replaced while awaiting
            // the server's decision.
            guard !didFinalizeCurrentSession,
                  playerPresentationID == expectedPresentationID,
                  self.itemID == itemID else {
                stopTranscodeSessionInBackground(transcodeSessionID, serverID: activePlaybackServerID)
                return
            }

            guard case .transcodeAvailable = result.outcome else {
                ErrorReporter.report(.engineFallbackFailed, reason: .serverStreamUnavailable, error: engineError)
                playbackSessionLogger.error(
                    "Server-stream fallback unavailable for ratingKey \(itemID, privacy: .public) (outcome \(String(describing: result.outcome), privacy: .public)); leaving the error surface in place"
                )
                return
            }

            if let failedRemuxSessionID = activeTranscodeSessionID {
                stopTranscodeSessionInBackground(failedRemuxSessionID, serverID: activePlaybackServerID)
            }
            activeTranscodeSessionID = transcodeSessionID
            confirmServerStreamOnFirstFrame(result, serverID: activePlaybackServerID)
            reportFallback(.directPlayToServerStream)
            activateReplacementAttempt(
                transitionLabel: "falling back to server stream after direct-play failure",
                attemptID: UUID(),
                details: details,
                itemID: itemID,
                media: media,
                part: part,
                playbackURL: result.url,
                sanitizedURL: self.media.sanitizedPlaybackURLString(for: result.url),
                playbackDecision: .serverStream,
                engineType: preferences.forceVLCKit ? .vlcKit : .avPlayer,
                resolverReason: "Direct play failed (\(failureDescription)); automatic server-stream fallback",
                videoEnhancementRequest: .disabled,
                startPosition: resumePosition
            )
        } catch {
            playbackSessionLogger.error(
                "Server-stream fallback failed for ratingKey \(itemID, privacy: .public): \(error.localizedDescription, privacy: .public); leaving the error surface in place"
            )
            ErrorReporter.report(.engineFallbackFailed, reason: .serverStreamRequestFailed, error: error)
            if self.media.isRemotePlaybackRefusal(error, serverID: activePlaybackServerID) {
                await recoverFromRemotePlaybackRefusal(
                    details: details,
                    itemID: itemID,
                    media: media,
                    part: part,
                    debugInfo: debugInfo,
                    startPosition: resumePosition,
                    expectedPresentationID: expectedPresentationID
                )
            }
        }
    }

    /// Plex refused the server stream as remote playback, which also explains
    /// why direct play died. When the server answers on the LAN after all,
    /// direct play restarts there; otherwise the session ends on the
    /// explanation instead of a generic engine error.
    private func recoverFromRemotePlaybackRefusal(
        details: MediaDetails,
        itemID: String,
        media: MediaVersion,
        part: MediaPart,
        debugInfo: PlaybackDebugInfo,
        startPosition: TimeInterval,
        expectedPresentationID: UUID
    ) async {
        let serverID = activePlaybackServerID
        let isLocalNow = await self.media.reconnectOverLocalNetwork(serverID: serverID)
        guard !didFinalizeCurrentSession,
              playerPresentationID == expectedPresentationID,
              self.itemID == itemID else {
            return
        }

        if isLocalNow, let directPlayURL = self.media.directPlayURL(for: part, serverID: serverID) {
            ErrorReporter.report(.engineFallback, reason: .remoteRefusalToLocal)
            activateReplacementAttempt(
                transitionLabel: "retrying direct play over the local network after Plex refused remote playback",
                attemptID: UUID(),
                details: details,
                itemID: itemID,
                media: media,
                part: part,
                playbackURL: directPlayURL,
                sanitizedURL: self.media.sanitizedPlaybackURLString(for: directPlayURL),
                playbackDecision: .directPlay,
                engineType: debugInfo.engine,
                resolverReason: "Plex refused remote playback; direct play over the local network",
                videoEnhancementRequest: .disabled,
                startPosition: startPosition
            )
            return
        }

        finalizeCurrentPlaybackSession(markCompleted: false)
        engine?.onPlaybackEnded = nil
        engine?.setPictureInPictureDelegate(nil)
        engine?.stop()
        engine = nil
        loadError = RemotePlaybackRefusal.message
    }

    /// The post-start proof of a server stream whose copy was only predicted
    /// (docs/jellyfin/04-architecture.md §12.2): once the engine plays the
    /// stream, ask the server once what it really does and log a mismatch.
    /// Plex streams open `.proven` (the decision lists every track), so for
    /// them this returns before doing anything.
    func confirmServerStreamOnFirstFrame(_ stream: ServerStream, serverID: String?) {
        guard stream.proof == .predicted else { return }
        Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !self.didFinalizeCurrentSession,
                      self.playbackSource?.url == stream.url,
                      let engine = self.engine,
                      engine.state != .error else { return }
                guard engine.state == .playing else { continue }
                guard let confirmed = await self.media.confirmServerStream(stream, serverID: serverID),
                      confirmed.video != stream.decisions.video || confirmed.audio != stream.decisions.audio else {
                    return
                }
                playbackSessionLogger.error(
                    "Server stream \(stream.sessionID, privacy: .public) differs from its prediction: predicted \(stream.decisions.logDescription, privacy: .public), confirmed \(confirmed.logDescription, privacy: .public)"
                )
                return
            }
        }
    }

    /// Fire-and-forget `/video/:/transcode/universal/stop` for Plex session
    /// hygiene; `MediaService` logs failures instead of throwing.
    func stopTranscodeSessionInBackground(_ transcodeSessionID: String, serverID: String?) {
        Task {
            await self.media.stopTranscodeSession(
                transcodeSessionID: transcodeSessionID,
                serverID: serverID
            )
        }
    }

    func handlePlaybackEnded() async {
        guard !isHandlingPlaybackEnded else { return }
        guard upNextPresentation == nil else { return }
        isHandlingPlaybackEnded = true
        defer { isHandlingPlaybackEnded = false }
        noteActivePlaybackState(.stopped)

        // The credits poster is up: its mode already decided how the episode
        // should end when it was raised.
        if let poster = upNextPoster {
            if poster.autoAdvancesAtEnd {
                // Continue straight into the next episode with no full-screen
                // Up Next screen — the poster already gave the heads-up.
                await startUpNextPosterPlayback(trigger: .autoplay)
            } else {
                // Manual mode (continuous play off / passout protection): fall
                // back to the full-screen "Are You Still Watching?" screen.
                let candidate = UpNextCandidate(item: poster.item, queueIndex: poster.queueIndex)
                dismissUpNextPoster()
                finalizeCurrentPlaybackSession(markCompleted: true)
                presentUpNext(for: candidate)
            }
            return
        }

        // Up Next During Credits off: the hidden card's direct advance.
        if let candidate = hiddenUpNextAdvance {
            hiddenUpNextAdvance = nil
            finalizeCurrentPlaybackSession(markCompleted: true)
            await startHiddenUpNextAdvance(candidate)
            return
        }

        if let activeItemDetails,
           let candidate = await resolveUpNext(after: activeItemDetails, prefersDownloadCache: false) {
            finalizeCurrentPlaybackSession(markCompleted: true)
            presentUpNext(for: candidate)
            return
        }

        finalizeCurrentPlaybackSession(markCompleted: true)
        sharePlayController.leave()
        showPlayer = false
    }

    func finalizeCurrentPlaybackSession(markCompleted: Bool) {
        guard !didFinalizeCurrentSession else { return }
        didFinalizeCurrentSession = true
        noteActivePlaybackState(.stopped)

        timelineTimer?.invalidate()
        timelineTimer = nil
        airPlayTransitionTask?.cancel()
        airPlayTransitionTask = nil
        spatialAudioTransitionTask?.cancel()
        spatialAudioTransitionTask = nil
        isPreparingAirPlay = false
        cancelDirectPlayFallbackWatch()

        // Plex session hygiene: release the server transcoder with the session.
        if let transcodeSessionID = activeTranscodeSessionID {
            stopTranscodeSessionInBackground(transcodeSessionID, serverID: activePlaybackServerID)
            activeTranscodeSessionID = nil
        }
        restoreAutomaticServerSelectionIfNeeded()

        let snapshot = timelineSnapshot(markCompleted: markCompleted)
        lastReportedTimeMs = snapshot.timeMs
        lastReportedDurationMs = snapshot.durationMs
        saveIPTVResumePoint(timeMs: snapshot.timeMs, durationMs: snapshot.durationMs)

        if let itemID {
            reportTimelineOrQueueOfflineSync(
                itemID: itemID,
                state: .stopped,
                timeMs: snapshot.timeMs,
                durationMs: snapshot.durationMs
            )

            if activeLiveTVContext == nil,
               !isPlayingIPTVCatchUp,
               !hasScrobbled,
               snapshot.durationMs > 0,
               snapshot.timeMs > Int(Double(snapshot.durationMs) * 0.9) {
                hasScrobbled = true
                recordFinishedPlayback(
                    itemID: itemID,
                    timeMs: snapshot.timeMs,
                    durationMs: snapshot.durationMs,
                    state: .stopped
                )
            }

            // Keep Next N Unwatched: a finished episode leaves the show's
            // window, so its smart download goes and the next one queues.
            if hasScrobbled, activeLiveTVContext == nil,
               let details = activeItemDetails, details.type == .episode,
               let showRatingKey = details.grandparentID {
                downloadManager?.smartDownloadsEpisodeWatched(
                    MediaItemID(serverID: activePlaybackServerID ?? details.serverID, itemID: itemID),
                    showRatingKey: showRatingKey
                )
            }
        }

        engine?.onPlaybackEnded = nil
        if let engine {
            nowPlayingController.updatePlaybackState(
                state: .stopped,
                currentTime: snapshot.timeMs > 0 ? TimeInterval(snapshot.timeMs) / 1000.0 : engine.currentTime,
                duration: snapshot.durationMs > 0 ? TimeInterval(snapshot.durationMs) / 1000.0 : engine.duration,
                force: true
            )
            engine.stop()
        }
        nowPlayingController.endSession()
    }

    func timelineSnapshot(markCompleted: Bool) -> (timeMs: Int, durationMs: Int) {
        let engineTimeMs = engine.map { Int($0.currentTime * 1000) } ?? 0
        let engineDurationMs = engine.map { Int($0.duration * 1000) } ?? 0

        let durationMs = max(lastReportedDurationMs, engineDurationMs)
        var timeMs = max(lastReportedTimeMs, engineTimeMs)

        if markCompleted, durationMs > 0, activeLiveTVContext == nil {
            timeMs = durationMs
        } else if durationMs > 0 {
            timeMs = min(timeMs, durationMs)
        }

        return (timeMs, durationMs)
    }

    func clearPlayerState() {
        timelineTimer?.invalidate()
        timelineTimer = nil
        cancelUpNextCountdown()
        cancelUpNextPosterCountdown()
        cancelDirectPlayFallbackWatch()
        airPlayTransitionTask?.cancel()
        airPlayTransitionTask = nil
        spatialAudioTransitionTask?.cancel()
        spatialAudioTransitionTask = nil
        isPreparingAirPlay = false
        upNextPresentation = nil
        upNextPoster = nil
        hiddenUpNextAdvance = nil
        prerollPlayback = nil
        clearAdjacentEpisodes()
        playbackQueue = nil
        spentAutoSkipMarkerIDs = []
        engine?.onPlaybackEnded = nil
        engine?.setPictureInPictureDelegate(nil)
        nowPlayingController.endSession()
        // Hand the display back to the system mode so the UI is not left running
        // at the content's refresh rate.
        DisplayModeMatcher.reset()
        engine = nil
        // Normally already stopped by finalize; belt-and-braces for paths
        // that clear without finalizing.
        if let transcodeSessionID = activeTranscodeSessionID {
            stopTranscodeSessionInBackground(transcodeSessionID, serverID: activePlaybackServerID)
        }
        isPictureInPictureActive = false
        pendingPictureInPictureRestoreCompletion = nil
        activeItemDetails = nil
        cancelLiveTVScheduleRefresh()
        activeLiveTVContext = nil
        isPlayingIPTVCatchUp = false
        activeIPTVResumeKey = nil
        activePlaybackServerID = nil
        activePlaybackUsesLocalDownload = false
        activeAudioStreamID = nil
        manuallySelectedAudioStreamID = nil
        manuallySelectedSubtitleStreamID = nil
        activeSubtitleStreamID = nil
        remuxTrackSelection = nil
        resetAudioOffset()
        resetSubtitleDelay()
        pendingExternalSubtitleStreamID = nil
        activeShowTrackScope = nil
        pendingExplicitTrackSelection = nil
        debugInfo = nil
        playbackSource = nil
        itemID = nil
        qualitySwitchError = nil
        loadError = nil
        loadingPlaceholder = nil
        currentPlaybackAttemptID = nil
        activePlaybackSessionIdentifier = nil
        activeTranscodeSessionID = nil
        hasScrobbled = false
        didFinalizeCurrentSession = false
        isHandlingPlaybackEnded = false
        lastReportedTimeMs = 0
        lastReportedDurationMs = 0
        continuousPlayEpisodeRunCount = 0
        noteActivePlaybackState(.idle)
    }

    func presentQualitySwitchError(_ message: String) {
        qualitySwitchError = message
        let expectedMessage = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard self?.qualitySwitchError == expectedMessage else { return }
            self?.qualitySwitchError = nil
        }
    }

    private func resolveMediaVersion(
        in details: MediaDetails,
        selectedMediaID: String?
    ) -> MediaVersion? {
        if let selectedMediaID {
            return details.media.first { media in
                media.id == selectedMediaID && !media.parts.isEmpty
            }
        }

        return StreamResolver.selectMediaVersion(
            from: details.media,
            preferredMaxResolution: preferences.maxResolution,
            preferredVersion: preferences.preferredVersion
        )
    }
}

// MARK: - Error reporting

extension PlaybackCoordinator {
    /// What `ErrorReporter` attaches to a playback error: the technical
    /// profile of the current session, through the sanitizer's allowlists.
    /// Never the title, rating key, server or URL in `debugInfo`.
    var errorReportingProfile: AnalyticsMediaProfile? {
        guard let debugInfo else { return nil }
        return AnalyticsErrorSanitizer.profile(
            engine: debugInfo.engine,
            decision: debugInfo.decision,
            locality: playbackSource?.locality,
            media: debugInfo.media,
            part: debugInfo.part
        )
    }

    /// The playing engine's own state for error reports (decoder, thermal
    /// state, lost pictures…). Nil when nothing is loaded.
    var errorReportingDiagnostics: AnalyticsPlaybackDiagnostics? {
        engine?.errorReportingDiagnostics
    }

    /// The raw Plex version of the server playing now (plex.tv resources'
    /// `productVersion`); `ErrorReporter` keeps only `major.minor.patch`.
    var errorReportingServerVersion: String? {
        guard let serverID = activePlaybackServerID?.nilIfEmpty else { return nil }
        return self.media.pool.server(for: serverID)?.productVersion
    }
}
