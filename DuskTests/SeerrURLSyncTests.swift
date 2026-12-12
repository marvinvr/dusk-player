import Foundation
import Testing
@testable import Dusk

@Suite("Seerr URL iCloud sync")
@MainActor
struct SeerrURLSyncTests {
    private let a = "https://seerr.example.com"
    private let b = "https://requests.example.org"
    private let c = "http://192.168.1.20:5055"

    // MARK: merge

    @Test func nothingAnywhereDoesNothing() {
        #expect(SeerrURLSync.merge(device: nil, cloud: nil, lastSynced: nil)
            == .init(action: .none, lastSynced: nil))
    }

    @Test func deviceOnlyPushes() {
        // Migration: an existing setup seeds iCloud.
        #expect(SeerrURLSync.merge(device: a, cloud: nil, lastSynced: nil)
            == .init(action: .push(a), lastSynced: a))
        #expect(SeerrURLSync.merge(device: a, cloud: nil, lastSynced: b)
            == .init(action: .push(a), lastSynced: a))
    }

    @Test func cloudOnlyAdopts() {
        #expect(SeerrURLSync.merge(device: nil, cloud: a, lastSynced: nil)
            == .init(action: .adopt(a), lastSynced: a))
        // A URL changed elsewhere after this device disconnected from another.
        #expect(SeerrURLSync.merge(device: nil, cloud: b, lastSynced: a)
            == .init(action: .adopt(b), lastSynced: b))
    }

    @Test func disconnectedURLIsNotReadopted() {
        #expect(SeerrURLSync.merge(device: nil, cloud: a, lastSynced: a)
            == .init(action: .none, lastSynced: a))
    }

    @Test func agreementRecordsLastSynced() {
        #expect(SeerrURLSync.merge(device: a, cloud: a, lastSynced: nil)
            == .init(action: .none, lastSynced: a))
        #expect(SeerrURLSync.merge(device: a, cloud: a, lastSynced: b)
            == .init(action: .none, lastSynced: a))
    }

    @Test func divergedSetupsKeepTheDeviceValue() {
        // Migration with two working setups: neither overwrites the other.
        #expect(SeerrURLSync.merge(device: a, cloud: b, lastSynced: nil)
            == .init(action: .none, lastSynced: nil))
        #expect(SeerrURLSync.merge(device: a, cloud: b, lastSynced: c)
            == .init(action: .none, lastSynced: c))
    }

    @Test func followsChangeWhileStillOnOldSyncedValue() {
        #expect(SeerrURLSync.merge(device: a, cloud: b, lastSynced: a)
            == .init(action: .adopt(b), lastSynced: b))
    }

    @Test func localChangeSinceSyncPushes() {
        #expect(SeerrURLSync.merge(device: b, cloud: a, lastSynced: a)
            == .init(action: .push(b), lastSynced: b))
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
        var value: String?
        var writes: [String] = []
        var handler: (@MainActor (Bool) -> Void)?

        func read() -> String? { value }
        func write(_ value: String) {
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
        #expect(cloud.value == a)
        // A fresh device adopts it.
        #expect(second.reconcile(device: nil) == a)

        // Changing the URL on the first device moves the second, which still
        // had the old synced value.
        first.didConnect(to: b)
        #expect(cloud.value == b)
        #expect(second.reconcile(device: a) == b)
        #expect(second.reconcile(device: b) == nil)
    }

    @Test func deviceWithItsOwnURLIsLeftAlone() {
        let cloud = FakeCloud()
        cloud.value = a
        let device = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())

        #expect(device.reconcile(device: c) == nil)
        #expect(cloud.writes.isEmpty)
        // A later change elsewhere still doesn't override it.
        cloud.value = b
        #expect(device.reconcile(device: c) == nil)
        #expect(cloud.writes.isEmpty)
    }

    @Test func disconnectKeepsCloudAndDoesNotComeBack() {
        let cloud = FakeCloud()
        let device = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())
        device.didConnect(to: a)

        device.didDisconnect(from: a)
        #expect(cloud.value == a)
        #expect(device.reconcile(device: nil) == nil)
        // A different URL connected on another device is offered again.
        cloud.value = b
        #expect(device.reconcile(device: nil) == b)
    }

    @Test func disconnectFromDivergedURLDoesNotAdoptTheCloudOne() {
        let cloud = FakeCloud()
        cloud.value = a
        let device = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())
        #expect(device.reconcile(device: c) == nil)

        device.didDisconnect(from: c)
        #expect(device.reconcile(device: nil) == nil)
        #expect(cloud.value == a)
    }

    @Test func discardedInitialPushDoesNotOverwriteWorkingSetup() {
        // Fresh install of an existing setup: iCloud reads empty before the
        // first download, so the device pushes; the download then wins.
        let cloud = FakeCloud()
        let device = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())
        #expect(device.reconcile(device: c) == nil)
        #expect(cloud.value == c)

        cloud.value = a
        #expect(device.reconcile(device: c, initialSync: true) == nil)
        #expect(cloud.value == a)
    }

    @Test func startMergesNowAndOnExternalChange() {
        let cloud = FakeCloud()
        cloud.value = a
        let device = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())
        var current: String?
        device.start(device: { current }, adopt: { current = $0 })
        #expect(current == a)

        cloud.value = b
        cloud.handler?(false)
        #expect(current == b)
    }

    @Test func secretBearingURLsNeverReachTheCloud() {
        let cloud = FakeCloud()
        let device = SeerrURLSyncCoordinator(cloud: cloud, defaults: makeDefaults())
        device.didConnect(to: "https://user:secret@seerr.example.com")
        #expect(device.reconcile(device: "https://seerr.example.com?apiKey=secret") == nil)
        #expect(cloud.writes.isEmpty)
    }
}
