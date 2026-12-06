import Foundation
import Testing
@testable import Dusk

@Suite("Offline Downloads fallback")
struct OfflineFallbackTests {
    @Test func airplaneModeDoesNotTrustARestoredConnection() {
        #expect(shows(network: false, availability: .ready(offlineServerNames: [])))
    }

    @Test func exhaustedCandidatesOpenDownloads() {
        #expect(shows(availability: .unreachable(reason: "Connection refused")))
    }

    @Test func discoveryFailureWithoutServersOpensDownloads() {
        #expect(shows(availability: .unknown, completed: true, failed: true))
        #expect(!shows(availability: .unknown, completed: false, failed: true))
    }

    @Test func partialOutageKeepsOnlineContent() {
        #expect(!shows(availability: .ready(offlineServerNames: ["Unavailable"]), completed: true, failed: true))
    }

    @Test func startupAndExplicitlyDisabledServersDoNotForceDownloads() {
        #expect(!shows(availability: .unknown))
        #expect(!shows(availability: .connecting))
        #expect(!shows(availability: .allDisabled, completed: true))
    }

    @Test func noRouteTakesPriorityOverAnUnfinishedPass() {
        #expect(shows(network: false, availability: .connecting))
        #expect(shows(network: false, availability: .unknown))
    }

    @Test func recoveryClearsTheFallback() {
        #expect(shows(availability: .unreachable(reason: nil), completed: true))
        #expect(!shows(availability: .ready(offlineServerNames: []), completed: true))
    }

    @Test func tvOSAndUnauthenticatedSessionsNeverEnterDownloads() {
        #expect(!OfflineFallback.showsDownloads(
            downloadsSupported: false, sessionReady: true, networkAvailable: false,
            availability: .unreachable(reason: nil), hasCompletedPass: true, connectionFailed: true
        ))
        #expect(!OfflineFallback.showsDownloads(
            downloadsSupported: true, sessionReady: false, networkAvailable: false,
            availability: .unreachable(reason: nil), hasCompletedPass: true, connectionFailed: true
        ))
    }

    @Test func cachedIdentityRequiresAutomaticSignInAndTheCorrectCredential() {
        #expect(canRestore(primary: "owner", home: nil))
        #expect(canRestore(primary: "owner", home: "owner"))
        #expect(canRestore(primary: "owner", home: "member", remembered: true))
        #expect(!canRestore(primary: "owner", home: "member"))
        #expect(!canRestore(primary: nil, home: nil))
        #expect(!canRestore(primary: "owner", home: "member", remembered: true, automatic: false))
        #expect(!canRestore(primary: "owner", home: nil, automatic: false))
    }

    @Test func malformedAccountResponsesHaveAHumanError() {
        let error = MediaServiceError.decodingError("keyNotFound(Swift.CodingKeys.authToken, DecodingError.Context(...))")
        #expect(error.localizedDescription == "Plex sent an invalid response. Please try again.")
        #expect(!error.localizedDescription.contains("DecodingError"))
    }

    @Test func onlyARejectedAccountEndsTheCachedSession() {
        #expect(OfflineFallback.permitsCachedSession(after: MediaServiceError.networkError("Offline")))
        #expect(OfflineFallback.permitsCachedSession(after: MediaServiceError.requestTimedOut))
        #expect(OfflineFallback.permitsCachedSession(after: MediaServiceError.httpError(statusCode: 503)))
        // A captive portal or proxy: plex.tv itself never answered.
        #expect(OfflineFallback.permitsCachedSession(after: MediaServiceError.httpError(statusCode: 403)))
        #expect(OfflineFallback.permitsCachedSession(after: MediaServiceError.decodingError("Invalid")))
        #expect(!OfflineFallback.permitsCachedSession(after: MediaServiceError.unauthorized))
        #expect(!OfflineFallback.permitsCachedSession(after: MediaServiceError.notAuthenticated))
        #expect(!OfflineFallback.permitsCachedSession(after: CancellationError()))
    }

    @Test func unprotectedLastProfileOpensItsDownloadsWithoutSigningIn() {
        #expect(OfflineFallback.canOpenLocalDownloads(primaryProfileID: "owner", homeProfileID: nil, homeProfileIsProtected: false))
        #expect(OfflineFallback.canOpenLocalDownloads(primaryProfileID: "owner", homeProfileID: "member", homeProfileIsProtected: false))
        #expect(!OfflineFallback.canOpenLocalDownloads(primaryProfileID: "owner", homeProfileID: "member", homeProfileIsProtected: true))
        #expect(!OfflineFallback.canOpenLocalDownloads(primaryProfileID: "owner", homeProfileID: "owner", homeProfileIsProtected: true))
        #expect(!OfflineFallback.canOpenLocalDownloads(primaryProfileID: nil, homeProfileID: nil, homeProfileIsProtected: false))
    }

    @Test @MainActor func bootstrapFailsFastWithoutARoute() async {
        let service = MediaService(urlProtocolClasses: [OfflineBootstrapStub.self])
        defer {
            service.session.invalidateAndCancel()
            service.slowQuerySession.invalidateAndCancel()
            service.probeSession.invalidateAndCancel()
            service.bootstrapSession.invalidateAndCancel()
        }
        #expect(!service.bootstrapSession.configuration.waitsForConnectivity)
        #expect(service.bootstrapSession.configuration.timeoutIntervalForResource == 3)
        service.bootstrapNetworkAvailable = false
        let start = ContinuousClock.now
        do {
            _ = try await service.rawPlexTVRequest(path: "/api/v2/home/users", bootstrap: true)
            Issue.record("An offline bootstrap request must fail")
        } catch {
            #expect(OfflineFallback.permitsCachedSession(after: error))
        }
        #expect(ContinuousClock.now - start < .seconds(1))
    }

    #if os(iOS)
    @Test @MainActor func offlineBootstrapRestoresTheProfileWithoutCompletingMigration() async throws {
        let service = MediaService(urlProtocolClasses: [OfflineBootstrapStub.self])
        defer {
            service.session.invalidateAndCancel()
            service.slowQuerySession.invalidateAndCancel()
            service.probeSession.invalidateAndCancel()
            service.bootstrapSession.invalidateAndCancel()
        }
        service.plexAccounts.legacy.state.primaryAccountToken = "offline-test"
        service.plexAccounts.legacy.state.activeAccountToken = "offline-test"
        service.plexAccounts.legacy.state.primaryProfileID = "offline-owner"
        service.plexAccounts.legacy.state.activeHomeUser = nil
        let defaults = UserDefaults.standard
        let automaticSignIn = defaults.object(forKey: MediaService.defaultsAutomaticHomeSignInKey)
        service.automaticHomeSignIn = true
        defer {
            if let automaticSignIn {
                defaults.set(automaticSignIn, forKey: MediaService.defaultsAutomaticHomeSignInKey)
            } else {
                defaults.removeObject(forKey: MediaService.defaultsAutomaticHomeSignInKey)
            }
        }
        let migration = UserDefaults.standard.object(forKey: MediaService.defaultsHomeMigrationCompletedKey) as? Bool
        try await service.bootstrapHomeSession()
        #expect(service.isSessionReady)
        #expect(service.isUsingOfflineHomeSession)
        #expect(service.activeProfileID == "offline-owner")
        #expect(UserDefaults.standard.object(forKey: MediaService.defaultsHomeMigrationCompletedKey) as? Bool == migration)
    }

    /// The reported dead end: automatic sign-in off, cold launch on a plane.
    @Test @MainActor func offlineBootstrapWithoutAutomaticSignInOpensLocalDownloadsOnly() async throws {
        let service = MediaService(urlProtocolClasses: [OfflineBootstrapStub.self])
        defer {
            service.session.invalidateAndCancel()
            service.slowQuerySession.invalidateAndCancel()
            service.probeSession.invalidateAndCancel()
            service.bootstrapSession.invalidateAndCancel()
        }
        service.plexAccounts.legacy.state.primaryAccountToken = "offline-test"
        service.plexAccounts.legacy.state.activeAccountToken = "offline-test"
        service.plexAccounts.legacy.state.primaryProfileID = "offline-owner"
        service.plexAccounts.legacy.state.activeHomeUser = nil
        let defaults = UserDefaults.standard
        let automaticSignIn = defaults.object(forKey: MediaService.defaultsAutomaticHomeSignInKey)
        service.automaticHomeSignIn = false
        defer {
            if let automaticSignIn {
                defaults.set(automaticSignIn, forKey: MediaService.defaultsAutomaticHomeSignInKey)
            } else {
                defaults.removeObject(forKey: MediaService.defaultsAutomaticHomeSignInKey)
            }
        }
        try await service.bootstrapHomeSession()
        #expect(service.isSessionReady)
        #expect(service.isUsingOfflineHomeSession)
        #expect(service.offlineSessionIsLocalOnly)
        #expect(service.activeProfileID == "offline-owner")
    }
    #endif

    @Test func aRetryKeepsDownloadsUntilAConnectionIsUsable() {
        #expect(shows(availability: .connecting, completed: true, failed: true))
        #expect(!shows(availability: .allDisabled, completed: true, failed: true))
        #expect(OfflineFallback.showsDownloads(
            downloadsSupported: true, sessionReady: true, networkAvailable: true,
            awaitingHomeValidation: true, availability: .ready(offlineServerNames: []),
            hasCompletedPass: false, connectionFailed: false
        ))
    }

    private func shows(
        network: Bool = true,
        availability: ServerAvailability,
        completed: Bool = false,
        failed: Bool = false
    ) -> Bool {
        OfflineFallback.showsDownloads(
            downloadsSupported: true, sessionReady: true, networkAvailable: network,
            availability: availability, hasCompletedPass: completed, connectionFailed: failed
        )
    }

    private func canRestore(
        primary: String?, home: String?, remembered: Bool = false, automatic: Bool = true
    ) -> Bool {
        OfflineFallback.canRestoreProfile(
            automaticSignIn: automatic, primaryProfileID: primary,
            homeProfileID: home, hasRememberedToken: remembered
        )
    }
}

private final class OfflineBootstrapStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}
