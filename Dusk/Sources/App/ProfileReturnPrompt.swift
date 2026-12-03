import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Whether coming back to the app should ask who's watching again.
enum ProfileReturnPolicy {
    static let minimumAbsence: TimeInterval = 10 * 60

    enum Decision: Equatable {
        case ask
        /// The player is open, or there is no network to switch profiles with:
        /// decide again once that changes.
        case wait
        case skip
    }

    /// Wall-clock time, so a device that slept counts as away.
    static func wasAwayLongEnough(since leftAt: Date?, now: Date) -> Bool {
        guard let leftAt else { return false }
        return now.timeIntervalSince(leftAt) >= minimumAbsence
    }

    static func decision(
        asksAtLaunch: Bool,
        isDownloading: Bool,
        isPlaying: Bool,
        isPlayerOpen: Bool,
        needsNetwork: Bool
    ) -> Decision {
        guard asksAtLaunch, !isDownloading, !isPlaying else { return .skip }
        return isPlayerOpen || needsNetwork ? .wait : .ask
    }
}

/// Shows the launch profile picker again after a while away, when automatic
/// sign-in is off. Apple TV rarely ends a suspended app, so launch alone
/// almost never asks. Uses the app's own notifications rather than
/// `scenePhase`: they arrive before the first frame, and on the Mac without an
/// open window.
@MainActor
final class ProfileReturnPrompt {
    private let plexService: PlexService
    private let playback: PlaybackCoordinator
    private let downloads: DownloadManager
    private var leftAt: Date?
    private var isWaiting = false

    init(plexService: PlexService, playback: PlaybackCoordinator, downloads: DownloadManager) {
        self.plexService = plexService
        self.playback = playback
        self.downloads = downloads

        #if os(macOS)
        let left = NSApplication.didResignActiveNotification
        let returned = NSApplication.willBecomeActiveNotification
        #else
        let left = UIApplication.didEnterBackgroundNotification
        let returned = UIApplication.willEnterForegroundNotification
        #endif
        // App-lifetime observers: never removed.
        NotificationCenter.default.addObserver(forName: left, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.leftAt = .now }
        }
        NotificationCenter.default.addObserver(forName: returned, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appDidReturn() }
        }
    }

    private func appDidReturn() {
        if ProfileReturnPolicy.wasAwayLongEnough(since: leftAt, now: .now) {
            isWaiting = true
        }
        leftAt = nil
        askIfWaiting()
    }

    /// Also called when the player closes.
    func askIfWaiting() {
        guard isWaiting else { return }
        let decision = ProfileReturnPolicy.decision(
            asksAtLaunch: !plexService.automaticHomeSignIn
                && plexService.hasPlexHome
                && plexService.isSessionReady
                // Asks by itself once plex.tv answers.
                && !plexService.isUsingOfflineHomeSession,
            isDownloading: downloads.records.contains {
                $0.status == .downloading || $0.status == .preparing
            },
            isPlaying: playback.isPictureInPictureActive || playback.engine?.state == .playing,
            isPlayerOpen: playback.showPlayer || playback.engine != nil,
            needsNetwork: !plexService.bootstrapNetworkAvailable && keepsDownloadsOffline
        )
        isWaiting = decision == .wait
        if decision == .ask {
            plexService.requestHomeUserSelection()
        }
    }

    /// Switching needs plex.tv, so an offline picker would lock the viewer out
    /// of their downloads. The path seen on return can be stale (airplane mode
    /// turned on while suspended): take the picker back then. The launch
    /// picker has no active profile and stays.
    func networkDidChange() {
        guard !plexService.bootstrapNetworkAvailable else {
            askIfWaiting()
            return
        }
        guard plexService.needsHomeUserSelection, keepsDownloadsOffline else { return }
        plexService.cancelHomeUserSelection()
        isWaiting = !plexService.needsHomeUserSelection
    }

    /// As at launch, a PIN-protected profile never opens by itself offline.
    private var keepsDownloadsOffline: Bool {
        DownloadsFeature.isVisible && plexService.activeHomeUser?.isProtected != true
    }
}
