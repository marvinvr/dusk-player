#if os(macOS)
import SwiftUI

/// One sign-in step on the Mac: a title, an optional line under it, the
/// step's content, a row of buttons and an optional quiet link under them,
/// in one centred column. Every Jellyfin step, the Add Server choice and
/// Plex's Add Server / Sign In Again sheet use it, so the window and the
/// sheets keep one look from step to step.
///
/// The column sits at the top of a box of fixed height, centred in the
/// window or sheet: an error, a code or a progress line appearing in it
/// moves nothing above it.
struct MacSignInPage<Content: View, Actions: View, Footer: View>: View {
    /// Tall enough for the Quick Connect code with its QR code and an error.
    static var height: CGFloat { 460 }

    let title: String
    var subtitle: String?
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.primary)

            if let subtitle {
                Text(subtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }

            content
                .padding(.top, 20)

            HStack(spacing: 10) {
                actions
            }
            .controlSize(.large)
            .padding(.top, 20)

            footer
                .padding(.top, 14)
        }
        .multilineTextAlignment(.center)
        // Plex's welcome column's width.
        .frame(maxWidth: 420)
        .padding(.horizontal, MacUILayout.contentInset)
        .padding(.top, 28)
        .frame(height: Self.height, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension MacSignInPage where Footer == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions
    ) {
        self.init(title: title, subtitle: subtitle, content: content, actions: actions, footer: { EmptyView() })
    }
}

/// The sign-in steps' quiet alternative ("Use a code…", "Sign in with
/// Password"): secondary text, not a blue link, underlined under the pointer.
struct MacSignInLinkButton: View {
    let title: String
    let action: () -> Void
    @State private var isHovering = false

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .underline(isHovering)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isHovering ? .primary : .secondary)
        .font(.callout)
        .pointerStyle(.link)
        .onHover { isHovering = $0 }
    }
}

/// A sign-in step's error under its fields.
struct MacSignInError: View {
    let message: String?

    var body: some View {
        if let message {
            Text(message)
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension View {
    /// The Add Server and Sign In Again sheets: one fixed size for every
    /// step, wide enough for the Plex Home member picker.
    func macSignInSheetSize() -> some View {
        frame(width: 560, height: MacSignInPage<EmptyView, EmptyView, EmptyView>.height + 40)
    }
}
#endif
