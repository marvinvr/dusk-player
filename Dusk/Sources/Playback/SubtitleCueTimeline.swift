import Foundation

/// The cues AVPlayer's legible output announced, by item time, so a subtitle
/// delay can show each one earlier or later than the media says. The output
/// runs ahead of playback (`advanceIntervalForDelegateInvocation`) to serve
/// negative delays; positive delays only need the recent past, which `prune`
/// keeps.
///
/// Each event is the complete text on screen from its time on (nil = nothing),
/// as the push delegate reports it. `Text` is the cue's text type (styled
/// text in the player, plain strings in tests).
struct SubtitleCueTimeline<Text: Equatable>: Equatable {
    struct Event: Equatable {
        var time: TimeInterval
        var text: Text?
    }

    /// Events closer than this are the same moment.
    private static var sameTimeTolerance: TimeInterval { 0.001 }

    private(set) var events: [Event] = []

    var isEmpty: Bool { events.isEmpty }

    /// Records what the output shows from `time` on. A later report for the
    /// same moment replaces the earlier one.
    mutating func record(_ text: Text?, at time: TimeInterval) {
        guard time.isFinite else { return }
        let index = events.firstIndex { $0.time > time - Self.sameTimeTolerance } ?? events.endIndex
        if index < events.endIndex, abs(events[index].time - time) < Self.sameTimeTolerance {
            events[index].text = text
        } else {
            events.insert(Event(time: time, text: text), at: index)
        }
    }

    /// Seek, new track or new item: what was announced no longer applies.
    mutating func flush() {
        events.removeAll()
    }

    /// The text to show at `playerTime` with `delaySeconds` (positive = later):
    /// the cue the media had on screen at `playerTime - delaySeconds`.
    func text(at playerTime: TimeInterval, delaySeconds: TimeInterval) -> Text? {
        let mediaTime = playerTime - delaySeconds
        return events.last { $0.time <= mediaTime + Self.sameTimeTolerance }?.text
    }

    /// Drops events that can no longer show: everything before the one active
    /// at `playerTime - delaySeconds`.
    mutating func prune(at playerTime: TimeInterval, delaySeconds: TimeInterval) {
        let mediaTime = playerTime - delaySeconds
        guard let activeIndex = events.lastIndex(where: { $0.time <= mediaTime + Self.sameTimeTolerance }),
              activeIndex > 0 else { return }
        events.removeFirst(activeIndex)
    }
}
