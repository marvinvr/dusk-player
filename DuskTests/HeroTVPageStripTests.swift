#if os(tvOS)
import Foundation
import Testing
@testable import Dusk

/// The tvOS Home hero's looping page strip: every one-page step, the wrap
/// included, is a move to the neighbouring slot, and one left/right press
/// is never counted twice.
@MainActor
@Suite("Hero TV page strip")
struct HeroTVPageStripTests {
    /// Lands on `slot` the way `settleTVPages` does: at rest there, with its
    /// neighbours brought round.
    private func land(_ strip: HeroTVPageStrip, on slot: Int, count: Int) {
        strip.restingSlot = slot
        strip.visibleSlots = HeroTVVisibleSlots(slot: slot)
        strip.ensureNeighbours(ofSlot: slot, count: count)
    }

    @Test("Every page sits on exactly one slot of a contiguous run", arguments: [1, 2, 3, 10])
    func runIsContiguous(count: Int) {
        let strip = HeroTVPageStrip(firstItem: 0)
        let slots = (0..<count).map { strip.slot(ofItem: $0, count: count) }
        #expect(Set(slots).count == count)
        #expect(slots.max()! - slots.min()! == count - 1)
        for item in 0..<count {
            #expect(strip.item(atSlot: strip.slot(ofItem: item, count: count), count: count) == item)
        }
        #expect(strip.slot(ofItem: 0, count: count) == HeroTVPageStrip.centerSlot)
    }

    @Test("The first page has the last one on its left", arguments: [3, 10])
    func firstPageHasLastOnTheLeft(count: Int) {
        let strip = HeroTVPageStrip(firstItem: 0)
        let first = strip.slot(ofItem: 0, count: count)
        #expect(strip.item(atSlot: first - 1, count: count) == count - 1)
        #expect(strip.item(atSlot: first + 1, count: count) == 1)
    }

    @Test("Stepping round the loop is always one slot", arguments: [3, 4, 10])
    func steppingRoundTheLoop(count: Int) {
        for direction in [1, -1] {
            let strip = HeroTVPageStrip(firstItem: 0)
            var slot = strip.slot(ofItem: 0, count: count)
            var item = 0
            for _ in 0..<(count * 3) {
                land(strip, on: slot, count: count)
                let next = (item + direction + count) % count
                #expect(strip.item(atSlot: slot + direction, count: count) == next)
                slot += direction
                item = next
            }
        }
    }

    @Test("Two pages: the other page is brought round to the side asked for")
    func twoPages() {
        let strip = HeroTVPageStrip(firstItem: 0)
        var slot = strip.slot(ofItem: 0, count: 2)
        var item = 0
        for _ in 0..<5 {
            land(strip, on: slot, count: 2)
            #expect(strip.bringNeighbour(ofSlot: slot, direction: 1, count: 2))
            #expect(strip.item(atSlot: slot + 1, count: 2) == 1 - item)
            slot += 1
            item = 1 - item
        }
    }

    @Test("A page on screen is never moved, unless asked to")
    func visiblePageStays() {
        let strip = HeroTVPageStrip(firstItem: 0)
        let first = strip.slot(ofItem: 0, count: 2)
        // Mid-slide from page 0 to page 1: both on screen.
        strip.visibleSlots = HeroTVVisibleSlots(offset: CGFloat(first) * 100 + 50, pageWidth: 100)
        #expect(!strip.bringNeighbour(ofSlot: first + 1, direction: 1, count: 2))
        #expect(strip.item(atSlot: first, count: 2) == 0)
        #expect(strip.bringNeighbour(ofSlot: first + 1, direction: 1, count: 2, evenIfVisible: true))
    }

    @Test("Recentring keeps the page at rest where it is")
    func recentringKeepsThePage() {
        let count = 10
        let strip = HeroTVPageStrip(firstItem: 0)
        var slot = strip.slot(ofItem: 0, count: count)
        var item = 0
        var recentred = false
        for _ in 0..<(HeroTVPageStrip.slotCount) {
            land(strip, on: slot, count: count)
            if let delta = strip.recentringDelta(count: count) {
                strip.recentre(by: delta)
                slot = strip.restingSlot
                recentred = true
            }
            #expect(strip.item(atSlot: slot, count: count) == item)
            #expect(slot > 0 && slot < HeroTVPageStrip.slotCount - 1)
            slot += 1
            item = (item + 1) % count
        }
        #expect(recentred)
    }

    @Test("Engine move, then the press's command: one step")
    func engineMoveThenCommand() {
        let strip = HeroTVPageStrip(firstItem: 0)
        strip.noteFocusMove(from: 0, to: 1, count: 10)
        #expect(strip.noteMoveCommand(1))
        // The next press, which the engine could not move for, is its own.
        #expect(!strip.noteMoveCommand(1))
    }

    @Test("The press's command, then the engine move: one step, the next press counts")
    func commandThenEngineMove() {
        let strip = HeroTVPageStrip(firstItem: 0)
        #expect(!strip.noteMoveCommand(1))
        strip.noteFocusMove(from: 0, to: 1, count: 10)
        #expect(!strip.noteMoveCommand(1))
    }

    @Test("A move the hero made itself is not the engine's")
    func programmaticMove() {
        let strip = HeroTVPageStrip(firstItem: 0)
        strip.programmaticFocusItem = 1
        strip.noteFocusMove(from: 0, to: 1, count: 10)
        #expect(!strip.noteMoveCommand(1))
    }

    @Test("A press the other way is not paired")
    func oppositeDirection() {
        let strip = HeroTVPageStrip(firstItem: 0)
        strip.noteFocusMove(from: 0, to: 1, count: 10)
        #expect(!strip.noteMoveCommand(-1))
    }
}
#endif
