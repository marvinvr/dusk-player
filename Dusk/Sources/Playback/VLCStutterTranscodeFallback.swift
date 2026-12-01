import Foundation

/// Decides when a VLCKit direct play should leave for a server transcode
/// because the device cannot keep the picture smooth ("Transcode When Playback
/// Stutters", `UserPreferences.transcodesWhenPlaybackStutters`).
///
/// Apple's hardware H.264 decoder refuses interlaced streams (a VideoToolbox
/// session that requires hardware fails with `kVTVideoDecoderMalfunctionErr`
/// for PAFF and MBAFF alike), so libvlc decodes them in software with a
/// deinterlacer on top: about ten times the CPU of the hardware path. A fast
/// chip carries that; an Apple TV may not, and then the picture turns choppy
/// while the audio carries on. The server can deinterlace and re-encode to
/// progressive H.264, which every device decodes in hardware.
///
/// - **Interlaced video** (server metadata, or libvlc found interlaced
///   pictures): the hardware decoder recovery never reopens (a reopen cannot
///   bring VideoToolbox back for such a stream), and the first real stutter,
///   or the device heating up to `serious`, asks for the transcode.
/// - **Progressive video**: the hardware decoder recovery keeps its reopens.
///   Once they are spent, the next real stutter asks for the transcode.
///
/// "Real stutter" is the video watchdog's own symptom
/// (`VLCVideoDegradationWatchdog`): a quarter of the frames lost over ten
/// seconds while the clock kept pace, or no picture at all, never judged
/// during start-up, seeks, pauses or buffering. A request is made once per
/// item; if the server cannot deliver, playback carries on as before.
struct VLCStutterTranscodeFallback {
    enum Reason: String, Sendable, Equatable {
        /// Interlaced video stuttered in software.
        case interlacedStutter
        /// Interlaced video heated the device up to `serious`.
        case interlacedThermal
        /// Progressive video stuttered after the hardware decoder reopens were spent.
        case stutterAfterDecoderRecovery
    }

    struct Input {
        /// The video is interlaced (server metadata or libvlc's own finding).
        var interlaced: Bool
        /// The hardware decoder recovery has used all its reopens on this item.
        var hardwareRecoverySpent: Bool
        /// The video watchdog's verdict for this sample.
        var symptom: VLCVideoDegradationWatchdog.Symptom?
        var thermalState: ProcessInfo.ThermalState
        /// Steady playback: not paused, seeking, starting or buffering.
        var eligible: Bool
    }

    /// Eligible samples in a row at `serious` or above before heat counts.
    static let thermalSamples = 3

    /// The transcode asked for on this item, if any.
    private(set) var request: Reason?
    /// The device was cooler than `serious` at some point during this item:
    /// only a rise counts, not a device that was already hot when it started.
    private var sawCoolerDevice = false
    private var hotSamples = 0

    /// A new item.
    mutating func reset() {
        self = Self()
    }

    /// Whether the hardware decoder recovery may reopen in place. Not for
    /// interlaced video: VideoToolbox would refuse it again.
    static func allowsHardwareDecoderReopen(interlaced: Bool) -> Bool {
        !interlaced
    }

    /// Returns a reason the first time this item should move to a server
    /// transcode; nil afterwards and otherwise.
    mutating func evaluate(_ input: Input) -> Reason? {
        if input.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue {
            sawCoolerDevice = true
            hotSamples = 0
        } else if input.eligible {
            hotSamples += 1
        }
        guard request == nil, input.eligible else { return nil }

        let reason: Reason?
        if input.interlaced {
            if input.symptom != nil {
                reason = .interlacedStutter
            } else if sawCoolerDevice, hotSamples >= Self.thermalSamples {
                reason = .interlacedThermal
            } else {
                reason = nil
            }
        } else if input.hardwareRecoverySpent, input.symptom != nil {
            reason = .stutterAfterDecoderRecovery
        } else {
            reason = nil
        }
        request = reason
        return reason
    }
}
