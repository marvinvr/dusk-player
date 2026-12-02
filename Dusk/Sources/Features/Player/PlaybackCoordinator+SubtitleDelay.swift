import Foundation

/// Subtitle timing offset. The rules live in `SubtitleDelayPolicy`; each
/// engine applies the value (`PlaybackEngine.setSubtitleDelay`).
extension PlaybackCoordinator {
    /// Whether the player controls show the delay: a subtitle is selected and
    /// the engine renders it on the device. Burned-in subtitles (Plex server
    /// streams/transcodes) and AirPlay cannot be moved.
    func canAdjustSubtitleDelay(hasSelectedSubtitle: Bool) -> Bool {
        SubtitleDelayPolicy.isAvailable(
            hasSelectedSubtitle: hasSelectedSubtitle,
            engineCanDelaySelection: engine?.canDelaySelectedSubtitle == true,
            isAirPlay: isAirPlaySession || debugInfo?.decision == .airPlay
        )
    }

    /// Sets the delay for the item now playing and remembers it for the item.
    func setSubtitleDelay(milliseconds requested: Int) {
        let milliseconds = SubtitleDelayPolicy.clamped(requested)
        guard milliseconds != subtitleDelayMilliseconds else { return }
        subtitleDelayMilliseconds = milliseconds
        engine?.setSubtitleDelay(milliseconds: milliseconds)
        if let subtitleDelayItemKey {
            SubtitleDelayStore.shared.setDelay(milliseconds, for: subtitleDelayItemKey)
        }
    }

    func stepSubtitleDelay(by steps: Int) {
        setSubtitleDelay(milliseconds: SubtitleDelayPolicy.stepped(subtitleDelayMilliseconds, by: steps))
    }

    /// A new library item: its remembered delay, or zero.
    func restoreSubtitleDelay(serverID: String?, itemID: String, on newEngine: any PlaybackEngine) {
        subtitleDelayItemKey = SubtitleDelayStore.key(serverID: serverID, itemID: itemID)
        subtitleDelayMilliseconds = subtitleDelayItemKey.map { SubtitleDelayStore.shared.delay(for: $0) } ?? 0
        newEngine.setSubtitleDelay(milliseconds: subtitleDelayMilliseconds)
    }

    /// Live TV, IPTV or teardown: nothing to remember.
    func resetSubtitleDelay() {
        subtitleDelayMilliseconds = 0
        subtitleDelayItemKey = nil
    }
}
