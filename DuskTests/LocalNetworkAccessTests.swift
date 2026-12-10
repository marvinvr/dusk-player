import Foundation
import Testing
@testable import Dusk

/// Local Network permission: which hosts need it, and when a failed
/// connection is denied access rather than no network (`LocalNetworkAccess`).
struct LocalNetworkAccessTests {
    // MARK: - Hosts

    @Test(arguments: [
        "192.168.1.10", "10.0.0.200", "172.16.0.1", "172.31.255.254", "169.254.10.20",
        "[fe80::1]", "fd12:3456::1", "[::ffff:192.168.0.5]",
        "nas.local", "jellyfin.lan", "media.home.arpa", "box.internal", "nas",
        "192-168-1-10.0123456789abcdef.plex.direct", "NAS.LOCAL",
    ])
    func lanHostsNeedThePermission(host: String) {
        #expect(LocalNetworkAccess.requiresPermission(host: host))
    }

    @Test(arguments: [
        "127.0.0.1", "::1", "localhost", "app.localhost", "8.8.8.8", "172.32.0.1", "172.15.0.1",
        "jellyfin.example.com", "100.64.1.2", "100.101.102.103", "fd7a:115c:a1e0::1",
        "storage.tail1234.ts.net", "84-12-3-4.0123456789abcdef.plex.direct", "",
    ])
    func otherHostsDoNot(host: String) {
        #expect(!LocalNetworkAccess.requiresPermission(host: host))
    }

    @Test func anyCandidateOnTheLANCounts() throws {
        let lan = try #require(URL(string: "http://192.168.1.10:8096"))
        let wan = try #require(URL(string: "https://jellyfin.example.com"))
        #expect(LocalNetworkAccess.requiresPermission(anyOf: [wan, lan]))
        #expect(!LocalNetworkAccess.requiresPermission(anyOf: [wan]))
        #expect(!LocalNetworkAccess.requiresPermission(anyOf: []))
    }

    @Test func seerrUsesTheSameRule() {
        #expect(SeerrServerURL.requiresLocalNetworkPermission(host: "192.168.1.10"))
        #expect(!SeerrServerURL.requiresLocalNetworkPermission(host: "100.64.1.2"))
        #expect(!SeerrServerURL.requiresLocalNetworkPermission(host: "localhost"))
    }

    // MARK: - Denial

    private static let urlDomain = NSURLErrorDomain
    private static let notConnected = URLError.notConnectedToInternet.rawValue

    @Test func notConnectedToALANHostIsDeniedOnlyWhenTheGateSaysSo() {
        func denied(_ gate: LocalNetworkGate.Status?) -> Bool {
            LocalNetworkAccess.isDenied(
                domain: Self.urlDomain, code: Self.notConnected, host: "192.168.1.10",
                pathReportsDenial: false, gate: gate
            )
        }
        #expect(denied(.denied))
        // Airplane mode: the same error, with access allowed.
        #expect(!denied(.allowed))
        #expect(!denied(.notRequired))
        #expect(!denied(nil))
    }

    @Test func aPublicHostOrAnHTTPFailureIsNeverTheGatesDenial() {
        #expect(!LocalNetworkAccess.isDenied(
            domain: Self.urlDomain, code: Self.notConnected, host: "jellyfin.example.com",
            pathReportsDenial: false, gate: .denied
        ))
        #expect(!LocalNetworkAccess.isDenied(
            domain: Self.urlDomain, code: URLError.serverCertificateUntrusted.rawValue, host: "192.168.1.10",
            pathReportsDenial: false, gate: .denied
        ))
        #expect(!LocalNetworkAccess.isDenied(
            domain: "NSPOSIXErrorDomain", code: Self.notConnected, host: "192.168.1.10",
            pathReportsDenial: false, gate: .denied
        ))
    }

    @Test func thePathsOwnWordIsTrustedForAnyHost() {
        #expect(LocalNetworkAccess.isDenied(
            domain: Self.urlDomain, code: Self.notConnected, host: "jellyfin.example.com",
            pathReportsDenial: true, gate: nil
        ))
    }

    @Test func pathReasonIsReadFromTheErrorOrItsUnderlyingError() {
        let path = "unsatisfied (Local network prohibited), interface: en0[802.11], ipv4, dns"
        let direct = URLError(.notConnectedToInternet, userInfo: [LocalNetworkAccess.pathKey: path])
        #expect(LocalNetworkAccess.pathReportsDenial(direct))

        let wrapped = NSError(domain: "Wrapper", code: 1, userInfo: [NSUnderlyingErrorKey: direct as NSError])
        #expect(LocalNetworkAccess.pathReportsDenial(wrapped))

        let offline = URLError(.notConnectedToInternet, userInfo: [LocalNetworkAccess.pathKey: "unsatisfied (No network route)"])
        #expect(!LocalNetworkAccess.pathReportsDenial(offline))
        #expect(!LocalNetworkAccess.pathReportsDenial(URLError(.notConnectedToInternet)))
    }

    @Test func aDeniedTransportCauseKeepsDomainAndCode() {
        let error = URLError(
            .notConnectedToInternet,
            userInfo: [LocalNetworkAccess.pathKey: "unsatisfied (Local network prohibited)"]
        )
        let cause = LocalNetworkAccess.cause(of: error)
        #expect(cause.kind == .localNetworkDenied)
        #expect(cause.domain == NSURLErrorDomain)
        #expect(cause.code == Self.notConnected)
        #expect(LocalNetworkAccess.cause(of: URLError(.notConnectedToInternet)).kind == nil)
    }

    // MARK: - Jellyfin sign-in

    private static let lanURL = URL(string: "http://192.168.1.10:8096")!
    private static let wanURL = URL(string: "https://jellyfin.example.com")!

    private static func failed(code: Int, kind: AnalyticsErrorKind? = nil) -> JellyfinSignInFlow.ProbeOutcome {
        JellyfinSignInFlow.ProbeOutcome(
            failure: "x", cause: AnalyticsErrorCause(domain: NSURLErrorDomain, code: code, kind: kind)
        )
    }

    @Test func signInMapsAGateDenialOnTheLANAddress() {
        let outcomes: [JellyfinSignInFlow.ProbeOutcome?] = [Self.failed(code: Self.notConnected)]
        #expect(JellyfinSignInFlow.localNetworkDenial(outcomes, candidates: [Self.lanURL], gate: .denied)?.code == Self.notConnected)
        #expect(JellyfinSignInFlow.localNetworkDenial(outcomes, candidates: [Self.lanURL], gate: .allowed) == nil)
        #expect(JellyfinSignInFlow.localNetworkDenial(outcomes, candidates: [Self.wanURL], gate: .denied) == nil)
    }

    @Test func signInMapsAPathDenialWithoutTheGate() {
        let outcomes: [JellyfinSignInFlow.ProbeOutcome?] = [nil, Self.failed(code: Self.notConnected, kind: .localNetworkDenied)]
        #expect(JellyfinSignInFlow.localNetworkDenial(outcomes, candidates: [Self.wanURL, Self.lanURL], gate: nil) != nil)
    }

    @Test func onlyANotConnectedLANFailureLooksLikeThePrompt() {
        #expect(JellyfinSignInFlow.hitPrompt([Self.failed(code: Self.notConnected)], candidates: [Self.lanURL]))
        #expect(!JellyfinSignInFlow.hitPrompt([Self.failed(code: Self.notConnected)], candidates: [Self.wanURL]))
        #expect(!JellyfinSignInFlow.hitPrompt(
            [Self.failed(code: URLError.cannotConnectToHost.rawValue)], candidates: [Self.lanURL]
        ))
    }

    @Test func theFailureShowsTheMessageAndReportsItsKind() {
        let transport = AnalyticsErrorCause(domain: NSURLErrorDomain, code: Self.notConnected)
        let failure = JellyfinSignInFlow.Failure.localNetworkDenied(cause: transport)
        #expect(failure.localizedDescription == LocalNetworkAccess.deniedMessage)

        var report = AnalyticsErrorReport(.signInFailed, reason: .jellyfinSignIn, error: failure)
        report.targetPrivate = true
        let properties = report.properties
        #expect(string(properties["kind"]) == "local_network_denied")
        #expect(string(properties["domain"]) == NSURLErrorDomain)
        #expect(int(properties["code"]) == Self.notConnected)
        #expect(string(properties["target_private"]) == "true")
    }

    @Test func aTransportErrorTheSystemCalledDeniedBecomesTheFailure() {
        let denied = JellyfinError.transport(
            code: Self.notConnected, description: "offline",
            cause: AnalyticsErrorCause(domain: NSURLErrorDomain, code: Self.notConnected, kind: .localNetworkDenied)
        )
        #expect(JellyfinSignInFlow.Failure.localNetworkDenial(in: denied)?.isLocalNetworkDenied == true)
        let offline = JellyfinError.transport(code: Self.notConnected, description: "offline")
        #expect(JellyfinSignInFlow.Failure.localNetworkDenial(in: offline) == nil)
        #expect(JellyfinSignInFlow.Failure.localNetworkDenial(in: JellyfinSignInFlow.Failure.notJellyfin) == nil)
    }

    @Test func targetPrivateIsSentAsFalseToo() {
        var report = AnalyticsErrorReport(.signInFailed, reason: .pinRequest)
        #expect(string(report.properties["target_private"]) == nil)
        report.targetPrivate = false
        #expect(string(report.properties["target_private"]) == "false")
    }

    // MARK: - Server connections

    private static func selection(_ entries: [(URL, ConnectionProbeOutcome)]) -> ConnectionSelector.Selection {
        let report = ConnectionReport(
            serverID: "server", serverName: "Server", trigger: "Test", startedAt: Date(), duration: 0,
            entries: entries.enumerated().map { index, entry in
                ConnectionReport.Entry(
                    id: index, url: entry.0, locality: .local, isSecure: false, source: .plex,
                    outcome: entry.1, isChosen: false
                )
            },
            chosenURL: nil, result: "Nothing reachable"
        )
        return ConnectionSelector.Selection(resolution: .failed("The Internet connection appears to be offline."), report: report)
    }

    private static func failedOutcome(_ code: Int) -> ConnectionProbeOutcome {
        .failed("x", cause: AnalyticsErrorCause(domain: NSURLErrorDomain, code: code))
    }

    private static let plexLAN = URL(string: "https://192-168-1-10.0123456789abcdef.plex.direct:32400")!
    private static let plexWAN = URL(string: "https://84-12-3-4.0123456789abcdef.plex.direct:32400")!

    @Test func aDeniedLANServerSaysSoAndReportsTheKind() async {
        let selection = Self.selection([
            (Self.plexLAN, Self.failedOutcome(Self.notConnected)),
            (Self.plexWAN, Self.failedOutcome(URLError.timedOut.rawValue)),
        ])
        var asked: [String] = []
        let checked = await ConnectionSelector.Selection.checkingLocalNetwork(
            selection, gate: { asked = $0; return .denied }, reselect: { Issue.record("no reselect"); return selection }
        )
        #expect(asked == [Self.plexLAN.host!])
        guard case let .failed(reason) = checked.resolution else { Issue.record("not failed"); return }
        #expect(reason == LocalNetworkAccess.deniedMessage)
        let report = checked.report.errorReport(reason: .unreachable, serverVersion: nil)
        #expect(report.kind == "local_network_denied")
    }

    @Test func accessAllowedInThePromptProbesAgain() async {
        let selection = Self.selection([(Self.plexLAN, Self.failedOutcome(Self.notConnected))])
        var reselected = false
        _ = await ConnectionSelector.Selection.checkingLocalNetwork(
            selection, gate: { _ in .allowed }, reselect: { reselected = true; return selection }
        )
        #expect(reselected)
    }

    @Test func aRefusedLANServerWithAccessAllowedIsLeftAlone() async {
        let selection = Self.selection([(Self.plexLAN, Self.failedOutcome(URLError.cannotConnectToHost.rawValue))])
        let checked = await ConnectionSelector.Selection.checkingLocalNetwork(
            selection, gate: { _ in .allowed }, reselect: { Issue.record("no reselect"); return selection }
        )
        guard case let .failed(reason) = checked.resolution else { Issue.record("not failed"); return }
        #expect(reason != LocalNetworkAccess.deniedMessage)
    }

    @Test func aRemoteOnlyFailureNeverAsksTheGate() async {
        let selection = Self.selection([(Self.plexWAN, Self.failedOutcome(Self.notConnected))])
        let checked = await ConnectionSelector.Selection.checkingLocalNetwork(
            selection, gate: { _ in Issue.record("gate asked"); return .denied }, reselect: { selection }
        )
        guard case let .failed(reason) = checked.resolution else { Issue.record("not failed"); return }
        #expect(reason != LocalNetworkAccess.deniedMessage)
    }

    @Test func macOSStyleNoGateStillTrustsThePath() async {
        let selection = Self.selection([(
            Self.plexLAN,
            .failed("x", cause: AnalyticsErrorCause(domain: NSURLErrorDomain, code: Self.notConnected, kind: .localNetworkDenied))
        )])
        let checked = await ConnectionSelector.Selection.checkingLocalNetwork(
            selection, gate: { _ in nil }, reselect: { selection }
        )
        guard case let .failed(reason) = checked.resolution else { Issue.record("not failed"); return }
        #expect(reason == LocalNetworkAccess.deniedMessage)
    }

    // MARK: - Helpers

    private func string(_ value: AnalyticsValue?) -> String? {
        if case let .string(text)? = value { return text }
        return nil
    }

    private func int(_ value: AnalyticsValue?) -> Int? {
        if case let .int(number)? = value { return number }
        return nil
    }
}
