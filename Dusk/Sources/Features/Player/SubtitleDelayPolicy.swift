import Foundation

/// Subtitle timing offset: shifts the cues of the selected subtitle against the
/// picture while playing. Positive values show subtitles later, negative values
/// earlier. Kept in whole milliseconds so 0.1 s steps never drift.
///
/// VLCKit applies it natively (`currentVideoSubTitleDelay`); AVPlayer draws the
/// cues itself through `SubtitleCueTimeline` while it is non-zero. Subtitles the
/// server burns into the picture (AirPlay, Plex server streams/transcodes)
/// cannot move, so the control is hidden there rather than shown inert.
enum SubtitleDelayPolicy {
    static let stepMilliseconds = 100
    static let range = -10_000...10_000

    /// Footer under the control: the sign is the one thing that is not obvious.
    static let timingDescription = "Positive values show subtitles later."

    static func clamped(_ milliseconds: Int) -> Int {
        min(max(milliseconds, range.lowerBound), range.upperBound)
    }

    /// A value on the 0.1 s grid, clamped to the range.
    static func stepped(_ milliseconds: Int, by steps: Int) -> Int {
        let base = (Double(milliseconds) / Double(stepMilliseconds)).rounded()
        return clamped((Int(base) + steps) * stepMilliseconds)
    }

    /// "0 s", "+0.5 s", "−1.2 s", "+10.0 s".
    static func title(for milliseconds: Int) -> String {
        if milliseconds == 0 { return "0 s" }
        let sign = milliseconds > 0 ? "+" : "\u{2212}"
        let tenths = (abs(milliseconds) + 50) / 100
        return "\(sign)\(tenths / 10).\(tenths % 10) s"
    }

    /// Whether the control applies to what is on screen: a subtitle is selected
    /// and the engine renders it on the device (not burned in, not on an
    /// AirPlay receiver).
    static func isAvailable(
        hasSelectedSubtitle: Bool,
        engineCanDelaySelection: Bool,
        isAirPlay: Bool
    ) -> Bool {
        hasSelectedSubtitle && engineCanDelaySelection && !isAirPlay
    }
}

/// The subtitle delay per item, so reopening an item brings its offset back
/// and every other item starts at zero. Small and throwaway: a capped
/// dictionary in UserDefaults keyed by server and item, the oldest entries
/// dropped first. Zero is never stored.
@MainActor
final class SubtitleDelayStore {
    struct Entry: Codable, Equatable, Sendable {
        var milliseconds: Int
        var updatedAt: Date

        enum CodingKeys: String, CodingKey {
            case milliseconds = "d"
            case updatedAt = "t"
        }
    }

    static let shared = SubtitleDelayStore()
    static let maximumCount = 100
    static let storageKey = "subtitleDelays"

    private let defaults: UserDefaults
    private let now: () -> Date
    private(set) var entries: [String: Entry]

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        entries = (defaults.data(forKey: Self.storageKey))
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    /// The item on its server; nil without an item id.
    static func key(serverID: String?, itemID: String?) -> String? {
        guard let itemID, !itemID.isEmpty else { return nil }
        let server = serverID.flatMap { $0.isEmpty ? nil : $0 } ?? "local"
        return "\(server.utf8.count):\(server)\(itemID)"
    }

    func delay(for key: String) -> Int {
        SubtitleDelayPolicy.clamped(entries[key]?.milliseconds ?? 0)
    }

    func setDelay(_ milliseconds: Int, for key: String) {
        let value = SubtitleDelayPolicy.clamped(milliseconds)
        if value == 0 {
            guard entries.removeValue(forKey: key) != nil else { return }
        } else {
            entries[key] = Entry(milliseconds: value, updatedAt: now())
            if entries.count > Self.maximumCount {
                let overflow = entries.count - Self.maximumCount
                for staleKey in entries.sorted(by: { $0.value.updatedAt < $1.value.updatedAt })
                    .prefix(overflow).map(\.key) {
                    entries.removeValue(forKey: staleKey)
                }
            }
        }
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
