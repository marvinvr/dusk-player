#if DEBUG
import Foundation
import Network

/// `-DuskDebugNetwork offline|hang|refuse` (DEBUG only): fakes a network
/// outage inside the app, so offline startup can be checked on a simulator
/// without touching the Mac's own network.
///
/// - `offline`: airplane mode. The path monitors report no route. A session
///   that waits for connectivity gets no answer until its own timeout; any
///   other request fails at once with `notConnectedToInternet`.
/// - `hang`: plane or hotel Wi-Fi before paying. The route is there, but
///   no request ever gets an answer, so each one runs into its timeout.
/// - `refuse`: the route is there and every host refuses the connection.
/// - `plextv`: only plex.tv (or the screenshot-mode stand-in) refuses; servers
///   answer, as on a LAN without internet.
/// - `localdenied`: Local Network access is off. LAN hosts
///   (`LocalNetworkAccess.requiresPermission`) fail with
///   `notConnectedToInternet` and a "Local network prohibited" path, as iOS
///   does; `LocalNetworkGate` answers denied. Everything else works.
///
/// Covers the Plex and Jellyfin sessions, artwork and `URLSession.shared`.
/// Local files, VLCKit's own sockets and the background download session
/// are not affected.
enum DebugNetworkCondition: String {
    case offline
    case hang
    case refuse
    case plextv
    case localdenied

    static let current = UserDefaults.standard.string(forKey: "DuskDebugNetwork")
        .flatMap { DebugNetworkCondition(rawValue: $0.lowercased()) }

    /// Routes `configuration`'s requests through the fake outage. Call it
    /// after `waitsForConnectivity` is set, and not on a test's session.
    static func apply(to configuration: URLSessionConfiguration) {
        guard current != nil else { return }
        configuration.protocolClasses = configuration.waitsForConnectivity
            ? [DebugNetworkWaitingBlocker.self]
            : [DebugNetworkBlocker.self]
    }

    /// Covers `URLSession.shared`, which never waits for connectivity.
    static func install() {
        guard current != nil else { return }
        URLProtocol.registerClass(DebugNetworkBlocker.self)
    }

    static func isSatisfied(_ path: NWPath) -> Bool {
        current == .offline ? false : path.status == .satisfied
    }
}

class DebugNetworkBlocker: URLProtocol {
    class var waitsForConnectivity: Bool { false }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let condition = DebugNetworkCondition.current, let url = request.url else { return false }
        let scheme = url.scheme?.lowercased()
        guard scheme == "http" || scheme == "https" else { return false }
        switch condition {
        case .plextv: return isPlexTV(url)
        case .localdenied: return url.host.map(LocalNetworkAccess.requiresPermission(host:)) ?? false
        default: return true
        }
    }

    private static func isPlexTV(_ url: URL) -> Bool {
        if let host = url.host?.lowercased(), host == "plex.tv" || host.hasSuffix(".plex.tv") { return true }
        guard let base = ScreenshotMode.plexTVBase.flatMap(URL.init(string:)) else { return false }
        return url.host == base.host && url.port == base.port
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        switch DebugNetworkCondition.current {
        case .offline where !Self.waitsForConnectivity:
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case .localdenied:
            client?.urlProtocol(self, didFailWithError: URLError(
                .notConnectedToInternet,
                userInfo: [LocalNetworkAccess.pathKey: "unsatisfied (Local network prohibited), interface: en0[802.11]"]
            ))
        case .refuse, .plextv:
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        default:
            // No answer: the task's own timeout ends it.
            break
        }
    }

    override func stopLoading() {}
}

final class DebugNetworkWaitingBlocker: DebugNetworkBlocker {
    override class var waitsForConnectivity: Bool { true }
}
#endif
