import Foundation

/// Mirrors the Seerr server URL through iCloud key-value storage, so it only
/// has to be typed once per iCloud account. Only the URL travels: sessions,
/// passwords and certificate trust stay on the device, and each device still
/// signs in itself (an adopted URL lands as "configured, not connected").
///
/// Rules (`merge`): a device without a URL adopts iCloud's; a device still on
/// the URL it last synced follows iCloud when that changes; a device with a
/// URL of its own keeps it. Connecting pushes the new URL. Disconnecting
/// touches neither iCloud nor other devices, and this device does not
/// re-adopt the URL it just removed (only a later, different one).
enum SeerrURLSync {
    /// What iCloud holds: the URL, and whether a device connected to it
    /// (`followable`) or merely seeded iCloud with its existing setup on the
    /// first launch with sync. Two existing devices can both seed from a
    /// stale empty read, so a seed never replaces a URL a device already
    /// has; only a deliberate connect does.
    struct CloudValue: Equatable, Sendable {
        var url: String
        var followable: Bool
    }

    enum Action: Equatable {
        case none
        /// Write this to iCloud.
        case push(CloudValue)
        /// Make iCloud's URL this device's URL.
        case adopt(String)
    }

    struct Outcome: Equatable {
        var action: Action
        /// The value to remember as the last URL this device and iCloud
        /// agreed on. For `.adopt`, recorded only once the adoption applied.
        var lastSynced: String?
    }

    /// The three-way merge of this device's URL, iCloud's, and the URL this
    /// device last synced (nil when it never did).
    static func merge(device: String?, cloud: CloudValue?, lastSynced: String?) -> Outcome {
        switch (device, cloud) {
        case (nil, nil):
            return Outcome(action: .none, lastSynced: lastSynced)
        case let (device?, nil):
            return Outcome(action: .push(CloudValue(url: device, followable: false)), lastSynced: device)
        case let (nil, cloud?):
            // Equal to lastSynced only after this device disconnected from it.
            return cloud.url == lastSynced
                ? Outcome(action: .none, lastSynced: lastSynced)
                : Outcome(action: .adopt(cloud.url), lastSynced: cloud.url)
        case let (device?, cloud?):
            if device == cloud.url {
                return Outcome(action: .none, lastSynced: device)
            }
            if device == lastSynced {
                // Connected elsewhere while this device still had the old
                // value: follow. Another device's seed: keep this setup.
                return cloud.followable
                    ? Outcome(action: .adopt(cloud.url), lastSynced: cloud.url)
                    : Outcome(action: .none, lastSynced: nil)
            }
            if cloud.url == lastSynced {
                // Changed here since the last sync (no connect recorded it).
                return Outcome(action: .push(CloudValue(url: device, followable: false)), lastSynced: device)
            }
            // Both set, never agreed: keep this device's working setup.
            return Outcome(action: .none, lastSynced: lastSynced)
        }
    }

    /// The URL as it may be stored in iCloud: http(s) with a host, no user
    /// info, query or fragment. nil for anything else, which is never synced.
    static func syncable(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty,
              let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.host?.isEmpty == false,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            return nil
        }
        return value
    }
}

/// Where the Seerr URL is mirrored for the user's other devices.
@MainActor
protocol SeerrURLCloud: AnyObject {
    func read() -> SeerrURLSync.CloudValue?
    func write(_ value: SeerrURLSync.CloudValue)
    /// Exchanges pending changes with iCloud (the system batches them).
    func synchronize()
    /// Calls back on the main actor when iCloud's copy changed.
    /// `resetsAgreement` is true when the change says nothing about what this
    /// device wrote: a local write discarded for the first download
    /// (`NSUbiquitousKeyValueStoreInitialSyncChange`) or another iCloud
    /// account's store (`NSUbiquitousKeyValueStoreAccountChange`).
    func observeExternalChanges(_ handler: @escaping @MainActor (_ resetsAgreement: Bool) -> Void)
}

/// iCloud key-value storage (`com.apple.developer.ubiquity-kvstore-identifier`).
/// Without the entitlement or an iCloud account the store keeps only a local
/// copy, so this degrades to device-only on its own.
@MainActor
final class UbiquitousSeerrURLCloud: SeerrURLCloud {
    static let key = "seerrBaseURL"
    private let store = NSUbiquitousKeyValueStore.default
    private var observer: NSObjectProtocol?

    func read() -> SeerrURLSync.CloudValue? {
        guard let dictionary = store.dictionary(forKey: Self.key),
              let url = dictionary["url"] as? String else {
            return nil
        }
        return SeerrURLSync.CloudValue(url: url, followable: dictionary["followable"] as? Bool ?? false)
    }

    func write(_ value: SeerrURLSync.CloudValue) {
        store.set(["url": value.url, "followable": value.followable], forKey: Self.key)
    }

    func synchronize() {
        store.synchronize()
    }

    func observeExternalChanges(_ handler: @escaping @MainActor (_ resetsAgreement: Bool) -> Void) {
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: store,
            queue: .main
        ) { notification in
            let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            let keys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            let resetsAgreement = reason == NSUbiquitousKeyValueStoreInitialSyncChange
                || reason == NSUbiquitousKeyValueStoreAccountChange
            MainActor.assumeIsolated {
                // Other keys (IPTV resume points) share the store.
                guard keys?.contains(Self.key) ?? true else { return }
                handler(resetsAgreement)
            }
        }
    }
}

/// Applies `SeerrURLSync.merge` against iCloud and the device's memory of
/// the last synced URL. `SeerrService` owns one and applies its adoptions.
@MainActor
final class SeerrURLSyncCoordinator {
    static let lastSyncedKey = "SeerrSyncedBaseURL"

    private let cloud: SeerrURLCloud
    private let defaults: UserDefaults

    init(cloud: SeerrURLCloud, defaults: UserDefaults = .standard) {
        self.cloud = cloud
        self.defaults = defaults
    }

    private var lastSynced: String? {
        get { defaults.string(forKey: Self.lastSyncedKey) }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Self.lastSyncedKey)
            } else {
                defaults.removeObject(forKey: Self.lastSyncedKey)
            }
        }
    }

    /// Starts syncing: merges once now and again whenever iCloud changes.
    /// `device` reads this device's current URL; `adopt` makes iCloud's URL
    /// this device's and returns whether it did (it may have to wait).
    func start(
        device: @escaping @MainActor () -> String?,
        adopt: @escaping @MainActor (String) -> Bool
    ) {
        cloud.observeExternalChanges { [weak self] resetsAgreement in
            self?.reconcile(device: device(), resetsAgreement: resetsAgreement, adopt: adopt)
        }
        cloud.synchronize()
        reconcile(device: device(), adopt: adopt)
    }

    /// Merges this device's URL with iCloud's: pushes are written here,
    /// adoptions go through `adopt`. Returns the URL adopted, if any.
    @discardableResult
    func reconcile(
        device: String?,
        resetsAgreement: Bool = false,
        adopt: (String) -> Bool = { _ in true }
    ) -> String? {
        // A push the initial download discarded never landed, and another
        // account's store never saw this device's: nothing was agreed.
        if resetsAgreement { lastSynced = nil }
        let stored = cloud.read()
        let cloudValue = SeerrURLSync.syncable(stored?.url).map {
            SeerrURLSync.CloudValue(url: $0, followable: stored?.followable ?? false)
        }
        let outcome = SeerrURLSync.merge(
            device: SeerrURLSync.syncable(device),
            cloud: cloudValue,
            lastSynced: lastSynced
        )
        switch outcome.action {
        case .none:
            lastSynced = outcome.lastSynced
            return nil
        case let .push(value):
            lastSynced = outcome.lastSynced
            cloud.write(value)
            return nil
        case let .adopt(value):
            // Skipped adoptions stay unagreed, so the next merge retries
            // instead of pushing the old URL back over the other device's.
            guard adopt(value) else { return nil }
            lastSynced = outcome.lastSynced
            return value
        }
    }

    /// The user connected to `url` on this device: the one change other
    /// devices on the previous URL follow.
    func didConnect(to url: String) {
        guard let value = SeerrURLSync.syncable(url) else { return }
        lastSynced = value
        let connected = SeerrURLSync.CloudValue(url: value, followable: true)
        if cloud.read() != connected {
            cloud.write(connected)
        }
    }

    /// The user disconnected on this device. iCloud keeps its URL for the
    /// other devices; remembering it as synced keeps it from coming back here.
    func didDisconnect(from url: String?) {
        if let value = SeerrURLSync.syncable(cloud.read()?.url) ?? SeerrURLSync.syncable(url) {
            lastSynced = value
        }
    }
}
