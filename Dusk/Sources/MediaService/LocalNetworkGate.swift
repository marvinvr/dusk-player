import Foundation
import Network
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Triggers the iOS/tvOS Local Network prompt and tells whether access is
/// allowed, before or after a connection to a LAN server (Seerr, sign-in,
/// server connection; see `LocalNetworkAccess`).
///
/// A Bonjour browse of the Plex service already declared in the app's
/// Info.plist is what makes the system show the prompt. `kDNSServiceErr_PolicyDenied`
/// (-65570) means the prompt is up or the user has already denied it. A working
/// HTTP connection still wins: the simulator sometimes reports the DNS error
/// even though the request is allowed.
enum LocalNetworkGate {
    enum Status: Equatable, Sendable {
        case notRequired
        case allowed
        case denied
    }

    /// Whether sign-in and server connections consult the gate. macOS is left
    /// out: Dusk's Mac app does not ask for Local Network access there.
    static var appliesToConnections: Bool {
        #if os(macOS)
        false
        #else
        true
        #endif
    }

    /// The gate for sign-in and server connections: nil where it does not
    /// apply (`appliesToConnections`).
    static func connectionStatus(forAnyOf hosts: [String]) async -> Status? {
        guard appliesToConnections else { return nil }
        return await status(forAnyOf: hosts)
    }

    static func status(for host: String) async -> Status {
        await status(forAnyOf: [host])
    }

    /// `.notRequired` unless one of `hosts` needs the permission. Waits while
    /// the system prompt is on screen; a previous denial answers in about 5 s.
    static func status(forAnyOf hosts: [String]) async -> Status {
        guard hosts.contains(where: LocalNetworkAccess.requiresPermission(host:)) else {
            return .notRequired
        }
        #if DEBUG
        if DebugNetworkCondition.current == .localdenied { return .denied }
        #endif
        return await Waiter().run()
    }
}

private final class LocalNetworkWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var browser: NWBrowser?
    private var continuation: CheckedContinuation<LocalNetworkGate.Status, Never>?
    private var resumed = false
    private var sawDenial = false
    private var promptVisible = false
    private let queue = DispatchQueue(label: "dusk.local-network")
    private var denyWork: DispatchWorkItem?
    private var capWork: DispatchWorkItem?

    func run() async -> LocalNetworkGate.Status {
        await withCheckedContinuation { continuation in
            lock.lock()
            self.continuation = continuation
            lock.unlock()

            let browser = NWBrowser(
                for: .bonjour(type: "_plexmediasvr._tcp", domain: "local."),
                using: .tcp
            )
            self.browser = browser
            browser.stateUpdateHandler = { [weak self] state in
                self?.handle(state)
            }
            browser.start(queue: queue)
            armDenyCheck(after: 5)
            armCap(after: 45)
        }
    }

    private func handle(_ state: NWBrowser.State) {
        switch state {
        case .ready:
            finish(.allowed)
        case .waiting(let error), .failed(let error):
            if isPolicyDenied(error) {
                noteDenial()
            } else {
                finish(.allowed)
            }
        case .cancelled, .setup:
            break
        @unknown default:
            break
        }
    }

    private func noteDenial() {
        lock.lock()
        sawDenial = true
        lock.unlock()
        Task { @MainActor in
            let inactive = Self.applicationIsInactive
            self.queue.async {
                self.lock.lock()
                if inactive { self.promptVisible = true }
                self.lock.unlock()
            }
        }
    }

    private func armDenyCheck(after seconds: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            self?.denyIfStillBlocked()
        }
        denyWork = work
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func armCap(after seconds: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let denied = self.sawDenial
            let waitingOnPrompt = self.promptVisible && denied
            self.lock.unlock()
            if waitingOnPrompt {
                self.queue.asyncAfter(deadline: .now() + 20) {
                    self.finish(.denied)
                }
            } else if denied {
                self.finish(.denied)
            } else {
                // Bonjour never answered. Don't hold the Seerr request for it.
                self.finish(.allowed)
            }
        }
        capWork = work
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func denyIfStillBlocked() {
        lock.lock()
        let blocked = sawDenial && !promptVisible
        lock.unlock()
        guard blocked else { return }
        Task { @MainActor in
            let inactive = Self.applicationIsInactive
            self.queue.async {
                if inactive {
                    self.lock.lock()
                    self.promptVisible = true
                    self.lock.unlock()
                    return
                }
                self.finish(.denied)
            }
        }
    }

    private func finish(_ status: LocalNetworkGate.Status) {
        lock.lock()
        guard !resumed, let continuation else {
            lock.unlock()
            return
        }
        resumed = true
        denyWork?.cancel()
        capWork?.cancel()
        let browser = self.browser
        self.browser = nil
        lock.unlock()
        browser?.stateUpdateHandler = nil
        browser?.cancel()
        continuation.resume(returning: status)
    }

    /// DNSServiceErrorType `kDNSServiceErr_PolicyDenied`.
    private func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error, code == -65570 {
            return true
        }
        return false
    }
}

private typealias Waiter = LocalNetworkWaiter

private extension LocalNetworkWaiter {
    /// The system's Local Network prompt takes the app out of the active state
    /// while it is on screen (iOS/tvOS), or out of the key app (macOS).
    @MainActor
    static var applicationIsInactive: Bool {
        #if os(macOS)
        !NSApplication.shared.isActive
        #else
        UIApplication.shared.applicationState != .active
        #endif
    }
}
