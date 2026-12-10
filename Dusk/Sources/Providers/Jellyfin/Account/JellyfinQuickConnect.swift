import Foundation
import Observation

/// One Quick Connect sign-in on the code screen (docs/jellyfin/04-architecture.md
/// §7.2): asks the server for a code, polls its secret until another device
/// approves it, then signs in with the secret. A code the server forgot
/// (`404`, after its 10 minute lifetime) is replaced by a new one a few times,
/// then the screen offers a new code instead of polling forever.
///
/// The network steps are injected, so the state logic is tested without a
/// server (`JellyfinQuickConnectTests`).
@MainActor
@Observable
final class JellyfinQuickConnectSession {
    enum Phase: Equatable {
        case requesting
        case waiting(code: String)
        /// Every code this session asked for expired unapproved.
        case expired
        /// The server turned Quick Connect off; only the password is left.
        case disabled
        case failed(String)
    }

    struct Steps {
        /// `POST /QuickConnect/Initiate`.
        var initiate: @MainActor () async throws -> (code: String, secret: String)
        /// `GET /QuickConnect/Connect`; `JellyfinError.notFound` once expired.
        var isApproved: @MainActor (_ secret: String) async throws -> Bool
        /// `POST /Users/AuthenticateWithQuickConnect` and the account record.
        var authenticate: @MainActor (_ secret: String) async throws -> JellyfinSignInFlow.Result
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    }

    private(set) var phase: Phase = .requesting
    /// What ended the session in `.failed`, for error reporting.
    private(set) var failure: (any Error)?

    private let steps: Steps
    let pollInterval: Duration
    /// Codes asked for before giving up on an unattended screen (~30 minutes).
    let maxCodes: Int
    /// Consecutive network failures a poll tolerates (Wi-Fi blips).
    let maxTransportFailures: Int

    init(steps: Steps, pollInterval: Duration = .seconds(3), maxCodes: Int = 3, maxTransportFailures: Int = 5) {
        self.steps = steps
        self.pollInterval = pollInterval
        self.maxCodes = maxCodes
        self.maxTransportFailures = maxTransportFailures
    }

    var code: String? {
        if case let .waiting(code) = phase { code } else { nil }
    }

    /// Runs until signed in (the result), or stopped (nil: see `phase`).
    /// Cancelling the calling task stops polling and leaves `phase` as is.
    func run() async -> JellyfinSignInFlow.Result? {
        failure = nil
        for _ in 0..<maxCodes {
            phase = .requesting
            let request: (code: String, secret: String)
            do {
                request = try await steps.initiate()
            } catch {
                return stop(error)
            }
            phase = .waiting(code: request.code)
            do {
                guard try await waitForApproval(secret: request.secret) else { continue }
                return try await steps.authenticate(request.secret)
            } catch {
                return stop(error)
            }
        }
        if !Task.isCancelled { phase = .expired }
        return nil
    }

    /// True once approved, false when the code expired.
    private func waitForApproval(secret: String) async throws -> Bool {
        var transportFailures = 0
        while true {
            try await steps.sleep(pollInterval)
            try Task.checkCancellation()
            do {
                if try await steps.isApproved(secret) { return true }
                transportFailures = 0
            } catch JellyfinError.notFound {
                return false
            } catch let error as JellyfinError {
                guard case .transport = error else { throw error }
                transportFailures += 1
                if transportFailures >= maxTransportFailures { throw error }
            }
        }
    }

    private func stop(_ error: any Error) -> JellyfinSignInFlow.Result? {
        if error is CancellationError || Task.isCancelled { return nil }
        if case JellyfinError.unauthorized = error {
            // `Initiate` answers 401 while Quick Connect is off.
            phase = .disabled
            return nil
        }
        let error = JellyfinSignInFlow.Failure.localNetworkDenial(in: error) ?? error
        failure = error
        phase = .failed(error.localizedDescription)
        return nil
    }
}

/// The jellyfin-web page that approves a Quick Connect code, for the QR code.
enum JellyfinQuickConnectLink {
    /// `#/quickconnect` reads `?code=` into its field since jellyfin-web
    /// 10.9.0 (the React page); signed out, the login keeps the route and
    /// returns to it (`?url=` = path + search).
    static func approvalURL(baseURL: URL, code: String) -> URL? {
        guard let code = code.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: "\(base)/web/#/quickconnect?code=\(code)")
    }

    /// The server version whose bundled web client has the page above.
    static func webSupportsCodeLink(serverVersion: String?) -> Bool {
        guard let parts = serverVersion?.split(separator: "."), parts.count >= 2,
              let major = Int(parts[0]), let minor = Int(parts[1]) else { return false }
        return (major, minor) >= (10, 9)
    }
}
