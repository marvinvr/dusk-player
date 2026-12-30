#if os(tvOS)
import SwiftUI

/// The settings sheet that replaced the old three-level gear menu.
///
/// This is the **only** part of the tvOS player that uses SwiftUI focus. While
/// it is up, `PlayerTVRemoteInputBridge` resigns capture (see
/// `PlayerSessionView.isTVRemoteCaptureEnabled`), so the focus engine owns the
/// remote outright and there is no first-responder fight. Menu closes it and
/// hands the remote back.
struct PlayerTVInfoPanel: View {
    @Environment(PlaybackCoordinator.self) private var playback

    let viewModel: PlayerViewModel
    let controller: PlayerTVHUDController
    let context: PlayerControlsContext
    let tabs: [PlayerTVPanelTab]
    let onClose: () -> Void

    @FocusState private var focusedRow: String?
    /// The Quality tab shows every preset instead of the basic list.
    @State private var showsAdvancedQuality = false

    var body: some View {
        VStack(spacing: 0) {
            tabStrip

            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 1)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: PlayerTVHUDLayout.panelRowSpacing) {
                    rows
                }
                .padding(.horizontal, PlayerTVHUDLayout.panelHorizontalPadding)
                .padding(.vertical, 24)
            }
            .focusSection()
        }
        .background {
            RoundedRectangle(cornerRadius: PlayerTVHUDLayout.panelCornerRadius, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: PlayerTVHUDLayout.panelCornerRadius, style: .continuous)
                        .fill(Color.black.opacity(0.18))
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: PlayerTVHUDLayout.panelCornerRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.10), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: PlayerTVHUDLayout.panelCornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 32, y: 12)
        .onExitCommand {
            // Back from an Advanced quality row returns to the basic list.
            if showsAdvancedQuality, focusedRow?.hasPrefix(Self.advancedQualityRowPrefix) == true {
                showAdvancedQuality(false, focusing: Self.advancedQualityRowID)
            } else {
                onClose()
            }
        }
        .onChange(of: controller.panelTab, initial: true) {
            showsAdvancedQuality = context.qualityMenu?.opensAdvanced == true
        }
        .onAppear {
            // The panel's first focusable view does not exist yet on the pass
            // that mounts it; yielding once lets the focus engine see it.
            Task { @MainActor in
                await Task.yield()
                focusedRow = Self.tabRowID(controller.panelTab)
            }
        }
        .onChange(of: focusedRow) { oldValue, newValue in
            guard let newValue, let tab = Self.tab(forRowID: newValue) else { return }
            guard controller.panelTab != tab else { return }
            // Up from a full-width row lands on whichever tab is geometrically
            // nearest (usually one in the middle). Coming up out of the rows
            // must return to the tab whose rows they are; only Left/Right
            // inside the strip switches tabs.
            if let oldValue, Self.tab(forRowID: oldValue) == nil {
                focusedRow = Self.tabRowID(controller.panelTab)
                return
            }
            controller.panelTab = tab
        }
    }

    // MARK: - Tabs

    private var tabStrip: some View {
        HStack(spacing: 12) {
            ForEach(tabs) { tab in
                Button {
                    controller.panelTab = tab
                } label: {
                    Label(tab.title, systemImage: tab.systemImage)
                        .font(DuskFont.TV.rowValue)
                        .labelStyle(.titleAndIcon)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .foregroundStyle(tabForeground(for: tab))
                        .background {
                            Capsule()
                                .fill(tabBackground(for: tab))
                        }
                }
                .duskSuppressTVOSButtonChrome()
                .focusEffectDisabled()
                .focused($focusedRow, equals: Self.tabRowID(tab))
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, PlayerTVHUDLayout.panelHorizontalPadding)
        .padding(.vertical, 22)
        .focusSection()
    }

    /// Focus is the tvOS white platter with dark text, readable over any
    /// frame; the selected tab keeps a dark fill, the others plain labels
    /// bright enough to read over bright video.
    private func tabForeground(for tab: PlayerTVPanelTab) -> Color {
        if focusedRow == Self.tabRowID(tab) { return Self.focusedForeground }
        return controller.panelTab == tab ? .white : .white.opacity(0.78)
    }

    private func tabBackground(for tab: PlayerTVPanelTab) -> Color {
        if focusedRow == Self.tabRowID(tab) { return Self.focusedFill }
        return controller.panelTab == tab ? Color.duskSurface.opacity(0.7) : .white.opacity(0.06)
    }

    private static let focusedFill = Color.white
    private static let focusedForeground = Color.black
    private static let focusedSecondaryForeground = Color.black.opacity(0.6)

    private static func tabRowID(_ tab: PlayerTVPanelTab) -> String {
        "tab.\(tab.rawValue)"
    }

    private static func tab(forRowID id: String) -> PlayerTVPanelTab? {
        guard id.hasPrefix("tab.") else { return nil }
        return PlayerTVPanelTab(rawValue: String(id.dropFirst(4)))
    }

    // MARK: - Rows

    @ViewBuilder
    private var rows: some View {
        switch controller.panelTab {
        case .info:
            infoRows
        case .chapters:
            chapterRows
        case .audio:
            audioRows
        case .subtitles:
            subtitleRows
        case .quality:
            qualityRows
        case .channel:
            channelRows
        case .speed:
            speedRows
        }
    }

    @ViewBuilder
    private var infoRows: some View {
        if let header = context.mediaHeader {
            Text(header.title)
                .font(DuskFont.TV.sectionHeader)
                .foregroundStyle(Color.duskTextPrimary)

            if let secondaryTitle = header.secondaryTitle {
                Text(secondaryTitle)
                    .font(DuskFont.TV.rowValue)
                    .foregroundStyle(Color.duskTextSecondary)
            }
        }

        if let summary = context.summary, !summary.isEmpty {
            Text(summary)
                .font(DuskFont.TV.body)
                .foregroundStyle(Color.duskTextPrimary.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .spoilerRevealable(context.blursSummary, text: summary)
                .padding(.bottom, 8)
        }

        ForEach(infoEntries) { entry in
            HStack(alignment: .top, spacing: 24) {
                Text(entry.label.uppercased())
                    .font(DuskFont.TV.groupHeader)
                    .foregroundStyle(Color.duskTextSecondary)
                    .frame(width: 220, alignment: .leading)

                Text(entry.value)
                    .font(DuskFont.TV.rowValue)
                    .foregroundStyle(Color.duskTextPrimary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 4)
        }

        if context.hasPlaybackInfo {
            panelRow(
                id: "info.more",
                title: "More…",
                subtitle: "Full playback diagnostics",
                systemImage: "info.circle"
            ) {
                // The panel stays open under the cover, so Back from Playback
                // Info returns to the Info tab instead of bare video.
                viewModel.showPlaybackInfo = true
            }
        }
    }

    /// Reads the engine's observed quality, so the panel follows a variant
    /// switch while it is open.
    private var currentQualitySummary: String? {
        let live = viewModel.engine.currentVideoQuality
        return (playback.debugInfo?.currentVideoQuality(live: live) ?? live)?.summary
    }

    private struct InfoEntry: Identifiable {
        let label: String
        let value: String
        var id: String { label }
    }

    private var infoEntries: [InfoEntry] {
        var entries: [InfoEntry] = []
        if let debugInfo = playback.debugInfo {
            entries.append(InfoEntry(label: "Engine", value: debugInfo.engineLabel))
            entries.append(InfoEntry(label: "Mode", value: debugInfo.decisionLabel))
        }
        if let currentQualitySummary {
            entries.append(InfoEntry(label: "Quality", value: currentQualitySummary))
        }
        if let debugInfo = playback.debugInfo {
            // What plays, not the source track: a remux converts DTS-HD MA
            // to ALAC/FLAC/E-AC-3, and "DTS 6ch" read as if DTS arrived.
            // A fallback (stream header / server decision) already says
            // where it came from; the source bracket would be noise.
            let delivery = viewModel.engine.currentAudioDelivery
            let value: String = if let summary = delivery?.summary {
                delivery?.provenance == .track ? "\(summary) (source \(debugInfo.audioLabel))" : summary
            } else {
                debugInfo.audioLabel
            }
            entries.append(InfoEntry(label: "Audio", value: value))
        }
        entries.append(InfoEntry(label: "Subtitles", value: context.subtitleControlTitle))
        return entries
    }

    @ViewBuilder
    private var chapterRows: some View {
        ForEach(viewModel.chapterMarkers) { marker in
            let start = TimeInterval(marker.startTimeOffset) / 1000
            panelRow(
                id: "chapter.\(marker.id)",
                title: marker.isIntro ? "Intro" : "Credits",
                subtitle: PlayerTVTimeFormatter.string(start),
                systemImage: marker.isIntro ? "chevron.forward.2" : "forward.end.fill"
            ) {
                viewModel.seek(to: start, revealControls: false)
                onClose()
            }
        }
    }

    @ViewBuilder
    private var audioRows: some View {
        if viewModel.audioTracks.isEmpty {
            emptyRow("No Audio Tracks")
        } else {
            ForEach(viewModel.audioTracks) { track in
                panelRow(
                    id: "audio.\(track.id)",
                    title: track.compactDisplayTitle,
                    subtitle: track.detailDisplayTitle,
                    isSelected: viewModel.selectedAudioTrackID == track.id
                ) {
                    viewModel.selectAudio(track)
                }
            }
        }

        audioOffsetRows
    }

    /// Manual audio sync (#67): −/+ in 50 ms steps and Reset. Dimmed with a
    /// short reason where it cannot apply (HDR on AVPlayer, AirPlay).
    @ViewBuilder
    private var audioOffsetRows: some View {
        let availability = playback.audioOffsetAvailability
        let offset = playback.audioOffsetMilliseconds
        let step = AudioOffsetPolicy.stepMilliseconds

        sectionHeader("Audio Offset")

        HStack(spacing: 16) {
            compactPanelButton(
                id: "audioOffset.earlier",
                systemImage: "minus",
                accessibilityLabel: "Audio Earlier",
                isDisabled: !availability.isAvailable || offset <= AudioOffsetPolicy.range.lowerBound
            ) {
                playback.setAudioOffset(milliseconds: offset - step)
            }

            Text(AudioOffsetPolicy.title(for: offset))
                .font(DuskFont.TV.rowTitle)
                .monospacedDigit()
                .foregroundStyle(availability.isAvailable ? Color.duskTextPrimary : Color.duskTextSecondary)
                .frame(minWidth: 170)

            compactPanelButton(
                id: "audioOffset.later",
                systemImage: "plus",
                accessibilityLabel: "Audio Later",
                isDisabled: !availability.isAvailable || offset >= AudioOffsetPolicy.range.upperBound
            ) {
                playback.setAudioOffset(milliseconds: offset + step)
            }

            if offset != 0 {
                compactPanelButton(
                    id: "audioOffset.reset",
                    title: "Reset",
                    isDisabled: !availability.isAvailable
                ) {
                    playback.setAudioOffset(milliseconds: 0)
                }
            }

            Spacer(minLength: 0)
        }
        .focusSection()

        Text(availability.unavailableReason ?? AudioOffsetPolicy.timingDescription)
            .font(DuskFont.TV.caption)
            .foregroundStyle(Color.duskTextSecondary)
            .padding(.top, 2)
    }

    @ViewBuilder
    private var subtitleRows: some View {
        if viewModel.subtitleTracks.isEmpty {
            emptyRow("No Subtitles")
        } else {
            panelRow(
                id: "subtitle.off",
                title: "Off",
                isSelected: viewModel.selectedSubtitleTrack == nil
            ) {
                viewModel.selectSubtitle(nil)
            }

            ForEach(viewModel.subtitleTracks) { track in
                panelRow(
                    id: "subtitle.\(track.id)",
                    title: track.displayTitle,
                    subtitle: track.pickerDetailTitle,
                    isSelected: viewModel.selectedSubtitleTrackID == track.id
                ) {
                    viewModel.selectSubtitle(track)
                }
            }
        }

        subtitleDelayRows

        if canResizeSubtitles {
            sectionHeader("Size")

            ForEach(SubtitleFontSize.allCases) { size in
                panelRow(
                    id: "subtitleSize.\(size.id)",
                    title: size.displayName,
                    subtitle: size.detailTitle,
                    isSelected: viewModel.subtitleFontSize == size
                ) {
                    viewModel.selectSubtitleFontSize(size)
                }
            }
        }

        if context.canDownloadSubtitles {
            panelRow(
                id: "subtitle.download",
                title: "Download Subtitles",
                systemImage: "arrow.down.circle"
            ) {
                onClose()
                viewModel.showSubtitleSearch = true
            }
        }
    }

    /// Subtitle timing offset: −/+ in 0.1 s steps and Reset, the same shape
    /// as the audio offset. Only present while a subtitle the device renders
    /// is selected (not burned in, not AirPlay).
    @ViewBuilder
    private var subtitleDelayRows: some View {
        if playback.canAdjustSubtitleDelay(hasSelectedSubtitle: viewModel.selectedSubtitleTrack != nil) {
            let delay = playback.subtitleDelayMilliseconds

            sectionHeader("Subtitle Delay")

            HStack(spacing: 16) {
                compactPanelButton(
                    id: "subtitleDelay.earlier",
                    systemImage: "minus",
                    accessibilityLabel: "Subtitles Earlier",
                    isDisabled: delay <= SubtitleDelayPolicy.range.lowerBound
                ) {
                    playback.stepSubtitleDelay(by: -1)
                }

                Text(SubtitleDelayPolicy.title(for: delay))
                    .font(DuskFont.TV.rowTitle)
                    .monospacedDigit()
                    .foregroundStyle(Color.duskTextPrimary)
                    .frame(minWidth: 170)

                compactPanelButton(
                    id: "subtitleDelay.later",
                    systemImage: "plus",
                    accessibilityLabel: "Subtitles Later",
                    isDisabled: delay >= SubtitleDelayPolicy.range.upperBound
                ) {
                    playback.stepSubtitleDelay(by: 1)
                }

                if delay != 0 {
                    compactPanelButton(id: "subtitleDelay.reset", title: "Reset") {
                        playback.setSubtitleDelay(milliseconds: 0)
                    }
                }

                Spacer(minLength: 0)
            }
            .focusSection()

            Text(SubtitleDelayPolicy.timingDescription)
                .font(DuskFont.TV.caption)
                .foregroundStyle(Color.duskTextSecondary)
                .padding(.top, 2)
        }
    }

    /// Subtitle size only means something for locally rendered subtitles.
    /// AirPlay sessions get theirs burned in by the Plex transcoder.
    private var canResizeSubtitles: Bool {
        !viewModel.subtitleTracks.isEmpty && !viewModel.usesServerTrackSelection
    }

    @ViewBuilder
    private var qualityRows: some View {
        if let currentQualitySummary {
            HStack(alignment: .top, spacing: 24) {
                Text("PLAYING")
                    .font(DuskFont.TV.groupHeader)
                    .foregroundStyle(Color.duskTextSecondary)

                Text(currentQualitySummary)
                    .font(DuskFont.TV.rowValue)
                    .foregroundStyle(Color.duskTextPrimary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 4)
        }

        if !context.canSelectQuality {
            emptyRow(context.qualityControlTitle)
        } else if let menu = context.qualityMenu {
            // One eager stack: moving focus between the two lists needs the
            // target row to exist, which a lazy row off screen does not.
            VStack(alignment: .leading, spacing: PlayerTVHUDLayout.panelRowSpacing) {
                if showsAdvancedQuality {
                    ForEach(PlaybackQualityPreset.displayOrder) { preset in
                        qualityRow(
                            preset,
                            id: Self.advancedQualityRowPrefix + preset.id,
                            title: preset.displayName,
                            subtitle: preset.detailTitle,
                            isSelected: preset == menu.selected
                        )
                    }
                } else {
                    ForEach(menu.options) { option in
                        qualityRow(
                            option.preset,
                            id: "quality.\(option.id)",
                            title: option.title,
                            subtitle: option.subtitle,
                            isSelected: option.id == menu.selectedOptionID
                        )
                    }
                    panelRow(id: Self.advancedQualityRowID, title: "Advanced", isDisabled: context.isChangingQuality) {
                        showAdvancedQuality(true, focusing: Self.advancedQualityRowPrefix + menu.selected.id)
                    }
                }
            }
        }
    }

    private static let advancedQualityRowID = "quality.advanced"
    private static let advancedQualityRowPrefix = "qualityAdvanced."

    private func qualityRow(
        _ preset: PlaybackQualityPreset,
        id: String,
        title: String,
        subtitle: String?,
        isSelected: Bool
    ) -> some View {
        panelRow(
            id: id, title: title, subtitle: subtitle, isSelected: isSelected, isDisabled: context.isChangingQuality
        ) {
            guard context.qualityMenu?.selected != preset else { return }
            onClose()
            Task {
                await playback.switchQuality(to: preset)
            }
        }
    }

    private func showAdvancedQuality(_ isAdvanced: Bool, focusing rowID: String) {
        showsAdvancedQuality = isAdvanced
        Task { @MainActor in
            await Task.yield()
            focusedRow = rowID
        }
    }

    @ViewBuilder
    private var channelRows: some View {
        if let live = context.liveTVContext {
            ForEach(live.lineup.channels) { channel in
                panelRow(
                    id: "channel.\(channel.id)",
                    title: [channel.displayNumber, channel.displayTitle]
                        .compactMap { $0 }
                        .joined(separator: " · "),
                    isSelected: channel.id == live.channel.id
                ) {
                    guard channel.id != live.channel.id else { return }
                    onClose()
                    let program = live.lineup.guide(for: channel)?.currentProgram()
                    Task {
                        await playback.playLiveTV(
                            channel: channel,
                            program: program,
                            lineup: live.lineup
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var speedRows: some View {
        if context.speedControl == .available {
            ForEach(PlayerViewModel.playbackSpeedOptions, id: \.self) { rate in
                panelRow(
                    id: "speed.\(rate)",
                    title: PlayerViewModel.playbackSpeedTitle(rate),
                    isSelected: abs(viewModel.playbackRate - rate) < 0.001
                ) {
                    viewModel.setPlaybackRate(rate)
                }
            }
        } else {
            emptyRow(PlayerSpeedControlAvailability.unavailableMessage)
        }
    }

    // MARK: - Building blocks

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(DuskFont.TV.groupHeader)
            .foregroundStyle(Color.duskTextSecondary)
            .padding(.top, 18)
            .padding(.bottom, 2)
    }

    private func emptyRow(_ title: String) -> some View {
        Text(title)
            .font(DuskFont.TV.rowValue)
            .foregroundStyle(Color.duskTextSecondary)
            .padding(.vertical, 12)
    }

    /// The − and + glyphs are shorter than the Reset label, so a button sized
    /// to its symbol sits at a different height. A symbol button is laid out
    /// as that label (one line, then squeezed to the glyph width) with the
    /// symbol drawn on top, so the three controls share one height.
    @ViewBuilder
    private func compactPanelButtonLabel(title: String?, systemImage: String?) -> some View {
        if let systemImage {
            Text("Reset")
                .font(DuskFont.TV.rowTitle)
                .lineLimit(1)
                .fixedSize()
                .opacity(0)
                .accessibilityHidden(true)
                .frame(width: 34)
                .overlay {
                    Image(systemName: systemImage)
                        .font(DuskFont.TV.glyphSmall.weight(.semibold))
                }
        } else if let title {
            Text(title)
                .font(DuskFont.TV.rowTitle)
                .lineLimit(1)
        }
    }

    private func compactPanelButton(
        id: String,
        title: String? = nil,
        systemImage: String? = nil,
        accessibilityLabel: String? = nil,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = focusedRow == id

        return Button(action: action) {
            compactPanelButtonLabel(title: title, systemImage: systemImage)
                .foregroundStyle(isFocused ? Self.focusedForeground : Color.duskTextPrimary)
                .padding(.horizontal, 26)
                .padding(.vertical, 16)
                .background(
                    isFocused ? Self.focusedFill : Color.duskSurface.opacity(0.55),
                    in: RoundedRectangle(cornerRadius: PlayerTVHUDLayout.panelRowCornerRadius, style: .continuous)
                )
                .opacity(isDisabled ? 0.5 : 1)
        }
        .duskSuppressTVOSButtonChrome()
        .focusEffectDisabled()
        .focused($focusedRow, equals: id)
        .disabled(isDisabled)
        .accessibilityLabel(accessibilityLabel ?? title ?? "")
    }

    private func panelRow(
        id: String,
        title: String,
        subtitle: String? = nil,
        systemImage: String? = nil,
        isSelected: Bool = false,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = focusedRow == id

        return Button(action: action) {
            HStack(alignment: .center, spacing: 18) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(DuskFont.TV.glyphSmall)
                        .foregroundStyle(isFocused ? Self.focusedSecondaryForeground : Color.duskTextSecondary)
                        .frame(width: 34)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(DuskFont.TV.rowTitle)
                        .foregroundStyle(isFocused ? Self.focusedForeground : Color.duskTextPrimary)
                        .lineLimit(1)

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(DuskFont.TV.caption)
                            .foregroundStyle(isFocused ? Self.focusedSecondaryForeground : Color.duskTextSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 20)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(DuskFont.TV.glyphSmall.weight(.bold))
                        .foregroundStyle(isFocused ? Self.focusedForeground : Color.duskTextPrimary)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isFocused ? Self.focusedFill : Color.duskSurface.opacity(0.55),
                in: RoundedRectangle(cornerRadius: PlayerTVHUDLayout.panelRowCornerRadius, style: .continuous)
            )
            .opacity(isDisabled ? 0.5 : 1)
        }
        .duskSuppressTVOSButtonChrome()
        .focusEffectDisabled()
        .focused($focusedRow, equals: id)
        .disabled(isDisabled)
    }
}
#endif
