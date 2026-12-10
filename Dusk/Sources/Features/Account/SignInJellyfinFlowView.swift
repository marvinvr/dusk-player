import SwiftUI

/// Jellyfin's sign-in steps inside the sign-in host (`SignInView`): the
/// server address, then a Quick Connect code approved in Jellyfin on another
/// device when the server has Quick Connect on, or a user name and password.
struct SignInJellyfinFlowView: View {
    @Environment(MediaService.self) private var media
    let flow: JellyfinSignInFlow
    /// Back to the host's welcome screen.
    let onCancel: () -> Void
    /// Where a finished sign-in goes; nil makes the user the primary account.
    /// Add Server links it instead (`SignInAddServerView`).
    private let onComplete: ((JellyfinSignInFlow.Result) async throws -> Void)?
    /// Add Server: refuses a server already in Dusk at the address step.
    private let refusesServer: ((String) -> Bool)?

    init(
        flow: JellyfinSignInFlow,
        onComplete: ((JellyfinSignInFlow.Result) async throws -> Void)? = nil,
        refusesServer: ((String) -> Bool)? = nil,
        onCancel: @escaping () -> Void
    ) {
        self.flow = flow
        self.onComplete = onComplete
        self.refusesServer = refusesServer
        self.onCancel = onCancel
    }

    fileprivate enum Step: Hashable {
        case credentials(JellyfinSignInFlow.Server)
        case quickConnect(JellyfinSignInFlow.Server)
    }

    @State private var path: [Step] = []
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var error: String?
    @State private var quickConnect: JellyfinQuickConnectSession?
    /// Bumped by "New Code" to restart the code screen's session.
    @State private var quickConnectAttempt = 0
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case address, username, password
    }

    var body: some View {
        content
            #if DEBUG
            .task {
                // `-DuskSignInAddress <address>` (with `-DuskSignInFlow
                // jellyfin`): submits it at launch, for simulator screenshots.
                guard address.isEmpty, path.isEmpty,
                      let debugAddress = UserDefaults.standard.string(forKey: "DuskSignInAddress") else { return }
                address = debugAddress
                submitAddress()
            }
            #endif
    }

    // MARK: - Actions

    private func submitAddress() {
        guard !isWorking else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                let server = try await flow.connect(to: address)
                if refusesServer?(JellyfinID.normalized(server.info.id)) == true {
                    throw JellyfinSignInFlow.Failure.serverAlreadyAdded
                }
                path = [server.quickConnectEnabled ? .quickConnect(server) : .credentials(server)]
            } catch {
                if !Self.isAddressMistake(error) {
                    Self.report(.jellyfinSignIn, error, target: JellyfinAddress.candidates(for: address))
                }
                self.error = Self.message(for: error)
                #if !os(tvOS)
                focusedField = .address
                #endif
            }
        }
    }

    private func signIn(to server: JellyfinSignInFlow.Server) {
        guard !isWorking else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                let result = try await flow.signIn(
                    to: server,
                    username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                    password: password
                )
                try await complete(result)
            } catch {
                if !Self.isUnreported(error) {
                    Self.report(.jellyfinSignIn, error, target: [server.baseURL])
                }
                self.error = Self.message(for: error)
                #if !os(tvOS)
                focusedField = .password
                #endif
            }
        }
    }

    /// A typo, or a server that is in Dusk already, is not a failure worth
    /// reporting.
    private static func isUnreported(_ error: any Error) -> Bool {
        guard let failure = error as? JellyfinSignInFlow.Failure else { return false }
        return failure == .wrongCredentials || failure == .serverAlreadyAdded
    }

    /// A `sign_in_failed` report, with whether the server is on the LAN
    /// (`target_private`), never its address.
    private static func report(_ reason: AnalyticsErrorReason, _ error: any Error, target: [URL]) {
        ErrorReporter.reportSignInFailure(
            reason: reason, error: error, targetPrivate: LocalNetworkAccess.requiresPermission(anyOf: target)
        )
    }

    private static func message(for error: any Error) -> String {
        (JellyfinSignInFlow.Failure.localNetworkDenial(in: error) ?? error).localizedDescription
    }

    /// The error is denied Local Network access: iOS offers Open Settings.
    private var needsLocalNetwork: Bool {
        error == LocalNetworkAccess.deniedMessage
            || quickConnect?.phase == .failed(LocalNetworkAccess.deniedMessage)
    }

    private static func isAddressMistake(_ error: any Error) -> Bool {
        guard let failure = error as? JellyfinSignInFlow.Failure else { return false }
        return failure == .invalidAddress || failure == .serverAlreadyAdded
    }

    private func complete(_ result: JellyfinSignInFlow.Result) async throws {
        if let onComplete {
            try await onComplete(result)
        } else {
            try await media.completeJellyfinSignIn(result)
        }
    }

    /// Runs one code screen session; it stops on its own when the code
    /// screen goes away (the view's `task`).
    private func runQuickConnect(on server: JellyfinSignInFlow.Server) async {
        let session = flow.quickConnectSession(on: server)
        quickConnect = session
        error = nil
        guard let result = await session.run() else {
            if session.phase == .disabled {
                path = [.credentials(server)]
            } else if let failure = session.failure {
                Self.report(.jellyfinQuickConnect, failure, target: [server.baseURL])
            }
            return
        }
        do {
            try await complete(result)
        } catch {
            if !Self.isUnreported(error) {
                Self.report(.jellyfinQuickConnect, error, target: [server.baseURL])
            }
            self.error = Self.message(for: error)
        }
    }

    private func useQuickConnect(on server: JellyfinSignInFlow.Server) {
        error = nil
        quickConnect = nil
        path = [.quickConnect(server)]
    }

    private func usePassword(on server: JellyfinSignInFlow.Server) {
        error = nil
        quickConnect = nil
        path = [.credentials(server)]
    }

    /// The line under the code, and whether something is still pending.
    private var quickConnectStatus: (text: String, isWaiting: Bool) {
        switch quickConnect?.phase {
        case nil, .requesting: ("Getting a code…", true)
        case .waiting: ("Waiting for approval…", true)
        case .expired: ("This code expired.", false)
        case .disabled: ("Quick Connect is off on this server.", false)
        case let .failed(message): (message, false)
        }
    }

    /// The QR code's link to the server's approval page, while a code waits.
    private func quickConnectQRPayload(_ server: JellyfinSignInFlow.Server) -> String? {
        quickConnect?.code.flatMap { server.quickConnectApprovalURL(code: $0)?.absoluteString }
    }

    private var trimmedAddress: String {
        address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Layout

    #if os(tvOS)
    @ViewBuilder
    private var content: some View {
        ZStack {
            Color.duskBackground.ignoresSafeArea()

            switch path.last {
            case nil:
                tvAddress
            case let .credentials(server):
                tvCredentials(server)
            case let .quickConnect(server):
                tvQuickConnect(server)
            }
        }
        .onExitCommand(perform: goBack)
        .animation(.default, value: path)
    }

    private func goBack() {
        error = nil
        guard !path.isEmpty else {
            onCancel()
            return
        }
        if case .quickConnect = path.last { quickConnect = nil }
        path.removeLast()
    }

    private var tvAddress: some View {
        tvColumn(
            title: "Sign in with Jellyfin",
            subtitle: "Enter the address of your Jellyfin server."
        ) {
            TextField("Server Address", text: $address, prompt: Text("jellyfin.example.com"))
                .textContentType(.URL)
                .autocorrectionDisabled()
                .onSubmit(submitAddress)
                .frame(width: 760)
        } actions: {
            tvButton(isWorking ? "Connecting…" : "Continue", action: submitAddress)
                .disabled(trimmedAddress.isEmpty || isWorking)
        }
    }

    private func tvCredentials(_ server: JellyfinSignInFlow.Server) -> some View {
        tvColumn(title: server.name, subtitle: nil) {
            VStack(spacing: 20) {
                TextField("User Name", text: $username)
                    .textContentType(.username)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .onSubmit { signIn(to: server) }
            }
            .frame(width: 760)
        } actions: {
            tvButton(isWorking ? "Signing In…" : "Sign In") { signIn(to: server) }
                .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
            if server.quickConnectEnabled {
                tvButton("Use Quick Connect") { useQuickConnect(on: server) }
            }
        }
    }

    private func tvQuickConnect(_ server: JellyfinSignInFlow.Server) -> some View {
        let status = quickConnectStatus
        let showsQRCode = server.hasQuickConnectPage && status.isWaiting
        return VStack(spacing: 32) {
            SignInCodeScreen(
                title: "Sign in with Jellyfin",
                instructions: showsQRCode
                    ? Text("Scan the QR code with your phone, or open\nQuick Connect in Jellyfin and enter this code.")
                    : Text("In Jellyfin, open Quick Connect and enter this code."),
                code: quickConnect?.code,
                codeLength: 6,
                showsQRCode: showsQRCode,
                qrPayload: quickConnectQRPayload(server),
                status: status.text,
                isWaiting: status.isWaiting
            ) {
                if !status.isWaiting {
                    SignInCodeScreenButton(title: "New Code") { quickConnectAttempt += 1 }
                }
                SignInCodeScreenButton(title: "Sign in with Password") { usePassword(on: server) }
                SignInCodeScreenButton(title: "Cancel", action: goBack)
            }
            .fixedSize(horizontal: false, vertical: true)

            if let error {
                Text(error)
                    .font(DuskFont.TV.body)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: quickConnectAttempt) { await runQuickConnect(on: server) }
    }

    private func tvColumn<Fields: View, Actions: View>(
        title: String,
        subtitle: String?,
        @ViewBuilder fields: () -> Fields,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(spacing: 0) {
            Text(title)
                .font(DuskFont.TV.pageTitle)
                .foregroundStyle(Color.duskTextPrimary)
                .multilineTextAlignment(.center)

            if let subtitle {
                Text(subtitle)
                    .font(DuskFont.TV.pageSubtitle)
                    .foregroundStyle(Color.duskTextSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 12)
            }

            fields()
                .padding(.top, 48)

            if let error {
                Text(error)
                    .font(DuskFont.TV.body)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 900)
                    .padding(.top, 24)
            }

            VStack(spacing: 24) {
                actions()
            }
            .padding(.top, 48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func tvButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(DuskFont.TV.buttonLabel)
                .frame(minWidth: 380)
        }
        .detailHeroNativePrimaryButtonStyle()
    }
    #elseif os(macOS)
    /// One step at a time in a single page, no navigation stack: a pushed
    /// step brought its own toolbar (title, back chevron, buttons in the
    /// title bar) and did not follow the flow's state, so the code screen
    /// stayed on "Getting a code…".
    private var content: some View {
        ZStack {
            switch path.last {
            case nil:
                macAddress
                    .transition(.opacity)
            case let .credentials(server):
                macCredentials(server)
                    .transition(.opacity)
            case let .quickConnect(server):
                macQuickConnect(server)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Signed out it fills the window; Add Server and Sign In Again
            // are sheets on the system background.
            if onComplete == nil {
                Color.duskBackground.ignoresSafeArea()
            }
        }
        .animation(.default, value: path)
        .onChange(of: path) { _, newPath in
            error = nil
            if !newPath.contains(where: { if case .quickConnect = $0 { true } else { false } }) {
                quickConnect = nil
            }
        }
    }

    private func goBack() {
        error = nil
        guard !path.isEmpty else {
            onCancel()
            return
        }
        path.removeLast()
    }

    private var macAddress: some View {
        MacSignInPage(title: "Jellyfin", subtitle: "Enter the address of your Jellyfin server.") {
            VStack(spacing: 10) {
                TextField("Server Address", text: $address, prompt: Text("jellyfin.example.com"))
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .address)
                    .onSubmit(submitAddress)
                    .macSignInField()
                MacSignInError(message: error)
            }
        } actions: {
            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
            macWorkingButton("Continue", action: submitAddress)
                .disabled(trimmedAddress.isEmpty || isWorking)
        }
        .onAppear { focusedField = .address }
    }

    private func macCredentials(_ server: JellyfinSignInFlow.Server) -> some View {
        MacSignInPage(title: server.name) {
            VStack(spacing: 10) {
                TextField("User Name", text: $username, prompt: Text("User Name"))
                    .textContentType(.username)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .username)
                    .onSubmit { focusedField = .password }
                    .macSignInField()
                SecureField("Password", text: $password, prompt: Text("Password"))
                    .textContentType(.password)
                    .focused($focusedField, equals: .password)
                    .onSubmit { signIn(to: server) }
                    .macSignInField()
                MacSignInError(message: error)
            }
        } actions: {
            Button("Back", action: goBack)
                .keyboardShortcut(.cancelAction)
            macWorkingButton("Sign In") { signIn(to: server) }
                .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
        } footer: {
            if server.quickConnectEnabled {
                MacSignInLinkButton("Use Quick Connect") { useQuickConnect(on: server) }
            }
        }
        .onAppear { focusedField = username.isEmpty ? .username : .password }
    }

    /// The code like Plex's link code, the QR code's place kept while the
    /// code loads or after it expired, so nothing moves when it arrives.
    private func macQuickConnect(_ server: JellyfinSignInFlow.Server) -> some View {
        let status = quickConnectStatus
        let code = quickConnect?.code
        let showsQR = showsQRCode(server)
        let qrImage = showsQR && status.isWaiting
            ? quickConnectQRPayload(server).flatMap(SignInQRCode.image(for:))
            : nil
        return MacSignInPage(
            title: server.name,
            subtitle: showsQR
                ? "Scan the QR code, or open Quick Connect in Jellyfin and enter this code."
                : "In Jellyfin, open Quick Connect and enter this code."
        ) {
            VStack(spacing: 14) {
                Text(code ?? "······")
                    .font(.system(size: 34, weight: .semibold, design: .monospaced))
                    .tracking(6)
                    .foregroundStyle(code == nil || !status.isWaiting ? .secondary : .primary)
                    .textSelection(.enabled)
                    .accessibilityLabel(code.map { $0.map(String.init).joined(separator: " ") } ?? "")

                if showsQR {
                    ZStack {
                        if let qrImage {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(.white)
                            Image(decorative: qrImage, scale: 1)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .padding(10)
                        } else {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(.quaternary)
                        }
                    }
                    .frame(width: 140, height: 140)
                }

                HStack(spacing: 8) {
                    if status.isWaiting {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(status.text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                MacSignInError(message: error)
            }
        } actions: {
            Button("Back", action: goBack)
                .keyboardShortcut(.cancelAction)
            if !status.isWaiting {
                Button("New Code") { quickConnectAttempt += 1 }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        } footer: {
            MacSignInLinkButton("Sign in with Password") { usePassword(on: server) }
        }
        .task(id: quickConnectAttempt) { await runQuickConnect(on: server) }
    }

    /// The QR code is for a phone; the Mac always shows it when the server
    /// serves the approval page.
    private func showsQRCode(_ server: JellyfinSignInFlow.Server) -> Bool {
        server.hasQuickConnectPage
    }

    /// The step's default button; a spinner beside the row while it works,
    /// so the buttons do not move.
    private func macWorkingButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(minWidth: 64)
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .overlay(alignment: .trailing) {
            if isWorking {
                ProgressView()
                    .controlSize(.small)
                    .offset(x: 28)
            }
        }
    }
    #else
    private var content: some View {
        NavigationStack(path: $path) {
            addressForm
                .navigationDestination(for: Step.self) { step in
                    switch step {
                    case let .credentials(server):
                        credentialsForm(server)
                    case let .quickConnect(server):
                        quickConnectPage(server)
                    }
                }
        }
        .onChange(of: path) { _, newPath in
            error = nil
            if !newPath.contains(where: { if case .quickConnect = $0 { true } else { false } }) {
                quickConnect = nil
            }
        }
    }

    private var addressForm: some View {
        Form {
            Section {
                TextField("Server Address", text: $address, prompt: Text("jellyfin.example.com"))
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .submitLabel(.continue)
                    #endif
                    .focused($focusedField, equals: .address)
                    .onSubmit(submitAddress)
            } footer: {
                errorFooter
            }
            .duskSettingsRowBackground()
        }
        .jellyfinSignInFormStyle()
        .navigationTitle("Jellyfin")
        .onAppear { focusedField = .address }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", action: onCancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                workingButton("Continue", action: submitAddress)
                    .disabled(trimmedAddress.isEmpty || isWorking)
            }
        }
    }

    private func credentialsForm(_ server: JellyfinSignInFlow.Server) -> some View {
        Form {
            Section {
                TextField("User Name", text: $username)
                    .textContentType(.username)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.next)
                    #endif
                    .focused($focusedField, equals: .username)
                    .onSubmit { focusedField = .password }
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    #if os(iOS)
                    .submitLabel(.go)
                    #endif
                    .focused($focusedField, equals: .password)
                    .onSubmit { signIn(to: server) }
            } footer: {
                errorFooter
            }
            .duskSettingsRowBackground()

            if server.quickConnectEnabled {
                Section {
                    Button("Use Quick Connect") { useQuickConnect(on: server) }
                }
                .duskSettingsRowBackground()
            }
        }
        .jellyfinSignInFormStyle()
        .navigationTitle(server.name)
        .onAppear { focusedField = username.isEmpty ? .username : .password }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                workingButton("Sign In") { signIn(to: server) }
                    .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
            }
        }
    }

    /// The Quick Connect code, large like the Plex link code, with the
    /// password as the way out.
    private func quickConnectPage(_ server: JellyfinSignInFlow.Server) -> some View {
        let status = quickConnectStatus
        let code = quickConnect?.code
        let qrImage = showsQRCode(server) ? quickConnectQRPayload(server).flatMap(SignInQRCode.image(for:)) : nil
        return VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 20) {
                Text(qrImage == nil
                     ? "In Jellyfin, open Quick Connect and enter this code."
                     : "Scan the QR code, or open Quick Connect in Jellyfin and enter this code.")
                    .font(.callout)
                    .foregroundStyle(Color.duskTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(code ?? "······")
                    .font(.system(size: 44, weight: .bold, design: .monospaced))
                    .tracking(8)
                    .foregroundStyle(code == nil ? Color.duskTextSecondary : Color.duskTextPrimary)
                    .textSelection(.enabled)
                    .accessibilityLabel(code.map { $0.map(String.init).joined(separator: " ") } ?? "")

                if let qrImage {
                    Image(decorative: qrImage, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(14)
                        .frame(width: 180, height: 180)
                        .background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }

                HStack(spacing: 8) {
                    if status.isWaiting {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(status.text)
                        .font(.callout)
                        .foregroundStyle(Color.duskTextSecondary)
                        .multilineTextAlignment(.center)
                }

                if let error {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }

                if needsLocalNetwork {
                    LocalNetworkSettingsButton()
                        .font(.callout.weight(.semibold))
                }
            }

            Spacer()

            VStack(spacing: 12) {
                if !status.isWaiting {
                    Button {
                        quickConnectAttempt += 1
                    } label: {
                        Text("New Code")
                            .font(DuskFont.buttonLabel(ios: .headline))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .foregroundStyle(Color.duskPrimaryActionLabel)
                    }
                    .detailHeroNativePrimaryButtonStyle()
                }
                Button {
                    usePassword(on: server)
                } label: {
                    Text("Sign in with Password")
                        .font(DuskFont.buttonLabel(ios: .headline))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .detailHeroNativeSecondaryButtonStyle()
            }
            .frame(maxWidth: 420)
            .padding(.bottom, 40)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.duskBackground.ignoresSafeArea())
        .navigationTitle(server.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task(id: quickConnectAttempt) { await runQuickConnect(on: server) }
    }

    /// Not on iPhone: the phone in hand is the one that would scan it.
    private func showsQRCode(_ server: JellyfinSignInFlow.Server) -> Bool {
        guard server.hasQuickConnectPage else { return false }
        return UIDevice.current.userInterfaceIdiom == .pad
    }

    @ViewBuilder
    private var errorFooter: some View {
        if let error {
            VStack(alignment: .leading, spacing: 8) {
                Text(error)
                    .foregroundStyle(.red)
                if needsLocalNetwork {
                    LocalNetworkSettingsButton()
                        .font(.footnote.weight(.semibold))
                }
            }
        }
    }

    private func workingButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if isWorking {
                ProgressView()
            } else {
                Text(title)
            }
        }
    }
    #endif
}

#if os(iOS)
private extension View {
    /// The settings forms' look: grouped, on the Dusk background.
    func jellyfinSignInFormStyle() -> some View {
        self
            .navigationBarTitleDisplayMode(.inline)
            .duskSettingsFormBackgroundHidden()
            .duskSettingsPageBackground()
    }
}
#endif

#if os(macOS)
private extension View {
    /// A sign-in field: a standard rounded field at one width, text leading.
    func macSignInField() -> some View {
        self
            .textFieldStyle(.roundedBorder)
            .controlSize(.large)
            .multilineTextAlignment(.leading)
            .frame(width: 300)
    }
}
#endif
