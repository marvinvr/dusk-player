#if os(iOS)
import SwiftUI
import UIKit

/// Opens Dusk's page in Settings, where Local Network access is switched on
/// (`LocalNetworkAccess.deniedMessage`). iOS only: tvOS cannot open Settings
/// and macOS has no such page.
struct LocalNetworkSettingsButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Open Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            }
        }
    }
}
#endif
