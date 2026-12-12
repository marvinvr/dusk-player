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
    enum Action: Equatable {
        case none
        /// Write the device's URL to iCloud.
        case push(String)
        /// Make iCloud's URL this device's URL.
        case adopt(String)
    }

    struct Outcome: Equatable {
        var action: Action
        /// The value to remember as the last URL this device and iCloud
        /// agreed on.
        var lastSynced: String?
    }

    /// The three-way merge of this device's URL, iCloud's, and the URL this
    /// device last synced (nil when it never did).
    static func merge(device: String?, cloud: String?, lastSynced: String?) -> Outcome {
        switch (device, cloud) {
        case (nil, nil):
            return Outcome(action: .none, lastSynced: lastSynced)
        case let (device?, nil):
            return Outcome(action: .push(device), lastSynced: device)
        case let (nil, cloud?):
            // Equal to lastSynced only after this device disconnected from it.
            return cloud == lastSynced
                ? Outcome(action: .none, lastSynced: lastSynced)
                : Outcome(action: .adopt(cloud), lastSynced: cloud)
        case let (device?, cloud?):
            if device == cloud {
                return Outcome(action: .none, lastSynced: device)
            }
            if device == lastSynced {
                // Changed on another device; this one still had the old value.
                return Outcome(action: .adopt(cloud), lastSynced: cloud)
            }
            if cloud == lastSynced {
                // Changed here since the last sync.
                return Outcome(action: .push(device), lastSynced: device)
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
    func read() -> String?
    func write(_ value: String)
    /// Exchanges pending changes with iCloud (the system batches them).
    func synchronize()
    /// Calls back on the main actor when iCloud's copy changed. `initialSync`
    /// is true when a local write was discarded in favour of the first
    /// download from iCloud (`NSUbiquitousKeyValueStoreInitialSyncChange`).
    func observeExternalChanges(_ handler: @escaping @MainActor (_ initialSync: Bool) -> Void)
}

/// iCloud key-value storage (`com.apple.developer.ubiquity-kvstore-identifier`).
/// Without the entitlement or an iCloud account the store keeps only a local
/// copy, so this degrades to device-only on its own.
@MainActor
final class UbiquitousSeerrURLCloud: SeerrURLCloud {
    static let key = "seerrBaseURL"
    private let store = NSUbiquitousKeyValueStore.default
    private var observer: NSObjectProtocol?

    func read() -> String? {
        store.string(forKey: Self.key)
    }

    func write(_ value: String) {
        store.set(value, forKey: Self.key)
    }

    func synchronize() {
        store.synchronize()
    }

    func observeExternalChanges(_ handler: @escaping @MainActor (_ initialSync: Bool) -> Void) {
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: store,
            queue: .main
        ) { notification in
            let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            let keys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            let initialSync = reason == NSUbiquitousKeyValueStoreInitialSyncChange
            MainActor.assumeIsolated {
                // Other keys (IPTV resume points) share the store.
                guard keys?.contains(Self.key) ?? true else { return }
                handler(initialSync)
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
    /// this device's.
    func start(
        device: @escaping @MainActor () -> String?,
        adopt: @escaping @MainActor (String) -> Void
    ) {
        cloud.observeExternalChanges { [weak self] initialSync in
            self?.reconcile(device: device(), initialSync: initialSync).map(adopt)
        }
        cloud.synchronize()
        reconcile(device: device()).map(adopt)
    }

    /// Merges this device's URL with iCloud's. Returns the URL to adopt, if
    /// any; pushes are written here.
    @discardableResult
    func reconcile(device: String?, initialSync: Bool = false) -> String? {
        // A push that the initial download discarded never landed, so an
        // earlier "agreed" value cannot be trusted.
        if initialSync { lastSynced = nil }
        let outcome = SeerrURLSync.merge(
            device: SeerrURLSync.syncable(device),
            cloud: SeerrURLSync.syncable(cloud.read()),
            lastSynced: lastSynced
        )
        lastSynced = outcome.lastSynced
        switch outcome.action {
        case .none:
            return nil
        case let .push(value):
            cloud.write(value)
            return nil
        case let .adopt(value):
            return value
        }
    }

    /// The user connected to `url` on this device.
    func didConnect(to url: String) {
        guard let value = SeerrURLSync.syncable(url) else { return }
        lastSynced = value
        if cloud.read() != value {
            cloud.write(value)
        }
    }

    /// The user disconnected on this device. iCloud keeps its URL for the
    /// other devices; remembering it as synced keeps it from coming back here.
    func didDisconnect(from url: String?) {
        if let value = SeerrURLSync.syncable(cloud.read()) ?? SeerrURLSync.syncable(url) {
            lastSynced = value
        }
    }
}
