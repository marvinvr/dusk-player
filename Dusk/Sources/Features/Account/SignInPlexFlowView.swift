import SwiftUI

/// Plex's sign-in steps inside the sign-in host (`SignInView`): a plex.tv PIN
/// approved in the browser (iOS, macOS) or with the plex.tv/link code and QR
/// code (tvOS), polled until it carries the account token.
///
/// Signed out, the token ends in `MediaService.completeSignIn`. From Add
/// Server (`adding`) the account joins the roster beside the others
/// (docs/accounts/equal-accounts-plan.md §5): an account already in Dusk is
/// refused, an account with a Plex Home picks its member once, and nothing is
/// stored before `MediaService.addAccount`.
struct SignInPlexFlowView: View {
    /// Add Server's ends of the flow. Sign In Again uses it too, with the
    /// account's identity, so the token can only land on that account.
    struct Adding {
        /// Only this account (its plex.tv uuid) is accepted: Sign In Again.
        var accountIdentity: String? = nil
        /// Sign In Again: the account's name, which the screen names.
        var accountName: String? = nil
        /// Leaves the flow; nothing was stored.
        let onCancel: () -> Void
        /// The account is in the roster.
        let onAdded: () -> Void
    }

    /// Sign In Again signed in to another account than the one it was for.
    private struct OtherAccount: LocalizedError {
        var errorDescription: String? { "This is a different Plex account." }
    }

    /// A Plex Home's members, waiting for the one-time pick.
    private struct MemberPick {
        let token: String
        let members: [PlexHomeUser]
    }

    @Environment(MediaService.self) private var media
    let flow: PlexSignInFlow
    /// The other providers' entries on the welcome screen, under Plex's own.
    var otherFlows: [SignInHostEntry] = []
    /// Add Server; nil on the signed-out screen.
    var adding: Adding? = nil
    @Environment(\.openURL) private var openURL
    @State private var linkPinCode: String?
    @State private var isSigningIn = false
    @State private var error: String?
    /// The account is in Dusk already: trying again cannot help.
    @State private var isDuplicate = false
    @State private var pollingTask: Task<Void, Never>?
    @State private var authURL: URL?
    @State private var memberPick: MemberPick?
    /// The approved account is being checked and added.
    @State private var isFinishing = false
    /// The flow went away (Cancel, a dismissed sheet): a pick still in flight
    /// must not add the account.
    @State private var isGone = false
    /// Add Server starts the sign-in on arrival, once.
    @State private var hasStarted = false
    #if os(macOS)
    /// The user chose "Use a code" instead of the browser approval page.
    @State private var macUsesLinkCodeOnly = false
    @State private var macIsHoveringCodeLink = false
    #endif

    var body: some View {
        Group {
            if let memberPick, let adding {
                memberPicker(memberPick, adding: adding)
            } else {
                ZStack {
                    #if os(macOS)
                    // Add Server is a sheet over Settings: the system's
                    // background, like the Settings forms.
                    if adding == nil {
                        Color.duskBackground.ignoresSafeArea()
                    }
                    #else
                    Color.duskBackground.ignoresSafeArea()
                    #endif

                    signInContent
                }
                #if os(iOS)
                .sheet(isPresented: authSheetPresented) {
                    if let authURL {
                        DuskSafariView(url: authURL)
                    }
                }
                #endif
            }
        }
        .onDisappear {
            isGone = true
            pollingTask?.cancel()
        }
    }

    @ViewBuilder
    private var signInContent: some View {
        #if os(tvOS)
        if adding != nil {
            tvAddContent
        } else {
            tvSignInContent
        }
        #elseif os(macOS)
        if adding != nil {
            macAddContent
        } else {
            macSignInContent
        }
        #else
        if adding != nil {
            iosAddContent
        } else {
            iosSignInContent
        }
        #endif
    }

    // MARK: - Add Server

    /// The one-time Plex Home member pick: the existing picker, choosing for
    /// the account being added.
    private func memberPicker(_ pick: MemberPick, adding: Adding) -> some View {
        HomeUserPickerView(
            profiles: pick.members.map(\.profile),
            pick: HomeUserPickerView.Pick { profile, pin in
                guard let member = pick.members.first(where: { $0.profile.id == profile.id }) else { return }
                let memberToken = try await flow.memberToken(for: member, pin: pin, token: pick.token)
                let result = try await flow.result(token: pick.token, member: member, memberToken: memberToken)
                try await add(result, adding: adding)
            },
            onCancel: { leave(adding) }
        )
    }

    /// The approved account, from Add Server: refused when it is in Dusk
    /// already, the member pick when it has a Plex Home, else added.
    private func finishAdding(token: String, adding: Adding) async {
        isFinishing = true
        authURL = nil
        do {
            let result = try await flow.result(token: token)
            if let identity = adding.accountIdentity, identity != result.identity { throw OtherAccount() }
            if isInDusk(result) { throw AccountRosterError.duplicate }
            let members = try await flow.homeUsers(token: token)
            guard !Task.isCancelled else { return }
            if members.count > 1 {
                memberPick = MemberPick(token: token, members: members)
                return
            }
            try await add(result, adding: adding)
        } catch {
            guard !Task.isCancelled, !isGone else { return }
            if error as? AccountRosterError != .duplicate, !(error is OtherAccount) {
                ErrorReporter.reportSignInFailure(reason: .pinRequest, error: error, targetPrivate: false)
            }
            self.error = Self.message(for: error)
            isDuplicate = error as? AccountRosterError == .duplicate
            isSigningIn = false
            isFinishing = false
            linkPinCode = nil
        }
    }

    private func add(_ result: SignInResult, adding: Adding) async throws {
        guard !Task.isCancelled, !isGone else { throw CancellationError() }
        try await media.addAccount(result)
        adding.onAdded()
    }

    /// The account is signed in already. One that needs a new sign-in is
    /// let through: adding it again is its Sign In Again. `addAccount` has
    /// the last word; this only spares the member pick.
    private func isInDusk(_ result: SignInResult) -> Bool {
        media.signedInAccounts.contains { account in
            guard account.account.kind == result.kind else { return false }
            let identity = account.session.accountIdentity
                ?? media.accounts.entry(id: account.account.id)?.identity
            return identity == result.identity && !media.accountNeedsSignIn(account)
        }
    }

    private func leave(_ adding: Adding) {
        isGone = true
        cancelSignIn()
        adding.onCancel()
    }

    /// Add Server starts where the signed-out screen's button would.
    private func startOnce() async {
        guard !hasStarted else { return }
        hasStarted = true
        await signIn()
    }

    private func cancel() {
        if let adding {
            leave(adding)
        } else {
            cancelSignIn()
        }
    }

    #if os(iOS)
    /// The signed-out screen's waiting state under a navigation bar: the
    /// approval page opens at once, the plex.tv/link code below.
    private var iosAddContent: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()

                if let signInAgainPrompt {
                    Text(signInAgainPrompt)
                        .foregroundStyle(Color.duskTextPrimary)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }

                if isSigningIn {
                    VStack(spacing: 12) {
                        Text("Complete sign-in in the Plex page that opened, or go to")
                            .foregroundStyle(Color.duskTextSecondary)
                            .font(.callout)
                            .multilineTextAlignment(.center)

                        if let linkPinCode {
                            linkCodeContent(
                                code: linkPinCode,
                                titleFont: .headline,
                                codeFont: .system(.title, design: .monospaced, weight: .bold)
                            )
                        }
                    }
                    .padding(.horizontal, 40)
                }

                signInError

                Spacer()

                signInButton
                    .frame(maxWidth: 420)
                    .padding(.horizontal, 40)
            }
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.duskBackground.ignoresSafeArea())
            .navigationTitle("Plex")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                }
            }
        }
        .task { await startOnce() }
    }
    #endif

    #if os(tvOS)
    /// The code screen at once; after a failure, the reason and a retry.
    @ViewBuilder
    private var tvAddContent: some View {
        Group {
            if isSigningIn {
                tvLinkContent
                    .transition(.opacity)
            } else {
                tvAddRetryContent
                    .transition(.opacity)
            }
        }
        .onExitCommand(perform: cancel)
        .task { await startOnce() }
    }

    private var tvAddRetryContent: some View {
        VStack(spacing: 0) {
            Text(tvAddTitle)
                .font(DuskFont.TV.pageTitle)
                .foregroundStyle(Color.duskTextPrimary)

            if let error {
                Text(error)
                    .font(DuskFont.TV.body)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 900)
                    .padding(.top, 24)
            }

            VStack(spacing: 24) {
                SignInCodeScreenButton(title: "Try Again") {
                    Task { await signIn() }
                }
                .focused($tvRetryFocus, equals: .tryAgain)
                SignInCodeScreenButton(title: "Cancel", action: cancel)
                    .focused($tvRetryFocus, equals: .cancel)
            }
            .padding(.top, 56)
            // An account already in Dusk fails the same way again: Cancel.
            .defaultFocus($tvRetryFocus, isDuplicate ? .cancel : .tryAgain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if isDuplicate { tvRetryFocus = .cancel }
        }
    }

    private enum TVRetryButton { case tryAgain, cancel }
    #endif

    #if os(macOS)
    /// Add Server and Sign In Again: the sign-in page the Jellyfin steps
    /// use, with Cancel in the same place before and while it waits.
    private var macAddContent: some View {
        MacSignInPage(title: "Plex", subtitle: signInAgainPrompt) {
            if isSigningIn {
                macWaitingStatus
            } else {
                MacSignInError(message: error)
            }
        } actions: {
            Button("Cancel", action: cancel)
                .keyboardShortcut(.cancelAction)
            if isSigningIn {
                if let url = URL(string: "https://plex.tv/link") {
                    Button("Open plex.tv/link") {
                        openURL(url)
                    }
                }
            } else {
                Button("Sign in with Plex") {
                    Task { await signIn() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        } footer: {
            if !isSigningIn {
                MacSignInLinkButton("Use a code on plex.tv/link instead") {
                    Task { await signIn(opensBrowser: false) }
                }
                .help("Sign in from any browser or device with a four-character code")
            }
        }
        .animation(.default, value: isSigningIn)
    }
    #endif

    #if os(macOS)
    /// The Mac's welcome screen: one centred group (logo, name, tagline, a
    /// normal-width prominent button and the link-code alternative) under a
    /// transparent title bar, nothing pinned to the window edges.
    private var macSignInContent: some View {
        VStack(spacing: 0) {
            Image("LaunchLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)

            Text("Dusk")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(Color.duskTextPrimary)
                .padding(.top, 18)

            Text(otherFlows.isEmpty ? "Sign in with your Plex account to get started." : "Sign in to get started.")
                .font(.title3)
                .foregroundStyle(Color.duskTextSecondary)
                .padding(.top, 4)

            Group {
                if isSigningIn {
                    macSigningInContent
                } else {
                    macWelcomeActions
                }
            }
            .padding(.top, 32)
            .frame(minHeight: 150, alignment: .top)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
        .padding(MacUILayout.contentInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The host (`SignInView`) hides the window's title bar.
        .animation(.default, value: isSigningIn)
    }

    private var macWelcomeActions: some View {
        VStack(spacing: 14) {
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                Task { await signIn() }
            } label: {
                Text("Sign in with Plex")
                    .frame(minWidth: 180)
            }
            // Bordered, not glass: its label stays legible while the window
            // is inactive.
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)

            ForEach(otherFlows) { entry in
                Button(action: entry.action) {
                    Text(entry.title)
                        .frame(minWidth: 180)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            // A quiet link, not a blue one (no tint): link cursor, and
            // underlined under the pointer so it reads as clickable.
            Button {
                Task { await signIn(opensBrowser: false) }
            } label: {
                Text("Use a code on plex.tv/link instead")
                    .underline(macIsHoveringCodeLink)
            }
            .buttonStyle(.plain)
            .foregroundStyle(macIsHoveringCodeLink ? .primary : .secondary)
            .font(.callout)
            .pointerStyle(.link)
            .onHover { macIsHoveringCodeLink = $0 }
            .help("Sign in from any browser or device with a four-character code")
        }
    }

    private var macLinkInstructions: Text {
        let link = Text("plex.tv/link").foregroundStyle(Color.duskTextPrimary)
        if macUsesLinkCodeOnly {
            return Text("Go to \(link) on any device and enter")
        }
        return Text("Approve Dusk in the browser that opened, or go to \(link) and enter")
    }

    private var macSigningInContent: some View {
        VStack(spacing: 14) {
            macWaitingStatus

            HStack(spacing: 10) {
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)

                if let url = URL(string: "https://plex.tv/link") {
                    Button("Open plex.tv/link") {
                        openURL(url)
                    }
                }
            }
            .controlSize(.large)
            .padding(.top, 4)
        }
    }

    /// "Waiting for approval…" and the link code.
    private var macWaitingStatus: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Waiting for approval…")
                    .font(.callout)
                    .foregroundStyle(Color.duskTextSecondary)
            }

            if let linkPinCode {
                VStack(spacing: 4) {
                    macLinkInstructions
                        .font(.callout)
                        .foregroundStyle(Color.duskTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(linkPinCode)
                        .font(.system(size: 34, weight: .semibold, design: .monospaced))
                        .tracking(6)
                        .foregroundStyle(Color.duskTextPrimary)
                        .textSelection(.enabled)
                }
            }
        }
    }
    #endif

    private var iosSignInContent: some View {
        VStack(spacing: 0) {
            Spacer()

            branding(iconSize: 80, titleFont: .largeTitle)

            Spacer()

            VStack(spacing: 24) {
                signInError

                if isSigningIn {
                    VStack(spacing: 12) {
                        Text("Complete sign-in in the Plex page that opened, or go to")
                            .foregroundStyle(Color.duskTextSecondary)
                            .font(.callout)

                        if let linkPinCode {
                            linkCodeContent(
                                code: linkPinCode,
                                titleFont: .headline,
                                codeFont: .system(.title, design: .monospaced, weight: .bold)
                            )
                        }
                    }
                }

                signInButton
                    // Phone width on iPad instead of a bar across the screen.
                    .frame(maxWidth: 420)
                    .padding(.horizontal, 40)

                if isSigningIn {
                    cancelButton
                } else {
                    ForEach(otherFlows) { entry in
                        Button(action: entry.action) {
                            Text(entry.title)
                                .font(DuskFont.buttonLabel(ios: .headline))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .detailHeroNativeSecondaryButtonStyle()
                        .frame(maxWidth: 420)
                        .padding(.horizontal, 40)
                    }
                }
            }

            Spacer()
                .frame(height: 60)
        }
    }

    #if os(tvOS)
    /// Apple TV sign-in: a calm start screen, then the plex.tv/link code next
    /// to a QR code that opens the link page on a phone with the code filled in.
    @ViewBuilder
    private var tvSignInContent: some View {
        if isSigningIn {
            tvLinkContent
                .transition(.opacity)
        } else {
            tvWelcomeContent
                .transition(.opacity)
        }
    }

    private var tvWelcomeContent: some View {
        VStack(spacing: 0) {
            Image("LaunchLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 150, height: 150)

            Text("Dusk")
                .font(DuskFont.TV.pageTitleRounded)
                .foregroundStyle(Color.duskTextPrimary)
                .padding(.top, 28)

            Text(otherFlows.isEmpty ? "Sign in with your Plex account to get started." : "Sign in to get started.")
                .font(DuskFont.TV.pageSubtitle)
                .foregroundStyle(Color.duskTextSecondary)
                .multilineTextAlignment(.center)
                .padding(.top, 12)

            if let error {
                Text(error)
                    .font(DuskFont.TV.body)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.top, 24)
            }

            VStack(spacing: 24) {
                Button {
                    Task { await signIn() }
                } label: {
                    Text("Sign in with Plex")
                        .font(DuskFont.TV.buttonLabel)
                        .frame(minWidth: 380)
                }
                .detailHeroNativePrimaryButtonStyle()

                ForEach(otherFlows) { entry in
                    Button(action: entry.action) {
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

    private var tvLinkContent: some View {
        SignInCodeScreen(
            title: adding == nil ? "Sign in with Plex" : tvAddTitle,
            instructions: Text("Scan the QR code with your phone,\nor go to \(Text("plex.tv/link").foregroundStyle(Color.duskTextPrimary)) and enter this code."),
            code: linkPinCode,
            codeLength: 4,
            showsQRCode: true,
            qrPayload: linkPinCode.map(Self.linkURL(code:)),
            status: isFinishing ? "Signing In…" : linkPinCode == nil ? "Getting a code…" : "Waiting for approval…"
        ) {
            SignInCodeScreenButton(title: "New Code") {
                Task { await signIn() }
            }
            .disabled(isFinishing)
            SignInCodeScreenButton(title: "Cancel", action: cancel)
        }
    }

    /// plex.tv/link reads a `token` query parameter into its code field
    /// (`PlexLinkClaim` → `PlexUtils.getParam("token")`); `plex.tv` 301s to
    /// `www.plex.tv` with the query intact.
    private static func linkURL(code: String) -> String {
        "https://plex.tv/link?token=\(code)"
    }
    #else
    private var tvSignInContent: some View { EmptyView() }
    #endif

    private func branding(iconSize: CGFloat, titleFont: Font) -> some View {
        VStack(spacing: 16) {
            Image("LaunchLogo")
                .resizable()
                .scaledToFit()
                .frame(width: iconSize, height: iconSize)

            VStack(spacing: 6) {
                Text("Dusk")
                    .font(titleFont)
                    .foregroundStyle(Color.duskTextPrimary)
                Text(otherFlows.isEmpty ? "Sign in with your Plex account to get started." : "Sign in to get started.")
                    .font(DuskFont.caption(ios: .subheadline))
                    .foregroundStyle(Color.duskTextSecondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    @ViewBuilder
    private var signInError: some View {
        if let error {
            Text(error)
                .foregroundStyle(.red)
                .font(DuskFont.body(ios: .callout))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
    }

    private var signInButton: some View {
        Button {
            Task { await signIn() }
        } label: {
            HStack(spacing: 8) {
                if isSigningIn {
                    ProgressView()
                        #if !os(tvOS)
                        .tint(Color.duskPrimaryActionLabel)
                        #endif
                }
                Text(isFinishing ? "Signing In…" : isSigningIn ? "Waiting for approval…" : "Sign in with Plex")
            }
            .font(DuskFont.buttonLabel(ios: .headline))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            #if !os(tvOS)
            .foregroundStyle(Color.duskPrimaryActionLabel)
            #endif
        }
        .disabled(isSigningIn)
        .detailHeroNativePrimaryButtonStyle()
    }

    private var cancelButton: some View {
        Button("Cancel") {
            cancelSignIn()
        }
        .duskFont(tvOnly: DuskFont.TV.buttonLabel)
        .foregroundStyle(Color.duskTextSecondary)
        .duskSuppressTVOSButtonChrome()
        .duskTVOSFocusEffectShape(Capsule())
    }

    private func linkCodeContent(code: String, titleFont: Font, codeFont: Font) -> some View {
        VStack(spacing: 12) {
            Text("plex.tv/link")
                .font(titleFont)
                .foregroundStyle(Color.duskTextPrimary)
            Text("and enter this code:")
                .foregroundStyle(Color.duskTextSecondary)
                .font(.callout)
            Text(code)
                .font(codeFont)
                .tracking(4)
                .foregroundStyle(Color.duskTextPrimary)
        }
    }

    /// `opensBrowser`: Mac only; false signs in with the plex.tv/link code
    /// alone (the "use a code" option) and never opens the approval page.
    private func signIn(opensBrowser: Bool = true) async {
        isSigningIn = true
        isFinishing = false
        error = nil
        isDuplicate = false
        linkPinCode = nil

        do {
            #if os(tvOS)
            let linkPin = try await flow.generatePin()
            linkPinCode = linkPin.code
            startPolling(primaryPinID: linkPin.id)
            #else
            // Plex uses a longer-lived "strong" PIN for browser approval, but
            // plex.tv/link expects the short code flow, so we keep both active.
            let browserPin = try await flow.generatePin(strong: true)
            let linkPin = try? await flow.generatePin()
            linkPinCode = linkPin?.code

            guard let url = flow.authURL(for: browserPin) else {
                throw MediaServiceError.invalidURL
            }

            #if os(macOS)
            macUsesLinkCodeOnly = !opensBrowser
            if opensBrowser {
                startPolling(primaryPinID: browserPin.id, fallbackPinID: linkPin?.id)
                openAuthURL(url)
            } else if let linkPin {
                // Only the link code can be approved, so it is polled first.
                startPolling(primaryPinID: linkPin.id)
            } else {
                throw MediaServiceError.invalidURL
            }
            #else
            startPolling(primaryPinID: browserPin.id, fallbackPinID: linkPin?.id)
            openAuthURL(url)
            #endif
            #endif
        } catch {
            ErrorReporter.reportSignInFailure(reason: .pinRequest, error: error, targetPrivate: false)
            self.error = Self.message(for: error)
            isSigningIn = false
        }
    }

    /// What a failed sign-in says: plex.tv refusing or not answering reads
    /// as what to do, never as a status code.
    static func message(for error: any Error) -> String {
        switch error {
        case MediaServiceError.httpError:
            "Plex couldn’t sign you in right now. Try again in a moment."
        case MediaServiceError.networkError, is URLError:
            "Couldn’t reach Plex. Check your connection and try again."
        default:
            error.localizedDescription
        }
    }

    /// Sign In Again names the account it is for.
    private var signInAgainPrompt: String? {
        adding?.accountName?.nilIfEmpty.map { "Sign in again as \($0)." }
    }

    #if os(tvOS)
    @FocusState private var tvRetryFocus: TVRetryButton?

    private var tvAddTitle: String {
        adding?.accountName?.nilIfEmpty.map { "Sign in again as \($0)" } ?? "Sign in with Plex"
    }
    #endif

    private func startPolling(primaryPinID: Int, fallbackPinID: Int? = nil) {
        pollingTask?.cancel()
        pollingTask = Task {
            let fallbackActivationAttempt = 15

            for attempt in 0..<120 {
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }

                if let token = try? await flow.checkPin(primaryPinID) {
                    await complete(token: token)
                    return
                }

                if attempt >= fallbackActivationAttempt,
                   let fallbackPinID,
                   let token = try? await flow.checkPin(fallbackPinID) {
                        await complete(token: token)
                        return
                }
            }

            // Ran the full window without approval — a genuine timeout.
            // Cancellation (Cancel button, closing the view, restarting sign-in)
            // returns early above, so aborting never surfaces this message.
            isSigningIn = false
            linkPinCode = nil
            authURL = nil
            ErrorReporter.reportSignInFailure(reason: .timeout, targetPrivate: false)
            error = "Sign-in timed out. Please try again."
        }
    }

    /// The approved PIN's account token: signed in from the signed-out
    /// screen, added from Add Server.
    private func complete(token: String) async {
        guard !Task.isCancelled else { return }
        if let adding {
            await finishAdding(token: token, adding: adding)
            return
        }
        media.completeSignIn(flow.storedAccount(), credential: token)
        isSigningIn = false
        linkPinCode = nil
        authURL = nil
    }

    private func cancelSignIn() {
        pollingTask?.cancel()
        isSigningIn = false
        isFinishing = false
        linkPinCode = nil
        authURL = nil
    }

    #if !os(tvOS)
    private var authSheetPresented: Binding<Bool> {
        Binding(
            get: { authURL != nil },
            set: {
                guard !$0 else { return }
                authURL = nil
            }
        )
    }

    /// Opens the Plex approval page for the browser PIN.
    ///
    /// On iPhone/iPad this presents the in-app `SFSafariViewController` sheet.
    /// For an iOS app running on macOS ("Designed for iPad") that sheet is
    /// unreliable — the system hands the URL to the default browser and
    /// dismisses the sheet immediately — so we open the external browser
    /// directly there instead. Either path leaves polling running and the
    /// `plex.tv/link` code on screen as the fallback.
    private func openAuthURL(_ url: URL) {
        #if os(macOS)
        // A native Mac app approves in the default browser.
        openURL(url)
        #else
        if ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.isMacCatalystApp {
            openURL(url)
        } else {
            authURL = url
        }
        #endif
    }
    #endif
}
