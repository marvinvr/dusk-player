import Foundation
import OSLog

/// The facade's request entry points. Routing and self-healing are the
/// routed send of the server's own account (`PlexServerRouter`, 04 §8), which
/// asks this service's pool for each step (`SessionRecovering`); one attempt,
/// the headers and the URL/decode helpers are `PlexClient`'s. plex.tv requests
/// go through the account provider's single path
/// (`PlexAccountProvider.plexTVData`) of the Plex account that drives, else
/// the first signed-in one (`plexTVAccount`).
extension MediaService {
    var clientIdentifier: String { client.clientIdentifier }
    var session: URLSession { client.session }
    var slowQuerySession: URLSession { client.slowQuerySession }
    var probeSession: URLSession { client.probeSession }
    var bootstrapSession: URLSession { client.bootstrapSession }
    var basePlexHeaders: [String: String] { client.basePlexHeaders }
    var plexRequestHeaders: [String: String] { client.plexRequestHeaders }

    func plexTVRequest<T: Decodable>(
        method: String = "GET",
        path: String,
        queryItems: [URLQueryItem]? = nil,
        formBody: [String: String]? = nil,
        jsonBody: Data? = nil,
        accountToken: String? = nil,
        timeoutInterval: TimeInterval? = nil,
        retriesFreshAuthentication: Bool = true,
        bootstrap: Bool = false
    ) async throws -> T {
        let data = try await rawPlexTVRequest(
            method: method,
            path: path,
            queryItems: queryItems,
            formBody: formBody,
            jsonBody: jsonBody,
            accountToken: accountToken,
            timeoutInterval: timeoutInterval,
            retriesFreshAuthentication: retriesFreshAuthentication,
            bootstrap: bootstrap
        )
        return try decodeJSON(T.self, from: data)
    }

    /// - Parameter timeoutInterval: Overrides the session's 15s request timeout
    ///   for this call only. Use it for plex.tv requests that are a nicety rather
    ///   than a requirement, so a LAN-only session (the server answers, the
    ///   internet does not) cannot stall a screen behind them.
    func rawPlexTVRequest(
        method: String = "GET",
        path: String,
        queryItems: [URLQueryItem]? = nil,
        formBody: [String: String]? = nil,
        jsonBody: Data? = nil,
        accountToken: String? = nil,
        timeoutInterval: TimeInterval? = nil,
        retriesFreshAuthentication: Bool = true,
        bootstrap: Bool = false
    ) async throws -> Data {
        try await plexTVAccount.plexTVData(
            method: method,
            path: path,
            queryItems: queryItems,
            formBody: formBody,
            jsonBody: jsonBody,
            accountToken: accountToken,
            timeoutInterval: timeoutInterval,
            retriesFreshAuthentication: retriesFreshAuthentication,
            bootstrap: bootstrap
        )
    }

    /// Sends a request to one server through the routed send
    /// (`PlexServerRouter.rawServerRequest`): `serverID` nil is the primary
    /// server; a missing session is re-authorized, a 401 refreshes the token
    /// and a dead endpoint re-selects that server's connection.
    func rawServerRequest(
        method: String = "GET",
        path: String,
        queryItems: [URLQueryItem]? = nil,
        timeoutInterval: TimeInterval? = nil,
        serverID: String? = nil
    ) async throws -> Data {
        try await plexRouter(forServer: serverID).rawServerRequest(
            method: method,
            path: path,
            queryItems: queryItems,
            timeoutInterval: timeoutInterval,
            serverID: serverID
        )
    }

    /// The provider every facet route of `serverID` goes to (04 §5.2): the
    /// server's session's when it is connected, else one built for the id,
    /// whose first request heals the session as a request always has. It is
    /// looked up by id, never only through a live session, so a server
    /// without one still reconnects.
    ///
    /// nil (or empty) is the primary-tracking provider: its facets pass nil
    /// on, so each request resolves the highest-priority server when it is
    /// sent.
    func serverProvider(for serverID: String?) -> any MediaServerProvider {
        var id = serverID?.nilIfEmpty
        // An account with its own session has one server, so nil is that
        // server, never a Plex primary-tracking provider.
        if id == nil, let accountServerID = drivingSession.accountServerID {
            id = accountServerID
        }
        if let id, let provider = pool.provider(for: id) {
            return provider
        }
        let factory = providers.factory(for: providers.kind(for: id, registry: serverRegistry)) ?? providers.factories[0]
        // The account that brought the server (the primary's, for nil), where
        // the pool knows it; else the factory's own fallback.
        let accountID = (id ?? (try? resolveServerID(nil))).flatMap { pool.accountID(forServer: $0) }
        return factory.makeServerProvider(
            ServerSessionSeed(
                serverID: id ?? "", name: "", version: nil, owned: false, sourceTitle: nil, accountID: accountID
            )
        )
    }

    func fetchMetadata<T: Decodable>(
        path: String,
        queryItems: [URLQueryItem]? = nil,
        serverID: String? = nil
    ) async throws -> [T] {
        let targetID = try resolveServerID(serverID)
        let data = try await rawServerRequest(path: path, queryItems: queryItems, serverID: targetID)
        let response = try decodeJSON(MetadataResponse<T>.self, from: data, serverID: targetID)
        return response.MediaContainer.Metadata ?? []
    }

    func fetchDirectories<T: Decodable>(
        path: String,
        queryItems: [URLQueryItem]? = nil,
        serverID: String? = nil
    ) async throws -> [T] {
        let targetID = try resolveServerID(serverID)
        let data = try await rawServerRequest(path: path, queryItems: queryItems, serverID: targetID)
        let response = try decodeJSON(DirectoryResponse<T>.self, from: data, serverID: targetID)
        return response.MediaContainer.Directory ?? []
    }

    func applyHeaders(to request: inout URLRequest, token: String?) {
        client.applyHeaders(to: &request, token: token)
    }

    /// One request through `client`, retried once when a 401 arrives right
    /// after a fresh sign-in (`retryAfterFreshAuthentication`).
    func executeRequest(
        _ request: URLRequest,
        retriesFreshAuthentication: Bool = true,
        using session: URLSession? = nil
    ) async throws -> Data {
        try await plexTVAccount.router.executeRequest(
            request,
            retriesFreshAuthentication: retriesFreshAuthentication,
            using: session
        )
    }

    /// Decodes a server payload with the server stamped onto the decoder, so
    /// every model — including nested ones — records which server it came from.
    /// Pass `serverID: nil` only for account-level (plex.tv) payloads.
    func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data, serverID: String? = nil) throws -> T {
        try client.decode(type, from: data, using: pool.decoder(for: serverID))
    }

    func buildURL(base: String, path: String, queryItems: [URLQueryItem]? = nil) -> URL? {
        client.buildURL(base: base, path: path, queryItems: queryItems)
    }
}

struct MetadataResponse<T: Decodable>: Decodable {
    let MediaContainer: Container

    struct Container: Decodable {
        let size: Int?
        let totalSize: Int?
        let offset: Int?
        let Metadata: [T]?
    }
}

struct DirectoryResponse<T: Decodable>: Decodable {
    let MediaContainer: Container

    struct Container: Decodable {
        let size: Int?
        let totalSize: Int?
        let offset: Int?
        let Directory: [T]?
    }
}

/// Envelope for endpoints that answer with a bare `Stream` array, such as
/// `/library/metadata/{itemID}/subtitles`. Some servers answer `size: 0`
/// with no `Stream` key, so the array stays optional.
struct StreamResponse<T: Decodable>: Decodable {
    let MediaContainer: Container

    struct Container: Decodable {
        let size: Int?
        let Stream: [T]?
    }
}
