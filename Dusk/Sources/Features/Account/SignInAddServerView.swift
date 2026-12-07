import SwiftUI

/// Add Server (docs/accounts/equal-accounts-plan.md §5): the sign-in host
/// opened from Server Priority and the Settings account section's Add
/// Account. One row per provider, then that provider's
/// flow, whose account joins the roster after the accounts already there
/// (`MediaService.addAccount`). Nothing is stored before that, so leaving at
/// any step adds nothing.
struct SignInAddServerView: View {
    @Environment(MediaService.self) private var media
    let onDone: () -> Void
    @State private var chosenFlow: ProviderKind?

    /// Add Server has something to offer.
    static func isAvailable(in media: MediaService) -> Bool {
        !media.signInFlows.isEmpty
    }

    private struct Entry: Identifiable {
        let id: ProviderKind
        let title: String
    }

    var body: some View {
        Group {
            if chosenFlow == .plex, let plex = media.signInFlows.lazy.compactMap({ $0 as? PlexSignInFlow }).first {
                SignInPlexFlowView(
                    flow: plex,
                    adding: SignInPlexFlowView.Adding(onCancel: back, onAdded: onDone)
                )
                .transition(.opacity)
            } else if chosenFlow == .jellyfin, let jellyfin = media.jellyfinSignInFlow {
                SignInJellyfinFlowView(
                    flow: jellyfin,
                    onComplete: { result in
                        try await media.linkJellyfinAccount(result)
                        onDone()
                    },
                    refusesServer: { media.hasServer($0) },
                    onCancel: back
                )
                .transition(.opacity)
            } else {
                chooser
                    .transition(.opacity)
            }
        }
        .animation(.default, value: chosenFlow)
        #if os(macOS)
        .macSignInSheetSize()
        #endif
    }

    private var entries: [Entry] {
        media.signInFlows.map { Entry(id: $0.kind, title: $0.productName) }
    }

    /// Cancel inside a flow. On Apple TV, Menu is one step back, to the
    /// choice; elsewhere Cancel leaves Add Server.
    private func back() {
        #if os(tvOS)
        chosenFlow = nil
        #else
        onDone()
        #endif
    }

    #if os(tvOS)
    private var chooser: some View {
        ZStack {
            Color.duskBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                Text("Add Server")
                    .font(DuskFont.TV.pageTitle)
                    .foregroundStyle(Color.duskTextPrimary)

                VStack(spacing: 24) {
                    ForEach(entries) { entry in
                        Button {
                            chosenFlow = entry.id
                        } label: {
                            Text(entry.title)
                                .font(DuskFont.TV.buttonLabel)
                                .frame(minWidth: 380)
                        }
                        .detailHeroNativePrimaryButtonStyle()
                    }
                }
                .padding(.top, 56)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onExitCommand(perform: onDone)
    }
    #elseif os(macOS)
    private var chooser: some View {
        MacSignInPage(title: "Add Server") {
            VStack(spacing: 10) {
                ForEach(entries) { entry in
                    Button {
                        chosenFlow = entry.id
                    } label: {
                        Text(entry.title)
                            .frame(minWidth: 180)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
        } actions: {
            Button("Cancel", action: onDone)
                .keyboardShortcut(.cancelAction)
        }
    }
    #else
    private var chooser: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(entries) { entry in
                        Button {
                            chosenFlow = entry.id
                        } label: {
                            HStack {
                                Text(entry.title)
                                    .foregroundStyle(Color.duskTextPrimary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                    }
                }
                .duskSettingsRowBackground()
            }
            .duskSettingsFormBackgroundHidden()
            .duskSettingsPageBackground()
            .duskNavigationTitle("Add Server")
            .duskNavigationBarTitleDisplayModeInline()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDone)
                }
            }
        }
    }
    #endif
}
