import Foundation
import Testing
@testable import Dusk

/// J-12 (docs/jellyfin/05-plan.md): Seerr sign-in, Trakt ids, SharePlay ids and
/// the analytics `provider` property for Jellyfin, and that Plex's are what
/// they were.
@Suite("Jellyfin integrations")
struct JellyfinIntegrationsTests {
    // MARK: Seerr

    private func settings(type: Int, login: Bool = true) throws -> SeerrPublicSettings {
        let json = #"{"initialized": true, "mediaServerType": \#(type), "mediaServerLogin": \#(login)}"#
        return try JSONDecoder().decode(SeerrPublicSettings.self, from: Data(json.utf8))
    }

    @Test("Jellyfin signs in only to a Jellyfin-backed Seerr with media-server login on")
    func jellyfinSeerrAccepts() throws {
        let auth = JellyfinSeerrAuth(username: "duskcompare")
        #expect(auth.accepts(try settings(type: 2)))
        #expect(!auth.accepts(try settings(type: 2, login: false)))
        #expect(!auth.accepts(try settings(type: 1)))
        #expect(!auth.accepts(try settings(type: 3)))
        // A fresh Seerr's first Jellyfin sign-in is its setup wizard's.
        #expect(!auth.accepts(try settings(type: 4)))
        // And the reverse: Plex never signs in to a Jellyfin-backed Seerr.
        #expect(!PlexSeerrAuth(accountToken: "token").accepts(try settings(type: 2)))
    }

    @Test("Jellyfin's Seerr login is auth/jellyfin with user name and password")
    func jellyfinSeerrLogin() throws {
        let auth = JellyfinSeerrAuth(username: "duskcompare")
        #expect(auth.passwordPrompt == SeerrPasswordPrompt(username: "duskcompare"))
        #expect(auth.login() == nil)
        #expect(auth.login(password: nil) == nil)

        let login = try #require(auth.login(password: "secret"))
        #expect(login.path == "api/v1/auth/jellyfin")
        let body = try #require(JSONSerialization.jsonObject(with: login.body) as? [String: String])
        #expect(body == ["username": "duskcompare", "password": "secret"])

        // A user without a password signs in with an empty one.
        #expect(auth.login(password: "") != nil)
        // Signed out: nothing to sign in as.
        #expect(JellyfinSeerrAuth(username: nil).passwordPrompt == nil)
        #expect(JellyfinSeerrAuth(username: nil).login(password: "secret") == nil)
    }

    @Test("Plex's Seerr sign-in takes no password and ignores one")
    func plexSeerrUnchanged() {
        let auth = PlexSeerrAuth(accountToken: "token")
        #expect(auth.passwordPrompt == nil)
        #expect(auth.login(password: "ignored") == auth.login())
        #expect(auth.login()?.path == "api/v1/auth/plex")
    }

    @Test("a Plex Seerr session encodes without a password key; a Jellyfin one keeps it")
    func storedSessionPassword() throws {
        let plex = SeerrStoredSession(baseURL: "https://seerr.example.com", profileID: "p", serverID: "s", cookies: ["connect.sid": "x"])
        let plexJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(plex)) as? [String: Any])
        #expect(Set(plexJSON.keys) == ["baseURL", "profileID", "serverID", "cookies"])

        var jellyfin = plex
        jellyfin.password = "secret"
        let decoded = try JSONDecoder().decode(SeerrStoredSession.self, from: JSONEncoder().encode(jellyfin))
        #expect(decoded.password == "secret")
        #expect(decoded != plex)
    }

    @Test("the Seerr Jellyfin password is a credential: host required, same-host redirects only")
    func seerrPasswordTransport() throws {
        let body = try #require(JellyfinSeerrAuth(username: "u").login(password: "p")).body
        var request = URLRequest(url: try #require(URL(string: "http://192.168.1.10:5055/api/v1/auth/jellyfin")))
        request.httpMethod = "POST"
        request.httpBody = body
        #expect(JellyfinCredentialPolicy.shared.carriesCredential(request))
        #expect(throws: Never.self) { try TransportSecurity.validate(request) }

        var hostless = request
        hostless.url = URL(string: "file:///api/v1/auth/jellyfin")
        #expect(throws: URLError.self) { try TransportSecurity.validate(hostless) }

        var redirect = request
        redirect.url = URL(string: "http://elsewhere.example.com/api/v1/auth/jellyfin")
        #expect(!TransportSecurity.allowsRedirect(redirect, original: request))
    }

    @Test("Seerr error copy names the account; Plex's reads as it always did")
    func seerrErrorCopy() {
        #expect(SeerrServiceError.notConnected(account: "Plex").localizedDescription == "Connect this Plex user to Seerr in Settings.")
        #expect(SeerrServiceError.serverMismatch(account: "Plex").localizedDescription == "This Seerr connection belongs to a different Plex server.")
        #expect(SeerrServiceError.mediaServerLoginUnavailable(account: "Plex").localizedDescription == "This Seerr server is not configured to accept Plex sign-in.")
        #expect(SeerrServiceError.unauthorized(account: "Plex").localizedDescription == "Seerr refused this Plex account.")
        #expect(SeerrServiceError.mediaServerLoginUnavailable(account: "Jellyfin").localizedDescription == "This Seerr server is not configured to accept Jellyfin sign-in.")
        #expect(SeerrServiceError.mapLogin(.serverError("Jellyfin login is disabled"), account: "Jellyfin") == .mediaServerLoginUnavailable(account: "Jellyfin"))
        #expect(SeerrServiceError.mapLogin(.authenticationRequired("INVALID_CREDENTIALS"), account: "Jellyfin") == .unauthorized(account: "Jellyfin"))
    }

    // MARK: Trakt

    @Test("a finished Jellyfin film and episode map to Trakt ids from ProviderIds")
    func traktFromJellyfin() throws {
        let film = JellyfinItemMapper.mapDetails(
            try JellyfinFixtures.decode(JellyfinItemDTO.self, "item-knives-out"),
            serverID: "feedfacefeedfacefeedfacefeedface"
        )
        #expect(film.guid == nil)
        let movie = try #require(TraktHistoryMapper.entry(
            type: film.type, guid: film.guid, externalIDs: film.externalIDs, watchedAt: .now, profileID: "jellyfin-a-b"
        ))
        #expect(movie.kind == .movie)
        #expect(movie.ids == TraktIDs(imdb: "tt8946378", tmdb: 546554))

        let episode = JellyfinItemMapper.mapDetails(
            try JellyfinFixtures.decode(JellyfinItemDTO.self, "item-the-office-s01e01"),
            serverID: "feedfacefeedfacefeedfacefeedface"
        )
        let entry = try #require(TraktHistoryMapper.entry(
            type: episode.type, guid: episode.guid, externalIDs: episode.externalIDs, watchedAt: .now, profileID: "jellyfin-a-b"
        ))
        #expect(entry.kind == .episode)
        #expect(entry.ids == TraktIDs(imdb: "tt0664521", tmdb: 170135, tvdb: 110413))
    }

    // MARK: SharePlay

    @MainActor
    @Test("SharePlay item ids: plex:// for Plex servers, dusk:// for Jellyfin")
    func sharePlayItemIdentifier() {
        let media = MediaService(serverRegistry: ServerRegistry(records: [
            "jf-server": ServerRecord(kind: .jellyfin, accountID: nil, name: nil),
        ]))
        let plex = DuskWatchTogetherActivity(serverIdentifier: "plex-server", itemID: "123", title: "T", subtitle: nil)
        let jellyfin = DuskWatchTogetherActivity(serverIdentifier: "jf-server", itemID: "abc", title: "T", subtitle: nil)
        #expect(media.sharePlayItemIdentifier(for: plex) == "plex://plex-server/metadata/123")
        #expect(plex.playbackItemIdentifier == "plex://plex-server/metadata/123")
        #expect(media.sharePlayItemIdentifier(for: jellyfin) == "dusk://jf-server/abc")
    }

    // MARK: Analytics

    @Test("the provider property is a closed vocabulary")
    func analyticsProvider() {
        #expect(AnalyticsProvider(kinds: []) == nil)
        #expect(AnalyticsProvider(kinds: [.plex]) == .plex)
        #expect(AnalyticsProvider(kinds: [.jellyfin]) == .jellyfin)
        #expect(AnalyticsProvider(kinds: [.plex, .jellyfin]) == .both)
    }

    @MainActor
    @Test("a playing server's provider comes from its kind")
    func analyticsServerProvider() {
        let media = MediaService(serverRegistry: ServerRegistry(records: [
            "jf-server": ServerRecord(kind: .jellyfin, accountID: nil, name: nil),
        ]))
        #expect(media.analyticsProvider(serverID: "jf-server") == .jellyfin)
        #expect(media.analyticsProvider(serverID: "plex-server") == .plex)
        #expect(media.analyticsProvider(serverID: nil) == nil)
    }

    @Test("error reports carry provider and the Jellyfin server version")
    func errorReportProvider() {
        var report = AnalyticsErrorReport(.transcodeFailed, reason: .playbackInfo)
        report.provider = .jellyfin
        report.serverVersion = AnalyticsErrorSanitizer.serverVersion("10.11.2")
        guard case .string(let provider)? = report.properties["provider"],
              case .string(let version)? = report.properties["server_version"],
              case .string(let reason)? = report.properties["reason"] else {
            Issue.record("missing properties")
            return
        }
        #expect(provider == "jellyfin")
        #expect(version == "10.11.2")
        #expect(reason == "playback_info")
        #expect(AnalyticsErrorReport(.signInFailed).properties["provider"] == nil)
        #expect(AnalyticsErrorReason.jellyfinSignIn.rawValue == "jf_signin")
        #expect(AnalyticsErrorReason.jellyfinQuickConnect.rawValue == "jf_quick_connect")
    }
}
