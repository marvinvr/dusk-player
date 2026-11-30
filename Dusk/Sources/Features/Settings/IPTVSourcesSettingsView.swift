import SwiftUI

/// Settings › Live TV › IPTV Sources: the list, plus Add IPTV Source.
struct IPTVSourcesSettingsView: View {
    @Environment(IPTVService.self) private var iptvService

    var body: some View {
        Group {
            #if os(tvOS)
            tvContent
            #else
            iosContent
            #endif
        }
        .duskSettingsPageBackground()
        .duskNavigationTitle("IPTV Sources")
        .task {
            iptvService.syncProfile()
            await iptvService.load()
        }
    }

    #if !os(tvOS)
    private var iosContent: some View {
        List {
            if !iptvService.sources.isEmpty {
                Section {
                    ForEach(iptvService.sources) { source in
                        NavigationLink {
                            IPTVSourceEditorView(source: source)
                        } label: {
                            sourceLabel(source)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            iptvService.delete(iptvService.sources[index])
                        }
                    }
                    .onMove { iptvService.move(fromOffsets: $0, toOffset: $1) }
                } header: {
                    Text("Sources")
                        .foregroundStyle(Color.duskTextSecondary)
                }
                .duskSettingsRowBackground()
            }

            Section {
                NavigationLink {
                    IPTVSourceEditorView(source: nil)
                } label: {
                    Label("Add IPTV Source", systemImage: "plus")
                        .foregroundStyle(Color.duskTextPrimary)
                }
            } footer: {
                Text(Self.footerText)
                    .foregroundStyle(Color.duskTextSecondary)
            }
            .duskSettingsRowBackground()
        }
        .duskSettingsFormBackgroundHidden()
        #if !os(macOS)
        // The Mac reorders by dragging a row, no edit mode.
        .toolbar {
            if iptvService.sources.count > 1 {
                EditButton()
            }
        }
        #endif
    }

    private func sourceLabel(_ source: IPTVSource) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(source.name)
                .foregroundStyle(Color.duskTextPrimary)
            Text(iptvService.status(for: source))
                .font(.caption)
                .foregroundStyle(Color.duskTextSecondary)
                .lineLimit(2)
        }
    }
    #endif

    #if os(tvOS)
    private var tvContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TVSettingsMetrics.sectionSpacing) {
                TVSettingsPageTitle("IPTV Sources")
                if !iptvService.sources.isEmpty {
                    TVSettingsSection(title: "Sources") {
                        ForEach(Array(iptvService.sources.enumerated()), id: \.element.id) { index, source in
                            if index > 0 { tvRowDivider }
                            TVSettingsNavigationRow(
                                title: source.name,
                                detail: iptvService.status(for: source)
                            ) {
                                IPTVSourceEditorView(source: source)
                            }
                        }
                    }
                }

                TVSettingsSection(title: "Add", footer: Self.footerText) {
                    TVSettingsNavigationRow(title: "Add IPTV Source") {
                        IPTVSourceEditorView(source: nil)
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
    #endif

    static let footerText = "IPTV channels always play in Apple’s player."
}

/// Add or edit one source. A new source is only created on Save. A source
/// is either a playlist (M3U URL, XMLTV URL, optional header) or a server
/// login (server URL, username, password), which is checked with the server
/// before it is saved.
struct IPTVSourceEditorView: View {
    @Environment(IPTVService.self) private var iptvService
    @Environment(\.dismiss) private var dismiss

    let source: IPTVSource?

    enum Kind: String, CaseIterable, Identifiable {
        case playlist, serverLogin

        var id: Self { self }

        var title: String {
            switch self {
            case .playlist: "Playlist"
            case .serverLogin: "Server Login"
            }
        }
    }

    @State private var kind: Kind
    @State private var name = ""
    @State private var playlistURL = ""
    @State private var guideURL = ""
    @State private var headerName = ""
    @State private var headerValue = ""
    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var didLoad = false
    @State private var confirmsDelete = false
    @State private var isChecking = false
    @State private var loginError: String?

    init(source: IPTVSource?, initialKind: Kind = .playlist) {
        self.source = source
        _kind = State(initialValue: source.map { $0.isServerLogin ? .serverLogin : .playlist } ?? initialKind)
    }

    var body: some View {
        Group {
            #if os(tvOS)
            tvContent
            #else
            iosContent
            #endif
        }
        .duskSettingsPageBackground()
        .duskNavigationTitle(source == nil ? "Add IPTV Source" : "Edit Source")
        .onAppear(perform: loadDraft)
        .onChange(of: [serverURL, username, password, kind.rawValue]) { loginError = nil }
        .confirmationDialog(
            "Delete \(source?.name ?? "this source")?",
            isPresented: $confirmsDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let source { iptvService.delete(source) }
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    #if !os(tvOS)
    private var iosContent: some View {
        Form {
            #if !os(macOS)
            if source == nil {
                Section {
                    kindPicker
                        .pickerStyle(.segmented)
                        .labelsHidden()
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            #endif

            Section {
                #if os(macOS)
                // A Mac form row: "Type" with a pop-up, like System Settings.
                if source == nil { kindPicker }
                #endif
                TextField("Name", text: $name, prompt: Text("My IPTV"))
                switch kind {
                case .playlist:
                    urlField("M3U URL", text: $playlistURL, prompt: "https://example.com/playlist.m3u")
                    urlField("XMLTV URL", text: $guideURL, prompt: "Optional")
                case .serverLogin:
                    urlField("Server URL", text: $serverURL, prompt: "http://example.com:8080")
                    TextField("Username", text: $username, prompt: Text("Username"))
                        #if !os(macOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password, prompt: Text("Password"))
                }
            } header: {
                Text("Source")
            } footer: {
                if kind == .playlist {
                    Text(Self.guideFooter)
                }
            }
            .duskSettingsRowBackground()

            if kind == .playlist {
                Section {
                    TextField("Header Name", text: $headerName, prompt: Text(IPTVSource.defaultHeaderName))
                        #if !os(macOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    SecureField("Value", text: $headerValue, prompt: Text("Bearer …"))
                        #if !os(macOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                } header: {
                    Text("Request Header")
                } footer: {
                    Text(Self.headerFooter)
                }
                .duskSettingsRowBackground()
            }

            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(loginError == nil ? Color.duskTextSecondary : Color.red)
                }
                .duskSettingsRowBackground()
            }

            if source != nil {
                Section {
                    Button("Delete Source", role: .destructive) { confirmsDelete = true }
                }
                .duskSettingsRowBackground()
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .duskSettingsFormBackgroundHidden()
        .disabled(isChecking)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isChecking {
                    ProgressView()
                } else {
                    Button("Save") { save() }
                        .disabled(draftSource == nil)
                }
            }
        }
    }

    private var kindPicker: some View {
        Picker("Type", selection: $kind) {
            ForEach(Kind.allCases) { Text($0.title).tag($0) }
        }
    }

    private func urlField(_ title: String, text: Binding<String>, prompt: String) -> some View {
        TextField(title, text: text, prompt: Text(prompt))
            #if !os(macOS)
            .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()
            #if !os(macOS)
            .keyboardType(.URL)
            #endif
    }
    #endif

    #if os(tvOS)
    private var tvContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TVSettingsMetrics.sectionSpacing) {
                TVSettingsPageTitle(source == nil ? "Add IPTV Source" : "Edit Source")
                TVSettingsSection(
                    title: "Source",
                    footer: kind == .playlist ? Self.guideFooter : nil
                ) {
                    if source == nil {
                        TVSettingsMenuRow(
                            title: "Type",
                            options: Kind.allCases,
                            selection: $kind,
                            selectedTitle: kind.title,
                            optionTitle: \.title
                        )
                        tvRowDivider
                    }
                    TVSettingsURLFieldRow(
                        prompt: "Name",
                        text: $name,
                        isDisabled: isChecking,
                        alertTitle: "Name",
                        alertMessage: "How the source is titled in Live TV.",
                        isURL: false
                    )
                    tvRowDivider
                    switch kind {
                    case .playlist:
                        TVSettingsURLFieldRow(
                            prompt: "M3U URL",
                            text: $playlistURL,
                            isDisabled: false,
                            alertTitle: "M3U URL",
                            alertMessage: "The address of the channel playlist, for example https://example.com/playlist.m3u."
                        )
                        tvRowDivider
                        TVSettingsURLFieldRow(
                            prompt: "XMLTV URL",
                            text: $guideURL,
                            isDisabled: false,
                            alertTitle: "XMLTV URL",
                            alertMessage: "Optional. The address of the program guide."
                        )
                    case .serverLogin:
                        TVSettingsURLFieldRow(
                            prompt: "Server URL",
                            text: $serverURL,
                            isDisabled: isChecking,
                            alertTitle: "Server URL",
                            alertMessage: "For example http://example.com:8080."
                        )
                        tvRowDivider
                        TVSettingsURLFieldRow(
                            prompt: "Username",
                            text: $username,
                            isDisabled: isChecking,
                            alertTitle: "Username",
                            alertMessage: "The username of your IPTV account.",
                            isURL: false
                        )
                        tvRowDivider
                        TVSettingsURLFieldRow(
                            prompt: "Password",
                            text: $password,
                            isDisabled: isChecking,
                            alertTitle: "Password",
                            alertMessage: "Stored in the Keychain.",
                            isURL: false,
                            isSecure: true
                        )
                    }
                }

                if kind == .playlist {
                    TVSettingsSection(title: "Request Header", footer: Self.headerFooter) {
                        TVSettingsURLFieldRow(
                            prompt: "Header Name",
                            text: $headerName,
                            isDisabled: false,
                            alertTitle: "Header Name",
                            alertMessage: "For example \(IPTVSource.defaultHeaderName).",
                            isURL: false
                        )
                        tvRowDivider
                        TVSettingsURLFieldRow(
                            prompt: "Value",
                            text: $headerValue,
                            isDisabled: false,
                            alertTitle: "Header Value",
                            alertMessage: "Stored in the Keychain.",
                            isURL: false,
                            isSecure: true
                        )
                    }
                }

                TVSettingsSection(
                    title: "Save",
                    footer: statusMessage,
                    footerColor: loginError == nil ? Color.duskTextSecondary : Color.red
                ) {
                    TVSettingsActionRow(
                        title: source == nil ? "Add Source" : "Save Changes",
                        isLoading: isChecking
                    ) { save() }
                        .disabled(draftSource == nil || isChecking)
                    if source != nil {
                        tvRowDivider
                        TVSettingsActionRow(title: "Delete Source", tint: .red, role: .destructive) {
                            confirmsDelete = true
                        }
                        .disabled(isChecking)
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
    #endif

    private static let guideFooter = "Leave XMLTV empty to use the guide named in the playlist’s url-tvg header."
    private static let headerFooter = "Optional, sent with every request for this source."

    // MARK: - Draft

    private func loadDraft() {
        guard !didLoad else { return }
        didLoad = true
        guard let source else { return }
        name = source.name
        if let user = source.serverUsername {
            serverURL = source.playlistURL.absoluteString
            username = user
            password = iptvService.password(for: source) ?? ""
        } else {
            playlistURL = source.playlistURL.absoluteString
            guideURL = source.guideURL?.absoluteString ?? ""
            headerName = source.headerName ?? ""
            headerValue = iptvService.headerValue(for: source) ?? ""
        }
        #if DEBUG
        if ScreenshotMode.checksIPTVLoginOnAppear { save(forcesCheck: true) }
        #endif
    }

    private var trimmedHeaderName: String? {
        headerName.trimmingCharacters(in: .whitespaces).nilIfEmpty
    }

    /// The source Save would store, or nil while the draft is incomplete.
    private var draftSource: IPTVSource? {
        guard let name = name.trimmingCharacters(in: .whitespaces).nilIfEmpty else { return nil }
        switch kind {
        case .playlist:
            guard let playlist = M3UParser.httpURL(playlistURL) else { return nil }
            let guideText = guideURL.trimmingCharacters(in: .whitespaces)
            let guide = M3UParser.httpURL(guideText)
            guard guideText.isEmpty || guide != nil else { return nil }
            // A value without a name would never be sent; take the usual one.
            let header = trimmedHeaderName
                ?? (headerValue.isEmpty ? nil : IPTVSource.defaultHeaderName)
            return IPTVSource(
                id: source?.id ?? UUID(),
                name: name,
                playlistURL: playlist,
                guideURL: guide,
                headerName: header
            )
        case .serverLogin:
            guard let server = IPTVServerLogin.serverURL(from: serverURL),
                  let user = username.trimmingCharacters(in: .whitespaces).nilIfEmpty,
                  !password.isEmpty else { return nil }
            return IPTVSource(id: source?.id ?? UUID(), name: name, playlistURL: server, serverUsername: user)
        }
    }

    /// The failed login check, else what is wrong with the draft.
    private var statusMessage: String? {
        loginError ?? validationMessage
    }

    private var validationMessage: String? {
        switch kind {
        case .playlist:
            if !playlistURL.isEmpty, M3UParser.httpURL(playlistURL) == nil {
                return "The M3U URL must be an http or https address."
            }
            let guideText = guideURL.trimmingCharacters(in: .whitespaces)
            if !guideText.isEmpty, M3UParser.httpURL(guideText) == nil {
                return "The XMLTV URL must be an http or https address."
            }
        case .serverLogin:
            if !serverURL.trimmingCharacters(in: .whitespaces).isEmpty, IPTVServerLogin.serverURL(from: serverURL) == nil {
                return "The server URL must be an http or https address."
            }
        }
        return nil
    }

    /// A server login is checked with the server first, unless only its
    /// name changed.
    private func save(forcesCheck: Bool = false) {
        guard let draft = draftSource else { return }
        guard let user = draft.serverUsername else {
            iptvService.save(draft, headerValue: headerValue)
            dismiss()
            return
        }
        let storedPassword = source.flatMap { iptvService.password(for: $0) }
        let loginChanged = source?.playlistURL != draft.playlistURL
            || source?.serverUsername != user
            || storedPassword != password
        guard loginChanged || forcesCheck else {
            iptvService.save(draft, headerValue: nil, password: password)
            dismiss()
            return
        }
        let password = password
        isChecking = true
        loginError = nil
        Task {
            defer { isChecking = false }
            do {
                try await iptvService.checkLogin(server: draft.playlistURL, username: user, password: password)
                #if DEBUG
                if ScreenshotMode.checksIPTVLoginOnAppear { return }
                #endif
                iptvService.save(draft, headerValue: nil, password: password)
                dismiss()
            } catch {
                loginError = error.localizedDescription
            }
        }
    }
}

#if DEBUG
/// Screenshot mode's `iptvAddLogin` / `iptvEditSource` screens.
struct IPTVScreenshotSourceEditor: View {
    @Environment(IPTVService.self) private var iptvService
    let editsFirst: Bool

    var body: some View {
        if editsFirst {
            if let source = iptvService.sources.first {
                IPTVSourceEditorView(source: source)
            }
        } else {
            // `-DuskScreenshotIPTVFormKind playlist` shows the playlist side.
            IPTVSourceEditorView(
                source: nil,
                initialKind: UserDefaults.standard.string(forKey: "DuskScreenshotIPTVFormKind")
                    .flatMap(IPTVSourceEditorView.Kind.init(rawValue:)) ?? .serverLogin
            )
        }
    }
}
#endif
