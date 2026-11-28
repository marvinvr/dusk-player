import Foundation
import Testing
@testable import Dusk

@Suite("VLCKit hardware decoder recovery")
struct VLCHardwareDecoderRecoveryTests {
    private typealias Recovery = VLCHardwareDecoderRecovery

    @Test("A mid-play VideoToolbox failure reopens once playback is past the margin")
    func midPlayFailureReopensAfterMargin() {
        var recovery = Recovery()
        recovery.reset(failureBaseline: 3)
        #expect(recovery.evaluate(bridgeFailures: 3, displayed: 100, position: 500, eligible: true) == nil)
        #expect(recovery.evaluate(bridgeFailures: 4, displayed: 140, position: 502, eligible: true) == .failed)
        #expect(recovery.pendingReopenPosition == 502 + Recovery.margin)
        #expect(recovery.evaluate(bridgeFailures: 4, displayed: 180, position: 510, eligible: true) == nil)
        #expect(recovery.evaluate(bridgeFailures: 4, displayed: 230, position: 514, eligible: false) == nil)
        #expect(recovery.evaluate(bridgeFailures: 4, displayed: 280, position: 516, eligible: true) == .reopen)
        #expect(recovery.recoveries == 1)
        #expect(recovery.pendingReopenPosition == nil)
    }

    @Test("A failure before the input showed a picture is left alone (no hardware, unsupported stream)")
    func startupFailureIsIgnored() {
        var recovery = Recovery()
        recovery.reset(failureBaseline: 0)
        // Simulator: VideoToolbox opens, fails on the first block, avcodec takes over.
        #expect(recovery.evaluate(bridgeFailures: 1, displayed: 40, position: 2, eligible: true) == nil)
        for second in stride(from: 4.0, through: 60, by: 2) {
            #expect(recovery.evaluate(bridgeFailures: 1, displayed: Int(second) * 24, position: second, eligible: true) == nil)
        }
        #expect(recovery.failures == 0)
    }

    @Test("A reopen that fails again at once does not loop; a later mid-play failure still recovers")
    func reopenedInputStartsOver() {
        var recovery = Recovery()
        recovery.reset(failureBaseline: 0)
        _ = recovery.evaluate(bridgeFailures: 0, displayed: 100, position: 100, eligible: true)
        #expect(recovery.evaluate(bridgeFailures: 1, displayed: 120, position: 102, eligible: true) == .failed)
        #expect(recovery.evaluate(bridgeFailures: 1, displayed: 400, position: 116, eligible: true) == .reopen)

        recovery.inputReopened(failureBaseline: 1)
        // The fresh input's first sample already carries a start-up failure.
        #expect(recovery.evaluate(bridgeFailures: 2, displayed: 30, position: 117, eligible: true) == nil)
        #expect(recovery.pendingReopenPosition == nil)

        recovery.inputReopened(failureBaseline: 2)
        _ = recovery.evaluate(bridgeFailures: 2, displayed: 50, position: 300, eligible: true)
        #expect(recovery.evaluate(bridgeFailures: 3, displayed: 90, position: 302, eligible: true) == .failed)
        #expect(recovery.evaluate(bridgeFailures: 3, displayed: 400, position: 320, eligible: true) == .reopen)
        #expect(recovery.recoveries == 2)
    }

    @Test("The reopen budget is per item")
    func budgetIsPerItem() {
        var recovery = Recovery()
        recovery.reset(failureBaseline: 0)
        var failures = 0
        var position: TimeInterval = 100
        for _ in 0..<Recovery.maximumRecoveries {
            _ = recovery.evaluate(bridgeFailures: failures, displayed: 100, position: position, eligible: true)
            failures += 1
            #expect(recovery.evaluate(bridgeFailures: failures, displayed: 140, position: position + 2, eligible: true) == .failed)
            #expect(recovery.evaluate(bridgeFailures: failures, displayed: 400, position: position + 20, eligible: true) == .reopen)
            recovery.inputReopened(failureBaseline: failures)
            position += 100
        }
        _ = recovery.evaluate(bridgeFailures: failures, displayed: 100, position: position, eligible: true)
        #expect(recovery.evaluate(bridgeFailures: failures + 1, displayed: 140, position: position + 2, eligible: true) == .failed)
        #expect(recovery.pendingReopenPosition == nil)
        #expect(recovery.evaluate(bridgeFailures: failures + 1, displayed: 400, position: position + 60, eligible: true) == nil)

        recovery.reset(failureBaseline: failures + 1)
        _ = recovery.evaluate(bridgeFailures: failures + 1, displayed: 100, position: 10, eligible: true)
        #expect(recovery.evaluate(bridgeFailures: failures + 2, displayed: 140, position: 12, eligible: true) == .failed)
        #expect(recovery.pendingReopenPosition != nil)
    }

    @Test("libvlc log lines are parsed")
    func logLines() {
        #expect(Recovery.videoDecoderModule(in: #"using video decoder module "videotoolbox""#) == "videotoolbox")
        #expect(Recovery.videoDecoderModule(in: #"using video decoder module "avcodec""#) == "avcodec")
        #expect(Recovery.videoDecoderModule(in: #"using audio decoder module "spdif""#) == nil)
        #expect(Recovery.isHardwareDecoderFailure("decoder failure, Abort."))
        #expect(!Recovery.isHardwareDecoderFailure("VideoToolbox reported invalid data."))
        #expect(Recovery.decoderDescription(module: "videotoolbox", failures: 0) == "videotoolbox (hardware)")
        #expect(Recovery.decoderDescription(module: "avcodec", failures: 1) == "avcodec (software), VideoToolbox failed 1× this item")
        #expect(Recovery.decoderDescription(module: nil, failures: 0) == "Unknown")
    }
}
