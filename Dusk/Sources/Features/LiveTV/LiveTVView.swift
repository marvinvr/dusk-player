import SwiftUI

struct LiveTVView: View {
    let viewModel: LiveTVViewModel
    @Binding var path: NavigationPath

    var body: some View {
        NavigationStack(path: $path) {
            LiveTVRootContent(viewModel: viewModel)
                .duskAppNavigationDestinations()
        }
    }
}

struct LiveTVRootContent: View {
    @Environment(MediaService.self) private var media
    @Environment(PlaybackCoordinator.self) private var playback
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif
    let viewModel: LiveTVViewModel
    @State private var selectedProgram: LiveProgram?
    /// Set by the program details' Watch Live and started once the details
    /// are gone (`onDismiss`). Presenting the player while they were still
    /// dismissing dropped the presentation on tvOS, so nothing ever played
    /// (issue #17).
    @State private var pendingPlay: PendingLivePlay?
    /// A past IPTV programme watched part of the way: asks whether to
    /// resume it or start over, like Plex's Resume / Play from Start.
    @State private var resumeOffer: IPTVResumeOffer?
    #if os(tvOS)
    /// One per guide section, so each source scrolls on its own.
    @State private var tvCursors: [String: LiveTVGuideCursor] = [:]
    #else
    @State private var gridJump = LiveTVGuideJump()
    #endif

    private struct PendingLivePlay {
        let channel: LiveChannel
        let program: LiveProgram
        let lineup: LiveTVLineup
        /// A past programme played back (catch-up or a recording), not the
        /// channel live.
        let isReplay: Bool
    }

    private struct IPTVResumeOffer {
        let channel: LiveChannel
        let program: LiveProgram
        let position: TimeInterval
    }

    var body: some View {
        ZStack {
            Color.duskBackground.ignoresSafeArea()

            if viewModel.hasGuide {
                guide()
            } else if viewModel.isLoadingAny {
                FeatureLoadingView()
            } else if !viewModel.isAvailable, viewModel.error == nil {
                FeatureEmptyStateView(
                    systemImage: "dot.radiowaves.left.and.right",
                    title: Self.unavailableTitle,
                    message: Self.unavailableMessage(product: media.accountProducts.sole)
                )
            } else if let error = viewModel.guideError {
                FeatureErrorView(
                    message: error,
                    title: "Couldn’t Load Channels",
                    secondaryAction: liveTVSettingsAction
                ) {
                    Task { await viewModel.load(force: true) }
                }
            }
        }
        .duskNavigationTitle("Live TV")
        .duskNavigationBarTitleDisplayModeLarge()
        // Reruns whenever the tab comes back, so a returning viewer gets a
        // current guide, then keeps it current while it stays open. Also
        // reruns when a DVR turns up after the tab opened on IPTV alone.
        .task(id: viewModel.provider?.id) {
            await viewModel.load()
            await viewModel.keepFresh()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await viewModel.load() }
            }
        }
        .refreshable {
            await viewModel.load(force: true)
        }
        .duskPopUp(item: $selectedProgram, onDismiss: playPending) { program in
            let match = channelAndLineup(for: program)
            let isReplay = match.map { viewModel.canReplay(program, on: $0.channel) } ?? false
            LiveTVProgramDetails(
                program: program,
                channel: match?.channel,
                canPlay: program.isAiring() || isReplay,
                isReplay: isReplay,
                play: {
                    if let match {
                        pendingPlay = PendingLivePlay(
                            channel: match.channel, program: program, lineup: match.lineup, isReplay: isReplay
                        )
                    }
                    selectedProgram = nil
                }
            )
            #if !os(tvOS)
            // Half height: the guide it came from stays in view.
            .presentationDetents([.medium, .large])
            #endif
            #if os(macOS)
            .macUISheetSize(minHeight: 320, idealHeight: 460)
            #endif
        }
        .confirmationDialog(
            resumeOffer?.program.primaryDisplayTitle ?? "",
            isPresented: Binding(
                get: { resumeOffer != nil },
                set: { if !$0 { resumeOffer = nil } }
            ),
            titleVisibility: .visible,
            presenting: resumeOffer
        ) { offer in
            Button(Self.resumeTitle(offer.position)) {
                Task {
                    await playback.playIPTVCatchUp(
                        channel: offer.channel, program: offer.program, startPosition: offer.position
                    )
                }
            }
            Button("Play from Start") {
                Task { await playback.playIPTVCatchUp(channel: offer.channel, program: offer.program) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// "Resume from 12:34" (1:02:03 past an hour): Plex's minutes-only
    /// label would read "0m" for a point under a minute in.
    private static func resumeTitle(_ position: TimeInterval) -> String {
        let pattern: Duration.TimeFormatStyle.Pattern = position >= 3600 ? .hourMinuteSecond : .minuteSecond
        return "Resume from \(Duration.seconds(Int(position)).formatted(.time(pattern: pattern)))"
    }

    /// Mac: "Open Live TV Settings…" next to Try Again when an IPTV source
    /// is involved, opening Settings on its Libraries tab (IPTV Sources).
    private var liveTVSettingsAction: FeatureStateAction? {
        #if os(macOS)
        guard viewModel.hasIPTVSources else { return nil }
        return FeatureStateAction(title: "Open Live TV Settings…") {
            MacSettingsView.open(.libraries, using: openSettings)
        }
        #else
        nil
        #endif
    }

    /// One product: "this Plex server", as before. Several: any of them.
    static func unavailableMessage(product: String?) -> String {
        let server = product.map { "this \($0) server" } ?? "one of your servers"
        return "Set up a tuner and program guide on \(server), or add an IPTV source in Settings, to watch live channels."
    }

    private static var unavailableTitle: String {
        #if os(macOS)
        "Live TV Isn’t Available"
        #else
        "Live TV isn’t available"
        #endif
    }

    private func playPending() {
        guard let pending = pendingPlay else { return }
        pendingPlay = nil
        if pending.isReplay {
            replay(pending.program, channel: pending.channel)
        } else {
            play(channel: pending.channel, program: pending.program, lineup: pending.lineup)
        }
    }

    /// The grid: channels down the side, programmes as blocks as wide as their
    /// airtime. Plex and every IPTV source feed the same `LiveTVLineup`
    /// model, so each is just another section, with its own time axis.
    private func guide() -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            GeometryReader { proxy in
                #if os(tvOS)
                let metrics = LiveTVGuideMetrics.tv
                #else
                let metrics = LiveTVGuideMetrics.forWidth(proxy.size.width)
                #endif
                let sections = guideSections(metrics: metrics, now: context.date)
                #if os(tvOS)
                LiveTVGuideTVGrid(
                    width: proxy.size.width,
                    sections: sections,
                    now: context.date,
                    imageURL: viewModel.imageURL(for:),
                    cursors: $tvCursors,
                    select: select,
                    showDetails: { selectedProgram = $0 },
                    jumpToNow: jumpToNow,
                    corner: { section, cursor in dayMenu(section: section, cursor: cursor) }
                )
                #else
                LiveTVGuideGrid(
                    width: proxy.size.width,
                    sections: sections,
                    now: context.date,
                    metrics: metrics,
                    imageURL: viewModel.imageURL(for:),
                    jump: gridJump,
                    select: select,
                    showDetails: { selectedProgram = $0 },
                    playChannel: { channel, lineup in play(channel: channel, program: nil, lineup: lineup) }
                )
                #endif
            }
        }
        #if !os(tvOS)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Now") { jumpToNow() }
                dayMenu
            }
        }
        #endif
    }

    /// The Plex lineup, then each IPTV source after it, headed by the name it
    /// was given in Settings. Each has its whole guide on one axis.
    /// A DVR with several tuner devices gets one Plex section per device,
    /// headed by the device's name, the same way IPTV sources are split.
    private func guideSections(metrics: LiveTVGuideMetrics, now: Date) -> [LiveTVGuideSection] {
        var sections: [LiveTVGuideSection] = []
        func add(id: String, title: String, lineup: LiveTVLineup, window: LiveTVGuideWindow, collapsesTrailingGap: Bool) {
            let timeline = LiveTVGuideTimeline(
                window: window,
                lineup: lineup,
                now: now,
                pointsPerMinute: metrics.pointsPerMinute,
                collapsedWidth: metrics.collapsedGapWidth,
                collapsesTrailingGap: collapsesTrailingGap
            )
            sections.append(LiveTVGuideSection(
                id: id, title: title, lineup: lineup, timeline: timeline, now: now,
                isReplayable: { program, channel in viewModel.canReplay(program, on: channel, now: now) }
            ))
        }
        for server in serverSections {
            // Placeholder airings drawn as empty time, so they collapse the
            // way an empty stretch of the guide does.
            let lineup = server.lineup.removingFillerAirings()
            add(
                id: server.id, title: server.title, lineup: lineup,
                window: LiveTVViewModel.timelineWindow(of: lineup, now: now),
                collapsesTrailingGap: false
            )
        }
        for iptv in viewModel.iptvLineups {
            // A relay's guide fills the days between live sessions with a
            // "No live session" programme, which drew those days to scale.
            let lineup = iptv.lineup.removingFillerAirings()
            add(
                id: "iptv-\(iptv.source.id)", title: iptv.source.name, lineup: lineup,
                window: LiveTVGuideTimeline.wholeGuideWindow(of: lineup, now: now),
                collapsesTrailingGap: false
            )
        }
        return sections
    }

    /// The server guide sections: one per tuner device, or the whole lineup
    /// as one section when there is a single device.
    private var serverSections: [LiveTVDeviceLineup] {
        if let groups = viewModel.deviceLineups { return groups }
        guard let lineup = viewModel.lineup else { return [] }
        return [LiveTVDeviceLineup(id: LiveTVLineup.serverSectionID, title: lineup.provider.title, lineup: lineup)]
    }

    /// Live plays; later shows the details; the past plays back when it can
    /// (catch-up or a recording) and otherwise shows the details. A gap (no
    /// guide data) tunes the channel: a guide is optional, the channel always
    /// plays (issue #17).
    private func select(_ cell: LiveTVGuideCell, row: LiveTVGuideRow, lineup: LiveTVLineup) {
        let now = Date.now
        if let program = cell.program, cell.hasEnded(at: now) {
            if cell.isReplayable, viewModel.canReplay(program, on: row.channel, now: now) {
                replay(program, channel: row.channel)
            } else {
                selectedProgram = program
            }
        } else if let program = cell.program, !cell.isAiring(at: now), cell.start > now {
            selectedProgram = program
        } else {
            play(channel: row.channel, program: cell.program, lineup: lineup)
        }
    }

    /// A past programme: an IPTV channel's catch-up, or the library copy of
    /// a Plex airing (played like any library item, resume point included).
    private func replay(_ program: LiveProgram, channel: LiveChannel) {
        if channel.iptv != nil {
            if let position = playback.iptvResumePosition(channel: channel, program: program) {
                resumeOffer = IPTVResumeOffer(channel: channel, program: program, position: position)
            } else {
                Task { await playback.playIPTVCatchUp(channel: channel, program: program) }
            }
        } else if let item = viewModel.recording(for: program) {
            Task {
                await playback.play(
                    id: item.id,
                    resumeOffsetMilliseconds: item.resumeOffsetMs,
                    resumeOffsetDurationMilliseconds: item.duration,
                    placeholder: PlaybackPlaceholder(item: item)
                )
            }
        }
    }

    private var dayBinding: Binding<Int> {
        Binding(
            get: { viewModel.selectedDayOffset },
            set: { offset in
                viewModel.selectDayOffset(offset)
                resetScroll()
            }
        )
    }

    private func jumpToNow() {
        dayBinding.wrappedValue = 0
    }

    /// Every section to the selected day: now for today, the start of any
    /// other day. Applied by the grid, which knows the timelines it draws.
    private func resetScroll() {
        let offset = viewModel.selectedDayOffset
        let day = offset == 0 ? nil : LiveTVGuideWindow.forDayOffset(offset).start
        #if os(tvOS)
        let sectionIDs = viewModel.iptvLineups.map { "iptv-\($0.source.id)" } + serverSections.map(\.id)
        for id in sectionIDs {
            var cursor = tvCursors[id] ?? LiveTVGuideCursor(time: .now)
            if let day {
                cursor.pending = .day(day)
            } else {
                cursor.pending = .now
            }
            tvCursors[id] = cursor
        }
        #else
        gridJump = LiveTVGuideJump(id: gridJump.id + 1, day: day)
        #endif
    }

    #if os(tvOS)
    /// The corner above the channel column: the day, as a native glass menu
    /// (Up from the first channel lands here). Play/Pause anywhere in the
    /// grid also jumps back to now.
    private func dayMenu(section: LiveTVGuideSection?, cursor: LiveTVGuideCursor?) -> some View {
        Menu {
            Button("Now", systemImage: "clock.arrow.circlepath") { jumpToNow() }
            Section {
                ForEach(viewModel.dayOffsetOptions, id: \.self) { offset in
                    Button {
                        dayBinding.wrappedValue = offset
                    } label: {
                        if offset == viewModel.selectedDayOffset {
                            Label(dayLabel(offset), systemImage: "checkmark")
                        } else {
                            Text(dayLabel(offset))
                        }
                    }
                }
            }
        } label: {
            Label(dayLabel(shownDayOffset(section: section, cursor: cursor)), systemImage: "calendar")
                .font(DuskFont.TV.buttonLabel)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
    }

    /// The day the focused section is on: each scrolls through its whole
    /// guide, so its day comes from where it has got to.
    private func shownDayOffset(section: LiveTVGuideSection?, cursor: LiveTVGuideCursor?) -> Int {
        guard section != nil, let cursor else { return viewModel.selectedDayOffset }
        let calendar = Calendar.current
        return calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: .now), to: calendar.startOfDay(for: cursor.time)
        ).day ?? viewModel.selectedDayOffset
    }

    #else
    private var dayMenu: some View {
        Menu {
            Picker("Day", selection: dayBinding) {
                ForEach(viewModel.dayOffsetOptions, id: \.self) { offset in
                    Text(dayLabel(offset)).tag(offset)
                }
            }
        } label: {
            Label(dayLabel(viewModel.selectedDayOffset), systemImage: "calendar")
        }
    }
    #endif

    /// A channel is always tunable; the program only labels the session and
    /// is dropped unless it is on now. Guide data is optional (issue #17).
    /// `lineup` is the channel's own (Plex or one IPTV source), which is what
    /// the in-player channel list then switches within.
    private func play(channel: LiveChannel, program: LiveProgram?, lineup: LiveTVLineup) {
        let program = program.flatMap { $0.isAiring() ? $0 : nil }
        // A tuner device's section switches within all Plex channels, as before.
        // An IPTV section's lineup lacks its filler programmes (guide only):
        // the player gets the source's full one.
        let lineup = lineup.provider.isIPTV
            ? (viewModel.iptvLineups.first { $0.lineup.provider.identifier == lineup.provider.identifier }?.lineup ?? lineup)
            : (viewModel.lineup ?? lineup)
        Task {
            await playback.playLiveTV(channel: channel, program: program, lineup: lineup)
        }
    }

    private func channelAndLineup(for program: LiveProgram) -> (channel: LiveChannel, lineup: LiveTVLineup)? {
        let lineups = [viewModel.lineup].compactMap { $0 } + viewModel.iptvLineups.map(\.lineup)
        for lineup in lineups {
            if let channel = lineup.channel(for: program) { return (channel, lineup) }
        }
        return nil
    }

    private func dayLabel(_ dayOffset: Int) -> String {
        if dayOffset == 0 { return "Today" }
        if dayOffset == 1 { return "Tomorrow" }
        if dayOffset == -1 { return "Yesterday" }
        let calendar = Calendar.current
        let date = calendar.date(byAdding: .day, value: dayOffset, to: calendar.startOfDay(for: .now)) ?? .now
        return date.formatted(.dateTime.weekday(.abbreviated).day())
    }
}

struct LiveTVProgramCard: View {
    @Environment(\.isFocused) private var isFocused
    /// Nil for a channel without guide data; the card then offers the channel
    /// itself.
    let program: LiveProgram?
    let imageURL: URL?
    /// Shown when the program carries no artwork of its own, which is common
    /// on XMLTV and cloud lineups. A centered channel logo says what the card
    /// is; an empty rectangle says nothing.
    var channelLogoURL: URL?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let imageURL {
                    DuskAsyncImage(url: imageURL) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            placeholder
                        }
                    }
                } else {
                    placeholder
                }
            }
            .frame(width: cardWidth, height: cardHeight)
            .clipped()

            LinearGradient(
                colors: [.clear, .black.opacity(0.86)],
                startPoint: .center,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(program?.displayTitle ?? "Watch Live")
                    .font(DuskFont.cardTitle(ios: .subheadline.weight(.semibold)))
                    .lineLimit(2)
                if program == nil {
                    Text("No program information")
                        .font(DuskFont.cardSubtitle(ios: .caption))
                        .foregroundStyle(.white.opacity(0.78))
                } else if let beginsAt = program?.beginsAt, let endsAt = program?.endsAt {
                    Text("\(beginsAt.formatted(date: .omitted, time: .shortened)) – \(endsAt.formatted(date: .omitted, time: .shortened))")
                        .font(DuskFont.cardSubtitle(ios: .caption))
                        .foregroundStyle(.white.opacity(0.78))
                }
            }
            .foregroundStyle(.white)
            .padding(12)

            if let program, let progress = program.progress(), program.isAiring() {
                VStack {
                    Spacer()
                    GeometryReader { proxy in
                        Capsule()
                            .fill(Color.white.opacity(0.92))
                            .frame(width: proxy.size.width * progress, height: 4)
                    }
                    .frame(height: 4)
                }
            }
        }
        .frame(width: cardWidth, height: cardHeight)
        .background(Color.duskSurface)
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        #if os(macOS)
        .macUIHoverLift(cornerRadius: Self.cornerRadius)
        #endif
    }

    private var placeholder: some View {
        Self.platter(isFocused: isFocused).overlay {
            if let channelLogoURL {
                DuskAsyncImage(url: channelLogoURL) { phase in
                    if case .success(let image) = phase {
                        image
                            .resizable()
                            .scaledToFit()
                            .padding(cardHeight * 0.22)
                    } else {
                        placeholderSymbol
                    }
                }
            } else {
                placeholderSymbol
            }
        }
    }

    private var placeholderSymbol: some View {
        Image(systemName: "tv")
            .font(DuskFont.glyphLarge(ios: .title2))
            .foregroundStyle(Color.duskTextSecondary)
    }

    static var cardWidth: CGFloat {
        #if os(tvOS)
        360
        #else
        260
        #endif
    }

    static var cardHeight: CGFloat {
        cardWidth * 9 / 16
    }

    static let cornerRadius: CGFloat = 16

    /// The card surface. Guides without artwork (most XMLTV and HDHomeRun
    /// lineups) are rows of identical dark tiles, where the system card's lift
    /// alone is easy to miss across the room, so the focused tile also turns
    /// a lighter neutral grey, the way tvOS platters brighten on focus.
    static func platter(isFocused: Bool) -> some View {
        #if os(tvOS)
        Color.duskSurface.overlay(Color.white.opacity(isFocused ? 0.22 : 0))
        #else
        Color.duskSurface
        #endif
    }

    private var cardWidth: CGFloat { Self.cardWidth }
    private var cardHeight: CGFloat { Self.cardHeight }
}

struct LiveTVProgramDetails: View {
    @Environment(\.dismiss) private var dismiss
    let program: LiveProgram
    let channel: LiveChannel?
    let canPlay: Bool
    /// A past programme that plays back (catch-up or a recording).
    var isReplay = false
    let play: () -> Void

    private var channelText: String? {
        channel.map { [$0.displayNumber, $0.displayTitle].compactMap { $0 }.joined(separator: " · ") }
    }

    private var statusText: String {
        program.endsAt.map { $0 < .now } == true
            ? "This program is no longer live."
            : "This program hasn’t started yet."
    }

    var body: some View {
        #if os(tvOS)
        tvBody
        #else
        sheetBody
        #endif
    }

    #if os(tvOS)
    /// Episode, then day (unless today) and airtime, the guide's way.
    private var tvTimeText: String? {
        var parts: [String] = []
        if let episode = program.episodeDisplayTitle { parts.append(episode) }
        if let beginsAt = program.beginsAt, let endsAt = program.endsAt {
            let day = Calendar.current.isDateInToday(beginsAt) ? "" : LiveTVGuideDayName.short(beginsAt, now: .now) + " "
            parts.append("\(day)\(beginsAt.formatted(date: .omitted, time: .shortened)) – \(endsAt.formatted(date: .omitted, time: .shortened))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }

    /// A `duskPopUp` like the other tvOS details: the text on the blurred
    /// guide, the one action under it, Menu to close.
    private var tvBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                // Same lines as the guide's info panel above the grid.
                HStack(spacing: 14) {
                    if isReplay {
                        Image(systemName: "play.fill")
                            .font(DuskFont.TV.badge)
                            .foregroundStyle(Color.duskTextSecondary)
                    } else if program.isAiring() {
                        Text("LIVE")
                            .font(DuskFont.TV.badge)
                            .foregroundStyle(Color.duskBackground)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.duskTextPrimary, in: Capsule())
                    }
                    if let channelText {
                        Text(channelText)
                            .font(DuskFont.TV.metadata)
                            .foregroundStyle(Color.duskTextSecondary)
                    }
                }
                .padding(.bottom, 12)
                Text(program.primaryDisplayTitle)
                    .font(DuskFont.TV.pageTitle)
                    .foregroundStyle(Color.duskTextPrimary)
                    .lineLimit(2)
                if let timeText = tvTimeText {
                    Text(timeText)
                        .font(DuskFont.TV.metadata)
                        .foregroundStyle(Color.duskTextPrimary.opacity(0.85))
                        .lineLimit(1)
                        .padding(.top, 14)
                }
                if let summary = program.summary?.nilIfEmpty {
                    Text(summary)
                        .font(DuskFont.TV.body)
                        .foregroundStyle(Color.primary.opacity(0.86))
                        .lineSpacing(4)
                        .lineLimit(8)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 28)
                }
            }
            // Something has to hold focus when there is nothing to play.
            .focusable(!canPlay)
            .focusEffectDisabled()

            if canPlay {
                Button(action: play) {
                    Label(isReplay ? "Play" : "Watch Live", systemImage: "play.fill")
                        .padding(.horizontal, 12)
                }
                .detailHeroNativePrimaryButtonStyle()
                .padding(.top, 44)
            } else {
                Text(statusText)
                    .font(DuskFont.TV.metadata)
                    .foregroundStyle(Color.duskTextSecondary)
                    .padding(.top, 44)
            }
        }
        .frame(maxWidth: 1180, alignment: .leading)
        .padding(.horizontal, 80)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    #else
    private var sheetBody: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(program.displayTitle)
                        .font(DuskFont.pageTitle(ios: .title.bold()))
                        .foregroundStyle(Color.duskTextPrimary)
                    if let subtitle = program.displaySubtitle {
                        Text(subtitle)
                            .duskFont(tvOnly: DuskFont.TV.pageSubtitle)
                            .foregroundStyle(Color.duskTextSecondary)
                    }
                    if let channelText {
                        Label(channelText, systemImage: "dot.radiowaves.left.and.right")
                        .duskFont(tvOnly: DuskFont.TV.metadata)
                        .foregroundStyle(Color.duskTextSecondary)
                    }
                    if let beginsAt = program.beginsAt, let endsAt = program.endsAt {
                        Text("\(beginsAt.formatted(date: .abbreviated, time: .shortened)) – \(endsAt.formatted(date: .omitted, time: .shortened))")
                            .duskFont(tvOnly: DuskFont.TV.metadata)
                            .foregroundStyle(Color.duskTextSecondary)
                    }
                    if let summary = program.summary?.nilIfEmpty {
                        Text(summary)
                            .duskFont(tvOnly: DuskFont.TV.body)
                            .foregroundStyle(Color.duskTextPrimary)
                    }
                    if canPlay {
                        Button(action: play) {
                            Label(isReplay ? "Play" : "Watch Live", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                                .foregroundStyle(Color.duskPrimaryActionLabel)
                        }
                        .detailHeroNativePrimaryButtonStyle()
                    } else {
                        Text(statusText)
                            .font(DuskFont.caption(ios: .subheadline))
                            .foregroundStyle(Color.duskTextSecondary)
                    }
                }
                .padding(24)
                .frame(maxWidth: 680, alignment: .leading)
            }
            .background(Color.duskBackground.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
    #endif
}
