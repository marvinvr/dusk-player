import Foundation
import Testing
@testable import Dusk

@Suite("Subtitle delay policy")
struct SubtitleDelayPolicyTests {
    @Test func titlesShowSignedTenths() {
        #expect(SubtitleDelayPolicy.title(for: 0) == "0 s")
        #expect(SubtitleDelayPolicy.title(for: 500) == "+0.5 s")
        #expect(SubtitleDelayPolicy.title(for: -1200) == "\u{2212}1.2 s")
        #expect(SubtitleDelayPolicy.title(for: 10_000) == "+10.0 s")
        #expect(SubtitleDelayPolicy.title(for: -100) == "\u{2212}0.1 s")
    }

    @Test func clampsToTenSecondsEachWay() {
        #expect(SubtitleDelayPolicy.clamped(12_000) == 10_000)
        #expect(SubtitleDelayPolicy.clamped(-12_000) == -10_000)
        #expect(SubtitleDelayPolicy.clamped(-300) == -300)
    }

    @Test func stepsStayOnTheTenthGridWithoutDrift() {
        var value = 0
        for _ in 0..<37 { value = SubtitleDelayPolicy.stepped(value, by: 1) }
        #expect(value == 3700)
        for _ in 0..<50 { value = SubtitleDelayPolicy.stepped(value, by: -1) }
        #expect(value == -1300)
        // An off-grid value snaps to the nearest tenth first.
        #expect(SubtitleDelayPolicy.stepped(1240, by: 1) == 1300)
        #expect(SubtitleDelayPolicy.stepped(9_950, by: 1) == 10_000)
        #expect(SubtitleDelayPolicy.stepped(-10_000, by: -1) == -10_000)
    }

    @Test func availableOnlyForALocallyRenderedSelection() {
        #expect(SubtitleDelayPolicy.isAvailable(hasSelectedSubtitle: true, engineCanDelaySelection: true, isAirPlay: false))
        // Off.
        #expect(!SubtitleDelayPolicy.isAvailable(hasSelectedSubtitle: false, engineCanDelaySelection: true, isAirPlay: false))
        // Burned in by the server: AVPlayer has no legible option selected.
        #expect(!SubtitleDelayPolicy.isAvailable(hasSelectedSubtitle: true, engineCanDelaySelection: false, isAirPlay: false))
        #expect(!SubtitleDelayPolicy.isAvailable(hasSelectedSubtitle: true, engineCanDelaySelection: true, isAirPlay: true))
    }
}

@Suite("Subtitle cue timeline")
struct SubtitleCueTimelineTests {
    /// Cue "A" 10–12 s, "B" 15–17 s, as the push delegate reports them.
    private func timeline() -> SubtitleCueTimeline<String> {
        var timeline = SubtitleCueTimeline<String>()
        timeline.record("A", at: 10)
        timeline.record(nil, at: 12)
        timeline.record("B", at: 15)
        timeline.record(nil, at: 17)
        return timeline
    }

    @Test func zeroDelayFollowsTheMedia() {
        let timeline = timeline()
        #expect(timeline.text(at: 9.9, delaySeconds: 0) == nil)
        #expect(timeline.text(at: 10, delaySeconds: 0) == "A")
        #expect(timeline.text(at: 11.9, delaySeconds: 0) == "A")
        #expect(timeline.text(at: 12, delaySeconds: 0) == nil)
        #expect(timeline.text(at: 16, delaySeconds: 0) == "B")
    }

    @Test func positiveDelayShowsCuesLater() {
        let timeline = timeline()
        #expect(timeline.text(at: 10.4, delaySeconds: 0.5) == nil)
        #expect(timeline.text(at: 10.5, delaySeconds: 0.5) == "A")
        #expect(timeline.text(at: 12.4, delaySeconds: 0.5) == "A")
        #expect(timeline.text(at: 12.5, delaySeconds: 0.5) == nil)
    }

    @Test func negativeDelayShowsCuesEarlier() {
        let timeline = timeline()
        #expect(timeline.text(at: 7.9, delaySeconds: -2) == nil)
        #expect(timeline.text(at: 8, delaySeconds: -2) == "A")
        #expect(timeline.text(at: 13, delaySeconds: -2) == "B")
        #expect(timeline.text(at: 15, delaySeconds: -2) == nil)
    }

    @Test func outOfOrderAndRepeatedReportsKeepOneOrderedEvent() {
        var timeline = SubtitleCueTimeline<String>()
        timeline.record("B", at: 15)
        timeline.record("A", at: 10)
        timeline.record("A2", at: 10.0001)
        timeline.record(nil, at: 12)
        #expect(timeline.events.map(\.time) == [10, 12, 15])
        #expect(timeline.text(at: 11, delaySeconds: 0) == "A2")
        // A nil report means nothing on screen.
        #expect(timeline.text(at: 13, delaySeconds: 0) == nil)
    }

    @Test func pruneKeepsTheActiveCueAndWhatFollows() {
        var timeline = timeline()
        timeline.prune(at: 16, delaySeconds: 0)
        #expect(timeline.events.map(\.time) == [15, 17])
        #expect(timeline.text(at: 16, delaySeconds: 0) == "B")
        // Nothing active yet: nothing to drop.
        var early = self.timeline()
        early.prune(at: 5, delaySeconds: 0)
        #expect(early.events.count == 4)
    }

    @Test func flushForgetsEverything() {
        var timeline = timeline()
        timeline.flush()
        #expect(timeline.isEmpty)
        #expect(timeline.text(at: 11, delaySeconds: 0) == nil)
    }
}

@Suite("Subtitle delay store")
@MainActor
struct SubtitleDelayStoreTests {
    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_793_000_000)
    }

    private func makeDefaults() -> UserDefaults {
        let name = "SubtitleDelayStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func remembersPerItemAndNewItemsStartAtZero() throws {
        let defaults = makeDefaults()
        let store = SubtitleDelayStore(defaults: defaults)
        let movie = try #require(SubtitleDelayStore.key(serverID: "server-a", itemID: "42"))
        let other = try #require(SubtitleDelayStore.key(serverID: "server-a", itemID: "43"))
        store.setDelay(700, for: movie)
        #expect(store.delay(for: movie) == 700)
        #expect(store.delay(for: other) == 0)
        // Survives a relaunch.
        #expect(SubtitleDelayStore(defaults: defaults).delay(for: movie) == 700)
    }

    @Test func keysAreServerScoped() {
        let a = SubtitleDelayStore.key(serverID: "ab", itemID: "1")
        let b = SubtitleDelayStore.key(serverID: "a", itemID: "b1")
        #expect(a != b)
        #expect(SubtitleDelayStore.key(serverID: nil, itemID: "1") == SubtitleDelayStore.key(serverID: "", itemID: "1"))
        #expect(SubtitleDelayStore.key(serverID: "a", itemID: nil) == nil)
    }

    @Test func zeroRemovesTheEntry() {
        let store = SubtitleDelayStore(defaults: makeDefaults())
        store.setDelay(-300, for: "k")
        store.setDelay(0, for: "k")
        #expect(store.entries.isEmpty)
        #expect(store.delay(for: "k") == 0)
    }

    @Test func storesClampedValues() {
        let store = SubtitleDelayStore(defaults: makeDefaults())
        store.setDelay(25_000, for: "k")
        #expect(store.delay(for: "k") == 10_000)
    }

    @Test func dropsTheOldestBeyondTheCap() {
        let clock = Clock()
        let store = SubtitleDelayStore(defaults: makeDefaults(), now: { clock.now })
        for index in 0..<(SubtitleDelayStore.maximumCount + 5) {
            clock.now = clock.now.addingTimeInterval(1)
            store.setDelay(100, for: "item-\(index)")
        }
        #expect(store.entries.count == SubtitleDelayStore.maximumCount)
        #expect(store.entries["item-0"] == nil)
        #expect(store.entries["item-4"] == nil)
        #expect(store.entries["item-5"] != nil)
        #expect(store.entries["item-\(SubtitleDelayStore.maximumCount + 4)"] != nil)
    }
}
