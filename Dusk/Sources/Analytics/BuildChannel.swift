import Foundation

/// Debug builds and TestFlight installs.
///
/// TestFlight's App Store receipt is named `sandboxReceipt`. An App Store
/// build's receipt is named `receipt`, so this stays false there. Read once
/// and cached for the process. Compiles on iOS, tvOS and macOS: the receipt
/// URL is Foundation, with no UIKit.
enum BuildChannel {
    static let isTestFlight: Bool = {
        #if DEBUG
        let debugBuild = true
        #else
        let debugBuild = false
        #endif
        return debugBuild
            || Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
    }()
}
