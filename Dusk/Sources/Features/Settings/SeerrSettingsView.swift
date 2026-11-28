import SwiftUI

struct SeerrSettingsView: View {
    @Environment(SeerrService.self) private var seerrService
    @State private var viewModel = SeerrSettingsViewModel()

    var body: some View {
        Group {
            #if os(tvOS)
            tvContent
            #else
            iosContent
            #endif
        }
        .duskSettingsPageBackground()
        .duskNavigationTitle("Seerr")
        .task {
            viewModel.load(from: seerrService)
        }
        .confirmationDialog(
            "Connect to Seerr?",
            isPresented: $viewModel.showsConnectionConfirmation,
            titleVisibility: .visible
        ) {
            Button("Connect") {
                Task { await viewModel.connect(using: seerrService) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(viewModel.confirmationMessage)
        }
        .alert("Connect to Seerr?", isPresented: $viewModel.showsPasswordPrompt) {
            SecureField("Password", text: $viewModel.password)
            Button("Connect") {
                Task { await viewModel.connect(using: seerrService) }
            }
            Button("Cancel", role: .cancel) {
                viewModel.password = ""
            }
        } message: {
            Text(viewModel.passwordPromptMessage(for: seerrService.passwordPrompt))
        }
    }

    #if !os(tvOS)
    private var iosContent: some View {
        SettingsList {
            Section {
                TextField(
                    "Server URL",
                    text: $viewModel.serverURL,
                    prompt: Text(SeerrServerURL.placeholder)
                )
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .keyboardType(.URL)
                    #endif
                    .disabled(seerrService.isConnected || viewModel.isWorking)

                connectionRow
            } header: {
                Text("Server")
            }
            .duskSettingsRowBackground()

            if let errorMessage = connectionError {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(Color.duskTextSecondary)
                    if viewModel.showsTrustCertificate {
                        Button("Trust this certificate") {
                            Task { await viewModel.trustPendingCertificate(using: seerrService) }
                        }
                        .disabled(viewModel.isWorking)
                    }
                }
                .duskSettingsRowBackground()
            }

            Section {
                if seerrService.isConnected {
                    Button("Disconnect", role: .destructive) {
                        Task { await viewModel.disconnect(using: seerrService) }
                    }
                    .disabled(viewModel.isWorking)
                } else {
                    Button {
                        Task { await viewModel.prepareConnection(using: seerrService) }
                    } label: {
                        HStack {
                            Text("Connect with \(seerrService.accountName)")
                            Spacer()
                            if viewModel.isWorking {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(viewModel.isWorking || viewModel.serverURL.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .duskSettingsRowBackground()
        }
        .duskSettingsFormBackgroundHidden()
    }
    #endif

    #if os(tvOS)
    private var tvContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TVSettingsMetrics.sectionSpacing) {
                TVSettingsPageTitle("Seerr")
                TVSettingsSection(title: "Server") {
                    TVSettingsURLFieldRow(
                        prompt: "Server URL",
                        text: $viewModel.serverURL,
                        isDisabled: seerrService.isConnected || viewModel.isWorking,
                        alertMessage: "Enter the address you use for Seerr, for example \(SeerrServerURL.placeholder)."
                    )

                    tvRowDivider
                    connectionRow
                }

                if let errorMessage = connectionError {
                    TVSettingsSection(title: "Connection") {
                        Text(errorMessage)
                            .font(DuskFont.TV.rowValue)
                            .foregroundStyle(Color.duskTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(
                                maxWidth: .infinity,
                                minHeight: TVSettingsMetrics.rowMinHeight,
                                alignment: .leading
                            )
                        if viewModel.showsTrustCertificate {
                            tvRowDivider
                            TVSettingsActionRow(
                                title: "Trust this certificate",
                                isLoading: viewModel.isWorking
                            ) {
                                Task { await viewModel.trustPendingCertificate(using: seerrService) }
                            }
                        }
                    }
                }

                TVSettingsSection(
                    title: "Account",
                    footer: seerrService.passwordPrompt == nil
                        ? "Each Plex Home user and server has its own connection."
                        : "Each \(seerrService.accountName) user and server has its own connection."
                ) {
                    if seerrService.isConnected {
                        TVSettingsActionRow(
                            title: "Disconnect",
                            tint: .red,
                            role: .destructive,
                            isLoading: viewModel.isWorking
                        ) {
                            Task { await viewModel.disconnect(using: seerrService) }
                        }
                    } else {
                        TVSettingsActionRow(
                            title: "Connect with \(seerrService.accountName)",
                            isLoading: viewModel.isWorking
                        ) {
                            Task { await viewModel.prepareConnection(using: seerrService) }
                        }
                    }
                }
            }
            .frame(maxWidth: 980, alignment: .leading)
            .padding(.horizontal, 60)
            .padding(.top, 48)
            .padding(.bottom, 88)
        }
    }
    #endif

    private var connectionRow: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Status")
                    .duskFont(tvOnly: DuskFont.TV.rowTitle)
                    .foregroundStyle(Color.duskTextPrimary)
                Text(connectionError != nil ? "Couldn't connect" : seerrService.connectionSubtitle)
                    .font(DuskFont.caption(ios: .caption))
                    .foregroundStyle(Color.duskTextSecondary)
            }
            Spacer()
            ConnectionStatusDot(tone: seerrStatusTone)
        }
        .frame(minHeight: 52)
    }

    /// The error under Connection; the status line follows it rather than
    /// still saying "Not configured" beside it.
    private var connectionError: String? {
        viewModel.errorMessage ?? seerrService.lastConnectionError
    }

    private var seerrStatusTone: ConnectionStatusTone {
        if connectionError != nil { return .bad }
        return seerrService.isConnected ? .good : .neutral
    }

    private var tvRowDivider: some View {
        Rectangle()
            .fill(Color.duskTextSecondary.opacity(0.16))
            .frame(height: 1)
    }
}
