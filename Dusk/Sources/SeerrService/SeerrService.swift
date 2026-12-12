import Foundation

@MainActor
@Observable
final class SeerrService {
    private static let defaultsBaseURLKey = "SeerrBaseURL"
    private static let defaultsServerIDKey = "SeerrPlexServerID"
    private static let trustDefaultsKey = "SeerrTrustedCertificates"

    private let media: MediaService
    private let sessionDelegate: SeerrURLSessionDelegate
    private let session: URLSession
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    private var storedSessions: [SeerrStoredSession]
    private(set) var configuredBaseURL: URL?
    private(set) var configuredPlexServerID: String?
    private(set) var currentUser: SeerrUser?
    private(set) var publicSettings: SeerrPublicSettings?
    /// The settings of the Seerr the connect prompt is about to connect to,
    /// read by `resolveServerURL`: they pick the account that signs in.
    private var probedSettings: SeerrPublicSettings?
    private(set) var isConnecting = false
    private(set) var lastConnectionError: String?
    /// Mirrors the URL (only the URL) to the user's other devices.
    private let urlSync: SeerrURLSyncCoordinator?

    /// `urlCloud` is where the server URL is mirrored; nil keeps it on the
    /// device (tests).
    init(media: MediaService, urlCloud: SeerrURLCloud? = UbiquitousSeerrURLCloud()) {
        self.media = media
        self.sessionDelegate = SeerrURLSessionDelegate()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        if let stored = UserDefaults.standard.dictionary(forKey: Self.trustDefaultsKey) as? [String: String] {
            sessionDelegate.replacePins(stored)
        }
        self.session = URLSession(
            configuration: configuration,
            delegate: sessionDelegate,
            delegateQueue: nil
        )

        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
        self.storedSessions = SeerrCredentialStore.load()

        if let value = UserDefaults.standard.string(forKey: Self.defaultsBaseURLKey) {
            self.configuredBaseURL = URL(string: value)
        }
        self.configuredPlexServerID = UserDefaults.standard.string(
            forKey: Self.defaultsServerIDKey
        )
        var syncsURL = true
        #if DEBUG
        if let url = ScreenshotMode.seerrBaseURL {
            self.configuredBaseURL = url
            syncsURL = false
        }
        #endif
        self.urlSync = syncsURL ? urlCloud.map { SeerrURLSyncCoordinator(cloud: $0) } : nil
        urlSync?.start(
            device: { [weak self] in self?.configuredBaseURL?.absoluteString },
            adopt: { [weak self] in self?.adoptSyncedURL($0) ?? false }
        )
    }

    /// Takes the URL another device connected to. Pre-fills only: sessions
    /// are per device and per profile, so this device signs in on its own
    /// (the settings row reads "Connect this … user").
    /// Returns false while a connect is in flight; the next merge retries.
    private func adoptSyncedURL(_ value: String) -> Bool {
        // Verbatim: it is the URL the other device connected to, and
        // re-normalizing could differ from iCloud's copy and push back.
        guard !isConnecting,
              SeerrURLSync.syncable(value) != nil,
              let url = URL(string: value) else {
            return false
        }
        guard url != configuredBaseURL else { return true }
        configuredBaseURL = url
        currentUser = nil
        publicSettings = nil
        probedSettings = nil
        lastConnectionError = nil
        persistConfiguration()
        guard isAvailableForCurrentContext else { return true }
        Task { [weak self] in
            do {
                try await self?.refreshConnectionStatus()
            } catch {
                self?.lastConnectionError = error.localizedDescription
            }
        }
        return true
    }

    var isConfigured: Bool {
        configuredBaseURL != nil
    }

    var isConnected: Bool {
        currentStoredSession != nil
    }

    /// Seerr belongs to one Plex server. The binding is the account's
    /// highest-priority enabled server (`media.seerrBindingServerID`),
    /// which is stable across launches and outages — unlike the pool's primary
    /// connection, which is nil until a server answers and moves to the next
    /// server whenever the top one is offline.
    var isAvailableForCurrentContext: Bool {
        isConnected && media.activeProfileID != nil
    }

    var connectionSubtitle: String {
        if let currentUser {
            return "Connected as \(currentUser.displayName)"
        }
        if isConnected {
            return "Connected"
        }
        if isConfigured {
            return "Connect this \(accountName) user"
        }
        return "Not configured"
    }

    /// The account that signs in to this Seerr (`MediaService.seerrAccount`):
    /// the one owning the bound server, else the first that Seerr accepts.
    private var signInAccount: any MediaAccountProvider {
        media.seerrAccount(
            boundTo: configuredPlexServerID ?? media.seerrBindingServerID,
            settings: probedSettings ?? publicSettings
        )
    }

    /// The signing-in account's product name ("Plex", "Jellyfin"), for copy.
    var accountName: String {
        signInAccount.account.displayName
    }

    /// Set when connecting asks for the account's password (Jellyfin): the
    /// connect prompt shows a password field for this user name.
    var passwordPrompt: SeerrPasswordPrompt? {
        signInAccount.seerrAuth.passwordPrompt
    }

    func contextDidChange() async {
        currentUser = nil
        publicSettings = nil
        probedSettings = nil
        lastConnectionError = nil

        guard media.isAuthenticated else {
            storedSessions = []
            SeerrCredentialStore.removeAll()
            return
        }

        rekeyLegacyServerIdentifiers()

        guard isAvailableForCurrentContext else { return }
        do {
            try await refreshConnectionStatus()
        } catch {
            lastConnectionError = error.localizedDescription
        }
    }

    /// `password` is the one typed into the connect prompt when the account
    /// has a `passwordPrompt`; it is kept with the session for re-signing in.
    func connect(serverURLString: String, password: String? = nil) async throws {
        guard !isConnecting else { return }
        guard let profileID = media.activeProfileID else {
            throw SeerrServiceError.notConnected(account: accountName)
        }

        isConnecting = true
        lastConnectionError = nil
        defer { isConnecting = false }

        let baseURL = try await resolveServerURL(serverURLString: serverURLString)
        var cookies: [String: String] = [:]
        let settings: SeerrPublicSettings = try await send(
            baseURL: baseURL,
            path: "api/v1/settings/public",
            cookies: &cookies
        )
        let account = media.seerrAccount(
            boundTo: configuredPlexServerID ?? media.seerrBindingServerID,
            settings: settings
        )
        let auth = account.seerrAuth
        let accountName = account.account.displayName
        let storedPassword = auth.passwordPrompt != nil ? password : nil
        guard let serverID = media.seerrServerID(for: account),
              let login = auth.login(password: storedPassword) else {
            throw SeerrServiceError.notConnected(account: accountName)
        }

        let user: SeerrUser
        do {
            user = try await send(
                baseURL: baseURL,
                method: "POST",
                path: login.path,
                body: login.body,
                cookies: &cookies
            )
        } catch let error as SeerrServiceError {
            throw SeerrServiceError.mapLogin(error, account: accountName)
        }

        guard cookies["connect.sid"] != nil else {
            throw SeerrServiceError.missingSession
        }

        configuredBaseURL = baseURL
        configuredPlexServerID = serverID
        publicSettings = settings
        probedSettings = nil
        currentUser = user
        persistConfiguration()
        urlSync?.didConnect(to: baseURL.absoluteString)
        storedSessions.removeAll {
            $0.baseURL != baseURL.absoluteString || $0.serverID != serverID
        }
        upsertSession(
            SeerrStoredSession(
                baseURL: baseURL.absoluteString,
                profileID: profileID,
                serverID: serverID,
                cookies: cookies,
                password: storedPassword
            )
        )
    }

    func resolveServerURL(serverURLString: String) async throws -> URL {
        let candidates = try SeerrServerURL.candidates(from: serverURLString)
        let permission: LocalNetworkGate.Status
        if let host = candidates.first?.host {
            permission = await LocalNetworkGate.status(for: host)
        } else {
            permission = .notRequired
        }

        do {
            let resolved = try await SeerrProbe.resolve(
                rawURL: serverURLString,
                session: session,
                delegate: sessionDelegate
            )
            // A fresh Seerr has no media server yet. Its first sign-in creates
            // the admin, so `initialized` is not required here.
            let account = media.seerrAccount(
                boundTo: configuredPlexServerID ?? media.seerrBindingServerID,
                settings: resolved.settings
            )
            guard account.seerrAuth.accepts(resolved.settings) else {
                throw SeerrServiceError.mediaServerLoginUnavailable(account: account.account.displayName)
            }
            probedSettings = resolved.settings
            return resolved.baseURL
        } catch let error as SeerrServiceError {
            if permission == .denied, error.isReachabilityFailure {
                throw SeerrServiceError.localNetworkDenied
            }
            throw error
        } catch {
            let mapped = mapTransport(error)
            if permission == .denied, mapped.isReachabilityFailure {
                throw SeerrServiceError.localNetworkDenied
            }
            throw mapped
        }
    }

    func trustCertificate(host: String, port: Int, fingerprint: String) {
        let key = SeerrServerURL.trustKey(host: host, port: port)
        sessionDelegate.allow(key: key, fingerprint: fingerprint)
        var stored = UserDefaults.standard.dictionary(forKey: Self.trustDefaultsKey) as? [String: String] ?? [:]
        stored[key] = fingerprint
        UserDefaults.standard.set(stored, forKey: Self.trustDefaultsKey)
    }

    func disconnect() async {
        if let baseURL = configuredBaseURL, var stored = currentStoredSession {
            _ = try? await sendWithoutResponse(
                baseURL: baseURL,
                method: "POST",
                path: "api/v1/auth/logout",
                cookies: &stored.cookies
            )
        }

        storedSessions = []
        SeerrCredentialStore.removeAll()

        urlSync?.didDisconnect(from: configuredBaseURL?.absoluteString)
        configuredBaseURL = nil
        configuredPlexServerID = nil
        currentUser = nil
        publicSettings = nil
        probedSettings = nil
        lastConnectionError = nil
        UserDefaults.standard.removeObject(forKey: Self.defaultsBaseURLKey)
        UserDefaults.standard.removeObject(forKey: Self.defaultsServerIDKey)
    }

    func refreshConnectionStatus() async throws {
        guard let baseURL = configuredBaseURL,
              var stored = currentStoredSession else {
            currentUser = nil
            throw SeerrServiceError.notConnected(account: accountName)
        }

        guard isUsableSession(stored) else {
            currentUser = nil
            throw SeerrServiceError.serverMismatch(account: accountName)
        }

        do {
            let settings: SeerrPublicSettings = try await send(
                baseURL: baseURL,
                path: "api/v1/settings/public",
                cookies: &stored.cookies
            )
            let user: SeerrUser
            do {
                user = try await send(
                    baseURL: baseURL,
                    path: "api/v1/auth/me",
                    cookies: &stored.cookies
                )
            } catch SeerrServiceError.permissionDenied {
                // `auth/me` needs no permission, so a 403 there means the
                // session is gone: Seerr answers 403, not 401, without a user.
                throw SeerrServiceError.authenticationRequired("Seerr session expired.")
            }
            publicSettings = settings
            currentUser = user
            upsertSession(stored)
        } catch let error as SeerrServiceError {
            guard case .authenticationRequired = error else {
                throw error
            }
            try await reauthenticate(baseURL: baseURL, stored: &stored)
            upsertSession(stored)
        }
    }

    func search(query: String) async throws -> [SeerrSearchMedia] {
        let response: SeerrSearchResponse = try await authenticatedSend(
            path: "api/v1/search",
            queryItems: [
                URLQueryItem(name: "query", value: query),
                URLQueryItem(name: "page", value: "1"),
            ]
        )
        return response.results.filter { $0.supportedMediaType != nil }
    }

    func movieDetails(id: Int) async throws -> SeerrMovieDetails {
        try await authenticatedSend(path: "api/v1/movie/\(id)")
    }

    func tvDetails(id: Int) async throws -> SeerrTVDetails {
        try await authenticatedSend(path: "api/v1/tv/\(id)")
    }

    func seasonDetails(tvID: Int, seasonNumber: Int) async throws -> SeerrSeasonDetails {
        try await authenticatedSend(path: "api/v1/tv/\(tvID)/season/\(seasonNumber)")
    }

    func quota() async throws -> SeerrQuotaResponse {
        try await ensureConnected()
        guard let userID = currentUser?.id else {
            throw SeerrServiceError.notConnected(account: accountName)
        }
        return try await authenticatedSend(path: "api/v1/user/\(userID)/quota")
    }

    @discardableResult
    func requestMovie(id: Int) async throws -> SeerrMediaRequest {
        try await createRequest(
            SeerrCreateRequestBody(
                mediaType: .movie,
                mediaId: id,
                seasons: nil,
                is4k: false
            )
        )
    }

    @discardableResult
    func requestTV(id: Int, seasons: SeerrRequestedSeasons) async throws -> SeerrMediaRequest {
        try await createRequest(
            SeerrCreateRequestBody(
                mediaType: .tv,
                mediaId: id,
                seasons: seasons,
                is4k: false
            )
        )
    }

    func requestState(
        mediaInfo: SeerrMediaInfo?,
        seasonNumber: Int? = nil
    ) -> SeerrRequestState {
        SeerrRequestState.resolve(
            mediaInfo: mediaInfo,
            currentUserID: currentUser?.id,
            seasonNumber: seasonNumber
        )
    }

    func posterURL(path: String?, width: Int = 500) -> URL? {
        imageURLs(path: path, size: SeerrImageURL.posterSize(forWidth: width)).first
    }

    /// Tried when `posterURL` fails to load; see `SeerrImageURL`.
    func posterFallbackURL(path: String?, width: Int = 500) -> URL? {
        imageURLs(path: path, size: SeerrImageURL.posterSize(forWidth: width)).dropFirst().first
    }

    func backdropURL(path: String?, width: Int = 1280) -> URL? {
        imageURLs(path: path, size: SeerrImageURL.backdropSize(forWidth: width)).first
    }

    func stillURL(path: String?) -> URL? {
        imageURLs(path: path, size: "w300").first
    }

    static func normalizedBaseURL(from value: String) throws -> URL {
        try SeerrServerURL.normalizedBaseURL(from: value)
    }

    private func ensureConnected() async throws {
        guard isAvailableForCurrentContext else {
            throw isConfigured ? SeerrServiceError.notConnected(account: accountName) : SeerrServiceError.notConfigured
        }
        if currentUser == nil {
            try await refreshConnectionStatus()
        }
    }

    private func authenticatedSend<T: Decodable>(
        method: String = "GET",
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Data? = nil
    ) async throws -> T {
        try await ensureConnected()
        guard let baseURL = configuredBaseURL else {
            throw SeerrServiceError.notConfigured
        }
        var stored = try requireStoredSession()
        do {
            let value: T = try await send(
                baseURL: baseURL,
                method: method,
                path: path,
                queryItems: queryItems,
                body: body,
                cookies: &stored.cookies
            )
            upsertSession(stored)
            return value
        } catch let error as SeerrServiceError {
            guard case .authenticationRequired = error else { throw error }
            try await reauthenticate(baseURL: baseURL, stored: &stored)
            let value: T = try await send(
                baseURL: baseURL,
                method: method,
                path: path,
                queryItems: queryItems,
                body: body,
                cookies: &stored.cookies
            )
            upsertSession(stored)
            return value
        }
    }

    private func createRequest(_ body: SeerrCreateRequestBody) async throws -> SeerrMediaRequest {
        try await ensureConnected()
        guard currentUser?.canRequest(body.mediaType) == true else {
            throw SeerrServiceError.permissionDenied(
                "This Seerr account does not have permission to request this media type."
            )
        }
        let payload = try encoder.encode(body)
        let request: SeerrMediaRequest = try await authenticatedSend(
            method: "POST",
            path: "api/v1/request",
            body: payload
        )
        return request
    }

    private func reauthenticate(
        baseURL: URL,
        stored: inout SeerrStoredSession
    ) async throws {
        let account = media.seerrAccount(boundTo: stored.serverID, settings: publicSettings)
        let accountName = account.account.displayName
        guard let login = account.seerrAuth.login(password: stored.password) else {
            throw SeerrServiceError.notConnected(account: accountName)
        }
        stored.cookies.removeValue(forKey: "connect.sid")
        let user: SeerrUser
        do {
            user = try await send(
                baseURL: baseURL,
                method: "POST",
                path: login.path,
                body: login.body,
                cookies: &stored.cookies
            )
        } catch let error as SeerrServiceError {
            throw SeerrServiceError.mapLogin(error, account: accountName)
        }
        guard stored.cookies["connect.sid"] != nil else {
            throw SeerrServiceError.missingSession
        }
        currentUser = user
    }

    private func imageURLs(path: String?, size: String) -> [URL] {
        SeerrImageURL.candidates(
            path: path,
            size: size,
            seerrBaseURL: configuredBaseURL,
            cachesImages: publicSettings?.cacheImages
        )
    }

    /// The session for this profile and this Seerr instance.
    ///
    /// The bound server is preferred, but a session stored against any other
    /// server this account knows still counts: the old binding followed
    /// whichever server happened to be connected at the time, and re-linking
    /// the same Seerr instance under a new key would only make the user sign in
    /// again for no reason.
    private var currentStoredSession: SeerrStoredSession? {
        guard let baseURL = configuredBaseURL?.absoluteString,
              let profileID = media.activeProfileID else {
            return nil
        }
        #if DEBUG
        // Screenshot mode: a signed-in session against the demo Seerr, never
        // read from or written to the Keychain.
        if ScreenshotMode.seerrBaseURL != nil {
            return SeerrStoredSession(
                baseURL: baseURL,
                profileID: profileID,
                serverID: media.seerrBindingServerID ?? "",
                cookies: ["connect.sid": "dusk-screenshot"]
            )
        }
        #endif
        let sessions = storedSessions.filter {
            $0.baseURL == baseURL && $0.profileID == profileID
        }
        if let bindingServerID = media.seerrBindingServerID,
           let bound = sessions.first(where: { $0.serverID == bindingServerID }) {
            return bound
        }
        return sessions.first { media.isKnownServerID($0.serverID) }
    }

    /// Whether a stored session still belongs to this account's servers.
    private func isUsableSession(_ session: SeerrStoredSession) -> Bool {
        session.serverID == media.seerrBindingServerID
            || media.isKnownServerID(session.serverID)
    }

    /// Sessions written before servers were identified by machine identifier
    /// carry a base-URL string where the identifier belongs, so they never match
    /// again. Re-key them once, where the URL still points at a known server.
    private func rekeyLegacyServerIdentifiers() {
        if let legacy = configuredPlexServerID,
           !media.isKnownServerID(legacy),
           let resolved = media.serverID(forLegacyConnectionURI: legacy) {
            configuredPlexServerID = resolved
            persistConfiguration()
        }

        var changed = false
        for index in storedSessions.indices {
            let serverID = storedSessions[index].serverID
            guard !media.isKnownServerID(serverID),
                  let resolved = media.serverID(forLegacyConnectionURI: serverID),
                  resolved != serverID else {
                continue
            }
            storedSessions[index] = SeerrStoredSession(
                baseURL: storedSessions[index].baseURL,
                profileID: storedSessions[index].profileID,
                serverID: resolved,
                cookies: storedSessions[index].cookies,
                password: storedSessions[index].password
            )
            changed = true
        }
        guard changed else { return }
        SeerrCredentialStore.save(storedSessions)
    }

    private func requireStoredSession() throws -> SeerrStoredSession {
        guard let currentStoredSession else {
            throw SeerrServiceError.notConnected(account: accountName)
        }
        return currentStoredSession
    }

    private func upsertSession(_ stored: SeerrStoredSession) {
        #if DEBUG
        if ScreenshotMode.seerrBaseURL != nil { return }
        #endif
        if storedSessions.contains(stored) {
            return
        }
        storedSessions.removeAll { $0.matches(stored) }
        storedSessions.append(stored)
        SeerrCredentialStore.save(storedSessions)
    }

    private func persistConfiguration() {
        if let configuredBaseURL {
            UserDefaults.standard.set(
                configuredBaseURL.absoluteString,
                forKey: Self.defaultsBaseURLKey
            )
        }
        if let configuredPlexServerID {
            UserDefaults.standard.set(
                configuredPlexServerID,
                forKey: Self.defaultsServerIDKey
            )
        }
    }

    private func send<T: Decodable>(
        baseURL: URL,
        method: String = "GET",
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        cookies: inout [String: String]
    ) async throws -> T {
        let (data, response, updatedCookies) = try await perform(
            baseURL: baseURL,
            method: method,
            path: path,
            queryItems: queryItems,
            body: body,
            cookies: cookies
        )
        cookies = updatedCookies
        try validate(response: response, data: data)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw SeerrServiceError.invalidResponse
        }
    }

    private func sendWithoutResponse(
        baseURL: URL,
        method: String,
        path: String,
        cookies: inout [String: String]
    ) async throws {
        let (data, response, updatedCookies) = try await perform(
            baseURL: baseURL,
            method: method,
            path: path,
            queryItems: [],
            body: nil,
            cookies: cookies
        )
        cookies = updatedCookies
        try validate(response: response, data: data)
    }

    private func perform(
        baseURL: URL,
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        body: Data?,
        cookies: [String: String]
    ) async throws -> (Data, HTTPURLResponse, [String: String]) {
        guard let url = endpointURL(baseURL: baseURL, path: path, queryItems: queryItems) else {
            throw SeerrServiceError.invalidServerURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        if !cookies.isEmpty {
            let cookieValue = cookies
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: "; ")
            request.setValue(cookieValue, forHTTPHeaderField: "Cookie")
        }
        if let xsrfToken = cookies["XSRF-TOKEN"] {
            request.setValue(xsrfToken, forHTTPHeaderField: "X-XSRF-TOKEN")
        }

        try TransportSecurity.validate(request)
        sessionDelegate.prepareForRequest()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw mapTransport(error)
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SeerrServiceError.invalidResponse
        }

        let updatedCookies = SeerrServerURL.mergingCookies(cookies, response: httpResponse, url: url)
        return (data, httpResponse, updatedCookies)
    }

    private func mapTransport(_ error: Error) -> SeerrServiceError {
        if let failure = sessionDelegate.takeTrustFailure() {
            return .tlsUntrusted(
                host: failure.host,
                port: failure.port,
                fingerprint: failure.fingerprint
            )
        }
        return .classifyTransport(error)
    }

    private func endpointURL(
        baseURL: URL,
        path: String,
        queryItems: [URLQueryItem] = []
    ) -> URL? {
        SeerrServerURL.endpointURL(base: baseURL, path: path, queryItems: queryItems)
    }

    private func validate(response: HTTPURLResponse, data: Data) throws {
        if response.statusCode == 202 {
            let message = (try? decoder.decode(SeerrErrorResponse.self, from: data))
                .flatMap { $0.message?.nilIfEmpty ?? $0.error?.nilIfEmpty }
                ?? "There are no new seasons available to request."
            throw SeerrServiceError.noSeasonsAvailable(message)
        }

        if (300..<400).contains(response.statusCode) {
            let location = response.value(forHTTPHeaderField: "Location") ?? ""
            if SeerrServerURL.isLoginLocation(location) {
                throw SeerrServiceError.authenticationRequired("Seerr redirected to its login page.")
            }
            throw SeerrServiceError.serverError("Seerr redirected the request.")
        }

        guard !(200...299).contains(response.statusCode) else { return }

        let message = (try? decoder.decode(SeerrErrorResponse.self, from: data))
            .flatMap { $0.message?.nilIfEmpty ?? $0.error?.nilIfEmpty }
            ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)

        switch response.statusCode {
        case 401:
            throw SeerrServiceError.authenticationRequired(message)
        case 403:
            throw SeerrServiceError.permissionDenied(message)
        case 409:
            throw SeerrServiceError.requestConflict(message)
        default:
            throw SeerrServiceError.serverError(message)
        }
    }
}

private struct SeerrErrorResponse: Decodable {
    let message: String?
    let error: String?
}

private extension SeerrStoredSession {
    func matches(_ other: SeerrStoredSession) -> Bool {
        baseURL == other.baseURL &&
            profileID == other.profileID &&
            serverID == other.serverID
    }
}


