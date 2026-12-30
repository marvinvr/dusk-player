import AVFoundation
import Foundation
import OSLog

private let spatialAudioLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Dusk",
    category: "SpatialAudio"
)

/// Dolby Atmos / spatial-audio delivery for files only VLCKit could direct
/// play. VLCKit decodes Dolby audio to plain PCM, which drops Atmos objects
/// and never reaches AirPods spatial audio; AVPlayer renders both. Plex copies
/// the original video and audio into fMP4 HLS (no re-encode), the session
/// plays on AVPlayer, and `RemuxHLSLoader` restores the Atmos
/// signaling Plex's muxer drops. See docs/playback.md → "Dolby Atmos and
/// spatial audio".
extension PlaybackCoordinator {
    struct SpatialAudioRemux {
        let url: URL
        let transcodeSessionID: String
        let reason: String
        /// Plex converts the audio (instead of copying it) in this remux.
        let convertsAudio: Bool
        /// The codec the converted audio arrives in (`eac3`, `flac`); nil when copied.
        var convertedAudioCodec: String? = nil
        /// The channel count Plex's decision gives the converted audio.
        var convertedAudioChannels: Int? = nil
        let restoresDolbyAtmos: Bool
        var fallback: HDRRemuxFallback? = nil
    }

    var isSpatialAudioSession: Bool {
        debugInfo?.decision.isSpatialAudio == true
    }

    /// Sessions whose audio/subtitle tracks are chosen by Plex (and changed by
    /// rebuilding the HLS session) rather than by the local engine.
    var usesServerTrackSelection: Bool {
        isAirPlaySession || isSpatialAudioSession || isPlexServerStreamSession
    }

    var isPlexServerStreamSession: Bool {
        switch debugInfo?.decision {
        case .serverStream, .transcode: true
        default: false
        }
    }

    /// Requests a copy-remux, or video copied with audio conversion (FLAC
    /// first for a lossless source, else or when declined E-AC-3).
    /// Validates Plex's container/codecs before loading an engine. A declined
    /// decision releases the server session and keeps plain direct play.
    ///
    /// Dolby Vision profile 5 files take the same remux for their video
    /// (AVPlayer renders DV5 from MP4; libvlc cannot) regardless of the
    /// spatial-audio setting, and have Plex convert any audio the fMP4 cannot
    /// carry instead of refusing. Other HDR files (HDR10, HDR10+, HLG, Dolby
    /// Vision 7/8) take it when `hdrVideoRemuxEnabled` is on and the audio can
    /// be copied. HDR/DV with TrueHD or DTS audio instead requests conversion
    /// up front: picture wins over local decoding, and a lossless track stays
    /// lossless as FLAC where the server can (docs/playback.md → "Lossless
    /// audio on the HDR remux").
    ///
    /// `requiresLosslessAudio` asks only for FLAC and returns nil, without
    /// touching the server selection, when this audio would not convert to
    /// FLAC; a declined FLAC answer is not followed by E-AC-3 or HDR
    /// recovery. Startup uses it to try a lossless sibling before the lossy
    /// pick.
    func requestSpatialAudioRemux(
        itemID: String,
        mediaIndex: Int,
        media: MediaVersion,
        part: MediaPart,
        audioStreamID: String?,
        subtitleStreamID: String?,
        convertsAudio: Bool = false,
        restoresServerSelection: Bool = false,
        allowsLosslessAudio: Bool = true,
        requiresLosslessAudio: Bool = false,
        sessionIdentifier: String,
        serverID: String?
    ) async -> SpatialAudioRemux? {
        let isAV1Remux = StreamResolver.canRemuxAV1(media)
        let isDolbyVisionRemux = StreamResolver.isDolbyVisionProfile5(media)
        let resolverDecision = StreamResolver.evaluate(media: media)
        // hev1 HEVC in MP4: the remux carries the picture AVPlayer cannot
        // show from the file (the loader retags the init segment hvc1).
        let isHEV1Remux = !isDolbyVisionRemux && resolverDecision.requiresServerTranscode
            && StreamResolver.containsHEV1Video(media)
        let audioStream = part.streams.first { $0.kind == .audio && $0.id == audioStreamID }
        if StreamResolver.containsAV1(media), !isAV1Remux { return nil }
        if isAV1Remux && !resolverDecision.requiresServerTranscode && !convertsAudio { return nil }
        let subtitleStream = subtitleStreamID.flatMap { id in
            part.streams.first { $0.kind == .subtitle && $0.id == id }
        }
        // Picture wins for HDR/DV + TrueHD/DTS even when VLCKit decodes the
        // audio. Decide before the first Plex request, including on stock
        // builds and track changes, so no SDR local/copy-only attempt
        // precedes the remux.
        let convertsHDRAudio = audioStream.map {
            StreamResolver.hdrAudioConversionRemuxBlocker(
                media: media,
                decision: resolverDecision,
                audioStream: $0,
                subtitleStream: subtitleStream,
                displaySupportsHDR: Self.remuxDisplaySupportsHDR,
                hdrVideoRemuxEnabled: preferences.hdrVideoRemuxEnabled
            ) == nil
        } ?? false
        let convertsAV1Audio = isAV1Remux && audioStream.map { !StreamResolver.canCopyAV1Audio($0) } == true
        let convertsAudio = convertsAudio || convertsHDRAudio || convertsAV1Audio
            || ((isDolbyVisionRemux || isHEV1Remux) && audioStream.map { !StreamResolver.canCopyIntoRemux(audio: $0) } == true)
        // A lossless source converts to FLAC first (the decoded PCM, bit for
        // bit); a declined or mismatching FLAC answer asks again for today's
        // E-AC-3. AV1 remuxes keep E-AC-3 (FLAC beside AV1 is unmeasured).
        // Once the server wrote FLAC AVFoundation cannot decode (32-bit,
        // `UnplayableRemuxAudio`), a source of up to 5.1 asks for ALAC, which
        // the server writes 24-bit; a wider one gets E-AC-3.
        let convertsLosslessly = convertsAudio && !isAV1Remux && allowsLosslessAudio
            && audioStream.map(StreamResolver.isLosslessAudio) == true
        let losslessTarget: AudioTarget? = if !convertsLosslessly {
            nil
        } else if !isFLACRemuxAudioRefused {
            .losslessFLAC
        } else if let channels = audioStream?.channels, channels > 0, channels <= (AudioTarget.losslessALAC.channels ?? 6) {
            .losslessALAC
        } else {
            nil
        }
        if requiresLosslessAudio, losslessTarget == nil { return nil }
        // Audio conversion serves picture preservation/decoder recovery, so
        // it does not depend on the spatial-audio preference.
        let considersSpatialAudio = preferences.spatialAudioRemuxEnabled || convertsAudio
        let considersHDRVideo = preferences.hdrVideoRemuxEnabled
        guard considersSpatialAudio || considersHDRVideo || isDolbyVisionRemux || isAV1Remux || isHEV1Remux,
              !preferences.forceAVPlayer,
              !preferences.forceVLCKit else {
            return nil
        }

        #if os(tvOS)
        // Enhanced SDR subtitles take priority over an optional Atmos copy
        // remux. Never veto a remux needed to decode audio or preserve HDR/DV.
        if !isAV1Remux, !isHEV1Remux, !convertsAudio, StreamResolver.evaluateForDirectPlayback(
            media: media,
            part: part,
            enhancementMode: preferences.videoEnhancementMode,
            selectedSubtitleStreamID: subtitleStreamID
        ).usesEnhancedSubtitleRenderer {
            return nil
        }
        #endif

        let blocker: String?
        // Which of the two non-DV5 reasons qualified, for the session reason.
        var qualifiesForSpatialAudio = false
        var qualifiesForHDRVideo = false
        if isAV1Remux {
            blocker = subtitleStream.map { StreamResolver.canRideRemux(subtitle: $0) } == false
                ? "selected subtitle requires video conversion" : nil
        } else if isHEV1Remux {
            blocker = StreamResolver.hev1RemuxBlocker(media: media, subtitleStream: subtitleStream)
        } else if isDolbyVisionRemux {
            blocker = StreamResolver.dolbyVisionRemuxBlocker(
                media: media,
                subtitleStream: subtitleStream,
                displaySupportsHDR: Self.remuxDisplaySupportsHDR
            )
        } else {
            let spatialAudioBlocker = considersSpatialAudio
                ? StreamResolver.spatialAudioRemuxBlocker(
                    media: media,
                    decision: resolverDecision,
                    audioStream: audioStream,
                    subtitleStream: subtitleStream,
                    displaySupportsHDR: Self.remuxDisplaySupportsHDR,
                    convertsAudio: convertsAudio
                )
                : "Dolby Atmos remux is off"
            let hdrVideoBlocker = considersHDRVideo
                ? StreamResolver.hdrVideoRemuxBlocker(
                    media: media,
                    decision: resolverDecision,
                    audioStream: audioStream,
                    subtitleStream: subtitleStream,
                    displaySupportsHDR: Self.remuxDisplaySupportsHDR
                )
                : "HDR remux is off"
            qualifiesForSpatialAudio = spatialAudioBlocker == nil
            qualifiesForHDRVideo = hdrVideoBlocker == nil
            blocker = qualifiesForSpatialAudio || qualifiesForHDRVideo
                ? nil
                : [spatialAudioBlocker, hdrVideoBlocker].compactMap { $0 }.joined(separator: "; ")
        }
        if let blocker {
            spatialAudioLogger.notice(
                "No spatial-audio remux for ratingKey \(itemID, privacy: .public): \(blocker, privacy: .public)"
            )
            return nil
        }

        // Plex builds a session's subtitle from the part's server-side
        // selection, so mirror the choice there first (as Plex's own clients
        // do on a track change). Always write it: `part` is the startup
        // snapshot, so comparing its selection after On → Off → On skips
        // necessary updates. Zero explicitly clears Plex's subtitle choice.
        do {
            try await self.media.selectStreams(
                partID: part.id,
                audioStreamID: audioStreamID,
                subtitleStreamID: subtitleStreamID ?? "0",
                serverID: serverID
            )
            if restoresServerSelection {
                noteAutomaticServerSelectionWrite(
                    part: part, audioStreamID: audioStreamID,
                    subtitleStreamID: subtitleStreamID, serverID: serverID
                )
            }
        } catch {
            spatialAudioLogger.error(
                "Could not record stream selection for ratingKey \(itemID, privacy: .public): \(error.localizedDescription, privacy: .public); declining remux"
            )
            return nil
        }

        func hdrFallback() async -> SpatialAudioRemux? {
            guard StreamResolver.containsHDRVideo(inPart: part), !Task.isCancelled else { return nil }
            return await requestHDRServerRemux(
                itemID: itemID, mediaIndex: mediaIndex, media: media, part: part,
                audioStreamID: audioStreamID, subtitleStreamID: subtitleStreamID,
                sessionIdentifier: sessionIdentifier, serverID: serverID,
                stages: [.convertedAudio]
            )
        }

        let audioTargets: [AudioTarget] = if let losslessTarget {
            requiresLosslessAudio ? [losslessTarget] : [losslessTarget, .surroundEAC3]
        } else {
            [.surroundEAC3]
        }

        for audioTarget in audioTargets {
            guard !Task.isCancelled else { return nil }
            let transcodeSessionID = UUID().uuidString
            let isLastTarget = audioTarget == audioTargets.last
            do {
                let result = try await self.media.spatialAudioRemuxURL(
                    itemID: itemID,
                    mediaIndex: mediaIndex,
                    sessionIdentifier: sessionIdentifier,
                    transcodeSessionID: transcodeSessionID,
                    audioStreamID: audioStreamID,
                    subtitleStreamID: subtitleStreamID,
                    convertsAudio: convertsAudio,
                    audioTarget: audioTarget,
                    dolbyVision: remuxDolbyVisionRequest(for: media),
                    serverID: serverID
                )
                let acceptsStreams: Bool
                if isAV1Remux {
                    acceptsStreams = result.decisions.container?.lowercased() == "mp4" &&
                        StreamResolver.isAV1Codec(result.decisions.videoCodec) &&
                        result.decisions.video == .copy &&
                        (audioStream == nil || (convertsAudio
                            ? result.decisions.isConvertedAudioRemux(sourceChannels: audioStream?.channels, target: audioTarget)
                            : result.decisions.audio == .copy))
                } else {
                    acceptsStreams = convertsAudio
                        ? result.decisions.isConvertedAudioRemux(sourceChannels: audioStream?.channels, target: audioTarget)
                        : result.decisions.isLosslessRemux
                }
                guard case .transcodeAvailable = result.outcome,
                      acceptsStreams,
                      subtitleStreamID == nil || result.decisions.subtitle == .textSegments else {
                    stopTranscodeSessionInBackground(transcodeSessionID, serverID: serverID)
                    spatialAudioLogger.notice(
                        "Plex declined a compatible spatial-audio remux for ratingKey \(itemID, privacy: .public) (outcome \(String(describing: result.outcome), privacy: .public), \(result.decisions.logDescription, privacy: .public)); \(isLastTarget ? "trying HDR server recovery where eligible" : "asking for \(audioTargets.last?.codec ?? "E-AC-3") instead of \(audioTarget.codec)", privacy: .public)"
                    )
                    if isLastTarget { return requiresLosslessAudio ? nil : await hdrFallback() }
                    continue
                }

                spatialAudioLogger.notice(
                    "Spatial-audio remux accepted for ratingKey \(itemID, privacy: .public): \(result.decisions.logDescription, privacy: .public)"
                )
                let convertedCodec = result.decisions.audioCodec?.uppercased() ?? "a supported codec"
                let reason: String
                if isAV1Remux {
                    let audioNote = convertsAudio ? ", audio converted to \(convertedCodec)" : ""
                    reason = "AV1 hardware decode via Plex fMP4 remux (video copied\(audioNote))"
                } else if isHEV1Remux {
                    let audioNote = convertsAudio
                        ? ", \(audioStream?.codec?.uppercased() ?? "audio") converted to \(convertedCodec)"
                        : ""
                    reason = "HEVC hev1 retagged hvc1 via lossless Plex remux\(audioNote)"
                } else if isDolbyVisionRemux {
                    let audioNote = convertsAudio
                        ? ", \(audioStream?.codec?.uppercased() ?? "audio") converted to \(convertedCodec)"
                        : ""
                    reason = "Dolby Vision profile 5 via lossless Plex remux\(audioNote)"
                } else if convertsAudio {
                    let source = audioStream?.codec?.uppercased() ?? "audio"
                    let target = audioTarget.isLossless ? "\(convertedCodec) (lossless)" : convertedCodec
                    let videoNote = remuxDolbyVision7Conversion(for: media, decision: .spatialAudio) != nil
                        ? ", Dolby Vision 7 → 8.1 on device"
                        : StreamResolver.containsHDRVideo(inPart: part) ? ", \(StreamResolver.hdrVideoLabel(for: media)) kept" : ""
                    reason = "\(source) converted to \(target) by Plex, video copied\(videoNote) (\(resolverDecision.reason))"
                } else {
                    var labels: [String] = []
                    if qualifiesForSpatialAudio {
                        labels.append(audioStream.map { StreamResolver.isDolbyAtmos($0) ? "Dolby Atmos" : "multichannel Dolby" } ?? "Dolby")
                    }
                    if remuxDolbyVision7Conversion(for: media, decision: .spatialAudio) != nil {
                        labels.append("Dolby Vision 7 → 8.1")
                    } else if qualifiesForHDRVideo {
                        labels.append(StreamResolver.hdrVideoLabel(for: media))
                    }
                    reason = "\(labels.joined(separator: " + ")) via lossless Plex remux (\(resolverDecision.reason))"
                }
                confirmServerStreamOnFirstFrame(result, serverID: serverID)
                return SpatialAudioRemux(
                    url: result.url,
                    transcodeSessionID: transcodeSessionID,
                    reason: reason,
                    convertsAudio: convertsAudio,
                    convertedAudioCodec: convertsAudio ? audioTarget.codec : nil,
                    convertedAudioChannels: convertsAudio ? result.decisions.audioChannels : nil,
                    restoresDolbyAtmos: result.decisions.hasDolbyAtmosAudio
                )
            } catch {
                stopTranscodeSessionInBackground(transcodeSessionID, serverID: serverID)
                spatialAudioLogger.error(
                    "Spatial-audio remux request failed for ratingKey \(itemID, privacy: .public): \(error.localizedDescription, privacy: .public); \(isLastTarget ? "trying HDR server recovery where eligible" : "asking for \(audioTargets.last?.codec ?? "E-AC-3") instead of \(audioTarget.codec)", privacy: .public)"
                )
                if isLastTarget { return requiresLosslessAudio ? nil : await hdrFallback() }
            }
        }
        return nil
    }

    /// The startup remux and the audio stream it plays. A lossy pick with a
    /// lossless sibling (Dune: AC-3 5.1 beside TrueHD 7.1) first asks for
    /// the sibling as FLAC; when the server cannot deliver that (declined,
    /// wrong codec, fewer channels — Plex downmixes 7.1 DTS-HD MA to 5.1),
    /// the lossy pick goes through the usual ladder. Remembered tracks skip
    /// the lossless try: the viewer chose them.
    func requestStartupRemux(
        itemID: String,
        mediaIndex: Int,
        media: MediaVersion,
        part: MediaPart,
        audioPick: MediaStream?,
        triesLosslessSibling: Bool,
        subtitleStreamID: String?,
        convertsAudio: Bool,
        restoresServerSelection: Bool,
        sessionIdentifier: String,
        serverID: String?
    ) async -> (remux: SpatialAudioRemux?, audioStreamID: String?) {
        if triesLosslessSibling,
           let lossless = PlayerViewModel.losslessRemuxAudioAlternative(to: audioPick, inPart: part),
           let remux = await requestSpatialAudioRemux(
               itemID: itemID, mediaIndex: mediaIndex, media: media, part: part,
               audioStreamID: lossless.id, subtitleStreamID: subtitleStreamID,
               convertsAudio: convertsAudio, restoresServerSelection: restoresServerSelection,
               requiresLosslessAudio: true,
               sessionIdentifier: sessionIdentifier, serverID: serverID
           ) {
            losslessSiblingReplacedAudioStreamID = audioPick?.id
            return (remux, lossless.id)
        }
        losslessSiblingReplacedAudioStreamID = nil
        guard !Task.isCancelled else { return (nil, audioPick?.id) }
        let remux = await requestSpatialAudioRemux(
            itemID: itemID, mediaIndex: mediaIndex, media: media, part: part,
            audioStreamID: audioPick?.id, subtitleStreamID: subtitleStreamID,
            convertsAudio: convertsAudio, restoresServerSelection: restoresServerSelection,
            sessionIdentifier: sessionIdentifier, serverID: serverID
        )
        return (remux, audioPick?.id)
    }

    /// The viewer picked different tracks in a remux session: rebuild the
    /// remux around them, or — when the new combination cannot ride a
    /// lossless remux (TrueHD, AAC, a PGS subtitle, …) — move to plain direct
    /// play with exactly those tracks. Serialized like AirPlay transitions.
    func scheduleSpatialAudioTrackChange() {
        let previousTask = spatialAudioTransitionTask
        previousTask?.cancel()
        spatialAudioTransitionTask = Task { @MainActor [weak self] in
            if let previousTask {
                await previousTask.value
            }
            guard !Task.isCancelled else { return }
            await self?.rebuildSpatialAudioSession(
                transitionLabel: "rebuilding the spatial-audio remux for selected tracks",
                declineReason: "Selected tracks cannot ride the spatial-audio remux; direct play"
            )
        }
    }

    /// A failed Dolby Vision 7 → 8.1 session: rebuilds the same remux without
    /// the conversion (the caller has already suppressed it for this item).
    /// Queued behind any track-change rebuild in flight, so the two never
    /// race; one that already replaced the failed engine counts as the retry.
    /// Returns false only when no rebuild could start, so the caller can take
    /// the next rung of the ladder instead of leaving the error overlay up.
    func retryRemuxWithoutDolbyVision7Conversion(failureDescription: String) async -> Bool {
        await retryFailedRemux(
            transitionLabel: "retrying the remux without Dolby Vision 7 conversion (\(failureDescription))",
            declineReason: "Remux unavailable after Dolby Vision 7 conversion failed; direct play"
        )
    }

    /// The server wrote FLAC AVFoundation cannot decode (the caller has set
    /// `isFLACRemuxAudioRefused` for this item): rebuilds the same remux with
    /// ALAC (up to 5.1) or E-AC-3, like the Dolby Vision 7 retry. Returns
    /// false only when no rebuild could start.
    func retryRemuxWithoutFLAC(failureDescription: String) async -> Bool {
        await retryFailedRemux(
            transitionLabel: "rebuilding the remux without FLAC (\(failureDescription))",
            declineReason: "Remux unavailable after the server's lossless audio was undecodable; direct play"
        )
    }

    /// A separate startup ladder, bypassing optional Atmos signaling. Never
    /// accepts a video transcode or a subtitle burn: that would lose HDR.
    /// Returns true for a superseded request as well as a prepared replacement.
    func retryHDRRemuxOnServer(failureDescription: String) async -> Bool {
        guard !didFinalizeCurrentSession, !activePlaybackUsesLocalDownload,
              !isSwitchingQuality, !isPreparingAirPlay,
              let details = activeItemDetails, let itemID, let debugInfo,
              let mediaIndex = details.media.firstIndex(where: { $0.id == debugInfo.media.id }) else {
            return false
        }
        let media = details.media[mediaIndex]
        let part = debugInfo.part
        let expectedPresentationID = playerPresentationID
        let serverID = activePlaybackServerID
        let resumePosition = currentResumePosition
        let sessionIdentifier = activePlaybackSessionIdentifier ?? UUID().uuidString
        activePlaybackSessionIdentifier = sessionIdentifier
        let stages: [HDRRemuxFallback] = switch playbackSource?.hdrRemuxFallback {
        case nil: [.copiedAudio, .convertedAudio]
        case .copiedAudio: [.convertedAudio]
        case .convertedAudio: []
        }
        let remux = await requestHDRServerRemux(
            itemID: itemID, mediaIndex: mediaIndex, media: media, part: part,
            audioStreamID: activeAudioStreamID, subtitleStreamID: activeSubtitleStreamID,
            sessionIdentifier: sessionIdentifier, serverID: serverID, stages: stages
        )
        guard !didFinalizeCurrentSession, playerPresentationID == expectedPresentationID,
              self.itemID == itemID, !Task.isCancelled else {
            if let remux { stopTranscodeSessionInBackground(remux.transcodeSessionID, serverID: serverID) }
            return true
        }
        guard let remux else { return false }
        if let oldSessionID = activeTranscodeSessionID {
            stopTranscodeSessionInBackground(oldSessionID, serverID: serverID)
        }
        activeTranscodeSessionID = remux.transcodeSessionID
        remuxAudioConversion = remux.convertsAudio
            ? RemuxAudioConversion(
                audioStreamID: activeAudioStreamID, restoresDolbyAtmos: false,
                codec: remux.convertedAudioCodec ?? AudioTarget.surroundEAC3.codec,
                channels: remux.convertedAudioChannels
            )
            : nil
        activateReplacementAttempt(
            transitionLabel: "retrying HDR through a Plex server remux",
            attemptID: UUID(), details: details, itemID: itemID,
            media: media, part: part, playbackURL: remux.url,
            sanitizedURL: self.media.sanitizedPlaybackURLString(for: remux.url),
            playbackDecision: .spatialAudio, engineType: .avPlayer,
            resolverReason: "HDR remux failed (\(failureDescription)); \(remux.reason)",
            videoEnhancementRequest: .disabled, startPosition: resumePosition,
            hdrRemuxFallback: remux.fallback
        )
        return true
    }

    private func requestHDRServerRemux(
        itemID: String, mediaIndex: Int, media: MediaVersion, part: MediaPart,
        audioStreamID: String?, subtitleStreamID: String?,
        sessionIdentifier: String, serverID: String?, stages: [HDRRemuxFallback]
    ) async -> SpatialAudioRemux? {
        let audio = part.streams.first { $0.kind == .audio && $0.id == audioStreamID }
        for stage in stages {
            guard !Task.isCancelled else { return nil }
            let convertsAudio = stage == .convertedAudio
            let sessionID = UUID().uuidString
            do {
                let result = try await self.media.spatialAudioRemuxURL(
                    itemID: itemID, mediaIndex: mediaIndex,
                    sessionIdentifier: sessionIdentifier, transcodeSessionID: sessionID,
                    audioStreamID: audioStreamID, subtitleStreamID: subtitleStreamID,
                    convertsAudio: convertsAudio, dolbyVision: remuxDolbyVisionRequest(for: media),
                    serverID: serverID
                )
                let streams = result.decisions
                let copiesHDRVideo = streams.container?.lowercased() == "mp4"
                    && streams.videoCodec?.lowercased() == "hevc" && streams.video == .copy
                let compatible = copiesHDRVideo && (convertsAudio
                    ? streams.isConvertedAudioRemux(sourceChannels: audio?.channels)
                    : streams.isLosslessRemux
                        && ["aac", "ac3", "eac3"].contains(streams.audioCodec?.lowercased() ?? ""))
                guard case .transcodeAvailable = result.outcome, compatible, !Task.isCancelled else {
                    stopTranscodeSessionInBackground(sessionID, serverID: serverID)
                    continue
                }
                confirmServerStreamOnFirstFrame(result, serverID: serverID)
                return SpatialAudioRemux(
                    url: result.url, transcodeSessionID: sessionID,
                    reason: "Plex server remux (video copied, audio \(convertsAudio ? "converted to E-AC-3" : "copied"))",
                    convertsAudio: convertsAudio, convertedAudioCodec: convertsAudio ? AudioTarget.surroundEAC3.codec : nil,
                    convertedAudioChannels: convertsAudio ? streams.audioChannels : nil,
                    restoresDolbyAtmos: false, fallback: stage
                )
            } catch {
                stopTranscodeSessionInBackground(sessionID, serverID: serverID)
                spatialAudioLogger.error("HDR server remux request failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        return nil
    }

    /// A live HDR remux died, typically because Plex dropped the transcode
    /// session: its URL will not come back, but a fresh session will. Rebuilds
    /// at the live position; when that is impossible or keeps failing the
    /// error surface stays up, since VLCKit cannot show HDR and quietly playing
    /// a flat picture is worse than saying so.
    func recoverLiveHDRRemux(failureDescription: String) async {
        guard liveRemuxRecoveryAttempts < Self.maxLiveRemuxRecoveryAttempts else {
            spatialAudioLogger.error(
                "Live HDR remux failed again (\(failureDescription, privacy: .public)); giving up after \(Self.maxLiveRemuxRecoveryAttempts, privacy: .public) fresh sessions"
            )
            return
        }
        liveRemuxRecoveryAttempts += 1
        spatialAudioLogger.notice(
            "Live HDR remux failed (\(failureDescription, privacy: .public)); requesting a fresh session (attempt \(self.liveRemuxRecoveryAttempts, privacy: .public))"
        )
        let didStart = await retryFailedRemux(
            transitionLabel: "replacing a failed live HDR remux (\(failureDescription))",
            declineReason: "Remux unavailable after a live HDR remux failed"
        )
        if !didStart {
            spatialAudioLogger.error("Could not rebuild the failed live HDR remux; leaving the error surface in place")
        }
    }

    /// Bounds `recoverLiveHDRRemux` for a stream that fails at the same spot
    /// every time, per item.
    private static let maxLiveRemuxRecoveryAttempts = 3

    private func retryFailedRemux(transitionLabel: String, declineReason: String) async -> Bool {
        let failedEngine = engine
        let previousTask = spatialAudioTransitionTask
        let retry = Task { @MainActor [weak self] () -> Bool in
            if let previousTask {
                await previousTask.value
            }
            guard let self else { return true }
            guard self.engine === failedEngine else { return true }
            return await self.rebuildSpatialAudioSession(
                transitionLabel: transitionLabel,
                declineReason: declineReason
            )
        }
        // A track change picked meanwhile waits for this retry to land.
        spatialAudioTransitionTask = Task { _ = await retry.value }
        return await retry.value
    }

    /// Asks Plex for a fresh remux of the live item around the active tracks
    /// and swaps to it at the live position (the old transcode session is
    /// stopped). When Plex declines, moves to direct play with `declineReason`.
    /// Returns false when the session is not in a state to rebuild (nothing
    /// was requested); true once it ran, including when it was superseded.
    @discardableResult
    func rebuildSpatialAudioSession(transitionLabel: String, declineReason: String) async -> Bool {
        guard isSpatialAudioSession,
              !isSwitchingQuality,
              !didFinalizeCurrentSession,
              let details = activeItemDetails,
              let itemID,
              let debugInfo,
              let mediaIndex = details.media.firstIndex(where: { $0.id == debugInfo.media.id }),
              let part = details.media[mediaIndex].parts.first else {
            return false
        }

        let media = details.media[mediaIndex]
        let playbackSessionID = activePlaybackSessionIdentifier ?? UUID().uuidString
        activePlaybackSessionIdentifier = playbackSessionID
        let expectedPresentationID = playerPresentationID
        let audioStreamID = activeAudioStreamID
        let subtitleStreamID = activeSubtitleStreamID
        let audioCodec = part.streams.first { $0.kind == .audio && $0.id == audioStreamID }?.codec
        // Keep converting when the remux being rebuilt already converts this
        // very stream (a subtitle change, the Dolby Vision 7 retry): TrueHD is
        // locally decodable on Dusk's VLCKit, so the codec alone would drop
        // the conversion and with it the remux (and HDR). A newly picked
        // decodable stream (TrueHD, DTS) still leaves for direct play.
        let keepsAudioConversion = remuxAudioConversion.map { $0.audioStreamID == audioStreamID } ?? false
        // Once this stream is on E-AC-3 (FLAC declined, or it failed and the
        // HDR rungs took over), rebuilds stay there; a live remux that keeps
        // failing stops asking for FLAC after the first fresh session.
        let staysOnEAC3 = keepsAudioConversion
            && !AudioTarget.isLosslessCodec(remuxAudioConversion?.codec)
        let allowsLosslessAudio = !staysOnEAC3 && liveRemuxRecoveryAttempts < 2

        let remux = await requestSpatialAudioRemux(
            itemID: itemID,
            mediaIndex: mediaIndex,
            media: media,
            part: part,
            audioStreamID: audioStreamID,
            subtitleStreamID: subtitleStreamID,
            convertsAudio: keepsAudioConversion || PlayerViewModel.isLocallyUndecodableAudioCodec(audioCodec),
            allowsLosslessAudio: allowsLosslessAudio,
            sessionIdentifier: playbackSessionID,
            serverID: activePlaybackServerID
        )

        guard !Task.isCancelled,
              !didFinalizeCurrentSession,
              playerPresentationID == expectedPresentationID,
              self.itemID == itemID else {
            if let remux {
                stopTranscodeSessionInBackground(remux.transcodeSessionID, serverID: activePlaybackServerID)
            }
            return true
        }

        guard let remux else {
            await leaveSpatialAudioRemux(reason: declineReason, keepsExplicitTracks: true)
            return true
        }

        let wasPlaying = engine?.state != .paused
        let resumePosition = currentResumePosition
        if let oldTranscodeSessionID = activeTranscodeSessionID {
            stopTranscodeSessionInBackground(oldTranscodeSessionID, serverID: activePlaybackServerID)
        }
        activeTranscodeSessionID = remux.transcodeSessionID
        remuxAudioConversion = remux.convertsAudio
            ? RemuxAudioConversion(
                audioStreamID: audioStreamID, restoresDolbyAtmos: remux.restoresDolbyAtmos,
                codec: remux.convertedAudioCodec ?? AudioTarget.surroundEAC3.codec,
                channels: remux.convertedAudioChannels
            )
            : nil
        activateReplacementAttempt(
            transitionLabel: transitionLabel,
            attemptID: UUID(),
            details: details,
            itemID: itemID,
            media: media,
            part: part,
            playbackURL: remux.url,
            sanitizedURL: self.media.sanitizedPlaybackURLString(for: remux.url),
            playbackDecision: .spatialAudio,
            engineType: .avPlayer,
            resolverReason: remux.reason,
            videoEnhancementRequest: .disabled,
            startPosition: resumePosition,
            shouldAutoPlay: wasPlaying,
            hdrRemuxFallback: remux.fallback
        )
        return true
    }

    /// Undecodable-audio fallback (TrueHD on VLCKit): restarts the session as
    /// a video-copy remux whose audio Plex converts (to 5.1 E-AC-3), on
    /// AVPlayer at the live position. Returns false when that is not possible
    /// so the caller can fall back to a full transcode. A bitmap subtitle
    /// cannot ride the remux and is dropped rather than forcing a video
    /// re-encode; picking one later moves the session to direct play.
    func playConvertedAudioRemux(audioStreamID: String?) async -> Bool {
        guard !didFinalizeCurrentSession,
              !isSwitchingQuality,
              !isAirPlayPlaybackActive,
              let details = activeItemDetails,
              let itemID,
              let debugInfo,
              let mediaIndex = details.media.firstIndex(where: { $0.id == debugInfo.media.id }),
              let part = details.media[mediaIndex].parts.first else {
            return false
        }

        let media = details.media[mediaIndex]
        let subtitleStreamID = activeSubtitleStreamID.flatMap { id -> String? in
            guard let stream = part.streams.first(where: { $0.kind == .subtitle && $0.id == id }) else {
                return nil
            }
            return StreamResolver.canRideRemux(subtitle: stream) ? id : nil
        }
        let playbackSessionID = activePlaybackSessionIdentifier ?? UUID().uuidString
        activePlaybackSessionIdentifier = playbackSessionID
        let expectedPresentationID = playerPresentationID

        guard let remux = await requestSpatialAudioRemux(
            itemID: itemID,
            mediaIndex: mediaIndex,
            media: media,
            part: part,
            audioStreamID: audioStreamID,
            subtitleStreamID: subtitleStreamID,
            convertsAudio: true,
            sessionIdentifier: playbackSessionID,
            serverID: activePlaybackServerID
        ) else {
            return false
        }

        guard !didFinalizeCurrentSession,
              playerPresentationID == expectedPresentationID,
              self.itemID == itemID else {
            stopTranscodeSessionInBackground(remux.transcodeSessionID, serverID: activePlaybackServerID)
            return true
        }

        let wasPlaying = engine?.state != .paused
        let resumePosition = currentResumePosition
        if let oldTranscodeSessionID = activeTranscodeSessionID {
            stopTranscodeSessionInBackground(oldTranscodeSessionID, serverID: activePlaybackServerID)
        }
        activeTranscodeSessionID = remux.transcodeSessionID
        activeAudioStreamID = audioStreamID
        activeSubtitleStreamID = subtitleStreamID
        remuxAudioConversion = RemuxAudioConversion(
            audioStreamID: audioStreamID, restoresDolbyAtmos: remux.restoresDolbyAtmos,
            codec: remux.convertedAudioCodec ?? AudioTarget.surroundEAC3.codec,
            channels: remux.convertedAudioChannels
        )
        activateReplacementAttempt(
            transitionLabel: "converting undecodable audio on the server (video copied)",
            attemptID: UUID(),
            details: details,
            itemID: itemID,
            media: media,
            part: part,
            playbackURL: remux.url,
            sanitizedURL: self.media.sanitizedPlaybackURLString(for: remux.url),
            playbackDecision: .spatialAudio,
            engineType: .avPlayer,
            resolverReason: remux.reason,
            videoEnhancementRequest: .disabled,
            startPosition: resumePosition,
            shouldAutoPlay: wasPlaying,
            hdrRemuxFallback: remux.fallback
        )
        return true
    }

    /// Original chosen while a converted quality plays: the stream a fresh
    /// start of the title gets when that is not the file itself (the HDR/Atmos
    /// remux, or the server stream of a file no engine plays), at the live
    /// position and with the viewer's own track picks. Returns false when the
    /// file direct-plays; the caller does that.
    func switchToOriginalServerStream(
        details: MediaDetails,
        itemID: String,
        mediaIndex: Int,
        media: MediaVersion,
        part: MediaPart
    ) async -> Bool {
        let requiresServerStream = StreamResolver.evaluate(
            media: media, forceAVPlayer: preferences.forceAVPlayer, forceVLCKit: preferences.forceVLCKit
        ).requiresServerTranscode
        let rememberedTracks = activeShowTrackScope.flatMap { showTrackPreferenceStore.preferences(for: $0) }
        let chosenAudio = part.streams.first { $0.kind == .audio && $0.id == manuallySelectedAudioStreamID }
            ?? rememberedTracks?.audioStream(in: part)
        let audioPick = chosenAudio ?? PlayerViewModel.preferredRemuxAudioStream(
            inPart: part, preferredLanguage: preferences.defaultAudioLanguage
        )
        var subtitleStreamID = StreamResolver.containsAV1(media)
            ? activeSubtitleStreamID
            : ShowTrackPreferences.remuxSubtitleStreamID(activeSubtitleStreamID, in: part)
        if requiresServerStream, !StreamResolver.containsAV1(media),
           let stream = part.streams.first(where: { $0.kind == .subtitle && $0.id == subtitleStreamID }),
           !StreamResolver.canRideRemux(subtitle: stream) {
            subtitleStreamID = nil
        }
        let convertsAudio = chosenAudio.map {
            (StreamResolver.containsAV1(media)
                ? !StreamResolver.canCopyAV1Audio($0)
                : !StreamResolver.canCopyIntoRemux(audio: $0)) &&
                (ShowTrackPreferences.hasHDRVideo(in: part) || PlayerViewModel.isLocallyUndecodableAudioCodec($0.codec))
        } == true
        let sessionIdentifier = activePlaybackSessionIdentifier ?? UUID().uuidString
        activePlaybackSessionIdentifier = sessionIdentifier
        let expectedPresentationID = playerPresentationID
        let serverID = activePlaybackServerID

        let (remux, audioStreamID) = await requestStartupRemux(
            itemID: itemID, mediaIndex: mediaIndex, media: media, part: part,
            audioPick: audioPick, triesLosslessSibling: chosenAudio == nil,
            subtitleStreamID: subtitleStreamID, convertsAudio: convertsAudio,
            restoresServerSelection: chosenAudio == nil && manuallySelectedSubtitleStreamID == nil
                && rememberedTracks?.hasMatch(in: part) != true,
            sessionIdentifier: sessionIdentifier, serverID: serverID
        )
        guard !Task.isCancelled, !didFinalizeCurrentSession,
              playerPresentationID == expectedPresentationID, self.itemID == itemID else {
            if let remux { stopTranscodeSessionInBackground(remux.transcodeSessionID, serverID: serverID) }
            return true
        }

        guard let remux else {
            // VLCKit decodes a hev1 file; a server stream would copy it again.
            guard requiresServerStream, !StreamResolver.containsHEV1Video(media) else { return false }
            activeAudioStreamID = audioStreamID
            activeSubtitleStreamID = subtitleStreamID
            isSwitchingQuality = false // The rebuild takes it over.
            await rebuildServerStreamSession(reason: "User selected Original; the file needs a server stream", inOriginalQuality: true)
            return true
        }

        if let oldTranscodeSessionID = activeTranscodeSessionID {
            stopTranscodeSessionInBackground(oldTranscodeSessionID, serverID: serverID)
        }
        activeTranscodeSessionID = remux.transcodeSessionID
        activeAudioStreamID = audioStreamID
        activeSubtitleStreamID = subtitleStreamID
        remuxAudioConversion = remux.convertsAudio
            ? RemuxAudioConversion(
                audioStreamID: audioStreamID, restoresDolbyAtmos: remux.restoresDolbyAtmos,
                codec: remux.convertedAudioCodec ?? AudioTarget.surroundEAC3.codec,
                channels: remux.convertedAudioChannels
            )
            : nil
        // A new remux gets the startup recovery ladder, as on a fresh start.
        didRemuxReachPlayback = false
        liveRemuxRecoveryAttempts = 0
        activateReplacementAttempt(
            transitionLabel: "returning to the original",
            attemptID: UUID(),
            details: details,
            itemID: itemID,
            media: media,
            part: part,
            playbackURL: remux.url,
            sanitizedURL: self.media.sanitizedPlaybackURLString(for: remux.url),
            playbackDecision: .spatialAudio,
            engineType: .avPlayer,
            resolverReason: remux.reason,
            videoEnhancementRequest: .disabled,
            startPosition: engine?.currentTime ?? playbackSource?.startPosition ?? 0,
            shouldAutoPlay: engine?.state != .paused,
            hdrRemuxFallback: remux.fallback
        )
        return true
    }

    /// Moves a remux session to plain direct play (the resolver's engine) at
    /// the live position. With `keepsExplicitTracks`, the viewer's current
    /// Plex stream choices are carried over instead of re-running automatic
    /// selection; otherwise (a failed remux) the normal policy applies.
    func leaveSpatialAudioRemux(reason: String, keepsExplicitTracks: Bool) async {
        guard isSpatialAudioSession,
              !didFinalizeCurrentSession,
              let details = activeItemDetails,
              let itemID,
              let debugInfo,
              let mediaIndex = details.media.firstIndex(where: { $0.id == debugInfo.media.id }),
              let part = details.media[mediaIndex].parts.first else {
            return
        }

        let media = details.media[mediaIndex]
        if StreamResolver.containsAV1(media) {
            await rebuildServerStreamSession(reason: reason)
            return
        }
        // An unsupported track or a failed Plex request must not turn a
        // working HDR/DV remux into VLC direct play. In particular DV5 has
        // no compatible base layer and produces pink/green video in VLC.
        if keepsExplicitTracks, StreamResolver.containsHDRVideo(inPart: part) {
            if let remuxTrackSelection {
                activeAudioStreamID = remuxTrackSelection.audioStreamID
                activeSubtitleStreamID = remuxTrackSelection.subtitleStreamID
            }
            // A dead engine has nothing to continue with; its error overlay
            // tells the story.
            if engine?.state != .error {
                presentQualitySwitchError("Couldn’t change tracks while preserving HDR video. Playback continues with the previous tracks.")
            }
            return
        }
        guard let directPlayURL = self.media.directPlayURL(for: part, serverID: activePlaybackServerID) else {
            return
        }
        let resolverDecision = StreamResolver.evaluateForDirectPlayback(
            media: media,
            part: part,
            enhancementMode: preferences.videoEnhancementMode,
            selectedSubtitleStreamID: keepsExplicitTracks ? activeSubtitleStreamID : PlayerViewModel.preferredSubtitleStreamID(
                inPart: part,
                policy: SubtitleSelectionPolicy(preferences: preferences),
                audioStream: nil
            ),
            forceAVPlayer: preferences.forceAVPlayer,
            forceVLCKit: preferences.forceVLCKit
        )
        let wasPlaying = engine?.state != .paused && engine?.state != .error
        let resumePosition = resolverDecision.usesEnhancedSubtitleRenderer &&
            (engine?.state == .playing || engine?.state == .paused)
            ? engine?.currentTime ?? currentResumePosition
            : currentResumePosition

        var audioTrackPosition: Int?
        if keepsExplicitTracks {
            let audioStreams = part.streams.filter { $0.kind == .audio }
            // Never open libvlc on a track it cannot decode (TrueHD): that is
            // a silent start. Automatic selection picks a decodable one.
            audioTrackPosition = audioStreams.firstIndex {
                $0.id == activeAudioStreamID && !PlayerViewModel.isLocallyUndecodableAudioCodec($0.codec)
            }
            pendingExplicitTrackSelection = ExplicitTrackSelection(
                audioStreamID: activeAudioStreamID,
                subtitleStreamID: activeSubtitleStreamID
            )
        } else {
            pendingExplicitTrackSelection = nil
        }

        if let oldTranscodeSessionID = activeTranscodeSessionID {
            stopTranscodeSessionInBackground(oldTranscodeSessionID, serverID: activePlaybackServerID)
        }
        activeTranscodeSessionID = nil
        remuxAudioConversion = nil
        spatialAudioLogger.notice(
            "Leaving spatial-audio remux for ratingKey \(itemID, privacy: .public): \(reason, privacy: .public)"
        )
        activateReplacementAttempt(
            transitionLabel: "leaving the spatial-audio remux for direct play",
            attemptID: UUID(),
            details: details,
            itemID: itemID,
            media: media,
            part: part,
            playbackURL: directPlayURL,
            sanitizedURL: self.media.sanitizedPlaybackURLString(for: directPlayURL),
            playbackDecision: .directPlay,
            engineType: resolverDecision.engine,
            resolverReason: "\(reason) (\(resolverDecision.reason))",
            videoEnhancementRequest: VideoEnhancementRequest.make(
                mode: preferences.videoEnhancementMode,
                media: media,
                part: part
            ),
            startPosition: resumePosition,
            shouldAutoPlay: wasPlaying,
            audioTrackPositionOverride: audioTrackPosition,
            audioChannelCountOverride: resolverDecision.usesEnhancedSubtitleRenderer
                ? part.streams.first(where: { $0.kind == .audio && $0.id == activeAudioStreamID })?.channels
                : nil
        )
    }

    /// The Dolby Vision signaling `RemuxHLSLoader` restores on a remux of a
    /// Dolby Vision profile 5 file, or of a profile 8.1/8.4 file while the
    /// HDR setting is on (any remux of it: HDR, Atmos or converted audio);
    /// nil for every other session.
    func remuxDolbyVisionConfiguration(
        for media: MediaVersion,
        decision: PlaybackDecision
    ) -> DolbyVisionConfiguration? {
        guard decision.isSpatialAudio else { return nil }
        return StreamResolver.dolbyVisionSignalingStream(
            in: media,
            includesProfile8: preferences.hdrVideoRemuxEnabled
        )
        .flatMap(DolbyVisionConfiguration.init(stream:))
    }

    /// The 8.1 configuration a remux of a Dolby Vision profile 7 file is
    /// converted to on device (`DolbyVision7HLSProxy`): any remux of it (HDR,
    /// Atmos or converted audio) while the HDR and conversion settings are
    /// on and the conversion has not failed for this item; nil otherwise.
    /// The single place that decides; extend it rather than checking elsewhere.
    func remuxDolbyVision7Conversion(
        for media: MediaVersion,
        decision: PlaybackDecision
    ) -> DolbyVisionConfiguration? {
        guard decision.isSpatialAudio,
              preferences.hdrVideoRemuxEnabled,
              preferences.dolbyVision7ConversionEnabled,
              !isDolbyVision7ConversionSuppressed else {
            return nil
        }
        return StreamResolver.dolbyVision7ConversionTarget(in: media)
    }

    /// The Dolby Vision a remux of `media` asks the server for: the same two
    /// decisions that configure `RemuxHLSLoader` and the profile 7 proxy when
    /// the stream plays, so what the server writes and what Dusk signals
    /// cannot disagree. Only servers that write the signalling read it.
    func remuxDolbyVisionRequest(for media: MediaVersion) -> RemuxDolbyVision {
        if remuxDolbyVision7Conversion(for: media, decision: .spatialAudio) != nil { return .profile7Conversion }
        if remuxDolbyVisionConfiguration(for: media, decision: .spatialAudio) != nil { return .native }
        return .none
    }

    /// `CODECS` for the remux variant, for when Plex's master omits it: the
    /// part's video plus the audio the remux carries (the conversion's codec,
    /// E-AC-3 or FLAC, when Plex converts the active stream, otherwise that
    /// stream's copied codec).
    func remuxVariantCodecs(in part: MediaPart) -> String? {
        guard let video = part.streams.first(where: { $0.kind == .video }) else { return nil }
        let audioStreams = part.streams.filter { $0.kind == .audio }
        let audioCodec: String?
        if let conversion = remuxAudioConversion, conversion.audioStreamID == activeAudioStreamID {
            audioCodec = conversion.codec
        } else {
            audioCodec = (audioStreams.first { $0.id == activeAudioStreamID }
                ?? audioStreams.first { $0.isServerSelected == true }
                ?? audioStreams.first)?.codec
        }
        return RemuxVariantCodecs.codecs(video: video, audioCodec: audioCodec, hasAudio: !audioStreams.isEmpty)
    }

    /// Whether the remux's audio is E-AC-3 + JOC. Only then does the session
    /// go through `RemuxHLSLoader`: claiming Atmos for a plain 5.1 E-AC-3
    /// track would mislabel it to the decoder (and to an HDMI receiver).
    /// What the stream's audio should be (`PlaybackSource.expectedAudio`):
    /// the server's decision on a remux, the file's own track on direct
    /// play. A lossless conversion keeps every source channel (the decision
    /// is refused otherwise, `isConvertedAudioRemux`), so the source count
    /// stands in when the decision named none.
    func expectedAudioDelivery(decision: PlaybackDecision, part: MediaPart) -> PlaybackAudioDelivery? {
        switch decision {
        case .directPlay, .localDownload, .spatialAudio: break
        case .transcode, .serverStream, .airPlay, .liveTV: return nil
        }
        let audioStreams = part.streams.filter { $0.kind == .audio }
        let stream = audioStreams.first { $0.id == activeAudioStreamID }
            ?? audioStreams.first { $0.isServerSelected ?? false }
            ?? audioStreams.first
        if decision.isSpatialAudio, let conversion = remuxAudioConversion,
           conversion.audioStreamID == activeAudioStreamID {
            let isLossless = ["flac", "alac"].contains(conversion.codec.lowercased())
            return PlaybackAudioDelivery(
                codec: PlaybackAudioDelivery.codecName(serverCodec: conversion.codec),
                channels: conversion.channels ?? (isLossless ? stream?.channels : nil),
                provenance: .serverDecision
            )
        }
        guard let stream else { return nil }
        return PlaybackAudioDelivery(
            codec: PlaybackAudioDelivery.codecName(serverCodec: stream.codec),
            channels: stream.channels,
            provenance: decision.isSpatialAudio ? .serverDecision : .sourceTrack
        )
    }

    func activeAudioStreamIsDolbyAtmos(in part: MediaPart) -> Bool {
        if let conversion = remuxAudioConversion, conversion.audioStreamID == activeAudioStreamID {
            return conversion.restoresDolbyAtmos
        }
        guard let stream = part.streams.first(where: {
            $0.kind == .audio && $0.id == activeAudioStreamID
        }) else {
            return false
        }
        return StreamResolver.isDolbyAtmos(stream)
    }

    /// Hands the carried-over track choice to the player exactly once.
    func consumePendingExplicitTrackSelection() -> ExplicitTrackSelection? {
        defer { pendingExplicitTrackSelection = nil }
        return pendingExplicitTrackSelection
    }

    private var currentResumePosition: TimeInterval {
        max(
            engine?.currentTime ?? 0,
            TimeInterval(lastReportedTimeMs) / 1000.0,
            playbackSource?.startPosition ?? 0
        )
    }
}

/// The audio stream a remux session has Plex convert (see
/// `PlaybackCoordinator.remuxAudioConversion`).
struct RemuxAudioConversion: Sendable, Equatable {
    let audioStreamID: String?
    var restoresDolbyAtmos = false
    /// What Plex converts it to: `eac3`, or `flac` for a lossless source.
    var codec = AudioTarget.surroundEAC3.codec
    /// The channel count Plex's decision gives it; nil when it said none.
    var channels: Int? = nil
}

/// Plex stream ids the viewer explicitly chose, carried across an engine swap
/// so the new engine opens on them instead of re-running automatic selection.
/// `subtitleStreamID == nil` means subtitles off.
struct ExplicitTrackSelection: Sendable, Equatable {
    let audioStreamID: String?
    let subtitleStreamID: String?
}

extension PlaybackCoordinator {
    /// Whether the display shows HDR, for the remux ladder's HDR gates.
    /// Screenshot mode can claim it (`-DuskScreenshotHDRDisplay 1`) so the
    /// plex-demo smoke check reaches the remux decisions on a simulator.
    static var remuxDisplaySupportsHDR: Bool {
        #if DEBUG
        if ScreenshotMode.forcesHDRDisplay { return true }
        #endif
        return AVPlayer.eligibleForHDRPlayback
    }
}
