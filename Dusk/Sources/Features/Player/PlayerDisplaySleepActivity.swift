import Foundation

/// Keeps the display awake for the iPad app on a Mac, where macOS ignores
/// `UIApplication.isIdleTimerDisabled`. Inert everywhere else. Holds at most
/// one activity; the system also ends it if this object goes away.
@MainActor
final class PlayerDisplaySleepActivity {
    private let isEnabled: Bool
    private let begin: () -> any NSObjectProtocol
    private let end: (any NSObjectProtocol) -> Void
    private var activity: (any NSObjectProtocol)?

    init(
        isEnabled: Bool = ProcessInfo.processInfo.isiOSAppOnMac,
        begin: @escaping () -> any NSObjectProtocol = {
            ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .userInitiated],
                reason: "Video playback"
            )
        },
        end: @escaping (any NSObjectProtocol) -> Void = { ProcessInfo.processInfo.endActivity($0) }
    ) {
        self.isEnabled = isEnabled
        self.begin = begin
        self.end = end
    }

    func update(preventsSleep: Bool) {
        if preventsSleep {
            guard isEnabled, activity == nil else { return }
            activity = begin()
        } else if let activity {
            self.activity = nil
            end(activity)
        }
    }
}
