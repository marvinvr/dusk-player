import SwiftUI

struct PlayerPlaybackInfoView: View {
    @Environment(\.dismiss) private var dismiss
    #if os(tvOS)
    @FocusState private var focusedTVInfoEntryID: String?
    #endif

    let debugInfo: PlaybackDebugInfo
    let state: PlaybackState
    let isBuffering: Bool
    let selectedAudioTrack: AudioTrack?
    let engineDiagnostics: [PlaybackEngineDiagnostic]
    /// Read here rather than passed by value so the row follows a variant
    /// switch while the sheet is up.
    let engine: any PlaybackEngine
    let videoEnhancementStatus: VideoEnhancementStatus

    var body: some View {
        #if os(tvOS)
        tvOSBody
        #else
        iOSBody
        #endif
    }

    private var iOSBody: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(infoEntries) { entry in
                        playbackInfoRow(entry)
                    }
                } header: {
                    Text(debugInfo.title)
                        .foregroundStyle(Color.duskTextSecondary)
                }
            }
            .duskScrollContentBackgroundHidden()
            .background(Color.duskBackground)
            .duskNavigationTitle("Playback Info")
            .duskNavigationBarTitleDisplayModeInline()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .duskSuppressTVOSButtonChrome()
                }
            }
        }
        .presentationBackground(Color.duskBackground)
    }

    #if os(tvOS)
    private var tvOSBody: some View {
        let entries = infoEntries

        return ZStack {
            Color.duskBackground
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Playback Info")
                        .font(DuskFont.TV.pageTitle)
                        .foregroundStyle(Color.duskTextPrimary)

                    Text(debugInfo.title)
                        .font(DuskFont.TV.body)
                        .foregroundStyle(Color.duskTextSecondary)
                        .lineLimit(2)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(entries) { entry in
                                tvOSPlaybackInfoRow(
                                    entry,
                                    isFocused: focusedTVInfoEntryID == entry.id
                                )
                                .id(entry.id)
                                .focusable(true)
                                .focused($focusedTVInfoEntryID, equals: entry.id)
                            }
                        }
                        .padding(28)
                    }
                    .scrollIndicators(.visible)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .strokeBorder(.white.opacity(0.08), lineWidth: 1)
                    }
                    .onAppear {
                        focusedTVInfoEntryID = entries.first?.id
                    }
                    .onChange(of: focusedTVInfoEntryID) { _, entryID in
                        guard let entryID else { return }
                        withAnimation(.easeInOut(duration: 0.18)) {
                            proxy.scrollTo(entryID, anchor: .center)
                        }
                    }
                }
            }
            .padding(.horizontal, 96)
            .padding(.vertical, 64)
        }
        .onExitCommand {
            dismiss()
        }
    }

    private func tvOSPlaybackInfoRow(_ entry: PlaybackInfoEntry, isFocused: Bool) -> some View {
        HStack(alignment: .top, spacing: 28) {
            Text(entry.label.uppercased())
                .font(DuskFont.TV.groupHeader)
                .foregroundStyle(Color.duskTextSecondary)
                .frame(width: 230, alignment: .leading)

            Text(entry.value)
                .font(DuskFont.TV.rowValue.monospaced())
                .foregroundStyle(Color.duskTextPrimary)
                .lineLimit(Self.extendedLineLabels.contains(entry.label) ? 5 : 2)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .background(
            isFocused ? Color.duskSurface.opacity(0.96) : Color.duskSurface.opacity(0.76),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isFocused ? .white.opacity(0.35) : .white.opacity(0.04),
                    lineWidth: 1
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    #endif

    private var infoEntries: [PlaybackInfoEntry] {
        var entries = [
            PlaybackInfoEntry(
                label: "Playing",
                value: debugInfo.currentVideoQuality(live: engine.currentVideoQuality).summary ?? "Unknown"
            ),
            PlaybackInfoEntry(label: "Engine", value: debugInfo.engineLabel),
            PlaybackInfoEntry(label: "Mode", value: debugInfo.decisionLabel),
            PlaybackInfoEntry(label: "Attempt", value: debugInfo.attemptLabel),
            PlaybackInfoEntry(label: "Resolver", value: debugInfo.resolverLabel),
            PlaybackInfoEntry(label: "Transcode", value: debugInfo.transcodeLabel),
            PlaybackInfoEntry(label: "Container", value: debugInfo.containerLabel),
            PlaybackInfoEntry(label: "Source Bitrate", value: debugInfo.bitrateLabel),
            PlaybackInfoEntry(label: "Source Video", value: debugInfo.videoLabel),
            PlaybackInfoEntry(label: "Source Audio", value: debugInfo.audioLabel),
            PlaybackInfoEntry(label: "Delivered Audio", value: debugInfo.deliveredAudioLabel(live: engine.currentAudioDelivery)),
            PlaybackInfoEntry(label: "Selected Audio", value: selectedAudioTrackLabel),
            PlaybackInfoEntry(label: "Source Resolution", value: debugInfo.resolutionLabel),
            PlaybackInfoEntry(label: "Enhancement", value: videoEnhancementStatus.stateLabel),
        ]

        // The session's route, read the same way for both engines
        // (`AudioSessionOutputReading`); VLCKit also lists its own policy
        // further down (Audio Route, Output Channels).
        if let output = engine.currentAudioDelivery?.outputSummary {
            entries.append(PlaybackInfoEntry(label: "Audio Output", value: output))
        }

        let enhancementDetail = videoEnhancementStatus.detailLabel
        if !enhancementDetail.isEmpty {
            entries.append(PlaybackInfoEntry(label: "Enhancement Detail", value: enhancementDetail))
        }

        #if os(tvOS)
        // Reports both the mode Dusk asked for and the reason it could not ask,
        // so "Match Content is off in tvOS Settings" is self-diagnosing.
        entries.append(PlaybackInfoEntry(label: "Display Mode", value: DisplayModeMatcher.statusLabel))
        #endif

        entries += [
            PlaybackInfoEntry(label: "File", value: debugInfo.fileSizeLabel),
            PlaybackInfoEntry(label: "Subtitles", value: debugInfo.subtitleLabel),
            PlaybackInfoEntry(label: "State", value: stateLabel),
            PlaybackInfoEntry(label: "URL", value: debugInfo.urlLabel),
        ]

        return entries + engineDiagnostics.map {
            PlaybackInfoEntry(label: $0.label, value: $0.value)
        }
    }

    private var selectedAudioTrackLabel: String {
        guard let selectedAudioTrack else { return "Unknown" }

        var details: [String] = [selectedAudioTrack.compactDisplayTitle]
        if let codec = selectedAudioTrack.codec, !codec.isEmpty {
            details.append(codec.uppercased())
        }
        if let channels = selectedAudioTrack.channels {
            details.append("\(channels)ch")
        }
        if let layout = selectedAudioTrack.channelLayout, !layout.isEmpty {
            details.append(layout)
        }

        return details.joined(separator: " / ")
    }

    private var stateLabel: String {
        let stateText: String
        switch state {
        case .idle:
            stateText = "Idle"
        case .loading:
            stateText = "Loading"
        case .playing:
            stateText = "Playing"
        case .paused:
            stateText = "Paused"
        case .stopped:
            stateText = "Stopped"
        case .error:
            stateText = "Error"
        }

        return isBuffering ? "\(stateText) / Buffering" : stateText
    }

    private func playbackInfoRow(_ entry: PlaybackInfoEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.label.uppercased())
                .font(DuskFont.badge(ios: .caption2.weight(.semibold)))
                .foregroundStyle(Color.duskTextSecondary)

            Text(entry.value)
                .font(DuskFont.caption(ios: .caption).monospaced())
                .foregroundStyle(Color.duskTextPrimary)
                .lineLimit(Self.extendedLineLabels.contains(entry.label) ? 4 : 2)
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.duskSurface)
    }

    private static let extendedLineLabels: Set<String> = [
        "Playing",
        "URL",
        "Resolver",
        "Enhancement Detail",
        "Audio Route",
        "Selected Audio",
        "VLC Audio Track",
        "VLC Audio Output",
    ]
}

struct PlayerPlaybackInfoUnavailableView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        #if os(tvOS)
        tvOSBody
        #else
        iOSBody
        #endif
    }

    private var iOSBody: some View {
        NavigationStack {
            ContentUnavailableView(
                "Playback Info Unavailable",
                systemImage: "info.circle",
                description: Text("No playback statistics are available for this session.")
            )
            .foregroundStyle(Color.duskTextSecondary)
            .background(Color.duskBackground)
            .duskNavigationTitle("Playback Info")
            .duskNavigationBarTitleDisplayModeInline()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .duskSuppressTVOSButtonChrome()
                }
            }
        }
        .presentationBackground(Color.duskBackground)
    }

    #if os(tvOS)
    private var tvOSBody: some View {
        ZStack {
            Color.duskBackground
                .ignoresSafeArea()

            VStack(spacing: 18) {
                Image(systemName: "info.circle")
                    .font(DuskFont.TV.glyphLarge)
                    .foregroundStyle(Color.duskTextSecondary)

                Text("Playback Info Unavailable")
                    .font(DuskFont.TV.sectionHeader)
                    .foregroundStyle(Color.duskTextPrimary)

                Text("No playback statistics are available for this session.")
                    .font(DuskFont.TV.body)
                    .foregroundStyle(Color.duskTextSecondary)
                    .multilineTextAlignment(.center)

            }
            .padding(42)
            .frame(width: 620)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(.white.opacity(0.08), lineWidth: 1)
            }
        }
        .onExitCommand {
            dismiss()
        }
    }
    #endif
}

private struct PlaybackInfoEntry: Identifiable {
    let label: String
    let value: String

    var id: String { label }
}
