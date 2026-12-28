import SwiftUI

/// Settings › Home › Hidden Rows: a switch per Plex row, grouped by library,
/// built like Hidden Libraries. Home's "Hide Row" turns one off; this is where
/// it comes back.
///
/// The switch is Plex's own "Home" column of Manage Recommendations
/// (`MediaService+HomeRows`), so it is saved on the server and Plex Web and the
/// other Plex apps follow it. Only owned servers are listed: Plex lets nobody
/// else change them.
struct HiddenHomeRowsSettingsView: View {
    @Environment(MediaService.self) private var media
    @State private var viewModel: HiddenHomeRowsSettingsViewModel?

    static let footerText = "Other apps that use your server hide these rows too."
    static let emptyText = "Only rows from servers you own can be hidden here."

    var body: some View {
        content
            .duskSettingsPageBackground()
            .duskNavigationTitle("Hidden Rows")
            .duskNavigationBarTitleDisplayModeInline()
            .task {
                let model = viewModel ?? HiddenHomeRowsSettingsViewModel(media: media)
                viewModel = model
                await model.load()
            }
    }

    @ViewBuilder
    private var content: some View {
        if let viewModel {
            if viewModel.isLoading, viewModel.groups.isEmpty {
                FeatureLoadingView()
            } else if let error = viewModel.error, viewModel.groups.isEmpty {
                FeatureErrorView(message: error) {
                    Task { await viewModel.load() }
                }
            } else if viewModel.groups.isEmpty {
                FeatureEmptyStateView(
                    systemImage: "rectangle.stack",
                    title: "No Rows",
                    message: Self.emptyText
                )
                // Fill the page so the background covers it, not just the text.
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                #if os(tvOS)
                // Something on the page has to hold focus, or it falls to the tab
                // bar and Back leaves the tab instead of the page.
                .focusable()
                #endif
            } else {
                editor(viewModel)
            }
        } else {
            FeatureLoadingView()
        }
    }

    @ViewBuilder
    private func editor(_ viewModel: HiddenHomeRowsSettingsViewModel) -> some View {
        let groups = viewModel.groups

        #if os(tvOS)
        ScrollView {
            VStack(alignment: .leading, spacing: TVSettingsMetrics.sectionSpacing) {
                TVSettingsPageTitle("Hidden Rows")
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    TVSettingsSection(
                        title: group.title,
                        footer: index == groups.count - 1 ? Self.footerText : nil
                    ) {
                        ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, row in
                            if index > 0 {
                                Rectangle()
                                    .fill(Color.duskTextSecondary.opacity(0.16))
                                    .frame(height: 1)
                            }

                            TVSettingsToggleRow(
                                title: row.title,
                                isOn: onHomeBinding(viewModel, row: row, in: group)
                            )
                        }
                    }
                }

                if let saveError = viewModel.saveError {
                    Text(saveError)
                        .font(DuskFont.TV.caption)
                        .foregroundStyle(Color.duskTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, TVSettingsMetrics.contentInset)
                }
            }
            .frame(maxWidth: 980, alignment: .leading)
            .padding(.horizontal, 60)
            .padding(.top, 48)
            .padding(.bottom, 88)
        }
        #else
        SettingsList {
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                Section {
                    ForEach(group.rows) { row in
                        Toggle(row.title, isOn: onHomeBinding(viewModel, row: row, in: group))
                            .foregroundStyle(Color.duskTextPrimary)
                    }
                } header: {
                    Text(group.title)
                        .foregroundStyle(Color.duskTextSecondary)
                } footer: {
                    if index == groups.count - 1 {
                        Text(Self.footerText)
                            .foregroundStyle(Color.duskTextSecondary)
                    }
                }
                .duskSettingsRowBackground()
            }

            if let saveError = viewModel.saveError {
                Section {
                    Text(saveError)
                        .foregroundStyle(Color.duskTextSecondary)
                }
                .duskSettingsRowBackground()
            }
        }
        .contentMargins(.top, 12, for: .scrollContent)
        .duskSettingsScrollBackgroundHidden()
        #endif
    }

    private func onHomeBinding(
        _ viewModel: HiddenHomeRowsSettingsViewModel,
        row: ManagedHub,
        in group: HiddenHomeRowsSettingsViewModel.LibraryGroup
    ) -> Binding<Bool> {
        Binding(
            get: { viewModel.isOnHome(row, in: group) },
            set: { onHome in Task { await viewModel.setOnHome(onHome, row: row, in: group) } }
        )
    }
}

/// The Manage Recommendations lists of every library Dusk shows on the
/// servers the account owns.
@MainActor
@Observable
final class HiddenHomeRowsSettingsViewModel {
    struct LibraryGroup: Identifiable {
        let library: Library
        let title: String
        var rows: [ManagedHub]

        var id: String { library.id }
    }

    static let loadErrorMessage = "Couldn't load your Home rows from your server."
    static func saveErrorMessage(product: String) -> String {
        "Couldn't save the change to your \(product) server."
    }

    private(set) var groups: [LibraryGroup] = []
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var saveError: String?

    private let media: MediaService

    init(media: MediaService) {
        self.media = media
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        error = nil
        defer { isLoading = false }

        do {
            _ = try await media.ensureLibraryOrderLoaded()
        } catch {
            self.error = Self.loadErrorMessage
            return
        }

        let libraries = media.libraryOrder.visibleSections.filter { library in
            guard let serverID = library.serverID,
                  media.canManageHomeRows(serverID: serverID) else { return false }
            return [.movie, .show, .video].contains(library.libraryType)
        }
        let labels = ServerLabeling.serverLabels(for: libraries, pool: media.pool)
        let service = media

        var loaded: [String: [ManagedHub]] = [:]
        var failed = false
        await withTaskGroup(of: (String, [ManagedHub]?).self) { group in
            for library in libraries {
                group.addTask {
                    let rows = try? await service.getManagedHubs(
                        sectionId: library.key,
                        serverID: library.serverID ?? ""
                    )
                    return (library.id, rows)
                }
            }
            for await (id, rows) in group {
                if let rows { loaded[id] = rows } else { failed = true }
            }
        }

        groups = libraries.compactMap { library in
            guard let rows = loaded[library.id], !rows.isEmpty else { return nil }
            return LibraryGroup(
                library: library,
                title: ServerLabeling.displayTitle(for: library, labels: labels),
                rows: rows
            )
        }
        if failed, groups.isEmpty {
            error = Self.loadErrorMessage
        }
    }

    func isOnHome(_ row: ManagedHub, in group: LibraryGroup) -> Bool {
        current(row, in: group)?.promotedToOwnHome ?? row.promotedToOwnHome
    }

    /// Flips the switch at once and puts it back if the server says no.
    func setOnHome(_ onHome: Bool, row: ManagedHub, in group: LibraryGroup) async {
        guard let previous = current(row, in: group), previous.promotedToOwnHome != onHome,
              let serverID = group.library.serverID else { return }
        saveError = nil
        replace(previous.withOwnHome(onHome), in: group)
        do {
            try await media.setManagedHub(
                previous.withOwnHome(onHome),
                sectionId: group.library.key,
                serverID: serverID
            )
        } catch {
            replace(previous, in: group)
            saveError = Self.saveErrorMessage(product: media.serverProductName(for: serverID))
        }
    }

    private func current(_ row: ManagedHub, in group: LibraryGroup) -> ManagedHub? {
        groups.first { $0.id == group.id }?.rows.first { $0.id == row.id }
    }

    private func replace(_ row: ManagedHub, in group: LibraryGroup) {
        guard let groupIndex = groups.firstIndex(where: { $0.id == group.id }),
              let rowIndex = groups[groupIndex].rows.firstIndex(where: { $0.id == row.id }) else { return }
        groups[groupIndex].rows[rowIndex] = row
    }
}
