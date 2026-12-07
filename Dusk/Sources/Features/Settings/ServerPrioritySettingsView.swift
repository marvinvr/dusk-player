import SwiftUI

/// Orders the account's Plex servers and turns individual ones off.
///
/// Dusk connects to every enabled server at once and merges what they return,
/// so this screen answers two questions: which server plays a title that exists
/// on several (the highest one), and which servers Dusk should ignore
/// completely. Edits are written straight to `ServerPriorityStore`.
///
/// The editors differ per platform because the input models do. iOS/iPadOS use
/// native list editing (`EditButton` + `onMove`). tvOS uses per-row position
/// menus — the same pattern as Library Order. **Do not replace the tvOS menus
/// with a focus-driven pick-up**: see the warning at the top of
/// `LibraryOrderSettingsView`.
struct ServerPrioritySettingsView: View {
    @Environment(MediaService.self) private var media
    @Environment(ServerConnectionCoordinator.self) private var connections
    @Environment(DownloadManager.self) private var downloadManager
    @State private var viewModel: ServerPrioritySettingsViewModel?
    @State private var isAddingServer = false
    @State private var pendingRemoval: ServerPrioritySettingsViewModel.Row?
    #if os(macOS)
    @State private var showsDiagnostics = false
    #endif

    var body: some View {
        content
            .duskSettingsPageBackground()
            .duskNavigationTitle("Server Priority")
            .duskNavigationBarTitleDisplayModeInline()
            #if os(tvOS)
            // tvOS centres the dialog; iOS and the Mac hang it off the row
            // being removed (`iosEditor`), so the popover points at it.
            .modifier(removalConfirmation(for: nil))
            #endif
            #if os(tvOS)
            .fullScreenCover(isPresented: $isAddingServer) {
                SignInAddServerView { isAddingServer = false }
            }
            #else
            .sheet(isPresented: $isAddingServer) {
                SignInAddServerView { isAddingServer = false }
            }
            #endif
            .task {
                let model = viewModel ?? ServerPrioritySettingsViewModel(
                    media: media,
                    connections: connections
                )
                viewModel = model
                await model.load()
            }
    }

    /// The Remove confirmation, for `row` alone or (nil) any pending row.
    private func removalConfirmation(for row: ServerPrioritySettingsViewModel.Row?) -> ServerRemovalConfirmation {
        ServerRemovalConfirmation(
            pendingRemoval: $pendingRemoval,
            row: row,
            message: { SettingsAccounts.removeServerMessage(serverID: $0.id, media: media, downloads: downloadManager) },
            remove: { row in Task { await viewModel?.remove(row.id) } }
        )
    }

    @ViewBuilder
    private var content: some View {
        if let viewModel {
            if viewModel.rows.isEmpty {
                if viewModel.isLoading {
                    FeatureLoadingView()
                } else {
                    FeatureErrorView(
                        message: viewModel.accountError ?? Self.noServersMessage,
                        retryTitle: "Check Again"
                    ) {
                        Task { await viewModel.refresh() }
                    }
                }
            } else {
                editor(viewModel)
            }
        } else {
            FeatureLoadingView()
        }
    }

    @ViewBuilder
    private func editor(_ viewModel: ServerPrioritySettingsViewModel) -> some View {
        #if os(tvOS)
        tvEditor(viewModel)
        #else
        iosEditor(viewModel)
        #endif
    }

    // MARK: - iOS

    #if !os(tvOS)
    private func iosEditor(_ viewModel: ServerPrioritySettingsViewModel) -> some View {
        List {
            if !viewModel.hasEnabledServer {
                Section {
                    ServerPriorityNotice(message: Self.nothingEnabledMessage)
                }
                .duskSettingsRowBackground()
            }

            Section {
                ForEach(viewModel.rows) { row in
                    ServerPriorityRow(row: row, viewModel: viewModel)
                        .deleteDisabled(!row.isRemovable)
                        .modifier(ServerRemovalMenu(isRemovable: row.isRemovable) { pendingRemoval = row })
                        .modifier(removalConfirmation(for: row))
                }
                .onMove { offsets, destination in
                    viewModel.move(fromOffsets: offsets, toOffset: destination)
                }
                .onDelete { offsets in
                    pendingRemoval = offsets.map { viewModel.rows[$0] }.first(where: \.isRemovable)
                }

                #if !os(macOS)
                if canAddServer {
                    Button {
                        isAddingServer = true
                    } label: {
                        Text("Add Server")
                            .foregroundStyle(Color.duskTextPrimary)
                    }
                    .duskSuppressTVOSButtonChrome()
                }
                #endif
            } header: {
                Text(viewModel.isSingleServer ? "Server" : "Priority")
                    .foregroundStyle(Color.duskTextSecondary)
            } footer: {
                Text(Self.footerText(isSingleServer: viewModel.isSingleServer))
                    .foregroundStyle(Color.duskTextSecondary)
            }
            .duskSettingsRowBackground()

            #if os(macOS)
            macActions(viewModel)
            #else
            Section {
                Button {
                    Task { await viewModel.refresh() }
                } label: {
                    HStack {
                        Text("Check Again")
                            .foregroundStyle(Color.duskTextPrimary)

                        Spacer()

                        if viewModel.isRefreshing {
                            ProgressView()
                        }
                    }
                }
                .disabled(viewModel.isRefreshing)
                .duskSuppressTVOSButtonChrome()

                NavigationLink {
                    ConnectionDiagnosticsView()
                } label: {
                    Text("Connection Diagnostics")
                }
            } footer: {
                if let accountError = viewModel.accountError {
                    Text(accountError)
                        .foregroundStyle(Color.duskTextSecondary)
                }
            }
            .duskSettingsRowBackground()
            #endif
        }
        .contentMargins(.top, 12, for: .scrollContent)
        .duskSettingsScrollBackgroundHidden()
        #if os(macOS)
        .navigationDestination(isPresented: $showsDiagnostics) {
            ConnectionDiagnosticsView()
        }
        #else
        // The Mac reorders by dragging a row, no edit mode.
        .toolbar {
            if !viewModel.isSingleServer {
                EditButton()
            }
        }
        #endif
    }
    #endif

    #if os(macOS)
    /// The Mac's page actions: push buttons in one row under the servers,
    /// as in the other Settings panes, not full-width rows.
    private func macActions(_ viewModel: ServerPrioritySettingsViewModel) -> some View {
        Section {
            HStack(spacing: 8) {
                if canAddServer {
                    Button("Add Server…") { isAddingServer = true }
                }
                Button("Check Again") {
                    Task { await viewModel.refresh() }
                }
                .disabled(viewModel.isRefreshing)
                if viewModel.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer(minLength: 8)
                Button("Connection Diagnostics") { showsDiagnostics = true }
            }
        } footer: {
            if let accountError = viewModel.accountError {
                Text(accountError)
                    .foregroundStyle(Color.duskTextSecondary)
            }
        }
    }
    #endif

    // MARK: - tvOS

    #if os(tvOS)
    private func tvEditor(_ viewModel: ServerPrioritySettingsViewModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TVSettingsMetrics.sectionSpacing) {
                TVSettingsPageTitle("Server Priority")
                if !viewModel.hasEnabledServer {
                    Text(Self.nothingEnabledMessage)
                        .font(.footnote)
                        .foregroundStyle(Color.duskTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, TVSettingsMetrics.contentInset)
                }

                ForEach(viewModel.rows) { row in
                    TVSettingsSection(title: row.name) {
                        HStack(spacing: 20) {
                            Text(row.ownership)
                                .font(.headline)
                                .foregroundStyle(Color.duskTextPrimary)

                            Spacer(minLength: 24)

                            HStack(spacing: 12) {
                                ConnectionStatusDot(tone: row.tone, size: 14)
                                Text(row.status)
                                    .foregroundStyle(Color.duskTextSecondary)
                            }
                        }
                        .frame(minHeight: 72)

                        if !viewModel.isSingleServer {
                            tvRowDivider

                            TVSettingsMenuRow(
                                title: "Position",
                                options: Array(viewModel.rows.indices),
                                selection: positionBinding(viewModel, for: row.id),
                                selectedTitle: ServerPriorityPositionName.label(
                                    for: viewModel.position(of: row.id)
                                )
                            ) {
                                ServerPriorityPositionName.label(for: $0)
                            }
                        }

                        tvRowDivider

                        TVSettingsToggleRow(
                            title: "Use This Server",
                            isOn: enabledBinding(viewModel, for: row.id, isEnabled: row.isEnabled)
                        )

                        if row.isRemovable {
                            tvRowDivider

                            TVSettingsActionRow(title: "Remove", tint: .red, role: .destructive) {
                                pendingRemoval = row
                            }
                        }
                    }
                }

                TVSettingsSection(
                    title: "All Servers",
                    footer: Self.footerText(isSingleServer: viewModel.isSingleServer)
                ) {
                    if canAddServer {
                        TVSettingsActionRow(title: "Add Server") {
                            isAddingServer = true
                        }

                        tvRowDivider
                    }

                    TVSettingsActionRow(
                        title: "Check Again",
                        isLoading: viewModel.isRefreshing
                    ) {
                        Task { await viewModel.refresh() }
                    }

                    tvRowDivider

                    TVSettingsNavigationRow(title: "Connection Diagnostics") {
                        ConnectionDiagnosticsView()
                    }

                    if let accountError = viewModel.accountError {
                        tvRowDivider

                        Text(accountError)
                            .font(.footnote)
                            .foregroundStyle(Color.duskTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 16)
                    }
                }
            }
            .frame(maxWidth: 980, alignment: .leading)
            .padding(.horizontal, 60)
            .padding(.top, 48)
            .padding(.bottom, 88)
        }
    }

    private var tvRowDivider: some View {
        Rectangle()
            .fill(Color.duskTextSecondary.opacity(0.16))
            .frame(height: 1)
    }

    private func positionBinding(
        _ viewModel: ServerPrioritySettingsViewModel,
        for serverID: String
    ) -> Binding<Int> {
        Binding(
            get: { viewModel.position(of: serverID) },
            set: { viewModel.move(serverID, to: $0) }
        )
    }

    private func enabledBinding(
        _ viewModel: ServerPrioritySettingsViewModel,
        for serverID: String,
        isEnabled: Bool
    ) -> Binding<Bool> {
        Binding(
            get: { isEnabled },
            set: { viewModel.setEnabled($0, for: serverID) }
        )
    }
    #endif

    private var canAddServer: Bool {
        SignInAddServerView.isAvailable(in: media)
    }

    // MARK: - Copy

    private static let noServersMessage = "No Plex servers found on your account."
    private static let nothingEnabledMessage = "Every server is turned off, so Dusk has nothing to show. Downloads still play. Turn a server back on to bring your libraries back."

    private static func footerText(isSingleServer: Bool) -> String {
        guard !isSingleServer else {
            return "Turning it off leaves Dusk empty until you turn it back on."
        }
        return "When a title is on several servers, the highest one plays it."
    }
}

// MARK: - Shared pieces

/// The server glyph, matching the icon containers used by the
/// other settings rows.
private struct ServerPriorityIcon: View {
    let size: CGFloat
    let cornerRadius: CGFloat
    let iconFont: Font

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.duskTextSecondary.opacity(0.14))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "server.rack")
                    .font(iconFont)
                    .foregroundStyle(Color.duskTextPrimary)
            }
    }
}

private struct ServerPriorityNotice: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.duskTextSecondary)

            Text(message)
                .foregroundStyle(Color.duskTextSecondary)
                .multilineTextAlignment(.leading)

            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.vertical, 4)
    }
}

/// "Remove ‹server›?". Removing the server signs out of its account, whose
/// downloads go with it (plan D3); the message says so.
private struct ServerRemovalConfirmation: ViewModifier {
    @Binding var pendingRemoval: ServerPrioritySettingsViewModel.Row?
    /// Only this row's removal; nil: any.
    let row: ServerPrioritySettingsViewModel.Row?
    let message: (ServerPrioritySettingsViewModel.Row) -> String?
    let remove: (ServerPrioritySettingsViewModel.Row) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Remove \(pendingRemoval?.name ?? "this server")?",
            isPresented: Binding(
                get: { pendingRemoval != nil && (row == nil || pendingRemoval?.id == row?.id) },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { pending in
            Button("Remove", role: .destructive) { remove(pending) }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            if let message = message(pending) {
                Text(message)
            }
        }
    }
}

// MARK: - iOS row

#if !os(tvOS)
/// The Remove item on a row added from Add Server; other rows get no menu.
/// The swipe (and the edit mode's delete control) says Remove as well, as
/// the dialog does.
private struct ServerRemovalMenu: ViewModifier {
    let isRemovable: Bool
    let remove: () -> Void

    func body(content: Content) -> some View {
        if isRemovable {
            content
                .contextMenu {
                    Button("Remove", role: .destructive, action: remove)
                }
                #if os(iOS)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    // Not `.destructive`: the List would take the row out
                    // before the dialog confirms.
                    Button("Remove", action: remove)
                        .tint(.red)
                }
                #endif
        } else {
            content
        }
    }
}

private struct ServerPriorityRow: View {
    let row: ServerPrioritySettingsViewModel.Row
    let viewModel: ServerPrioritySettingsViewModel

    var body: some View {
        HStack(spacing: 14) {
            ServerPriorityIcon(size: 36, cornerRadius: 12, iconFont: .subheadline.weight(.semibold))
                .opacity(row.isEnabled ? 1 : 0.4)

            VStack(alignment: .leading, spacing: 3) {
                Text(row.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(row.isEnabled ? Color.duskTextPrimary : Color.duskTextSecondary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(row.ownership)
                        .foregroundStyle(Color.duskTextSecondary)
                        .lineLimit(1)

                    Text("·")
                        .foregroundStyle(Color.duskTextSecondary)

                    ConnectionStatusDot(tone: row.tone, size: 7)

                    Text(row.status)
                        .foregroundStyle(Color.duskTextSecondary)
                }
                .font(.caption)
            }

            Spacer(minLength: 12)

            Toggle(
                "Use \(row.name)",
                isOn: Binding(
                    get: { row.isEnabled },
                    set: { viewModel.setEnabled($0, for: row.id) }
                )
            )
            .labelsHidden()
            #if os(macOS)
            // A List row's toggle is a checkbox on the Mac; Settings uses
            // switches, at the Settings panes' size.
            .toggleStyle(.switch)
            .controlSize(.mini)
            #endif
        }
        .padding(.vertical, 4)
    }
}
#endif

// MARK: - Status dot

/// Shared with the Seerr status row. Deliberately not the coral accent: next to
/// a status word, coral reads as an error.
struct ConnectionStatusDot: View {
    let tone: ConnectionStatusTone
    var size: CGFloat = 9

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var color: Color {
        switch tone {
        case .good: .green
        case .degraded: .yellow
        case .bad: .red
        case .neutral: Color.duskTextSecondary.opacity(0.5)
        }
    }
}

// MARK: - tvOS position labels

#if os(tvOS)
/// Ordinal labels for the tvOS position menus. Formatted rather than hardcoded
/// so the list is not capped at a handful of names. `NumberFormatter` is not
/// `Sendable`, so the cached instance is pinned to the main actor.
@MainActor
private enum ServerPriorityPositionName {
    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .ordinal
        return formatter
    }()

    static func label(for index: Int) -> String {
        formatter.string(from: NSNumber(value: index + 1)) ?? "\(index + 1)"
    }
}
#endif
