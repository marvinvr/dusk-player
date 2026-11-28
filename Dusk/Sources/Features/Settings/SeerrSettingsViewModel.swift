import Foundation

@MainActor
@Observable
final class SeerrSettingsViewModel {
    var serverURL = ""
    var showsConnectionConfirmation = false
    /// The confirmation with a password field, for an account whose Seerr
    /// sign-in needs one (`SeerrService.passwordPrompt`).
    var showsPasswordPrompt = false
    var password = ""
    private(set) var isWorking = false
    private(set) var errorMessage: String?
    private(set) var pendingTrust: SeerrTrustFailure?
    private var resolvedServerURL: URL?

    var showsTrustCertificate: Bool {
        pendingTrust?.fingerprint.isEmpty == false
    }

    func load(from service: SeerrService) {
        guard serverURL.isEmpty else { return }
        serverURL = service.configuredBaseURL?.absoluteString ?? ""
    }

    func prepareConnection(using service: SeerrService) async {
        isWorking = true
        errorMessage = nil
        pendingTrust = nil
        resolvedServerURL = nil
        defer { isWorking = false }

        do {
            resolvedServerURL = try await service.resolveServerURL(
                serverURLString: serverURL
            )
            if service.passwordPrompt != nil {
                password = ""
                showsPasswordPrompt = true
            } else {
                showsConnectionConfirmation = true
            }
        } catch let error as SeerrServiceError {
            note(error)
        } catch {
            note(SeerrServiceError.classifyTransport(error))
        }
    }

    func trustPendingCertificate(using service: SeerrService) async {
        guard let pendingTrust else { return }
        service.trustCertificate(
            host: pendingTrust.host,
            port: pendingTrust.port,
            fingerprint: pendingTrust.fingerprint
        )
        await prepareConnection(using: service)
    }

    func connect(using service: SeerrService) async {
        isWorking = true
        errorMessage = nil
        defer {
            isWorking = false
            password = ""
        }

        do {
            let destination = resolvedServerURL?.absoluteString ?? serverURL
            try await service.connect(serverURLString: destination, password: password)
            serverURL = service.configuredBaseURL?.absoluteString ?? serverURL
            resolvedServerURL = service.configuredBaseURL
        } catch let error as SeerrServiceError {
            note(error)
        } catch {
            note(SeerrServiceError.classifyTransport(error))
        }
    }

    func disconnect(using service: SeerrService) async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        await service.disconnect()
        resolvedServerURL = nil
    }

    var confirmationMessage: String {
        "Dusk will try to sign in to Seerr with your current Plex account.\(transportWarning)"
    }

    func passwordPromptMessage(for prompt: SeerrPasswordPrompt?) -> String {
        let user = prompt?.username ?? ""
        return "Dusk will sign in to Seerr as \(user) and keep the password on this device.\(transportWarning)"
    }

    private var transportWarning: String {
        let normalized = resolvedServerURL
            ?? (try? SeerrService.normalizedBaseURL(from: serverURL))
        return normalized?.scheme == "http"
            ? " This connection isn’t encrypted."
            : ""
    }

    private func note(_ error: SeerrServiceError) {
        errorMessage = error.localizedDescription
        if case let .tlsUntrusted(host, port, fingerprint) = error, !fingerprint.isEmpty {
            pendingTrust = SeerrTrustFailure(host: host, port: port, fingerprint: fingerprint)
        } else {
            pendingTrust = nil
        }
    }
}
