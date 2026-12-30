import SwiftUI

struct PlayerSelectionSheet<Item: Identifiable, Footer: View>: View {
    let title: String
    /// A quiet line above the rows, e.g. what the choice currently resolves to.
    var headerText: String?
    var allowsDeselection = false
    var deselectionTitle = "Off"
    let items: [Item]
    let selectedID: Item.ID?
    let itemTitle: KeyPath<Item, String>
    let itemSubtitle: KeyPath<Item, String?>
    let onSelect: (Item?) -> Void
    let onDismiss: () -> Void
    /// Extra sections below the rows (the Audio sheet's offset control).
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        NavigationStack {
            List {
                if let headerText {
                    Section {
                        rows
                    } header: {
                        Text(headerText)
                            .textCase(nil)
                            .foregroundStyle(Color.duskTextSecondary)
                    }
                } else {
                    rows
                }

                footer()
            }
            .playerSheetPage(title: title)
            .playerSheetDoneButton(onDismiss)
        }
        .playerSheetPresentation()
    }

    @ViewBuilder
    private var rows: some View {
        if allowsDeselection {
            PlayerSelectionRow(title: deselectionTitle, isSelected: selectedID == nil) {
                onSelect(nil)
            }
        }

        ForEach(items) { item in
            PlayerSelectionRow(
                title: item[keyPath: itemTitle],
                subtitle: item[keyPath: itemSubtitle],
                isSelected: selectedID == item.id
            ) {
                onSelect(item)
            }
        }
    }
}

private struct PlayerSelectionRow: View {
    let title: String
    var subtitle: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .duskFont(tvOnly: DuskFont.TV.rowTitle)
                        .foregroundStyle(Color.duskTextPrimary)

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(DuskFont.caption(ios: .caption))
                            .foregroundStyle(Color.duskTextSecondary)
                    }
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(DuskFont.glyphSmall(ios: .caption.weight(.bold)))
                        .foregroundStyle(Color.duskTextPrimary)
                }
            }
        }
        .listRowBackground(Color.duskSurface)
        .duskSuppressTVOSButtonChrome()
    }
}

#if !os(tvOS)
/// The Quality picker: one row per resolution, with every preset and bitrate
/// one step further under Advanced.
struct PlayerQualitySheet: View {
    let menu: PlaybackQualityMenu
    let headerText: String?
    let onSelect: (PlaybackQualityPreset) -> Void
    let onDismiss: () -> Void
    @State private var path: [Page]

    private enum Page { case advanced }

    init(
        menu: PlaybackQualityMenu,
        headerText: String?,
        onSelect: @escaping (PlaybackQualityPreset) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.menu = menu
        self.headerText = headerText
        self.onSelect = onSelect
        self.onDismiss = onDismiss
        _path = State(initialValue: menu.opensAdvanced ? [.advanced] : [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(menu.options) { option in
                        PlayerSelectionRow(
                            title: option.title,
                            subtitle: option.subtitle,
                            isSelected: option.id == menu.selectedOptionID
                        ) {
                            onSelect(option.preset)
                        }
                    }

                    NavigationLink("Advanced", value: Page.advanced)
                        .foregroundStyle(Color.duskTextPrimary)
                        .listRowBackground(Color.duskSurface)
                } header: {
                    if let headerText {
                        Text(headerText)
                            .textCase(nil)
                            .foregroundStyle(Color.duskTextSecondary)
                    }
                }
            }
            .playerSheetPage(title: "Quality")
            .playerSheetDoneButton(onDismiss)
            .navigationDestination(for: Page.self) { _ in
                List(PlaybackQualityPreset.displayOrder) { preset in
                    PlayerSelectionRow(
                        title: preset.displayName,
                        subtitle: preset.detailTitle,
                        isSelected: preset == menu.selected
                    ) {
                        onSelect(preset)
                    }
                }
                .playerSheetPage(title: "Advanced")
            }
        }
        .playerSheetPresentation()
    }
}
#endif

extension PlayerSelectionSheet where Footer == EmptyView {
    init(
        title: String,
        headerText: String? = nil,
        allowsDeselection: Bool = false,
        deselectionTitle: String = "Off",
        items: [Item],
        selectedID: Item.ID?,
        itemTitle: KeyPath<Item, String>,
        itemSubtitle: KeyPath<Item, String?>,
        onSelect: @escaping (Item?) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.init(
            title: title,
            headerText: headerText,
            allowsDeselection: allowsDeselection,
            deselectionTitle: deselectionTitle,
            items: items,
            selectedID: selectedID,
            itemTitle: itemTitle,
            itemSubtitle: itemSubtitle,
            onSelect: onSelect,
            onDismiss: onDismiss,
            footer: { EmptyView() }
        )
    }
}

private extension View {
    func playerSheetPage(title: String) -> some View {
        duskScrollContentBackgroundHidden()
            .background(Color.duskBackground)
            .duskNavigationTitle(title)
            .duskNavigationBarTitleDisplayModeInline()
    }

    func playerSheetDoneButton(_ action: @escaping () -> Void) -> some View {
        toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done", action: action)
                    .duskSuppressTVOSButtonChrome()
            }
        }
    }

    func playerSheetPresentation() -> some View {
        // iPad form sheets at .medium are too short for the Audio sheet's
        // offset row; start them full height there.
        #if os(iOS)
        let detents: Set<PresentationDetent> =
            UIDevice.current.userInterfaceIdiom == .pad ? [.large] : [.medium, .large]
        #else
        let detents: Set<PresentationDetent> = [.medium]
        #endif
        return presentationDetents(detents)
            .presentationBackground(Color.duskBackground)
            .playerSheetHorizontalSystemBars()
    }

    /// iPhone Duo's cover display: a sheet over the player otherwise brings the
    /// vertical bar back, an empty ~80pt strip down one side of the picker
    /// (the player itself opts out, see `playerHorizontalSystemBars`). The
    /// sheet's own preference wins while it is up. No-op everywhere else.
    @ViewBuilder
    func playerSheetHorizontalSystemBars() -> some View {
        #if os(iOS)
        if #available(iOS 27.1, *) {
            toolbarVerticalBehavior(.disabled)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if os(iOS)
/// Manual audio sync (#67) below the Audio sheet's tracks: a native stepper
/// in 50 ms steps, the current value, and Reset. Disabled with a short reason
/// where it cannot apply (HDR on AVPlayer, AirPlay).
struct PlayerAudioOffsetSection: View {
    @Environment(PlaybackCoordinator.self) private var playback

    var body: some View {
        let availability = playback.audioOffsetAvailability
        let offset = playback.audioOffsetMilliseconds

        Section {
            Stepper(
                value: Binding(
                    get: { playback.audioOffsetMilliseconds },
                    set: { playback.setAudioOffset(milliseconds: $0) }
                ),
                in: AudioOffsetPolicy.range,
                step: AudioOffsetPolicy.stepMilliseconds
            ) {
                HStack {
                    Text("Audio Offset")
                        .foregroundStyle(Color.duskTextPrimary)
                    Spacer()
                    Text(AudioOffsetPolicy.title(for: offset))
                        .monospacedDigit()
                        .foregroundStyle(Color.duskTextSecondary)
                }
            }
            .disabled(!availability.isAvailable)
            .accessibilityValue(AudioOffsetPolicy.title(for: offset))
            .listRowBackground(Color.duskSurface)

            if offset != 0, availability.isAvailable {
                Button("Reset") {
                    playback.setAudioOffset(milliseconds: 0)
                }
                .listRowBackground(Color.duskSurface)
            }
        } footer: {
            Text(availability.unavailableReason ?? AudioOffsetPolicy.timingDescription)
                .foregroundStyle(Color.duskTextSecondary)
        }
    }
}

/// Subtitle timing offset below the Subtitles sheet's tracks: a native
/// stepper in 0.1 s steps, the current value, and Reset. Only present while a
/// subtitle the device renders is selected.
struct PlayerSubtitleDelaySection: View {
    @Environment(PlaybackCoordinator.self) private var playback
    let hasSelectedSubtitle: Bool

    var body: some View {
        if playback.canAdjustSubtitleDelay(hasSelectedSubtitle: hasSelectedSubtitle) {
            let delay = playback.subtitleDelayMilliseconds

            Section {
                Stepper(
                    value: Binding(
                        get: { playback.subtitleDelayMilliseconds },
                        set: { playback.setSubtitleDelay(milliseconds: $0) }
                    ),
                    in: SubtitleDelayPolicy.range,
                    step: SubtitleDelayPolicy.stepMilliseconds
                ) {
                    HStack {
                        Text("Subtitle Delay")
                            .foregroundStyle(Color.duskTextPrimary)
                        Spacer()
                        Text(SubtitleDelayPolicy.title(for: delay))
                            .monospacedDigit()
                            .foregroundStyle(Color.duskTextSecondary)
                    }
                }
                .accessibilityValue(SubtitleDelayPolicy.title(for: delay))
                .listRowBackground(Color.duskSurface)

                if delay != 0 {
                    Button("Reset") {
                        playback.setSubtitleDelay(milliseconds: 0)
                    }
                    .listRowBackground(Color.duskSurface)
                }
            } footer: {
                Text(SubtitleDelayPolicy.timingDescription)
                    .foregroundStyle(Color.duskTextSecondary)
            }
        }
    }
}
#endif
