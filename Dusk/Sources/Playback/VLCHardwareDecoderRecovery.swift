import Foundation

/// Brings libvlc's hardware video decoder back after it gave up mid-play.
///
/// libvlc 3's VideoToolbox decoder (`modules/codec/videotoolbox.m`) turns one
/// bad status into a permanent fallback: `kVTVideoDecoderBadDataErr` (a
/// damaged block), an unknown status, `NotAvailableNow` or two restarts in a
/// row log "decoder failure, Abort.", set `videotoolbox-failed` on the decoder
/// object and reload it onto `avcodec`. That variable lives as long as the
/// decoder, so seeks and flushes keep the software decoder for the rest of the
/// input; only a reopen creates a fresh decoder that tries VideoToolbox again.
///
/// Software HEVC/H.264 costs ~30× the CPU of VideoToolbox (1080p23.976 HEVC:
/// ~1 % vs ~28 % of a core on an M5 Max). Starved of CPU it shows exactly the
/// field symptom: audio carries on, about half the pictures are displayed and
/// the rest are counted as lost, and a re-seek changes nothing.
///
/// So once a mid-play failure is seen, the engine plays on in software until
/// the position is `margin` past the failure (a reopen seeks to the keyframe
/// before its target, which must not land in the same damaged GOP again), then
/// reopens in place. A failure on an input that never displayed a picture is
/// left alone: VideoToolbox could not decode that stream at all (or there is
/// no hardware decoder, as in the simulator), and reopening would only loop.
struct VLCHardwareDecoderRecovery {
    /// Playback past the failure before reopening.
    static let margin: TimeInterval = 12
    /// Reopens per item. A file damaged in many places plays on in software.
    static let maximumRecoveries = 2

    private(set) var recoveries = 0
    /// Every reopen this item gets has been used.
    var isSpent: Bool { recoveries >= Self.maximumRecoveries }
    /// Mid-play failures seen on this item, reopened or not.
    private(set) var failures = 0
    /// Failures counted by the log bridge that are already accounted for.
    private var failureBaseline = 0
    /// The current input displayed a picture before the failure.
    private var inputHadPictures = false
    /// Reopen once playback reaches this position.
    private(set) var pendingReopenPosition: TimeInterval?

    /// A new item: the recovery budget starts over.
    mutating func reset(failureBaseline: Int) {
        self = Self()
        self.failureBaseline = failureBaseline
    }

    /// The same item reopened (by this recovery or anything else): libvlc's
    /// counters restart and a new decoder is created.
    mutating func inputReopened(failureBaseline: Int) {
        self.failureBaseline = max(self.failureBaseline, failureBaseline)
        inputHadPictures = false
        pendingReopenPosition = nil
    }

    enum Event: Equatable {
        /// VideoToolbox gave up mid-play; a reopen is scheduled.
        case failed
        /// Reopen in place now.
        case reopen
    }

    /// Feed it every couple of seconds while the input is playing.
    /// `bridgeFailures` is the log bridge's never-reset failure count,
    /// `displayed` libvlc's displayed pictures for the current input.
    /// `allowsReopen` false (interlaced video with the stutter transcode on,
    /// see `VLCStutterTranscodeFallback`) counts failures but never reopens,
    /// and drops a reopen that was already scheduled.
    mutating func evaluate(
        bridgeFailures: Int,
        displayed: Int,
        position: TimeInterval,
        eligible: Bool,
        allowsReopen: Bool = true
    ) -> Event? {
        if !allowsReopen { pendingReopenPosition = nil }
        var event: Event?
        if bridgeFailures > failureBaseline {
            failureBaseline = bridgeFailures
            if inputHadPictures {
                failures += 1
                event = .failed
                if allowsReopen, recoveries < Self.maximumRecoveries {
                    pendingReopenPosition = position + Self.margin
                }
            }
        }
        // After the failure check: a failure first seen in the same sample as
        // the first pictures happened at start-up.
        if displayed > 0 { inputHadPictures = true }

        if event == nil, eligible, let target = pendingReopenPosition, position >= target {
            pendingReopenPosition = nil
            recoveries += 1
            return .reopen
        }
        return event
    }

    // MARK: libvlc log lines

    /// libvlc's error when VideoToolbox gives up on an ES.
    static func isHardwareDecoderFailure(_ message: String) -> Bool {
        message.hasPrefix("decoder failure, Abort")
    }

    /// libvlc found interlaced pictures: the video output's debug line, or
    /// the VideoToolbox decoder refusing them on iOS/tvOS.
    static func isInterlacedVideoSign(_ message: String) -> Bool {
        message.hasPrefix("Detected interlaced video")
            || message.hasPrefix("VT decoder doesn't handle deinterlacing")
    }

    private static let videoDecoderPrefix = "using video decoder module \""

    /// The module in `src/input/decoder.c`'s "using video decoder module "x"".
    static func videoDecoderModule(in message: String) -> String? {
        guard message.hasPrefix(videoDecoderPrefix) else { return nil }
        let name = message.dropFirst(videoDecoderPrefix.count).prefix { $0 != "\"" }
        return name.isEmpty ? nil : String(name)
    }

    /// Playback Info wording for the decoder libvlc runs now.
    static func decoderDescription(module: String?, failures: Int) -> String {
        guard let module else { return "Unknown" }
        let kind = module == "videotoolbox" ? "hardware" : "software"
        guard failures > 0 else { return "\(module) (\(kind))" }
        return "\(module) (\(kind)), VideoToolbox failed \(failures)× this item"
    }
}
