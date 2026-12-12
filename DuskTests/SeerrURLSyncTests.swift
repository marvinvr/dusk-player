import Foundation
import Testing
@testable import Dusk

@Suite("Seerr URL iCloud sync")
@MainActor
struct SeerrURLSyncTests {
    private let a = "https://seerr.example.com"
    private let b = "https://requests.example.org"
    private let c = "http://192.168.1.20:5055"

    private func seed(_ url: String) -> SeerrURLSync.CloudValue { .init(url: url, followable: false) }
    private func connected(_ url: String) -> SeerrURLSync.CloudValue { .init(url: url, followable: true) }

    // MARK: merge

    @Test func nothingAnywhereDoesNothing() {
        #expect(SeerrURLSync.merge(device: nil, cloud: nil, lastSynced: nil)
            == .init(action: .none, lastSynced: nil))
    }

    @Test func deviceOnlySeeds() {
        // Migration: an existing setup seeds iCloud.
        #expect(SeerrURLSync.merge(device: a, cloud: nil, lastSynced: nil)
            == .init(action: .push(seed(a)), lastSynced: a))
        #expect(SeerrURLSync.merge(device: a, cloud: nil, lastSynced: b)
            == .init(action: .push(seed(a)), lastSynced: a))
    }

    @Test func cloudOnlyAdoptsSeedOrConnect() {
        #expect(SeerrURLSync.merge(device: nil, cloud: seed(a), lastSynced: nil)
            == .init(action: .adopt(a), lastSynced: a))
        #expect(SeerrURLSync.merge(device: nil, cloud: connected(a), lastSynced: nil)
            == .init(action: .adopt(a), lastSynced: a))
        // A URL changed elsewhere after this device disconnected from another.
        #expect(SeerrURLSync.merge(device: nil, cloud: connected(b), lastSynced: a)
            == .init(action: .adopt(b), lastSynced: b))
    }

    @Test func disconnectedURLIsNotReadopted() {
        #expect(SeerrURLSync.merge(device: nil, cloud: connected(a), lastSynced: a)
            == .init(action: .none, lastSynced: a))
    }

    @Test func agreementRecordsLastSynced() {
        #expect(SeerrURLSync.merge(device: a, cloud: seed(a), lastSynced: nil)
            == .init(action: .none, lastSynced: a))
        #expect(SeerrURLSync.merge(device: a, cloud: connected(a), lastSynced: b)
            == .init(action: .none, lastSynced: a))
    }

    @Test func divergedSetupsKeepTheDeviceValue() {
        // Migration with two working setups: neither overwrites the other.
        for value in [seed(b), connected(b)] {
            #expect(SeerrURLSync.merge(device: a, cloud: value, lastSynced: nil)
                == .init(action: .none, lastSynced: nil))
            #expect(SeerrURLSync.merge(device: a, cloud: value, lastSynced: c)
                == .init(action: .none, lastSynced: c))
        }
    }

    @Test func followsConnectWhileStillOnOldSyncedValue() {
        #expect(SeerrURLSync.merge(device: a, cloud: connected(b), lastSynced: a)
            == .init(action: .adopt(b), lastSynced: b))
    }

    @Test func neverFollowsAnotherDevicesSeed() {
        // This device seeded `a`, another (stale) seeded `b` and won.
        #expect(SeerrURLSync.merge(device: a, cloud: seed(b), lastSynced: a)
            == .init(action: .none, lastSynced: nil))
    }

    @Test func localChangeSinceSyncSeeds() {
        #expect(SeerrURLSync.merge(device: b, cloud: connected(a), lastSynced: a)
            == .init(action: .push(seed(b)), lastSynced: b))
    }

    @Test func onlyPlainServerURLsAreSyncable() {
        #expect(SeerrURLSync.syncable(a) == a)
        #expect(SeerrURLSync.syncable(c) == c)
        #expect(SeerrURLSync.syncable("https://seerr.example.com/seerr") == "https://seerr.example.com/seerr")
        #expect(SeerrURLSync.syncable(nil) == nil)
        #expect(SeerrURLSync.syncable("") == nil)
        #expect(SeerrURLSync.syncable("ftp://seerr.example.com") == nil)
        #expect(SeerrURLSync.syncable("seerr.example.com") == nil)
        #expect(SeerrURLSync.syncable("https://user:secret@seerr.example.com") == nil)
        #expect(SeerrURLSync.syncable("https://seerr.example.com?apiKey=secret") == nil)
        #expect(SeerrURLSync.syncable("https://seerr.example.com#token") == nil)
    }

    // MARK: coordinator

    private final class FakeCloud: SeerrURLCloud {
        var value: SeerrURLSync.CloudValue?
        var writes: [SeerrURLSync.CloudValue] = []
        var handler: (@MainActor (Bool) -> Void)?

        func read() -> SeerrURLSync.CloudValue? { value }
        func write(_ value: SeerrURLSync.CloudValue) {
            self.value = value
            writes.append(value)
        }
        func synchronize() {}
        func observeExternalChanges(_ handler: @escaping @MainActor (Bool) -> Void) {
            self.handler = handler
        }
    }

    private func makeDefaults() -> UserDefaults {
        let name = "SeerrURLSyncTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func twoDevicesShareOneURL() {
        let cloud = FakeCloud()
        let first = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())
        let second = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())

        // Existing user: the first device seeds iCloud on launch.
        #expect(first.reconcile(device: a) == nil)
        #expect(cloud.value == seed(a))
        // A fresh device adopts it.
        #expect(second.reconcile(device: nil) == a)

        // Changing the URL on the first device moves the second, which still
        // had the old synced value.
        first.didConnect(to: b)
        #expect(cloud.value == connected(b))
        #expect(second.reconcile(device: a) == b)
        #expect(second.reconcile(device: b) == nil)
    }

    @Test func deviceWithItsOwnURLIsLeftAlone() {
        let cloud = FakeCloud()
        cloud.value = connected(a)
        let device = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())

        #expect(device.reconcile(device: c) == nil)
        #expect(cloud.writes.isEmpty)
        // A later change elsewhere still doesn't override it.
        cloud.value = connected(b)
        #expect(device.reconcile(device: c) == nil)
        #expect(cloud.writes.isEmpty)
    }

    @Test func disconnectKeepsCloudAndDoesNotComeBack() {
        let cloud = FakeCloud()
        let device = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())
        device.didConnect(to: a)

        device.didDisconnect(from: a)
        #expect(cloud.value == connected(a))
        #expect(device.reconcile(device: nil) == nil)
        // A different URL connected on another device is offered again.
        cloud.value = connected(b)
        #expect(device.reconcile(device: nil) == b)
    }

    @Test func disconnectFromDivergedURLDoesNotAdoptTheCloudOne() {
        let cloud = FakeCloud()
        cloud.value = connected(a)
        let device = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())
        #expect(device.reconcile(device: c) == nil)

        device.didDisconnect(from: c)
        #expect(device.reconcile(device: nil) == nil)
        #expect(cloud.value == connected(a))
    }

    @Test func discardedInitialPushDoesNotOverwriteWorkingSetup() {
        // Fresh install of an existing setup: iCloud reads empty before the
        // first download, so the device pushes; the download then wins.
        let cloud = FakeCloud()
        let device = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())
        #expect(device.reconcile(device: c) == nil)
        #expect(cloud.value == seed(c))

        cloud.value = connected(a)
        #expect(device.reconcile(device: c, resetsAgreement: true) == nil)
        #expect(cloud.value == connected(a))
    }

    @Test func startMergesNowAndOnExternalChange() {
        let cloud = FakeCloud()
        cloud.value = seed(a)
        let device = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())
        var current: String?
        device.start(device: { current }, adopt: { current = $0; return true })
        #expect(current == a)

        cloud.value = connected(b)
        cloud.handler?(false)
        #expect(current == b)
    }

    @Test func twoExistingSetupsSeedingFromStaleReadsKeepTheirOwn() {
        // Both devices read iCloud empty (offline / not yet downloaded) on the
        // first launch with sync and seed their own URL.
        let phoneCloud = FakeCloud()
        let tvCloud = FakeCloud()
        let phone = SeerrURLSyncCoordinator(cloud: phoneCloud, defaults: makeDefaults())
        let tv = SeerrURLSyncCoordinator(cloud: tvCloud, defaults: makeDefaults())
        #expect(phone.reconcile(device: a) == nil)
        #expect(tv.reconcile(device: c) == nil)

        // Whichever write iCloud keeps, the other device does not follow it.
        phoneCloud.value = tvCloud.value
        #expect(phone.reconcile(device: a) == nil)
        tvCloud.value = seed(a)
        #expect(tv.reconcile(device: c) == nil)

        // A deliberate connect later still doesn't move a diverged device.
        phoneCloud.value = connected(b)
        #expect(phone.reconcile(device: a) == nil)
    }

    @Test func skippedAdoptionIsRetriedNotPushedBack() {
        let cloud = FakeCloud()
        let device = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())
        device.didConnect(to: a)
        cloud.value = connected(b)
        cloud.writes = []

        // A connect was in flight: adoption waits.
        #expect(device.reconcile(device: a, adopt: { _ in false }) == nil)
        #expect(device.reconcile(device: a) == b)
        #expect(cloud.writes.isEmpty)
    }

    @Test func accountChangeDoesNotReplaceWorkingSetup() {
        let cloud = FakeCloud()
        let device = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())
        device.didConnect(to: a)
        // Another iCloud account's store, holding another connect.
        cloud.value = connected(b)
        #expect(device.reconcile(device: a, resetsAgreement: true) == nil)
        #expect(device.reconcile(device: a) == nil)
    }

    @Test func secretBearingURLsNeverReachTheCloud() {
        let cloud = FakeCloud()
        let device = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())
        device.didConnect(to: "https://user:secret@seerr.example.com")
        #expect(device.reconcile(device: "https://seerr.example.com?apiKey=secret") == nil)
        #expect(cloud.writes.isEmpty)
    }
}
