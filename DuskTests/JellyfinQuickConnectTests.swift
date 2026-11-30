import Foundation
import Testing
@testable import Dusk

/// Quick Connect sign-in: the code screen's session (polling, expiry, network
/// blips, Quick Connect turned off, cancel), the QR link to the approval page,
/// and the flow against a stubbed server. Nothing reaches a real server.
@Suite("Jellyfin Quick Connect", .serialized)
@MainActor
struct JellyfinQuickConnectTests {
    // MARK: Session

    /// Scripted network steps: codes "100001", "100002", … and one poll
    /// answer per call (`true` approved, `false` pending, or an error).
    @MainActor
    final class Script {
        var polls: [Swift.Result<Bool, JellyfinError>]
        var initiateError: (any Error)?
        var authenticateError: (any Error)?
        private(set) var codesIssued = 0
        private(set) var pollCount = 0
        private(set) var authenticatedSecrets: [String] = []
        /// Runs before each poll; tests cancel from here.
        var beforePoll: () -> Void = {}

        init(polls: [Swift.Result<Bool, JellyfinError>]) {
            self.polls = polls
        }

        func session(maxCodes: Int = 3, maxTransportFailures: Int = 5) -> JellyfinQuickConnectSession {
            JellyfinQuickConnectSession(
                steps: .init(
                    initiate: { [self] in
                        if let initiateError { throw initiateError }
                        codesIssued += 1
                        return (code: String(100_000 + codesIssued), secret: "secret-\(codesIssued)")
                    },
                    isApproved: { [self] _ in
                        beforePoll()
                        pollCount += 1
                        guard !polls.isEmpty else { return false }
                        return try polls.removeFirst().get()
                    },
                    authenticate: { [self] secret in
                        if let authenticateError { throw authenticateError }
                        authenticatedSecrets.append(secret)
                        return JellyfinSignInFlow.Result(record: JellyfinAccountTests.record(), accessToken: "tok-qc")
                    },
                    sleep: { _ in }
                ),
                pollInterval: .seconds(3),
                maxCodes: maxCodes,
                maxTransportFailures: maxTransportFailures
            )
        }
    }

    @Test func approvedCodeSignsInWithItsSecret() async {
        let script = Script(polls: [.success(false), .success(false), .success(true)])
        let session = script.session()

        let result = await session.run()

        #expect(result?.accessToken == "tok-qc")
        #expect(script.authenticatedSecrets == ["secret-1"])
        #expect(script.pollCount == 3)
        #expect(session.phase == .waiting(code: "100001"))
    }

    @Test func expiredCodeIsReplacedByANewOne() async {
        let script = Script(polls: [.success(false), .failure(.notFound), .success(false), .success(true)])
        let session = script.session()

        let result = await session.run()

        #expect(result != nil)
        #expect(script.codesIssued == 2)
        #expect(script.authenticatedSecrets == ["secret-2"])
    }

    @Test func unattendedScreenStopsAfterItsLastCodeExpires() async {
        let script = Script(polls: [.failure(.notFound), .failure(.notFound)])
        let session = script.session(maxCodes: 2)

        let result = await session.run()

        #expect(result == nil)
        #expect(session.phase == .expired)
        #expect(session.code == nil)
        #expect(script.codesIssued == 2)
        #expect(session.failure == nil)
    }

    @Test func networkBlipsKeepPolling() async {
        let blip = JellyfinError.transport(code: -1009, description: "offline")
        let script = Script(polls: [.failure(blip), .failure(blip), .success(false), .failure(blip), .success(true)])
        let session = script.session(maxTransportFailures: 3)

        let result = await session.run()

        #expect(result != nil)
        #expect(script.codesIssued == 1)
    }

    @Test func lastingNetworkFailureStopsWithTheError() async {
        let blip = JellyfinError.transport(code: -1004, description: "Could not connect to the server.")
        let script = Script(polls: [.failure(blip), .failure(blip), .failure(blip)])
        let session = script.session(maxTransportFailures: 3)

        let result = await session.run()

        #expect(result == nil)
        #expect(session.phase == .failed("Could not connect to the server."))
        #expect(session.failure != nil)
        #expect(script.authenticatedSecrets.isEmpty)
    }

    @Test func quickConnectTurnedOffMeansPassword() async {
        let script = Script(polls: [])
        script.initiateError = JellyfinError.unauthorized
        let session = script.session()

        let result = await session.run()

        #expect(result == nil)
        #expect(session.phase == .disabled)
        #expect(session.failure == nil)
    }

    @Test func serverErrorWhileAskingForACodeFails() async {
        let script = Script(polls: [])
        script.initiateError = JellyfinError.httpStatus(503)
        let session = script.session()

        let result = await session.run()

        #expect(result == nil)
        if case .failed = session.phase {} else { Issue.record("expected .failed, got \(session.phase)") }
    }

    @Test func failedAuthenticationAfterApprovalFails() async {
        let script = Script(polls: [.success(true)])
        script.authenticateError = JellyfinError.badRequest(message: nil)
        let session = script.session()

        let result = await session.run()

        #expect(result == nil)
        if case .failed = session.phase {} else { Issue.record("expected .failed, got \(session.phase)") }
    }

    @Test func cancellingStopsPollingQuietly() async {
        let script = Script(polls: [])
        let session = script.session()
        let task = Task { await session.run() }
        script.beforePoll = { if script.pollCount == 2 { task.cancel() } }

        let result = await task.value

        #expect(result == nil)
        #expect(script.pollCount == 3)
        #expect(script.authenticatedSecrets.isEmpty)
        #expect(session.failure == nil)
        #expect(session.phase == .waiting(code: "100001"))
    }

    @Test func waitsThePollIntervalBeforeEveryPoll() async {
        let sleeps = Recorder()
        let polls = Counter()
        let session = JellyfinQuickConnectSession(
            steps: .init(
                initiate: { (code: "123456", secret: "s") },
                isApproved: { _ in polls.next() == 3 },
                authenticate: { _ in JellyfinSignInFlow.Result(record: JellyfinAccountTests.record(), accessToken: "t") },
                sleep: { sleeps.append($0) }
            ),
            pollInterval: .seconds(3)
        )

        _ = await session.run()

        #expect(sleeps.values == [.seconds(3), .seconds(3), .seconds(3)])
    }

    // MARK: Approval link

    @Test func approvalLinkOpensTheWebQuickConnectPageWithTheCode() {
        let url = JellyfinQuickConnectLink.approvalURL(baseURL: URL(string: "http://jellyfin-demo")!, code: "549468")
        #expect(url?.absoluteString == "http://jellyfin-demo/web/#/quickconnect?code=549468")
    }

    @Test func approvalLinkKeepsAReverseProxyPath() {
        let url = JellyfinQuickConnectLink.approvalURL(baseURL: URL(string: "https://example.com/jellyfin/")!, code: "012345")
        #expect(url?.absoluteString == "https://example.com/jellyfin/web/#/quickconnect?code=012345")
    }

    @Test func codeLinkNeedsJellyfinWeb109OrLater() {
        #expect(JellyfinQuickConnectLink.webSupportsCodeLink(serverVersion: "10.9.0"))
        #expect(JellyfinQuickConnectLink.webSupportsCodeLink(serverVersion: "10.11.2"))
        #expect(JellyfinQuickConnectLink.webSupportsCodeLink(serverVersion: "12.4.0"))
        #expect(!JellyfinQuickConnectLink.webSupportsCodeLink(serverVersion: "10.8.13"))
        #expect(!JellyfinQuickConnectLink.webSupportsCodeLink(serverVersion: nil))
        #expect(!JellyfinQuickConnectLink.webSupportsCodeLink(serverVersion: "unstable"))
    }

    // MARK: Flow against a stub server

    @Test func serverWithWebClientGetsTheQRLink() async throws {
        let host = "qc-web-\(UUID().uuidString.prefix(8).lowercased()).test"
        Self.stub(host: host, webClient: true)
        defer { JellyfinStubURLProtocol.unregister(host: host) }
        let flow = Self.flow()

        let server = try await flow.connect(to: "http://\(host)")

        #expect(server.quickConnectEnabled)
        #expect(server.hasQuickConnectPage)
        #expect(server.quickConnectApprovalURL(code: "111222")?.absoluteString
            == "http://\(host)/web/#/quickconnect?code=111222")
    }

    @Test func serverWithoutWebClientHasNoQRLink() async throws {
        let host = "qc-noweb-\(UUID().uuidString.prefix(8).lowercased()).test"
        Self.stub(host: host, webClient: false)
        defer { JellyfinStubURLProtocol.unregister(host: host) }

        let server = try await Self.flow().connect(to: "http://\(host)")

        #expect(server.quickConnectEnabled)
        #expect(!server.hasQuickConnectPage)
        #expect(server.quickConnectApprovalURL(code: "111222") == nil)
    }

    @Test func quickConnectSignInBuildsTheSameRecordAsThePassword() async throws {
        let host = "qc-ok-\(UUID().uuidString.prefix(8).lowercased()).test"
        let polls = Counter()
        Self.stub(host: host, webClient: true) { request in
            switch request.url?.path {
            case "/QuickConnect/Initiate":
                return (200, #"{"Authenticated":false,"Secret":"s3cret","Code":"549468"}"#)
            case "/QuickConnect/Connect":
                let approved = polls.next() >= 2
                return (200, #"{"Authenticated":\#(approved),"Secret":"s3cret","Code":"549468"}"#)
            case "/Users/AuthenticateWithQuickConnect":
                return (200, #"{"AccessToken":"tok-qc","ServerId":"\#(Self.serverID)","User":{"Id":"\#(Self.userID)","Name":"duskcompare"}}"#)
            case "/Sessions/Capabilities/Full":
                return (204, "")
            default:
                return nil
            }
        }
        defer { JellyfinStubURLProtocol.unregister(host: host) }
        let flow = Self.flow()
        let server = try await flow.connect(to: "http://\(host)")
        let session = flow.quickConnectSession(on: server, pollInterval: .milliseconds(10))

        let result = await session.run()

        #expect(result?.accessToken == "tok-qc")
        #expect(result?.record.deviceID == server.deviceID)
        #expect(result?.record.id == "jellyfin-\(Self.serverID)-\(Self.userID)")
        #expect(flow.storedAccount(for: try #require(result)).kind == .jellyfin)
    }

    // MARK: Fixtures

    nonisolated private static let serverID = "99d23e4060434e129f9ae072bf97d30d"
    nonisolated private static let userID = "1b0f0a8a3c3b4f7e9a6f1e2d3c4b5a69"

    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Duration] = []
        var values: [Duration] { lock.withLock { stored } }
        func append(_ value: Duration) { lock.withLock { stored.append(value) } }
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.withLock { value += 1; return value } }
    }

    private static func flow() -> JellyfinSignInFlow {
        JellyfinSignInFlow(account: JellyfinAccountProvider(
            sessions: JellyfinSessions(urlProtocolClasses: [JellyfinStubURLProtocol.self])
        ))
    }

    private static func stub(
        host: String,
        webClient: Bool,
        more: @escaping @Sendable (URLRequest) -> (Int, String)? = { _ in nil }
    ) {
        JellyfinStubURLProtocol.register(host: host) { request in
            guard request.url?.scheme == "http" else { return nil }
            switch request.url?.path {
            case "/System/Info/Public": return (200, JellyfinAccountTests.publicInfo(id: serverID))
            case "/QuickConnect/Enabled": return (200, "true")
            case "/web/index.html": return webClient ? (200, "<!DOCTYPE html>") : (404, "")
            default: return more(request) ?? (404, "")
            }
        }
    }
}
