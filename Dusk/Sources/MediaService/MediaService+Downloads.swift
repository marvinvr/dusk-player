import Foundation

/// Downloads: routes to the server's `DownloadProviding` facet. The facade
/// keeps what needs the pool and the active profile: which session a request
/// goes to, the owning-profile and switched-off-server checks around every
/// await of a converted download, and the healing server read for snapshots.
extension MediaService {
    /// The presets the download quality menu offers for an item.
    func downloadQualities(for item: MediaItemID) -> [DownloadQuality] {
        serverProvider(for: item.serverID).downloads.qualities(for: item)
    }

    /// Whether the user may start a download from this server. Existing
    /// downloads stay playable and deletable either way.
    func canDownload(serverID: String?) -> Bool {
        serverProvider(for: serverID).permissions.canDownload
    }

    /// The provider behind a server id, from its live session when there is
    /// one. A server without a session or record is Plex (`ServerRegistry`).
    func downloadProviderKind(for serverID: String?) -> ProviderKind {
        pool.connection(for: serverID)?.provider?.descriptor.kind ?? .plex
    }

    /// The snapshot formats of every provider in this build, for reading the
    /// offline metadata without a session.
    var metadataSnapshotFormats: MetadataSnapshotFormats {
        MetadataSnapshotFormats([ProviderKind.plex, .jellyfin].compactMap {
            (providers.factory(for: $0) as? any MetadataSnapshotFormatProviding)?.metadataSnapshotFormat
        })
    }

    // MARK: - Accounts leaving (plan D3)

    /// The servers whose downloads leave Dusk with `account`: every server it
    /// brought into the pool or remembers, except one another signed-in
    /// account also holds or listed this launch (that server stays, under the
    /// other account: `removeAccount`'s hand-over).
    func downloadServerIDs(leavingWith account: any MediaAccountProvider) -> Set<String> {
        let kept = signedInAccounts
            .filter { $0 !== account }
            .reduce(into: Set<String>()) { kept, other in
                kept.formUnion(serverIDs(of: other))
                if other.account.kind == account.account.kind, other.session.accountServerID == nil,
                   account.session.accountServerID == nil {
                    kept.formUnion(listedServerIDs[other.account.id] ?? [])
                }
            }
        return serverIDs(of: account).subtracting(kept)
    }

    /// The same by account id, for the removal dialog's count. Empty for an
    /// account that is not signed in.
    func downloadServerIDs(leavingWithAccount accountID: String) -> Set<String> {
        guard let account = signedInAccount(id: accountID) else { return [] }
        return downloadServerIDs(leavingWith: account)
    }

    /// `removeAccount` calls this while the account and its servers are still
    /// known. Signing out of everything does not: only its dialog's own
    /// action deletes (`DownloadManager.deleteDownloadsOfEveryAccount`), so a
    /// recovery screen's Sign In or the picker's Sign Out keeps them.
    ///
    /// - Parameter keeping: servers another account takes over after all
    ///   (asked just now, or waiting for its next discovery).
    func accountServersWillLeave(with account: any MediaAccountProvider, keeping: Set<String> = []) {
        let serverIDs = downloadServerIDs(leavingWith: account).subtracting(keeping)
        guard !serverIDs.isEmpty else { return }
        onAccountServersLeaving?(serverIDs)
    }

    // MARK: - Original file, sidecars, snapshot

    /// The original file's transfer request on the item's server.
    func originalDownloadRequest(for part: MediaPart, serverID: String) -> URLRequest? {
        guard let connection = pool.connection(for: serverID),
              let sourceURL = directPlayURL(for: part, serverID: serverID),
              let downloads = connection.provider?.downloads else {
            return nil
        }
        return downloads.originalFileRequest(for: part, directPlayURL: sourceURL, credential: connection.token)
    }

    /// One external text subtitle saved next to a download.
    func offlineSidecar(for stream: MediaStream, serverID: String) -> SidecarDownload? {
        guard let url = externalSubtitleURL(for: stream, serverID: serverID),
              let downloads = pool.connection(for: serverID)?.provider?.downloads else {
            return nil
        }
        return SidecarDownload(request: URLRequest(url: url)) { request in
            try await downloads.fetchSidecar(request)
        }
    }

    /// The payload the offline cache stores for `key`, from the server's
    /// provider (Plex: the same healing server read every other request takes).
    func metadataSnapshot(_ key: MetadataSnapshotKey, serverID: String) async throws -> Data {
        try await serverProvider(for: serverID).downloads.metadataSnapshot(key)
    }

    // MARK: - Converted downloads

    /// `clientIdentifier` must be unique to this durable download request; see
    /// `DownloadProviding.conversionHeaders`.
    func captureConversionContext(
        serverID: String,
        profileID: String,
        clientIdentifier: String
    ) throws -> DownloadConversionContext {
        guard !profileID.isEmpty, activeProfileID == profileID else {
            throw DownloadPreparationError.wrongProfile
        }
        guard !clientIdentifier.isEmpty, let connection = pool.connection(for: serverID),
              let downloads = connection.provider?.downloads else {
            throw MediaServiceError.noServerConnected
        }
        return DownloadConversionContext(
            profileID: profileID,
            connection: connection,
            headers: downloads.conversionHeaders(clientIdentifier: clientIdentifier, credential: connection.token)
        )
    }

    /// Server-assigned. Idempotent for the context's client identifier and
    /// user. Persist the result before adding.
    func createConversionQueue(context: DownloadConversionContext) async throws -> String {
        try await conversionProvider(context).createConversionQueue(via: conversionTransport(context))
    }

    func addConversionJob(
        context: DownloadConversionContext,
        queueID: String,
        itemID: String,
        mediaIndex: Int,
        quality: DownloadQuality
    ) async throws -> String {
        try await conversionProvider(context).addConversionJob(
            queueID: queueID, itemID: itemID, mediaIndex: mediaIndex, quality: quality,
            via: conversionTransport(context)
        )
    }

    func conversionJobs(context: DownloadConversionContext, queueID: String) async throws -> [ConversionJob] {
        try await conversionProvider(context).conversionJobs(queueID: queueID, via: conversionTransport(context))
    }

    func conversionJob(
        context: DownloadConversionContext,
        queueID: String,
        jobID: String
    ) async throws -> ConversionJob {
        try await conversionProvider(context).conversionJob(queueID: queueID, jobID: jobID, via: conversionTransport(context))
    }

    func preparedConversion(
        context: DownloadConversionContext,
        queueID: String,
        jobID: String,
        sourceMedia: MediaVersion
    ) async throws -> ConvertedDownload {
        try await conversionProvider(context).preparedConversion(
            queueID: queueID, jobID: jobID, sourceMedia: sourceMedia, via: conversionTransport(context)
        )
    }

    func removeConversionJob(
        context: DownloadConversionContext,
        queueID: String,
        jobID: String
    ) async throws {
        try await conversionProvider(context).removeConversionJob(queueID: queueID, jobID: jobID, via: conversionTransport(context))
    }

    /// How the server makes a converted copy. A server without a session is
    /// asked nothing: `.serverJob`, whose first step then finds no connection.
    func downloadConversionKind(serverID: String) -> DownloadConversionKind {
        pool.connection(for: serverID)?.provider?.downloads.conversionKind ?? .serverJob
    }

    /// `.segmentedStream`: the converted copy's segment plan, on the
    /// context's server, checked against the owning profile on both sides of
    /// the await.
    func segmentedConversion(
        context: DownloadConversionContext,
        itemID: String,
        sourceMedia: MediaVersion,
        mediaIndex: Int,
        quality: DownloadQuality
    ) async throws -> ConvertedDownload {
        try validateConversionContext(context)
        let prepared = try await conversionProvider(context).segmentedConversion(
            itemID: itemID, sourceMedia: sourceMedia, mediaIndex: mediaIndex, quality: quality
        )
        try Task.checkCancellation()
        try validateConversionContext(context)
        return prepared
    }

    private func conversionProvider(_ context: DownloadConversionContext) throws -> any DownloadProviding {
        guard let downloads = context.connection.provider?.downloads else { throw MediaServiceError.noServerConnected }
        return downloads
    }

    private func conversionTransport(_ context: DownloadConversionContext) -> any DownloadConversionTransport {
        ConversionTransport(media: self, context: context)
    }

    fileprivate func validateConversionContext(_ context: DownloadConversionContext) throws {
        guard activeProfileID == context.profileID else { throw DownloadPreparationError.wrongProfile }
        guard pool.state(for: context.connection.serverID) != .disabled else {
            throw MediaServiceError.noServerConnected
        }
    }
}

/// The facade's side of a converted download's requests: the captured
/// connection and headers, the context check before and after every await,
/// and no token refresh, which could land on another Home user's token.
@MainActor
private struct ConversionTransport: DownloadConversionTransport {
    let media: MediaService
    let context: DownloadConversionContext

    func request(method: String, path: String, queryItems: [URLQueryItem]) throws -> URLRequest {
        try media.validateConversionContext(context)
        guard let url = media.buildURL(base: context.connection.baseURL.absoluteString, path: path, queryItems: queryItems) else {
            throw MediaServiceError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.allHTTPHeaderFields = context.headers
        try TransportSecurity.validate(request)
        return request
    }

    func send(method: String, path: String, queryItems: [URLQueryItem], canExpire: Bool) async throws -> Data {
        let request = try request(method: method, path: path, queryItems: queryItems)
        do {
            // This request must not refresh into another Home user's token.
            let data = try await media.executeRequest(request, retriesFreshAuthentication: false)
            try Task.checkCancellation()
            try media.validateConversionContext(context)
            return data
        } catch MediaServiceError.httpError(let status) where canExpire && [404, 410].contains(status) {
            throw DownloadPreparationError.expired
        }
    }

    func response(for request: URLRequest) async throws -> URLResponse {
        try media.validateConversionContext(context)
        let (_, response) = try await media.session.data(for: request)
        try Task.checkCancellation()
        try media.validateConversionContext(context)
        return response
    }
}
