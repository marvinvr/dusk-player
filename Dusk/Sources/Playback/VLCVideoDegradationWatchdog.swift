import Foundation

/// Spots a VLCKit picture that has gone bad while the clock keeps running,
/// so the engine can do what a manual seek does: re-seek in place.
///
/// Field reports (Apple TV 4K, plain 1080p H.264 SDR MKV, VLCKit direct play):
/// after minutes of clean playback the picture turns choppy or freezes while
/// the audio carries on, and seeking back to the same spot plays smoothly
/// again. The degradation is inside libvlc's video pipeline and a seek flushes
/// it, so the watchdog keys on libvlc's own counters over a sliding window:
///
/// - **Late frames**: pictures libvlc threw away as too late (`lostPictures`),
///   plus frames the Metal enhancement renderer coalesced away, are a large
///   share of what should have shown, while the clock kept pace (a starving
///   network stream drops late pictures between refills too, and a seek would
///   only throw its buffer away).
/// - **Frozen picture**: the clock moved several seconds but not one picture
///   was displayed. Once per item: a still-image or sparse variable-frame-rate
///   track looks the same, and if one re-seek did not bring pictures back a
///   second will not either.
///
/// Feed it a sample every couple of seconds. Ineligible samples (paused, a
/// seek in flight, rate ≠ 1, no video output…) restart the window and the
/// settle time, so start-up, seeks and resumes never count.
struct VLCVideoDegradationWatchdog {
    enum Symptom: Equatable {
        case lateFrames(dropped: Int)
        case frozenPicture
    }

    struct Sample {
        var date: Date
        var position: TimeInterval
        var displayed: Int
        var lost: Int
        /// Frames the enhancement renderer replaced before drawing them.
        var rendererDropped: Int
    }

    /// Time the window must span before it is judged.
    static let window: TimeInterval = 10
    /// Clean playback needed after start, seek, resume or recovery.
    static let settle: TimeInterval = 15
    /// At least this many frames dropped in the window…
    static let minimumDropped = 48
    /// …and at least this share of the frames that should have shown.
    static let minimumDroppedRatio = 0.25
    /// The clock must advance this far in the window for a frozen picture.
    static let frozenClockAdvance: TimeInterval = 6
    /// Share of the window's wall time the clock must advance for late frames.
    static let lateFramesClockShare = 0.8
    /// Between two recoveries.
    static let cooldown: TimeInterval = 120
    /// Recoveries per item. Content that is simply too heavy must not loop.
    static let maximumRecoveries = 3

    private(set) var recoveries = 0
    private var frozenRecoveries = 0
    private var samples: [Sample] = []
    private var eligibleSince: Date?
    private var lastRecoveryAt: Date?

    /// A new item: everything starts over, including the recovery budget.
    mutating func reset() {
        self = Self()
    }

    /// Returns a symptom when the engine should re-seek in place now.
    mutating func evaluate(_ sample: Sample, eligible: Bool) -> Symptom? {
        guard eligible, recoveries < Self.maximumRecoveries else {
            restartWindow()
            return nil
        }
        if let last = samples.last,
           sample.displayed < last.displayed || sample.lost < last.lost
            || sample.rendererDropped < last.rendererDropped || sample.position < last.position {
            // Counters went backwards: libvlc reopened the input.
            restartWindow()
        }
        if eligibleSince == nil { eligibleSince = sample.date }
        samples.append(sample)

        guard let eligibleSince, sample.date.timeIntervalSince(eligibleSince) >= Self.settle else { return nil }
        if let lastRecoveryAt, sample.date.timeIntervalSince(lastRecoveryAt) < Self.cooldown { return nil }

        // Oldest sample that still leaves a full window to judge.
        guard let start = samples.last(where: { sample.date.timeIntervalSince($0.date) >= Self.window }) else {
            return nil
        }
        samples.removeAll { $0.date < start.date }

        let displayed = sample.displayed - start.displayed
        let dropped = (sample.lost - start.lost) + (sample.rendererDropped - start.rendererDropped)
        let advanced = sample.position - start.position

        let symptom: Symptom?
        let span = sample.date.timeIntervalSince(start.date)
        if displayed == 0, advanced >= Self.frozenClockAdvance, sample.displayed > 0 {
            symptom = frozenRecoveries == 0 ? .frozenPicture : nil
        } else if dropped >= Self.minimumDropped,
                  advanced >= span * Self.lateFramesClockShare,
                  Double(dropped) / Double(max(dropped + displayed, 1)) >= Self.minimumDroppedRatio {
            symptom = .lateFrames(dropped: dropped)
        } else {
            symptom = nil
        }

        if symptom != nil {
            if symptom == .frozenPicture { frozenRecoveries += 1 }
            recoveries += 1
            lastRecoveryAt = sample.date
            restartWindow()
        }
        return symptom
    }

    private mutating func restartWindow() {
        samples.removeAll()
        eligibleSince = nil
    }
}
