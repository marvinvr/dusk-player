import Foundation

/// A time seek carried out as a byte-position seek, for inputs libvlc cannot
/// seek by time.
///
/// libvlc 3's MPEG-TS demuxer only seeks by time, and only measures a file's
/// length, on a stream that can "fast seek" (`modules/demux/mpeg/ts.c`,
/// `SeekToTime` / `ProbeEnd`). Its HTTP access never can
/// (`modules/access/http/access.c`), so a TS file played from a server has
/// no length and every time seek fails ("INPUT_CONTROL_SET_TIME … failed or
/// not possible"): a resume played from the start. A position seek still
/// works there, as a seek to that fraction of the file's bytes, and the
/// clock is right afterwards (measured against plex-demo: asked for 300 s,
/// landed at 301.9 s).
///
/// The fraction comes from the server's duration, so it is only as exact as
/// the bitrate is even. The first landing is checked and corrected when it is
/// far off. The seek must not be issued before the input reported a time:
/// the demuxer takes its clock origin from the first PCR it reads, and a
/// seek ahead of that makes the whole session count from zero.
struct VLCPositionSeekEmulation: Equatable {
    /// A landing this close to the target is good enough.
    static let tolerance: TimeInterval = 3
    static let maximumCorrections = 2

    let target: TimeInterval
    /// The item's duration from the server's metadata.
    let duration: TimeInterval
    /// Where playback was when the seek was issued.
    let origin: TimeInterval
    private(set) var fraction: Double
    private(set) var corrections = 0

    init(target: TimeInterval, duration: TimeInterval, origin: TimeInterval) {
        self.target = target
        self.duration = duration
        self.origin = origin
        fraction = Self.clamp(target / duration)
    }

    enum Verdict: Equatable {
        /// The reported time is still the old position's.
        case waiting
        /// Landed close enough, or out of corrections.
        case landed
        /// Landed far off: seek again to this fraction.
        case correct(fraction: Double)
    }

    /// A seek that has not shown up in the reported time after this long is
    /// judged where it is (a short seek can land nearer its origin).
    static let settleTime: TimeInterval = 2

    /// Feed it the times libvlc reports after the seek, with the time since
    /// the seek was issued.
    mutating func observe(time: TimeInterval, elapsed: TimeInterval) -> Verdict {
        // Landed means closer to the target than to where the seek started.
        guard abs(time - target) < abs(time - origin) || elapsed >= Self.settleTime else { return .waiting }
        let error = target - time
        guard abs(error) > Self.tolerance, corrections < Self.maximumCorrections else { return .landed }
        corrections += 1
        fraction = Self.clamp(fraction + error / duration)
        return .correct(fraction: fraction)
    }

    private static func clamp(_ fraction: Double) -> Double {
        min(max(fraction, 0), 0.999)
    }
}
