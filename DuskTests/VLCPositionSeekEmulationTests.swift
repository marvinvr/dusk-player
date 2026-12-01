import Foundation
import Testing
@testable import Dusk

@Suite("VLCKit position seek emulation")
struct VLCPositionSeekEmulationTests {
    private typealias Emulation = VLCPositionSeekEmulation

    @Test("The fraction is the target's share of the server's duration")
    func fractionFromDuration() {
        let emulation = Emulation(target: 300, duration: 2820, origin: 0.4)
        #expect(abs(emulation.fraction - 300.0 / 2820.0) < 1e-9)
        #expect(Emulation(target: 5000, duration: 2820, origin: 0).fraction == 0.999)
        #expect(Emulation(target: 0, duration: 2820, origin: 900).fraction == 0)
    }

    @Test("Times still at the old position wait; a close landing ends the seek")
    func landsClose() {
        var emulation = Emulation(target: 300, duration: 2820, origin: 0.4)
        #expect(emulation.observe(time: 0.6, elapsed: 0.2) == .waiting)
        #expect(emulation.observe(time: 0.9, elapsed: 0.5) == .waiting)
        // plex-demo, 1080i TS: asked for 300 s, libvlc reported 301.9 s.
        #expect(emulation.observe(time: 301.9, elapsed: 0.9) == .landed)
        #expect(emulation.corrections == 0)
    }

    @Test("A landing far off is corrected by the miss, at most twice")
    func correctsAFarLanding() {
        var emulation = Emulation(target: 1200, duration: 3600, origin: 10)
        let first = emulation.fraction
        // Uneven bitrate: a third of the bytes was only 1,110 s in.
        #expect(emulation.observe(time: 1110, elapsed: 0.8) == .correct(fraction: first + 90.0 / 3600))
        #expect(emulation.observe(time: 1212, elapsed: 1.6) == .correct(fraction: first + 90.0 / 3600 - 12.0 / 3600))
        #expect(emulation.corrections == Emulation.maximumCorrections)
        // Out of corrections: whatever it is now, the seek is over.
        #expect(emulation.observe(time: 1190, elapsed: 2.4) == .landed)
    }

    @Test("A short seek that lands nearer its origin is judged after the settle time")
    func shortSeekSettles() {
        var emulation = Emulation(target: 110, duration: 2820, origin: 100)
        #expect(emulation.observe(time: 100.4, elapsed: 0.4) == .waiting)
        #expect(emulation.observe(time: 104, elapsed: 1.0) == .waiting)
        // Still short after the settle time: corrected like any miss.
        let expected = 110.0 / 2820 + 5.0 / 2820
        #expect(emulation.observe(time: 105, elapsed: Emulation.settleTime) == .correct(fraction: expected))
        #expect(emulation.observe(time: 109, elapsed: Emulation.settleTime + 0.6) == .landed)
    }

    @Test("A backwards seek lands the same way")
    func backwardsSeek() {
        var emulation = Emulation(target: 60, duration: 2820, origin: 900)
        #expect(emulation.observe(time: 900.5, elapsed: 0.3) == .waiting)
        #expect(emulation.observe(time: 61.2, elapsed: 0.9) == .landed)
    }
}
