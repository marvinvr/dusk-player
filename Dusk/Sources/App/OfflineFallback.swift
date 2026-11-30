import Foundation

/// The iOS shell can offer local files without turning a partial server outage
/// into an account-wide failure. Keep this decision independent of navigation.
enum OfflineFallback {
    static func showsDownloads(
        downloadsSupported: Bool,
        sessionReady: Bool,
        networkAvailable: Bool,
        awaitingHomeValidation: Bool = false,
        availability: ServerAvailability,
        hasCompletedPass: Bool,
        connectionFailed: Bool
    ) -> Bool {
        guard downloadsSupported, sessionReady else { return false }
        if !networkAvailable || awaitingHomeValidation { return true }
        if availability == .allDisabled { return false }
        if availability.isReady { return false }
        if case .unreachable = availability { return true }
        return hasCompletedPass && connectionFailed
    }

    /// Only resume an identity that was allowed to sign in automatically.
    /// A saved Home member without its remembered token is not an offline PIN
    /// bypass, and must never fall back to the owner's downloads.
    static func canRestoreProfile(
        automaticSignIn: Bool,
        primaryProfileID: String?,
        homeProfileID: String?,
        hasRememberedToken: Bool
    ) -> Bool {
        guard automaticSignIn else { return false }
        if let homeProfileID {
            return hasRememberedToken || homeProfileID == primaryProfileID
        }
        return primaryProfileID != nil
    }

    /// When `canRestoreProfile` says no, the last profile can still open its
    /// own downloads (local files only, no server) unless a PIN guards it:
    /// with no plex.tv there is no "who's watching" to ask, and a dead end
    /// with Retry and Sign Out helps nobody on a plane.
    static func canOpenLocalDownloads(
        primaryProfileID: String?,
        homeProfileID: String?,
        homeProfileIsProtected: Bool
    ) -> Bool {
        guard !homeProfileIsProtected else { return false }
        return homeProfileID != nil || primaryProfileID != nil
    }

    /// Only plex.tv rejecting the account ends the offline session. Anything
    /// else (no route, a timeout, a captive portal or proxy answering 403 or
    /// an HTML page, an outage) says plex.tv could not be used.
    static func permitsCachedSession(after error: Error) -> Bool {
        guard let error = error as? MediaServiceError else { return false }
        switch error {
        case .unauthorized, .notAuthenticated, .authenticationPending: return false
        default: return true
        }
    }
}
