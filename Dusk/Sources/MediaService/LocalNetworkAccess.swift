import Foundation

/// iOS/tvOS Local Network privacy: which hosts it covers, and how a failed
/// connection to one is told apart from no network at all.
///
/// Denied access shows up as an ordinary `URLError`, usually
/// `notConnectedToInternet` (-1009), which airplane mode produces too. So a
/// failure only counts as denied access when the system says so (the request's
/// network path is "Local network prohibited") or `LocalNetworkGate` finds
/// access denied, and only for a host that needs the permission.
enum LocalNetworkAccess {
    /// What the sign-in and server screens show. iOS adds an Open Settings
    /// button (`LocalNetworkSettingsButton`); tvOS and macOS say where to go.
    static var deniedMessage: String {
        #if os(iOS)
        "Dusk needs Local Network access to reach your server."
        #elseif os(tvOS)
        "Dusk needs Local Network access to reach your server. Turn on Local Network for Dusk in Settings."
        #else
        "Dusk needs Local Network access to reach your server. Turn it on in System Settings › Privacy & Security › Local Network."
        #endif
    }

    // MARK: - Hosts

    /// Whether reaching `host` needs Local Network permission: private,
    /// link-local and unique-local addresses (also inside a `*.plex.direct`
    /// name), `.local` and other LAN-only names. Loopback and Tailscale
    /// addresses do not; a public name that resolves to a LAN address cannot
    /// be told from here.
    static func requiresPermission(host: String) -> Bool {
        let host = host
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]").union(.whitespaces))
            .lowercased()
        guard !host.isEmpty, host != "localhost", !host.hasSuffix(".localhost") else { return false }
        let address = ServerEndpoint.plexDirectIPAddress(in: host) ?? host
        if ServerEndpoint.isTailnetAddress(address) { return false }
        if isLoopback(address) { return false }
        if ServerEndpoint.isPrivateAddress(address) { return true }
        if ServerEndpoint.isSingleLabelHostName(address) { return true }
        return localSuffixes.contains { host.hasSuffix($0) }
    }

    /// Whether any URL the typed address stands for needs the permission.
    static func requiresPermission(anyOf urls: [URL]) -> Bool {
        urls.contains { $0.host.map(requiresPermission(host:)) ?? false }
    }

    private static let localSuffixes = [".local", ".lan", ".home", ".internal", ".home.arpa"]

    private static func isLoopback(_ address: String) -> Bool {
        address.hasPrefix("127.") || address == "::1" || address == "0:0:0:0:0:0:0:1"
    }

    // MARK: - Failures

    /// `URLError` codes denied access can surface as.
    static let blockedCodes: Set<Int> = [
        URLError.notConnectedToInternet.rawValue,
        URLError.cannotConnectToHost.rawValue,
        URLError.cannotFindHost.rawValue,
        URLError.timedOut.rawValue,
        URLError.networkConnectionLost.rawValue,
    ]

    /// Whether a failure to reach `host` is worth asking the gate about: a
    /// host that needs the permission, and a transport error denied access
    /// can cause.
    static func isSuspect(domain: String?, code: Int?, host: String) -> Bool {
        guard domain == NSURLErrorDomain, let code, blockedCodes.contains(code) else { return false }
        return requiresPermission(host: host)
    }

    /// The decision: the system said so (`pathReportsDenial`, trusted for any
    /// host), or the gate found access denied and the failure is one it causes.
    static func isDenied(
        domain: String?,
        code: Int?,
        host: String,
        pathReportsDenial: Bool,
        gate: LocalNetworkGate.Status?
    ) -> Bool {
        if pathReportsDenial { return true }
        return gate == .denied && isSuspect(domain: domain, code: code, host: host)
    }

    /// The failed request's network path says Local Network access is off
    /// ("unsatisfied (Local network prohibited)" in `_NSURLErrorNWPathKey`).
    /// Best effort: the key is not public API, and the simulator never sets it.
    static func pathReportsDenial(_ error: any Error) -> Bool {
        var current: NSError? = error as NSError
        var depth = 0
        while let error = current, depth < 4 {
            if let path = error.userInfo[pathKey], isDeniedPathDescription(String(describing: path)) {
                return true
            }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    static let pathKey = "_NSURLErrorNWPathKey"

    static func isDeniedPathDescription(_ description: String) -> Bool {
        description.localizedCaseInsensitiveContains("local network prohibited")
    }

    // MARK: - Error reports

    /// `cause` marked as denied Local Network access, keeping its domain and code.
    static func deniedCause(_ cause: AnalyticsErrorCause?) -> AnalyticsErrorCause {
        var cause = cause ?? AnalyticsErrorCause()
        cause.kind = .localNetworkDenied
        return cause
    }

    /// The cause of a transport error: domain and code, marked denied when
    /// the path says so.
    static func cause(of error: URLError) -> AnalyticsErrorCause {
        let cause = AnalyticsErrorCause(error: error)
        return pathReportsDenial(error) ? deniedCause(cause) : cause
    }
}
