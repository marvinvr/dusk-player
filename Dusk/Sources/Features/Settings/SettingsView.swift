import SwiftUI
#if os(iOS)
import UIKit
#endif

struct SettingsView: View {
    @Binding var path: NavigationPath
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad, horizontalSizeClass == .regular {
            // iPad: sidebar + detail split; the detail column owns the path.
            SettingsRootContent(splitDetailPath: $path)
        } else {
            stack
        }
        #else
        stack
        #endif
    }

    private var stack: some View {
        NavigationStack(path: $path) {
            SettingsRootContent()
                .duskAppNavigationDestinations()
        }
    }
}

/// The settings screen without its own `NavigationStack`, usable both as the
/// Settings tab's root and as a destination pushed from the More tab.
struct SettingsRootContent: View {
    @State private var viewModel = SettingsViewModel()
    /// iPad's split layout; see `SettingsIOSView.splitDetailPath`.
    var splitDetailPath: Binding<NavigationPath>? = nil

    var body: some View {
        #if os(tvOS)
        SettingsTVView(viewModel: viewModel)
        #else
        SettingsIOSView(viewModel: viewModel, splitDetailPath: splitDetailPath)
        #endif
    }
}
