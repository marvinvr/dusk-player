import SwiftUI

/// Shared profile picker (Plex Home members) used during app startup and from
/// Settings. Shows the account's `Profile`s.
///
/// PINs are deliberately held only in this view's transient state. The service
/// receives the PIN for the switch request and persists the resulting profile
/// token only when `rememberSelection` is enabled.
///
/// Without a `Pick` it is the driving account's Switch User. With one it picks
/// for whoever passed it in (Add Server's one-time Plex Home member pick,
/// docs/accounts/equal-accounts-plan.md §5): no current user, no Remember
/// toggle, and the active profile's queues are left alone.
struct HomeUserPickerView: View {
    /// A pick made for someone other than the driving account.
    struct Pick {
        var secret: ProfileSecretKind = .pin
        /// Runs the pick; a thrown error is shown under the cards or the PIN.
        let choose: (_ profile: Profile, _ secret: String?) async throws -> Void
    }

    @Environment(MediaService.self) private var media
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(OfflinePlaybackSyncManager.self) private var offlinePlaybackSyncManager

    let users: [Profile]
    var onComplete: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil
    var onSignOut: (() -> Void)? = nil
    private var pick: Pick?

    @State private var rememberSelection: Bool
    #if os(tvOS)
    @FocusState private var rememberRowIsFocused: Bool
    @FocusState private var focusedProfileID: String?
    @State private var returningProfileID: String?
    #endif
    @State private var pendingUser: Profile?
    @State private var pin = ""
    @State private var switchingProfileID: String?
    @State private var switchError: String?
    @State private var confirmsSigningOut = false

    init(
        profiles: [Profile],
        rememberSelection: Bool = true,
        onComplete: (() -> Void)? = nil,
        onCancel: (() -> Void)? = nil,
        onSignOut: (() -> Void)? = nil
    ) {
        self.users = profiles
        self.onComplete = onComplete
        self.onCancel = onCancel
        self.onSignOut = onSignOut
        _rememberSelection = State(initialValue: rememberSelection)
    }

    /// A pick for someone other than the driving account; Cancel leaves it.
    init(profiles: [Profile], pick: Pick, onCancel: @escaping () -> Void) {
        self.users = profiles
        self.pick = pick
        self.onCancel = onCancel
        _rememberSelection = State(initialValue: false)
    }

    private var secret: ProfileSecretKind {
        pick?.secret ?? media.profileSecret
    }

    private func isCurrent(_ user: Profile) -> Bool {
        pick == nil && user.id == media.activeProfile?.id
    }

    private var isMac: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    var body: some View {
        NavigationStack {
            ZStack {
                #if os(macOS)
                // The standard window/sheet background throughout.
                Color.clear
                #else
                Color.duskBackground.ignoresSafeArea()
                #endif

                if let pendingUser {
                    pinEntry(for: pendingUser)
                } else {
                    profileSelection
                }
            }
            #if os(tvOS)
            .onExitCommand {
                if pendingUser != nil {
                    leavePINEntry()
                } else {
                    onCancel?()
                }
            }
            #else
            .overlay(alignment: .topLeading) {
                if !isMac, pendingUser != nil {
                    HomeUserBackButton(
                        isDisabled: switchingProfileID != nil,
                        action: leavePINEntry
                    )
                    .padding(.leading, 20)
                    .padding(.top, 16)
                }
            }
            .toolbar {
                // The Mac's Cancel sits in the content, bottom-trailing: a
                // sheet toolbar item becomes a separate footer band.
                if !isMac, pendingUser == nil, let onCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", action: onCancel)
                            .tint(Color.duskTextSecondary)
                            .disabled(switchingProfileID != nil)
                    }
                }
            }
            #endif
        }
        .confirmationDialog(
            "Sign out of \(media.accountProductName)?",
            isPresented: $confirmsSigningOut,
            titleVisibility: .visible
        ) {
            Button("Sign Out", role: .destructive) { onSignOut?() }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var profileSelection: some View {
        #if os(tvOS)
        tvProfileSelection
        #elseif os(macOS)
        macProfileSelection
        #else
        iosProfileSelection
        #endif
    }

    #if os(macOS)
    /// The Mac picker: a centred group of compact profile cards, a plain
    /// "Remember this user" checkbox and Sign Out as a bordered button.
    private var macProfileSelection: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 28) {
                    VStack(spacing: 6) {
                        Text("Who’s Watching?")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(Color.duskTextPrimary)

                        Text(pickerPrompt)
                            .font(.body)
                            .foregroundStyle(Color.duskTextSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 460)
                    }

                    LazyVGrid(columns: macProfileColumns, spacing: 16) {
                        ForEach(users, id: \.id) { user in
                            MacHomeUserCard(
                                user: user,
                                isCurrent: isCurrent(user),
                                isSwitching: switchingProfileID == user.id,
                                isDisabled: switchingProfileID != nil
                            ) {
                                select(user)
                            }
                        }
                    }
                    .fixedSize()

                    VStack(spacing: 16) {
                        if offersRememberSelection {
                            Toggle("Remember this user", isOn: $rememberSelection)
                                .toggleStyle(.checkbox)
                                .help("Open Dusk with this profile next time. You can change this anytime in Settings.")
                        }

                        if let switchError {
                            Label(switchError, systemImage: "exclamationmark.triangle.fill")
                                .font(.callout)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 460)
                        }

                        if onCancel == nil, onSignOut != nil {
                            Button("Sign Out") { confirmsSigningOut = true }
                                .buttonStyle(.bordered)
                                .disabled(switchingProfileID != nil)
                        }
                    }
                }
                .padding(MacUILayout.contentInset * 2)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let onCancel {
                HStack {
                    Spacer()
                    Button("Cancel", action: onCancel)
                        .keyboardShortcut(.cancelAction)
                        .controlSize(.large)
                        .disabled(switchingProfileID != nil)
                }
                .padding(MacUILayout.contentInset)
            }
        }
        .navigationTitle("Who’s Watching?")
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }

    private var macProfileColumns: [GridItem] {
        Array(
            repeating: GridItem(.fixed(MacHomeUserCard.size.width), spacing: 16),
            count: min(max(users.count, 1), 5)
        )
    }
    #endif

    #if os(iOS)
    private var iosProfileSelection: some View {
        ScrollView {
            VStack(spacing: 30) {
                pickerHeader(titleSize: 38, iconSize: 66)

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 132, maximum: 180), spacing: 18)],
                    spacing: 18
                ) {
                    ForEach(users, id: \.id) { user in
                        HomeUserCard(
                            user: user,
                            avatarSize: 88,
                            isCurrent: isCurrent(user),
                            isSwitching: switchingProfileID == user.id,
                            isDisabled: switchingProfileID != nil
                        ) {
                            select(user)
                        }
                    }
                }
                // No wider than the cards need, so a short row stays centred
                // instead of leaving empty grid columns on the right.
                .frame(maxWidth: min(680, CGFloat(users.count) * 198 - 18))

                if offersRememberSelection {
                    selectionOptions
                        .frame(maxWidth: 680)
                }

                bottomActions
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.top, 36)
            .padding(.bottom, 44)
        }
        .duskNavigationTitle("")
    }
    #endif

    #if os(tvOS)
    private var tvProfileSelection: some View {
        ScrollView {
            VStack(spacing: 34) {
                pickerHeader(titleSize: DuskFont.TV.Size.pageTitle, iconSize: 72)

                LazyVGrid(
                    columns: tvProfileColumns,
                    spacing: 34
                ) {
                    ForEach(users, id: \.id) { user in
                        HomeUserCard(
                            user: user,
                            avatarSize: 142,
                            isCurrent: isCurrent(user),
                            isSwitching: switchingProfileID == user.id,
                            isDisabled: switchingProfileID != nil,
                            profileFocus: $focusedProfileID
                        ) {
                            select(user)
                        }
                    }
                }
                .frame(width: tvProfileGridWidth)
                .defaultFocus($focusedProfileID, returningProfileID ?? users.first?.id)
                .task {
                    if let returningProfileID {
                        focusedProfileID = returningProfileID
                    }
                }

                if offersRememberSelection {
                    selectionOptions
                        .frame(maxWidth: 1120)
                }

                bottomActions
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 64)
            .padding(.top, 58)
            .padding(.bottom, 80)
        }
    }

    private var tvProfileColumns: [GridItem] {
        Array(
            repeating: GridItem(.fixed(250), spacing: 34),
            count: min(max(users.count, 1), 4)
        )
    }

    private var tvProfileGridWidth: CGFloat {
        let columnCount = CGFloat(min(max(users.count, 1), 4))
        return (columnCount * 250) + (max(columnCount - 1, 0) * 34)
    }
    #endif

    /// A Plex Home PIN means Plex Home; any other account picks a user of
    /// its server.
    private var pickerPrompt: String {
        switch secret {
        case .pin:
            isMac
                ? "Choose a Plex Home user. Watch history and recommendations stay with each profile."
                : "Choose a Plex Home user. Watch history and recommendations will stay with this profile."
        case .password:
            "Choose a user. Watch history and recommendations stay with each user."
        }
    }

    /// Only Plex Home asks whether to reopen on the chosen member; other
    /// accounts always reopen on the last user.
    private var offersRememberSelection: Bool {
        pick == nil && secret == .pin
    }

    private func pickerHeader(titleSize: CGFloat, iconSize: CGFloat) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "person.2.fill")
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(Color.duskTextSecondary)

            VStack(spacing: 9) {
                Text("Who’s Watching?")
                    .font(.system(size: titleSize, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.duskTextPrimary)

                Text(pickerPrompt)
                    .font(DuskFont.pageSubtitle(ios: .body))
                    .foregroundStyle(Color.duskTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 680)
            }
        }
    }

    private var selectionOptions: some View {
        Toggle(isOn: $rememberSelection) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Remember This User")
                    .font(DuskFont.rowTitle(ios: .headline))
                    .foregroundStyle(Color.duskTextPrimary)

                Text("Open Dusk with this profile next time. You can change this anytime in Settings.")
                    .font(DuskFont.caption(ios: .subheadline))
                    .foregroundStyle(Color.duskTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        #if os(tvOS)
        .focused($rememberRowIsFocused)
        #endif
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        #if !os(tvOS)
        .background(Color.duskSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        #else
        // The bare Toggle gets no visible tvOS focus inside this card; lay the
        // Settings rows' band over the card fill so Select never flips it unseen.
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.duskSurface)
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.duskTextPrimary.opacity(rememberRowIsFocused ? 0.20 : 0))
            }
        }
        .animation(.easeOut(duration: 0.18), value: rememberRowIsFocused)
        #endif
    }

    @ViewBuilder
    private var bottomActions: some View {
        if let switchError {
            Label(switchError, systemImage: "exclamationmark.triangle.fill")
                .font(DuskFont.body(ios: .callout))
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 680)
        }

        #if os(tvOS)
        if onCancel == nil, onSignOut != nil {
            HomeUserTextButton(title: "Sign Out", tint: .red, role: .destructive) { confirmsSigningOut = true }
                .disabled(switchingProfileID != nil)
        }
        #else
        if onCancel == nil, onSignOut != nil {
            Button("Sign Out", role: .destructive) { confirmsSigningOut = true }
                .font(.headline)
                .disabled(switchingProfileID != nil)
        }
        #endif
    }

    private func select(_ user: Profile) {
        switchError = nil

        if user.isProtected {
            pin = ""
            pendingUser = user
        } else {
            switchTo(user, pin: nil)
        }
    }

    @ViewBuilder
    private func pinEntry(for user: Profile) -> some View {
        if secret == .password {
            HomeUserPasswordView(
                user: user,
                password: $pin,
                isSubmitting: switchingProfileID != nil,
                error: switchError,
                onSubmit: { switchTo(user, pin: pin) },
                onBack: macBackAction
            )
        } else {
            pinPadEntry(for: user)
        }
    }

    private var macBackAction: (() -> Void)? {
        #if os(macOS)
        leavePINEntry
        #else
        nil
        #endif
    }

    @ViewBuilder
    private func pinPadEntry(for user: Profile) -> some View {
        #if os(tvOS)
        TVHomeUserPINView(
            user: user,
            pin: $pin,
            isSubmitting: switchingProfileID != nil,
            error: switchError,
            onSubmit: { switchTo(user, pin: pin) }
        )
        #else
        IOSHomeUserPINView(
            user: user,
            pin: $pin,
            isSubmitting: switchingProfileID != nil,
            error: switchError,
            onSubmit: { switchTo(user, pin: pin) },
            onBack: leavePINEntry
        )
        #endif
    }

    private func leavePINEntry() {
        guard switchingProfileID == nil else { return }
        pin = ""
        switchError = nil
        #if os(tvOS)
        returningProfileID = pendingUser?.id
        #endif
        pendingUser = nil
    }

    private func switchTo(_ user: Profile, pin: String?) {
        guard switchingProfileID == nil else { return }

        switchError = nil
        switchingProfileID = user.id

        if let pick {
            Task {
                do {
                    try await pick.choose(user, pin?.nilIfEmpty)
                    switchingProfileID = nil
                    self.pin = ""
                    onComplete?()
                } catch {
                    switchError = error.localizedDescription
                    switchingProfileID = nil
                    self.pin = ""
                }
            }
            return
        }

        Task {
            downloadManager.prepareForProfileSwitch()
            await offlinePlaybackSyncManager.prepareForProfileSwitch()

            do {
                try await media.switchProfile(
                    user,
                    secret: pin?.nilIfEmpty,
                    remember: rememberSelection
                )
                downloadManager.activateProfile()
                offlinePlaybackSyncManager.activateProfile()
                switchingProfileID = nil
                self.pin = ""
                pendingUser = nil
                onComplete?()
            } catch {
                // The service keeps the previous identity active when switching
                // fails, so resume that profile's queues and delayed sync work.
                downloadManager.activateProfile()
                offlinePlaybackSyncManager.activateProfile()
                switchError = error.localizedDescription
                switchingProfileID = nil
                self.pin = ""
            }
        }
    }
}

#if !os(tvOS)
private struct HomeUserBackButton: View {
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.duskTextPrimary)
                .frame(width: 46, height: 46)
                .background(.ultraThinMaterial, in: Circle())
                .overlay {
                    Circle()
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1)
        .duskSuppressTVOSButtonChrome()
        .accessibilityLabel("Back")
    }
}
#endif

// MARK: - Shared profile artwork

struct ProfileAvatar: View {
    let profile: Profile
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.duskTextSecondary.opacity(0.14))

            DuskAsyncImage(url: profile.avatarURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                case .empty, .failure:
                    Image(systemName: "person.fill")
                        .font(.system(size: size * 0.44, weight: .medium))
                        .foregroundStyle(Color.duskTextSecondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay {
            Circle()
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }
}

private struct HomeUserCard: View {
    let user: Profile
    let avatarSize: CGFloat
    let isCurrent: Bool
    let isSwitching: Bool
    let isDisabled: Bool
    #if os(tvOS)
    var profileFocus: FocusState<String?>.Binding? = nil
    #endif
    let action: () -> Void

    #if os(tvOS)
    @FocusState private var fallbackFocusedProfileID: String?
    private var isFocused: Bool {
        (profileFocus ?? $fallbackFocusedProfileID).wrappedValue == user.id
    }
    #endif

    var body: some View {
        Button(action: action) {
            VStack(spacing: 14) {
                ZStack(alignment: .bottomTrailing) {
                    ProfileAvatar(profile: user, size: avatarSize)

                    if user.isProtected {
                        Image(systemName: "lock.fill")
                            .font(DuskFont.badge(ios: .caption.weight(.bold)))
                            .foregroundStyle(Color.duskTextPrimary)
                            .padding(8)
                            .background(Color.duskSurface, in: Circle())
                    }
                }

                HStack(spacing: 6) {
                    Text(user.displayName)
                        .font(DuskFont.rowTitle(ios: .headline))
                        .foregroundStyle(Color.duskTextPrimary)
                        .lineLimit(1)

                    if isCurrent {
                        Image(systemName: "checkmark.circle.fill")
                            .font(DuskFont.glyphSmall(ios: .subheadline))
                            .foregroundStyle(Color.duskTextSecondary)
                    }
                }

                ZStack {
                    if isSwitching {
                        ProgressView()
                    }
                }
                .frame(height: 24)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 14)
            .padding(.vertical, 20)
            .background(Color.duskSurface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .stroke(isCurrent ? Color.duskTextPrimary.opacity(0.35) : Color.primary.opacity(0.05), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        #if os(macOS)
        // The card is the button; no push-button bezel around it.
        .buttonStyle(.plain)
        #endif
        .disabled(isDisabled)
        .duskSuppressTVOSButtonChrome()
        #if os(tvOS)
        .focused(profileFocus ?? $fallbackFocusedProfileID, equals: user.id)
        .duskTVOSFocusedScale(isFocused)
        #endif
        .accessibilityLabel(user.displayName)
        .accessibilityHint(user.isProtected ? "PIN required" : "Switch to this user")
    }
}

#if os(macOS)
/// A Mac profile card: avatar and name on a quiet rounded tile that lifts
/// its fill on hover, about 140 × 170.
private struct MacHomeUserCard: View {
    static let size = CGSize(width: 140, height: 170)

    let user: Profile
    let isCurrent: Bool
    let isSwitching: Bool
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    ProfileAvatar(profile: user, size: 96)
                        .overlay {
                            if isSwitching {
                                Circle().fill(.black.opacity(0.45))
                                ProgressView()
                                    .controlSize(.small)
                                    .environment(\.colorScheme, .dark)
                            }
                        }

                    if user.isProtected {
                        Image(systemName: "lock.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .padding(6)
                            .background(.regularMaterial, in: Circle())
                            .help("PIN required")
                    }
                }

                HStack(spacing: 4) {
                    Text(user.displayName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.duskTextPrimary)
                        .lineLimit(1)

                    if isCurrent {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .help("Current profile")
                    }
                }
                .padding(.horizontal, 8)
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isHovered ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.fill.quaternary))
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .accessibilityLabel(user.displayName)
        .accessibilityHint(user.isProtected ? "PIN required" : "Switch to this user")
    }
}
#endif

/// The password a saved-elsewhere user needs before it joins this device
/// (an account whose profiles are users with passwords). Held only in the
/// picker's transient state, like a PIN.
private struct HomeUserPasswordView: View {
    let user: Profile
    @Binding var password: String
    let isSubmitting: Bool
    let error: String?
    let onSubmit: () -> Void
    /// Mac only: Back next to Continue (iOS has the overlay one, tvOS Menu).
    var onBack: (() -> Void)?

    @FocusState private var fieldIsFocused: Bool

    var body: some View {
        VStack(spacing: 24) {
            ProfileAvatar(profile: user, size: avatarSize)

            VStack(spacing: 8) {
                Text("Enter Password")
                    #if os(tvOS)
                    .font(DuskFont.TV.pageTitleRounded)
                    #elseif os(macOS)
                    .font(.title2.bold())
                    #else
                    .font(.largeTitle.bold())
                    #endif
                    .foregroundStyle(Color.duskTextPrimary)

                Text("Enter the password for \(user.displayName).")
                    .font(DuskFont.pageSubtitle(ios: .body))
                    .foregroundStyle(Color.duskTextSecondary)
                    .multilineTextAlignment(.center)
            }

            SecureField("Password", text: $password)
                .textContentType(.password)
                #if os(macOS)
                .textFieldStyle(.roundedBorder)
                .frame(width: 260)
                #elseif os(tvOS)
                .frame(width: 620)
                #else
                .padding(.horizontal, 18)
                .frame(maxWidth: 360, minHeight: 52)
                .background(Color.duskSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .submitLabel(.go)
                #endif
                .focused($fieldIsFocused)
                .onSubmit(onSubmit)
                .disabled(isSubmitting)

            if let error {
                Text(error)
                    .font(DuskFont.body(ios: .footnote))
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                #if os(macOS)
                if let onBack {
                    Button("Back", action: onBack)
                        .keyboardShortcut(.cancelAction)
                        .disabled(isSubmitting)
                }
                #endif
                Button(action: onSubmit) {
                    HStack(spacing: 8) {
                        if isSubmitting {
                            ProgressView()
                                #if os(macOS)
                                .controlSize(.small)
                                #endif
                        }
                        Text("Continue")
                    }
                    #if os(tvOS)
                    .font(DuskFont.TV.buttonLabel)
                    .frame(minWidth: 380)
                    #elseif os(iOS)
                    .font(.headline)
                    .frame(maxWidth: 360)
                    .padding(.vertical, 8)
                    #else
                    .frame(minWidth: 90)
                    #endif
                }
                #if os(macOS)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                #else
                .detailHeroNativePrimaryButtonStyle()
                #endif
                .disabled(isSubmitting)
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            #if !os(tvOS)
            fieldIsFocused = true
            #endif
        }
        #if !os(tvOS)
        // Disabled while it is checked, which drops the keyboard: a wrong
        // password gets it back for the next try.
        .onChange(of: isSubmitting) { _, submitting in
            if !submitting {
                fieldIsFocused = true
            }
        }
        #endif
    }

    private var avatarSize: CGFloat {
        #if os(tvOS)
        176
        #elseif os(macOS)
        80
        #else
        104
        #endif
    }
}

#if !os(tvOS)
private struct IOSHomeUserPINView: View {
    @Environment(\.openURL) private var openURL

    let user: Profile
    @Binding var pin: String
    let isSubmitting: Bool
    let error: String?
    let onSubmit: () -> Void
    /// Mac only: the Back button next to Continue (iOS has the overlay one).
    var onBack: (() -> Void)? = nil

    @FocusState private var pinIsFocused: Bool

    var body: some View {
        Group {
            #if os(macOS)
            macBody
            #else
            iosBody
            #endif
        }
        // The field is disabled while the PIN is checked, which drops the
        // keyboard: a wrong PIN gets it back for the next try.
        .onChange(of: isSubmitting) { _, submitting in
            if !submitting {
                pinIsFocused = true
            }
        }
    }

    #if os(macOS)
    private var macBody: some View {
        VStack(spacing: 18) {
            ProfileAvatar(profile: user, size: 80)

            VStack(spacing: 4) {
                Text("Enter PIN")
                    .font(.title2.bold())
                    .foregroundStyle(Color.duskTextPrimary)

                Text("Enter the four-digit Plex Home PIN for \(user.displayName).")
                    .foregroundStyle(Color.duskTextSecondary)
            }

            SecureField("PIN", text: $pin)
                .textContentType(.oneTimeCode)
                .font(.system(.title2, design: .monospaced, weight: .semibold))
                .multilineTextAlignment(.center)
                .textFieldStyle(.roundedBorder)
                .frame(width: 140)
                .focused($pinIsFocused)
                .onChange(of: pin) { _, newValue in
                    pin = String(newValue.filter(\.isNumber).prefix(4))
                }
                .onSubmit(onSubmit)
                .disabled(isSubmitting)

            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 10) {
                if let onBack {
                    Button("Back", action: onBack)
                        .keyboardShortcut(.cancelAction)
                        .disabled(isSubmitting)
                }

                Button(action: onSubmit) {
                    HStack(spacing: 6) {
                        if isSubmitting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text("Continue")
                    }
                    .frame(minWidth: 90)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(pin.count != 4 || isSubmitting)
            }
            .controlSize(.large)

            Button("Forgot PIN?") {
                openURL(SettingsSupport.plexAccountURL)
            }
            .buttonStyle(.link)
            .font(.callout)
            .disabled(isSubmitting)
        }
        .multilineTextAlignment(.center)
        .padding(MacUILayout.contentInset * 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            pinIsFocused = true
        }
    }
    #endif

    private var iosBody: some View {
        ScrollView {
            VStack(spacing: 24) {
                ProfileAvatar(profile: user, size: 104)

                VStack(spacing: 8) {
                    Text("Enter PIN")
                        .font(.largeTitle.bold())
                        .foregroundStyle(Color.duskTextPrimary)

                    Text("Enter the four-digit Plex Home PIN for \(user.displayName).")
                        .font(.body)
                        .foregroundStyle(Color.duskTextSecondary)
                        .multilineTextAlignment(.center)
                }

                SecureField("PIN", text: $pin)
                    #if !os(macOS)
                    .keyboardType(.numberPad)
                    #endif
                    .textContentType(.oneTimeCode)
                    .font(.system(.title, design: .monospaced, weight: .bold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
                    .frame(width: 220, height: 56)
                    .background(Color.duskSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .focused($pinIsFocused)
                    .onChange(of: pin) { _, newValue in
                        pin = String(newValue.filter(\.isNumber).prefix(4))
                    }
                    .onSubmit(onSubmit)
                    .disabled(isSubmitting)

                if let error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }

                Button(action: onSubmit) {
                    HStack(spacing: 9) {
                        if isSubmitting {
                            ProgressView()
                                .tint(Color.duskPrimaryActionLabel)
                        }
                        Text("Continue")
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
                #if os(macOS)
                .buttonStyle(.plain)
                #endif
                .foregroundStyle(Color.duskPrimaryActionLabel)
                .background(Color.primary.opacity(0.88), in: Capsule())
                .disabled(pin.count != 4 || isSubmitting)
                .opacity(pin.count == 4 ? 1 : 0.45)
                .frame(maxWidth: 360)

                Button("Forgot PIN?") {
                    openURL(SettingsSupport.plexAccountURL)
                }
                .font(.footnote)
                .foregroundStyle(Color.duskTextSecondary)
                .disabled(isSubmitting)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 32)
            .padding(.vertical, 44)
        }
        .scrollDismissesKeyboard(.interactively)
        .task {
            pinIsFocused = true
        }
    }
}
#endif

#if os(tvOS)
private struct TVHomeUserPINView: View {
    let user: Profile
    @Binding var pin: String
    let isSubmitting: Bool
    let error: String?
    let onSubmit: () -> Void

    private let keypadRows = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"],
        ["", "0", "delete.left"],
    ]

    var body: some View {
        HStack(spacing: 120) {
            VStack(spacing: 28) {
                ProfileAvatar(profile: user, size: 176)

                VStack(spacing: 10) {
                    Text("Enter PIN")
                        .font(DuskFont.TV.pageTitleRounded)
                        .foregroundStyle(Color.duskTextPrimary)

                    Text("Enter the four-digit Plex Home PIN for \(user.displayName).")
                        .font(DuskFont.TV.pageSubtitle)
                        .foregroundStyle(Color.duskTextSecondary)
                        .multilineTextAlignment(.center)
                }

                HStack(spacing: 16) {
                    ForEach(0..<4, id: \.self) { index in
                        Circle()
                            .fill(index < pin.count ? Color.duskTextPrimary : Color.duskSurface)
                            .frame(width: 25, height: 25)
                            .overlay {
                                Circle()
                                    .stroke(Color.duskTextSecondary.opacity(0.35), lineWidth: 1)
                            }
                    }
                }
                .padding(.vertical, 8)

                ZStack {
                    if let error {
                        Text(error)
                            .font(DuskFont.TV.body)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .frame(maxWidth: 620)
                    }
                }
                .frame(height: 60)

                Text("Forgot your PIN? Manage Plex Home from your Plex account on another device.")
                    .font(DuskFont.TV.caption)
                    .foregroundStyle(Color.duskTextSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 620)
            }
            .frame(width: 650)

            VStack(spacing: 22) {
                ForEach(Array(keypadRows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 22) {
                        ForEach(row, id: \.self) { key in
                            if key.isEmpty {
                                Color.clear
                                    .frame(width: 112, height: 82)
                            } else {
                                TVPINKey(
                                    key: key,
                                    isEnabled: keyEnabled(key),
                                    action: { activate(key) }
                                )
                            }
                        }
                    }
                }

                ZStack {
                    if isSubmitting {
                        ProgressView()
                    }
                }
                .frame(height: 32)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: 1420)
        .padding(.horizontal, 80)
        .padding(.vertical, 72)
    }

    private func keyEnabled(_ key: String) -> Bool {
        guard !isSubmitting else { return false }
        if key == "delete.left" {
            return !pin.isEmpty
        }
        return pin.count < 4
    }

    private func activate(_ key: String) {
        switch key {
        case "delete.left":
            if !pin.isEmpty {
                pin.removeLast()
            }
        default:
            guard pin.count < 4 else { return }
            pin.append(key)
            if pin.count == 4 {
                onSubmit()
            }
        }
    }
}

private struct TVPINKey: View {
    let key: String
    let isEnabled: Bool
    let action: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            Group {
                if key == "delete.left" {
                    Image(systemName: key)
                } else {
                    Text(key)
                }
            }
            // One-off: the keypad digit is sized to the key tile, not to a text
            // role, so it stays an explicit point size (see DuskFont's escape
            // hatch) rather than borrowing a semantic token.
            .font(.system(size: 40, weight: .semibold))
            .foregroundStyle(Color.duskTextPrimary)
            .frame(width: 112, height: 82)
            .background(Color.duskSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .duskSuppressTVOSButtonChrome()
        .focused($isFocused)
        .duskTVOSFocusedScale(isFocused)
    }
}

private struct HomeUserTextButton: View {
    let title: String
    let tint: Color
    var role: ButtonRole? = nil
    let action: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        Group {
            if let role {
                Button(role: role, action: action) {
                    Text(title)
                }
            } else {
                Button(action: action) {
                    Text(title)
                }
            }
        }
        .font(DuskFont.TV.buttonLabel)
        .foregroundStyle(tint)
        .padding(.horizontal, 26)
        .padding(.vertical, 10)
        .background(Color.duskSurface.opacity(isFocused ? 1 : 0), in: Capsule())
        .duskSuppressTVOSButtonChrome()
        .focused($isFocused)
        .duskTVOSFocusedScale(isFocused)
    }
}
#endif
