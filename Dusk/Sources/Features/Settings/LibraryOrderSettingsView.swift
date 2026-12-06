import SwiftUI

/// Reorders the connected servers' libraries. The order is an account-level Plex
/// setting, so it also drives the sidebar in Plex Web and the other Plex apps.
/// Hidden libraries are not listed: hiding lives in one place,
/// `HiddenLibrariesSettingsView`.
///
/// This view owns the view model and its load/error states for both platforms;
/// the editors differ because the input models do. iOS/iPadOS use native list
/// editing (`EditButton` + `onMove`). tvOS uses per-row position menus — the
/// same pattern as Navigation Tabs. **Do not replace the tvOS menus with a
/// focus-driven pick-up**: the previous Home layout editor did that and it was
/// unusable on a real remote (directional commands only reach an `onMoveCommand`
/// handler when the focus engine has no candidate, and the tab bar sits above
/// this screen).
struct LibraryOrderSettingsView: View {
    @Environment(MediaService.self) private var media
    @State private var viewModel: LibraryOrderSettingsViewModel?

    private var footerText: String { Self.footer(products: media.accountProducts) }

    /// Each account's apps read its own libraries' order: "Other Plex apps",
    /// "Other Plex and Jellyfin apps".
    static func footer(products: AccountProducts) -> String {
        let apps = products.joined.map { "Other \($0) apps" } ?? "Other apps"
        return "\(apps) use this order too."
    }

    var body: some View {
        content
            .duskSettingsPageBackground()
            .duskNavigationTitle("Library Order")
            .duskNavigationBarTitleDisplayModeInline()
            .task {
                let model = viewModel ?? LibraryOrderSettingsViewModel(media: media)
                viewModel = model
                await model.load()
            }
            .onDisappear {
                guard let viewModel else { return }
                // The debounce may still be counting down; leaving the screen
                // must not drop the edit.
                Task { await viewModel.flushPendingWrite() }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let viewModel {
            if viewModel.isLoading, viewModel.libraries.isEmpty {
                FeatureLoadingView()
            } else if let error = viewModel.error, viewModel.libraries.isEmpty {
                FeatureErrorView(message: error) {
                    Task { await viewModel.load() }
                }
            } else {
                editor(viewModel)
            }
        } else {
            FeatureLoadingView()
        }
    }

    @ViewBuilder
    private func editor(_ viewModel: LibraryOrderSettingsViewModel) -> some View {
        #if os(tvOS)
        tvEditor(viewModel)
        #else
        iosEditor(viewModel)
        #endif
    }

    // MARK: - iOS

    #if !os(tvOS)
    private func iosEditor(_ viewModel: LibraryOrderSettingsViewModel) -> some View {
        List {
            Section {
                ForEach(viewModel.visibleLibraries) { library in
                    Label(
                        viewModel.displayTitle(for: library),
                        systemImage: Self.iconName(for: library)
                    )
                    .foregroundStyle(Color.duskTextPrimary)
                }
                .onMove { offsets, destination in
                    viewModel.move(fromOffsets: offsets, toOffset: destination)
                }
            } header: {
                HStack {
                    Text("Order")
                        .foregroundStyle(Color.duskTextSecondary)

                    Spacer()

                    if viewModel.isSaving {
                        ProgressView()
                    }
                }
            } footer: {
                Text(footerText)
                    .foregroundStyle(Color.duskTextSecondary)
            }
            .duskSettingsRowBackground()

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
        #if !os(macOS)
        // The Mac reorders by dragging a row, no edit mode.
        .toolbar {
            EditButton()
        }
        #endif
    }
    #endif

    // MARK: - tvOS

    #if os(tvOS)
    private func tvEditor(_ viewModel: LibraryOrderSettingsViewModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TVSettingsMetrics.sectionSpacing) {
                TVSettingsPageTitle("Library Order")
                let visibleLibraries = viewModel.visibleLibraries
                if !visibleLibraries.isEmpty {
                    TVSettingsSection(
                        title: "Order",
                        footer: footerText
                    ) {
                        ForEach(Array(visibleLibraries.enumerated()), id: \.element.id) { index, library in
                            if index > 0 {
                                tvRowDivider
                            }

                            TVSettingsMenuRow(
                                title: viewModel.displayTitle(for: library),
                                options: Array(visibleLibraries.indices),
                                selection: positionBinding(viewModel, for: library),
                                selectedTitle: LibraryOrderPositionName.label(for: index)
                            ) {
                                LibraryOrderPositionName.label(for: $0)
                            }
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
    }

    private var tvRowDivider: some View {
        Rectangle()
            .fill(Color.duskTextSecondary.opacity(0.16))
            .frame(height: 1)
    }

    private func positionBinding(
        _ viewModel: LibraryOrderSettingsViewModel,
        for library: Library
    ) -> Binding<Int> {
        Binding(
            get: { viewModel.position(of: library) },
            set: { viewModel.move(library, to: $0) }
        )
    }
    #endif

    // MARK: - Shared

    /// Music and photo sections are listed here even though Dusk cannot browse
    /// them, so they need icons `LibraryKind` does not model.
    private static func iconName(for library: Library) -> String {
        if let systemImage = library.libraryType?.systemImage {
            return systemImage
        }

        switch library.type {
        case "artist":
            return "music.note"
        case "photo":
            return "photo"
        default:
            return "folder"
        }
    }
}

#if os(tvOS)
/// Position labels for the tvOS order menus. Formatted rather than hardcoded so
/// the list is not capped at a handful of names — a server can have any number of
/// sections. `NumberFormatter` is not `Sendable`, so the cached instance is
/// pinned to the main actor.
@MainActor
private enum LibraryOrderPositionName {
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

#if os(iOS)
/// Opens Library Order from the top bar of a library tab, styled like
/// `SearchToolbarLink` beside it.
struct LibraryOrderToolbarLink: View {
    var body: some View {
        NavigationLink(value: AppNavigationRoute.libraryOrder) {
            Image(systemName: "arrow.up.arrow.down")
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color.primary)
        }
        .tint(Color.primary)
        .accessibilityLabel("Library Order")
    }
}
#endif
