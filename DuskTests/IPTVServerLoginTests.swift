import Foundation
import Testing
@testable import Dusk

@Suite("IPTV server login")
struct IPTVServerLoginTests {
    @Test func serverURLIsNormalized() {
        func server(_ text: String) -> String? { IPTVServerLogin.serverURL(from: text)?.absoluteString }
        #expect(server("panel.example.com:8080") == "http://panel.example.com:8080")
        #expect(server(" http://panel.example.com:8080/ ") == "http://panel.example.com:8080")
        #expect(server("HTTPS://panel.example.com/base/") == "https://panel.example.com/base")
        #expect(server("http://panel.example.com:8080/player_api.php?username=a&password=b")
            == "http://panel.example.com:8080")
        #expect(server("http://panel.example.com/get.php?username=a") == "http://panel.example.com")
        #expect(server("ftp://panel.example.com") == nil)
        #expect(server("") == nil)
        #expect(server("not a url") == nil)
    }

    @Test func endpointsEncodeCredentialsStrictly() throws {
        let server = try #require(URL(string: "http://panel.example.com:8080"))
        let playlist = try #require(IPTVServerLogin.playlistURL(server: server, username: "user one", password: "p&ss+w=rd#1"))
        #expect(playlist.absoluteString
            == "http://panel.example.com:8080/get.php?username=user%20one&password=p%26ss%2Bw%3Drd%231&type=m3u_plus&output=m3u8")
        // The parser reads the same credentials back for its live-URL rewrite.
        let credentials = try #require(XtreamURL.credentials(fromPlaylistURL: playlist))
        #expect(credentials.username == "user one")
        #expect(credentials.password == "p&ss+w=rd#1")

        let based = try #require(URL(string: "https://panel.example.com/tv"))
        #expect(IPTVServerLogin.guideURL(server: based, username: "u", password: "p")?.absoluteString
            == "https://panel.example.com/tv/xmltv.php?username=u&password=p")
        #expect(IPTVServerLogin.accountURL(server: based, username: "u", password: "p")?.absoluteString
            == "https://panel.example.com/tv/player_api.php?username=u&password=p")
    }

    @Test func loginSourceHasSameIdentityAsItsPlaylistURL() throws {
        let server = try #require(URL(string: "http://panel.example.com:8080"))
        let built = try #require(IPTVServerLogin.playlistURL(server: server, username: "alice", password: "secret"))
        let pasted = try #require(URL(string: "http://panel.example.com:8080/get.php?username=alice&password=other&type=m3u_plus&output=ts"))
        #expect(IPTVResumeKey.sourceIdentity(playlistURL: built) == IPTVResumeKey.sourceIdentity(playlistURL: pasted))
    }

    @Test func activeAccountPasses() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let json = #"{"user_info":{"username":"u","auth":1,"status":"Active","exp_date":"1900000000"},"server_info":{}}"#
        let account = try IPTVServerLogin.account(from: Data(json.utf8), now: now)
        #expect(account.status == "Active")
        #expect(account.expiresAt == Date(timeIntervalSince1970: 1_900_000_000))

        let loose = #"{"user_info":{"auth":"1","status":"Active","exp_date":null}}"#
        #expect(try IPTVServerLogin.account(from: Data(loose.utf8), now: now).expiresAt == nil)
    }

    @Test func refusedLoginsSayWhy() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func error(_ json: String) -> IPTVServerLogin.LoginError? {
            do {
                _ = try IPTVServerLogin.account(from: Data(json.utf8), now: now)
                return nil
            } catch {
                return error as? IPTVServerLogin.LoginError
            }
        }
        #expect(error(#"{"user_info":{"auth":0}}"#) == .wrongCredentials)
        #expect(error("[]") == .wrongCredentials)
        #expect(error(#"{"user_info":{"auth":1,"status":"Expired","exp_date":"1700000000"}}"#)
            == .expired(Date(timeIntervalSince1970: 1_700_000_000)))
        // An Active status past its expiry date is expired too.
        #expect(error(#"{"user_info":{"auth":1,"status":"Active","exp_date":1700000000}}"#)
            == .expired(Date(timeIntervalSince1970: 1_700_000_000)))
        #expect(error(#"{"user_info":{"auth":1,"status":"Banned"}}"#) == .disabled)
        #expect(error(#"{"user_info":{"auth":1,"status":"Disabled"}}"#) == .disabled)
        #expect(error(#"{"user_info":{"auth":1,"status":"Paused"}}"#) == .inactive)
        #expect(error("<html>Not here</html>") == .notALoginServer)
        #expect(error(#"{"status":"ok"}"#) == .notALoginServer)
    }

    @Test func loginSourceLoadsFromBuiltEndpoints() throws {
        let server = try #require(URL(string: "http://panel.example.com:8080"))
        let source = IPTVSource(name: "Panel", playlistURL: server, headerName: "X-Ignored", serverUsername: "alice")
        let endpoints = try IPTVSourceLoader.endpoints(for: source, password: "secret")
        #expect(endpoints.playlist.absoluteString
            == "http://panel.example.com:8080/get.php?username=alice&password=secret&type=m3u_plus&output=m3u8")
        #expect(endpoints.guide?.absoluteString == "http://panel.example.com:8080/xmltv.php?username=alice&password=secret")
        #expect(IPTVSourceLoader.headers(for: source, headerValue: "x").isEmpty)
        #expect(throws: IPTVServerLogin.LoginError.missingPassword) {
            try IPTVSourceLoader.endpoints(for: source, password: nil)
        }

        let playlist = IPTVSource(name: "M3U", playlistURL: try #require(URL(string: "https://a.example.com/p.m3u")))
        #expect(try IPTVSourceLoader.endpoints(for: playlist, password: nil).playlist == playlist.playlistURL)
    }

    @Test func passwordLivesInItsOwnKeychainItem() throws {
        let defaults = try #require(UserDefaults(suiteName: "dusk-iptv-login-tests-\(UUID().uuidString)"))
        let headers = Box()
        let passwords = Box()
        let store = IPTVSourceStore(
            defaults: defaults,
            secrets: .init(load: { headers.data }, save: { headers.data = $0 }, delete: { headers.data = nil }),
            passwords: .init(load: { passwords.data }, save: { passwords.data = $0 }, delete: { passwords.data = nil })
        )
        let source = IPTVSource(
            name: "Panel",
            playlistURL: try #require(URL(string: "http://panel.example.com:8080")),
            serverUsername: "alice"
        )
        store.save([source], profileID: "p")
        store.setPassword("s3cret pw", for: source.id)

        #expect(store.sources(profileID: "p") == [source])
        #expect(store.password(for: source.id) == "s3cret pw")
        #expect(headers.data == nil)
        let stored = try #require(defaults.data(forKey: "IPTVSources.p"))
        #expect(!String(decoding: stored, as: UTF8.self).contains("s3cret"))

        store.setPassword(nil, for: source.id)
        #expect(passwords.data == nil)
    }

    private final class Box: @unchecked Sendable {
        var data: Data?
    }
}
