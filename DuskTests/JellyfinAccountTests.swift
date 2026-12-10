import Foundation
import Testing
@testable import Dusk

/// J-01, EA-02J: the Jellyfin account layer. Address normalisation, the
/// stored accounts (one per server, `JellyfinAccounts.v2`) and the drop of
/// the 2.0 keys, permissions from `Policy`, the pool's probe, the sign-in
/// flow's address race, profiles and Switch User, a refused token, and
/// Jellyfin accounts as peers on the facade. Every request goes to a stub;
/// nothing reaches a server.
@Suite("Jellyfin accounts", .serialized)
@MainActor
struct JellyfinAccountTests {
    nonisolated private static let serverID = "99d23e4060434e129f9ae072bf97d30d"
    nonisolated private static let userID = "1b0f0a8a3c3b4f7e9a6f1e2d3c4b5a69"

    // MARK: Address

    @Test func bareHostTriesHTTPSThenTheDefaultPorts() {
        #expect(JellyfinAddress.candidates(for: "jellyfin.example.com").map(\.absoluteString) == [
            "https://jellyfin.example.com",
            "http://jellyfin.example.com:8096",
            "https://jellyfin.example.com:8920",
            "http://jellyfin.example.com",
        ])
    }

    @Test func typedSchemeIsTakenAsItIs() {
        #expect(JellyfinAddress.candidates(for: " http://jellyfin-demo ").map(\.absoluteString) == ["http://jellyfin-demo"])
        #expect(JellyfinAddress.candidates(for: "HTTPS://media.example.com:8443/").map(\.absoluteString)
            == ["https://media.example.com:8443"])
    }

    @Test func hostWithPortTriesHTTPSThenHTTPOnThatPort() {
        #expect(JellyfinAddress.candidates(for: "192.168.1.20:8096").map(\.absoluteString) == [
            "https://192.168.1.20:8096",
            "http://192.168.1.20:8096",
        ])
    }

    @Test func reverseProxyPathIsKeptAndWebPageIsDropped() {
        #expect(JellyfinAddress.candidates(for: "https://example.com/jellyfin/").map(\.absoluteString)
            == ["https://example.com/jellyfin"])
        #expect(JellyfinAddress.candidates(for: "https://example.com/jellyfin/web/index.html").map(\.absoluteString)
            == ["https://example.com/jellyfin"])
        #expect(JellyfinAddress.candidates(for: "https://example.com/webmedia").map(\.absoluteString)
            == ["https://example.com/webmedia"])
    }

    @Test func nonsenseGivesNoCandidates() {
        #expect(JellyfinAddress.candidates(for: "").isEmpty)
        #expect(JellyfinAddress.candidates(for: "two words").isEmpty)
        #expect(JellyfinAddress.candidates(for: "ftp://example.com").isEmpty)
        #expect(JellyfinAddress.candidates(for: "https://user:pw@example.com").isEmpty)
    }

    @Test func localAddressIsKeptOnlyWhenItIsAnotherEndpoint() throws {
        let base = try #require(URL(string: "http://jellyfin-demo"))
        #expect(JellyfinAddress.localAddress("http://172.19.0.31:8096", distinctFrom: base)?.absoluteString
            == "http://172.19.0.31:8096")
        #expect(JellyfinAddress.localAddress("http://jellyfin-demo:80", distinctFrom: base) == nil)
        #expect(JellyfinAddress.localAddress("", distinctFrom: base) == nil)
        #expect(JellyfinAddress.localAddress(nil, distinctFrom: base) == nil)
    }

    // MARK: Records and permissions

    @Test func accountIDIsTheStorageScopeWithNormalisedIDs() {
        #expect(JellyfinAccountRecord.accountID(serverID: "99D23E40-6043-4E12-9F9A-E072BF97D30D", userID: Self.userID)
            == "jellyfin-\(Self.serverID)-\(Self.userID)")
    }

    @Test func persistedNamesAreFixed() {
        #expect(JellyfinAccountStore.defaultsKey == "JellyfinAccounts.v2")
        #expect(JellyfinAccountStore.tokenKey(recordID: "jellyfin-a-b") == "JellyfinAccessToken.v2.jellyfin-a-b")
        #expect(JellyfinAccountProvider.accountID(serverID: Self.serverID) == "jellyfin-\(Self.serverID)")
        #expect(JellyfinAccountProvider.accountID(serverID: Self.serverID)
            == AccountRosterEntry.mintID(kind: .jellyfin, identity: Self.serverID, taken: []))
        #expect(JellyfinAccountProvider.serverID(accountID: "jellyfin-\(Self.serverID)") == Self.serverID)
        #expect(JellyfinAccountProvider.serverID(accountID: "plex") == nil)
        // The 2.0 names, only ever read to drop them.
        #expect(JellyfinAccountStore.Legacy.accountsKey == "JellyfinAccounts")
        #expect(JellyfinAccountStore.Legacy.activeAccountKey == "JellyfinActiveAccountID")
        #expect(JellyfinAccountStore.Legacy.linkedAccountsKey == "JellyfinLinkedAccounts")
        #expect(JellyfinAccountStore.Legacy.tokenKey(accountID: "jellyfin-a-b") == "JellyfinAccessToken.jellyfin-a-b")
        #expect(JellyfinAccountStore.Legacy.linkedTokenKey(accountID: "jellyfin-a-b") == "JellyfinLinkedAccessToken.jellyfin-a-b")
    }

    @Test func accountsRoundTripThroughTheStoreOneEntryPerServer() throws {
        try Self.withStorage { storage in
            let defaults = storage.defaults
            #expect(JellyfinAccountStore.loadServers(defaults: defaults).isEmpty)
            let a = Self.record()
            let b = Self.record(server: Self.otherServerID, user: Self.otherUserID, device: "device-b")
            JellyfinAccountStore.save(JellyfinStoredServer(serverID: a.serverID, users: [a], activeUserID: a.userID), defaults: defaults)
            JellyfinAccountStore.save(JellyfinStoredServer(serverID: b.serverID, users: [b], activeUserID: b.userID), defaults: defaults)
            #expect(JellyfinAccountStore.loadServers(defaults: defaults).map(\.serverID) == [a.serverID, b.serverID])

            // Replacing one entry keeps the other and the order.
            var renamed = a
            renamed.userName = "renamed"
            JellyfinAccountStore.save(JellyfinStoredServer(serverID: a.serverID, users: [renamed], activeUserID: nil), defaults: defaults)
            #expect(JellyfinAccountStore.loadServers(defaults: defaults).map(\.serverID) == [a.serverID, b.serverID])
            #expect(JellyfinAccountStore.server(a.serverID, defaults: defaults)?.users.first?.userName == "renamed")
            #expect(JellyfinAccountStore.server(b.serverID, defaults: defaults)?.activeUserID == b.userID)

            JellyfinAccountStore.remove(serverID: a.serverID, defaults: defaults)
            #expect(JellyfinAccountStore.loadServers(defaults: defaults).map(\.serverID) == [b.serverID])
            JellyfinAccountStore.remove(serverID: b.serverID, defaults: defaults)
            #expect(defaults.object(forKey: JellyfinAccountStore.defaultsKey) == nil)

            // Unreadable data reads as none; an unreadable entry is skipped.
            defaults.set(Data("garbage".utf8), forKey: JellyfinAccountStore.defaultsKey)
            #expect(JellyfinAccountStore.loadServers(defaults: defaults).isEmpty)
            let good = try JSONEncoder().encode(JellyfinStoredServer(serverID: b.serverID, users: [b], activeUserID: nil))
            let mixed = "[{\"serverID\":1}," + String(decoding: good, as: UTF8.self) + "]"
            defaults.set(Data(mixed.utf8), forKey: JellyfinAccountStore.defaultsKey)
            #expect(JellyfinAccountStore.loadServers(defaults: defaults).map(\.serverID) == [b.serverID])
        }
    }

    /// `JellyfinAccounts.v2` as stored: frozen once released.
    @Test func theStoredShapeIsFrozen() throws {
        try Self.withStorage { storage in
            let record = Self.record()
            JellyfinAccountStore.save(
                JellyfinStoredServer(serverID: record.serverID, users: [record], activeUserID: record.userID),
                defaults: storage.defaults
            )
            let data = try #require(storage.defaults.data(forKey: "JellyfinAccounts.v2"))
            let json = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            #expect(json.count == 1)
            let entry = try #require(json.first)
            #expect(Set(entry.keys) == ["serverID", "users", "activeUserID"])
            #expect(entry["serverID"] as? String == Self.serverID)
            #expect(entry["activeUserID"] as? String == Self.userID)
            let user = try #require((entry["users"] as? [[String: Any]])?.first)
            #expect(Set(user.keys) == [
                "serverID", "serverName", "serverVersion", "userID", "userName", "baseURL",
                "localAddress", "deviceID", "policy", "hasPrimaryImage",
            ])
            #expect(user["deviceID"] as? String == "device-a")

            // What a released build wrote still reads.
            let written = #"[{"activeUserID":"\#(Self.userID)","serverID":"\#(Self.serverID)","users":[{"baseURL":"http:\/\/jellyfin-demo","deviceID":"device-a","hasPrimaryImage":false,"localAddress":"http:\/\/172.19.0.31:8096","policy":{"enableCollectionManagement":false,"enableContentDownloading":true,"enableLiveTvAccess":true,"enableMediaPlayback":true,"enableSubtitleManagement":false,"enableUserPreferenceAccess":true,"isAdministrator":false},"serverID":"\#(Self.serverID)","serverName":"Demo","serverVersion":"12.4.0","userID":"\#(Self.userID)","userName":"duskcompare"}]}]"#
            storage.defaults.set(Data(written.utf8), forKey: "JellyfinAccounts.v2")
            #expect(JellyfinAccountStore.loadServers(defaults: storage.defaults)
                == [JellyfinStoredServer(serverID: record.serverID, users: [record], activeUserID: record.userID)])
        }
    }

    @Test func policyMapsOntoPermissions() throws {
        let noDownloads = try Self.policy(#"{"IsAdministrator":false,"EnableContentDownloading":false,"EnableSubtitleManagement":false,"EnableMediaPlayback":true,"EnableUserPreferenceAccess":true}"#)
        #expect(noDownloads.permissions == ServerPermissions(
            canManageHomeRows: true, canInstallSubtitles: false, canDownload: false,
            canPlay: true, canEditPlaylists: true, ownerLabel: nil
        ))

        let admin = try Self.policy(#"{"IsAdministrator":true,"EnableContentDownloading":true,"EnableSubtitleManagement":false,"EnableUserPreferenceAccess":false}"#)
        #expect(admin.permissions.canInstallSubtitles)
        #expect(!admin.permissions.canManageHomeRows)

        // A user without a policy in the answer gets the server defaults.
        #expect(JellyfinPolicySnapshot(nil) == .serverDefaults)
        #expect(JellyfinPolicySnapshot.serverDefaults.permissions.canDownload)
    }

    @Test func poolServerCarriesBothEndpointsAndTheToken() {
        let server = JellyfinAccountProvider.accountServer(for: Self.record(), token: "token-1")
        #expect(server.clientIdentifier == Self.serverID)
        #expect(server.usableAccessToken == "token-1")
        #expect(server.sourceTitle == nil)
        #expect(server.connections.map(\.uri) == ["http://jellyfin-demo", "http://172.19.0.31:8096"])
        #expect(server.connections.map(\.local) == [false, true])
        let candidates = ServerPool.connectionCandidates(for: server).map(\.baseURL.absoluteString)
        #expect(candidates.contains("http://jellyfin-demo"))
        #expect(candidates.contains("http://172.19.0.31:8096"))
    }

    // MARK: Probe

    @Test func probeIsIdentityGatedAndChecksTheToken() async throws {
        let base = try #require(URL(string: "http://jellyfin.probe"))
        let identity = JellyfinClientIdentity(device: "Test", deviceID: "d1", version: "2.0")
        let credentials = JellyfinCredentials(accessToken: "t", userID: Self.userID)

        let reachable = await JellyfinAccountProvider.probe(
            base, serverID: Self.serverID, identity: identity, credentials: credentials,
            transport: JellyfinRoutingTransport(routes: [
                "/System/Info/Public": (200, Self.publicInfo(id: Self.serverID)),
                "/Users/Me": (200, Self.user(id: Self.userID)),
            ])
        )
        #expect(reachable.isReachable)

        let other = await JellyfinAccountProvider.probe(
            base, serverID: Self.serverID, identity: identity, credentials: credentials,
            transport: JellyfinRoutingTransport(routes: [
                "/System/Info/Public": (200, Self.publicInfo(id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")),
            ])
        )
        #expect(other == .wrongServer("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))

        let revoked = await JellyfinAccountProvider.probe(
            base, serverID: Self.serverID, identity: identity, credentials: credentials,
            transport: JellyfinRoutingTransport(routes: [
                "/System/Info/Public": (200, Self.publicInfo(id: Self.serverID)),
                "/Users/Me": (401, ""),
            ])
        )
        #expect(revoked == .unauthorized)
    }

    // MARK: Sign-in flow

    @Test func addressRaceTakesTheMostPreferredJellyfinAnswer() async throws {
        let host = "race-\(UUID().uuidString.prefix(8).lowercased()).test"
        // https://host does not answer; http://host:8096 is Jellyfin.
        JellyfinStubURLProtocol.register(host: host) { request in
            guard request.url?.scheme == "http", request.url?.port == 8096 else { return nil }
            switch request.url?.path {
            case "/System/Info/Public": return (200, Self.publicInfo(id: Self.serverID))
            case "/QuickConnect/Enabled": return (200, "true")
            default: return (404, "")
            }
        }
        defer { JellyfinStubURLProtocol.unregister(host: host) }
        let account = JellyfinAccountProvider(sessions: JellyfinSessions(urlProtocolClasses: [JellyfinStubURLProtocol.self]))
        let flow = JellyfinSignInFlow(account: account)

        let server = try await flow.connect(to: host)
        #expect(server.baseURL.absoluteString == "http://\(host):8096")
        #expect(server.quickConnectEnabled)
        #expect(server.info.id == Self.serverID)
        #expect(!server.deviceID.isEmpty)
    }

    @Test func addressThatIsNotJellyfinSaysSo() async throws {
        let host = "plex-\(UUID().uuidString.prefix(8).lowercased()).test"
        JellyfinStubURLProtocol.register(host: host) { request in
            request.url?.scheme == "https" && request.url?.port == nil ? (200, #"{"Id":"x","ProductName":"Emby Server"}"#) : nil
        }
        defer { JellyfinStubURLProtocol.unregister(host: host) }
        let account = JellyfinAccountProvider(sessions: JellyfinSessions(urlProtocolClasses: [JellyfinStubURLProtocol.self]))

        await #expect(throws: JellyfinSignInFlow.Failure.notJellyfin) {
            _ = try await JellyfinSignInFlow(account: account).connect(to: host)
        }
        await #expect(throws: JellyfinSignInFlow.Failure.invalidAddress) {
            _ = try await JellyfinSignInFlow(account: account).connect(to: "  ")
        }
    }

    @Test func wrongPasswordIsTheSignInError() async throws {
        let host = "auth-\(UUID().uuidString.prefix(8).lowercased()).test"
        JellyfinStubURLProtocol.register(host: host) { request in
            switch request.url?.path {
            case "/System/Info/Public": return (200, Self.publicInfo(id: Self.serverID))
            case "/QuickConnect/Enabled": return (200, "false")
            case "/Users/AuthenticateByName": return (401, "")
            default: return (404, "")
            }
        }
        defer { JellyfinStubURLProtocol.unregister(host: host) }
        let account = JellyfinAccountProvider(sessions: JellyfinSessions(urlProtocolClasses: [JellyfinStubURLProtocol.self]))
        let flow = JellyfinSignInFlow(account: account)
        let server = try await flow.connect(to: "http://\(host)")

        await #expect(throws: JellyfinSignInFlow.Failure.wrongCredentials) {
            _ = try await flow.signIn(to: server, username: "duskcompare", password: "wrong")
        }
    }

    @Test func passwordSignInBuildsTheRecordWithItsOwnDeviceID() async throws {
        let host = "ok-\(UUID().uuidString.prefix(8).lowercased()).test"
        let auth = #"{"AccessToken":"tok-1","ServerId":"\#(Self.serverID)","User":{"Id":"\#(Self.userID)","Name":"duskcompare","Policy":{"IsAdministrator":false,"EnableContentDownloading":false}}}"#
        JellyfinStubURLProtocol.register(host: host) { request in
            switch request.url?.path {
            case "/System/Info/Public": return (200, Self.publicInfo(id: Self.serverID))
            case "/QuickConnect/Enabled": return (200, "true")
            case "/Users/AuthenticateByName": return (200, auth)
            case "/Sessions/Capabilities/Full": return (204, "")
            default: return (404, "")
            }
        }
        defer { JellyfinStubURLProtocol.unregister(host: host) }
        let account = JellyfinAccountProvider(sessions: JellyfinSessions(urlProtocolClasses: [JellyfinStubURLProtocol.self]))
        let flow = JellyfinSignInFlow(account: account)
        let server = try await flow.connect(to: "http://\(host)")
        let result = try await flow.signIn(to: server, username: "duskcompare", password: "pw")

        #expect(result.accessToken == "tok-1")
        #expect(result.record.id == "jellyfin-\(Self.serverID)-\(Self.userID)")
        #expect(result.record.deviceID == server.deviceID)
        #expect(result.record.localAddress?.absoluteString == "http://172.19.0.31:8096")
        #expect(!result.record.policy.permissions.canDownload)
        let stored = flow.storedAccount(for: result)
        #expect(stored.kind == .jellyfin)
        #expect(stored.deviceID == server.deviceID)

        // A second attempt never reuses the first one's device id (one token per id).
        let again = try await flow.connect(to: "http://\(host)")
        #expect(again.deviceID != server.deviceID)
    }

    // MARK: Profiles

    @Test func profilesAreSavedUsersThenUnsavedLoginScreenUsers() {
        let account = JellyfinAccountProvider(sessions: JellyfinSessions(urlProtocolClasses: [JellyfinStubURLProtocol.self]))
        let active = Self.record()
        account.state.records = [active]
        account.state.tokens = [active.id: "t"]
        account.state.activeAccountID = active.id
        account.state.publicUsers = [
            JellyfinPublicUser(id: Self.userID, name: "duskcompare", hasPassword: true, hasPrimaryImage: false),
            JellyfinPublicUser(id: "406e80605b154eb38d29e34a87ffc2ce", name: "Dusk Family", hasPassword: true, hasPrimaryImage: false),
        ]

        let profiles = JellyfinProfiles(account: account)
        #expect(profiles.all.map(\.displayName) == ["duskcompare", "Dusk Family"])
        #expect(profiles.all.map(\.isProtected) == [false, true])
        #expect(profiles.canSwitch)
        #expect(profiles.current?.id == active.id)
        #expect(account.activeProfileID == active.id)
        #expect(account.profileSecret == .password)

        account.state.publicUsers = []
        #expect(!profiles.canSwitch)
    }

    @Test func registryFindsTheProviderThroughTheAccountThatHoldsTheServer() throws {
        try Self.withStorage { storage in
            let factory = Self.factory(storage)
            let registry = ProviderRegistry([factory])
            #expect(registry.kind(for: Self.serverID, registry: ServerRegistry()) == .plex)

            factory.directory.store(Self.result())
            #expect(registry.kind(for: Self.serverID, registry: ServerRegistry()) == .jellyfin)
            // Anything else, and every id persisted before Jellyfin, stays Plex.
            #expect(registry.kind(for: "a3d5f7e9b1c2d4e6f8a0b2c4d6e8f0a1b3c5d7e9", registry: ServerRegistry()) == .plex)
            #expect(registry.kind(for: nil, registry: ServerRegistry()) == .plex)
        }
    }

    // MARK: Accounts as peers

    /// Two servers restore as two accounts, each on its own user, token and
    /// `DeviceId` (docs/accounts/equal-accounts-plan.md, EA-02J).
    @Test func twoServersRestoreAsTwoAccounts() throws {
        try Self.withStorage { storage in
            let a = Self.result()
            let b = Self.result(server: Self.otherServerID, user: Self.otherUserID, device: "device-b", token: "tok-b")
            let first = Self.factory(storage)
            let storedA = first.storeAccount(a.signInResult, id: JellyfinAccountProvider.accountID(serverID: Self.serverID))
            let storedB = first.storeAccount(b.signInResult, id: JellyfinAccountProvider.accountID(serverID: Self.otherServerID))
            #expect(storedA !== storedB)

            // The next launch.
            let factory = Self.factory(storage)
            #expect(factory.legacyRosterEntries().isEmpty)
            let entryA = AccountRosterEntry(id: "jellyfin-\(Self.serverID)", kind: .jellyfin, identity: Self.serverID)
            let entryB = AccountRosterEntry(id: "jellyfin-\(Self.otherServerID)", kind: .jellyfin, identity: Self.otherServerID)
            let accountA = try #require(factory.restoreAccount(entryA) as? JellyfinAccountProvider)
            let accountB = try #require(factory.restoreAccount(entryB) as? JellyfinAccountProvider)
            #expect(factory.restoreAccount(entryA) === accountA)
            #expect(accountA.account.id == entryA.id)
            #expect(accountB.account.id == entryB.id)

            #expect(accountA.state.activeRecord == a.record)
            #expect(accountB.state.activeRecord == b.record)
            #expect(accountA.token(for: a.record) == "tok")
            #expect(accountB.token(for: b.record) == "tok-b")
            #expect(accountA.state.activeRecord?.deviceID == "device-a")
            #expect(accountB.state.activeRecord?.deviceID == "device-b")
            #expect(accountA.session.accountIdentity == Self.serverID)
            #expect(accountB.session.activeUserID == Self.otherUserID)
            #expect(accountA.session.derivedScopeID == a.record.id)
            #expect(accountB.session.derivedScopeID == b.record.id)
            #expect(accountA.session.state == .ready)
            #expect(accountA.session.storedServers().map(\.clientIdentifier) == [Self.serverID])
            #expect(accountB.session.storedServers().map(\.usableAccessToken) == ["tok-b"])

            // Each server's requests go out as its own account's user.
            #expect(factory.ownsServer(Self.serverID) && factory.ownsServer(Self.otherServerID))
            let provider = try #require(factory.makeServerProvider(Self.seed(Self.otherServerID)) as? JellyfinServerProvider)
            #expect(provider.account === accountB)
            #expect(factory.connectionProbe(serverID: Self.otherServerID, credential: "tok-b") != nil)
            #expect(factory.connectionProbe(serverID: "0123456789abcdef0123456789abcdef", credential: "x") == nil)

            // Removing one account leaves the other.
            #expect(accountA.userSession.isSignedIn)
            accountA.session.signOut()
            #expect(!accountA.userSession.isSignedIn)
            #expect(accountB.userSession.isSignedIn)
            #expect(JellyfinAccountStore.loadServers(defaults: storage.defaults).map(\.serverID) == [Self.otherServerID])
            #expect(storage.secrets.string(key: JellyfinAccountStore.tokenKey(recordID: a.record.id)) == nil)
            #expect(storage.secrets.string(key: JellyfinAccountStore.tokenKey(recordID: b.record.id)) == "tok-b")
            #expect(Self.factory(storage).restoreAccount(entryA) == nil)
            #expect(Self.factory(storage).restoreAccount(entryB) != nil)
        }
    }

    /// Switch User lists the saved users of the account's own server; the
    /// switch is stored and the next launch opens on that user.
    @Test func switchUserStaysOnTheAccountsServer() async throws {
        try await Self.withStorage { storage in
            let factory = Self.factory(storage)
            let first = Self.result()
            let second = Self.result(user: Self.otherUserID, device: "device-a2", token: "tok-2", name: "family")
            let other = Self.result(server: Self.otherServerID, user: Self.otherUserID, device: "device-b", token: "tok-b")
            factory.directory.store(first)
            let account = factory.directory.store(second)
            factory.directory.store(other)

            #expect(account.state.activeRecord == second.record)
            #expect(account.session.profiles.map(\.id) == [first.record.id, second.record.id])
            #expect(account.session.canSwitchProfiles)
            let target = try #require(account.session.profiles.first { $0.id == first.record.id })
            try await account.session.switchProfile(target, secret: nil, remember: true)
            #expect(account.session.derivedScopeID == first.record.id)
            #expect(JellyfinAccountStore.server(Self.serverID, defaults: storage.defaults)?.activeUserID == first.record.userID)

            let relaunched = try #require(Self.factory(storage).directory.account(forServer: Self.serverID))
            #expect(relaunched.session.derivedScopeID == first.record.id)
            // The other server's account has its one user only.
            let otherAccount = try #require(Self.factory(storage).directory.account(forServer: Self.otherServerID))
            #expect(otherAccount.session.profiles.map(\.id) == [other.record.id])
            #expect(!otherAccount.session.canSwitchProfiles)
        }
    }

    /// A refused token leaves the account in place on its cached user, which
    /// keeps the scope; signing in again restores it (plan §4.3).
    @Test func revokedTokenNeedsSignInAndKeepsTheUser() async throws {
        let host = "revoked-\(UUID().uuidString.prefix(8).lowercased()).test"
        JellyfinStubURLProtocol.register(host: host) { request in
            request.url?.path == "/Users/Me" ? (401, "") : (404, "")
        }
        defer { JellyfinStubURLProtocol.unregister(host: host) }
        try await Self.withStorage { storage in
            let factory = Self.factory(storage, stubbed: true)
            let revoked = Self.result(baseURL: "http://\(host)")
            let saved = Self.result(user: Self.otherUserID, device: "device-a2", token: "tok-2", name: "family", baseURL: "http://\(host)")
            factory.directory.store(saved)
            let account = factory.directory.store(revoked)

            await #expect(throws: MediaServiceError.unauthorized) {
                try await account.session.refreshActiveUser()
            }
            #expect(account.session.state == .needsSignIn)
            #expect(account.userSession.isSignedIn)
            #expect(account.session.derivedScopeID == revoked.record.id)
            #expect(account.session.accountIdentity == Self.serverID)
            #expect(account.session.activeUserID == Self.userID)
            #expect(!account.session.canSwitchProfiles)
            #expect(!account.session.hasActiveCredential)
            #expect(account.session.storedServers().map(\.accessToken) == [nil])
            #expect(account.client(for: revoked.record) == nil)
            // Nothing was removed.
            #expect(JellyfinAccountStore.server(Self.serverID, defaults: storage.defaults)?.users.count == 2)
            #expect(storage.secrets.string(key: JellyfinAccountStore.tokenKey(recordID: revoked.record.id)) == "tok")

            // Sign In Again: the same account takes the new session.
            let again = Self.result(device: "device-a3", token: "tok-new", baseURL: "http://\(host)")
            let stored = factory.storeAccount(again.signInResult, id: account.account.id)
            #expect(stored === account)
            #expect(account.session.state == .ready)
            #expect(account.session.canSwitchProfiles)
            #expect(account.session.storedServers().map(\.accessToken) == ["tok-new"])
        }
    }

    /// A container a 2.0 build wrote (Jellyfin first, or linked Jellyfin
    /// next to Plex) starts signed out of Jellyfin, with the old keys gone
    /// and nothing else touched. A 1.9 container is not written to.
    @Test func earlierBuildsJellyfinKeysAreDroppedAtLaunch() throws {
        try Self.withStorage { storage in
            let defaults = storage.defaults
            let saved = Self.record()
            let linked = Self.record(server: Self.otherServerID, user: Self.otherUserID, device: "device-b")
            defaults.set(try JSONEncoder().encode([saved]), forKey: "JellyfinAccounts")
            defaults.set(saved.id, forKey: "JellyfinActiveAccountID")
            defaults.set(try JSONEncoder().encode([linked]), forKey: "JellyfinLinkedAccounts")
            defaults.set(["x"], forKey: "LinkedAccounts.scope")
            defaults.set("keep", forKey: "PlexServerID")
            storage.secrets.save(key: "JellyfinAccessToken.\(saved.id)", data: Data("old".utf8))
            storage.secrets.save(key: "JellyfinLinkedAccessToken.\(linked.id)", data: Data("old-linked".utf8))
            storage.secrets.save(key: "PlexAuthToken", data: Data("plex".utf8))

            let factory = Self.factory(storage)
            #expect(factory.droppedServerIDs == [Self.serverID, Self.otherServerID])
            #expect(factory.legacyRosterEntries().isEmpty)
            #expect(factory.restoreAccount(AccountRosterEntry(id: "jellyfin-\(Self.serverID)", kind: .jellyfin)) == nil)
            #expect(factory.restoreAccount(AccountRosterEntry(id: "jellyfin-\(Self.otherServerID)", kind: .jellyfin)) == nil)
            for key in ["JellyfinAccounts", "JellyfinActiveAccountID", "JellyfinLinkedAccounts", JellyfinAccountStore.defaultsKey] {
                #expect(defaults.object(forKey: key) == nil, "\(key)")
            }
            #expect(storage.secrets.load(key: "JellyfinAccessToken.\(saved.id)") == nil)
            #expect(storage.secrets.load(key: "JellyfinLinkedAccessToken.\(linked.id)") == nil)
            // Not Jellyfin's to drop.
            #expect(defaults.stringArray(forKey: "LinkedAccounts.scope") == ["x"])
            #expect(defaults.string(forKey: "PlexServerID") == "keep")
            #expect(storage.secrets.string(key: "PlexAuthToken") == "plex")

            // Unreadable 2.0 data goes too, without a crash.
            defaults.set(Data("{".utf8), forKey: "JellyfinAccounts")
            #expect(Self.factory(storage).droppedServerIDs.isEmpty)
            #expect(defaults.object(forKey: "JellyfinAccounts") == nil)
        }
        try Self.withStorage { storage in
            storage.defaults.set("1.9", forKey: "PlexServerID")
            let before = storage.defaults.dictionaryRepresentation()
            let factory = Self.factory(storage)
            #expect(factory.droppedServerIDs.isEmpty)
            #expect(factory.legacyRosterEntries().isEmpty)
            #expect(storage.defaults.dictionaryRepresentation().keys.sorted() == before.keys.sorted())
            #expect((storage.secrets as? InMemorySecretStore)?.keys.isEmpty == true)
        }
    }

    // MARK: Facade

    /// Jellyfin through the roster (EA-02): the first sign-in drives; a
    /// second server joins as its own account without Switch User; the
    /// same server is refused; removing the driving account hands Switch
    /// User to the next one; signing out of everything leaves no account.
    @Test func facadeRunsJellyfinAccountsAsPeers() async throws {
        let suite = "JellyfinAccountTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let storage = AccountStorage(secrets: InMemorySecretStore(), defaults: defaults)
        let service = MediaService(urlProtocolClasses: [FakeNetworkRecorder.self], accountStorage: storage)
        defer {
            service.session.invalidateAndCancel()
            service.probeSession.invalidateAndCancel()
            service.bootstrapSession.invalidateAndCancel()
            defaults.removePersistentDomain(forName: suite)
        }
        service.pool.clear(forgetCredentials: false)
        let factory = try #require(service.providers.factory(for: .jellyfin) as? JellyfinProviderFactory)
        #expect(service.sessionState == .signedOut)
        #expect(service.serverProvider(for: nil).descriptor.kind == .plex)

        let a = Self.result()
        try await service.completeJellyfinSignIn(a)
        let accountA = try #require(factory.directory.account(forServer: Self.serverID))
        #expect(service.drivingSession === accountA.userSession)
        #expect(service.sessionState == .ready)
        #expect(service.activeProfileID == a.record.id)
        #expect(service.profileSecret == .password)
        #expect(service.serverProvider(for: nil).descriptor.kind == .jellyfin)
        #expect(service.serverProvider(for: Self.serverID).descriptor.id == Self.serverID)

        // A second server joins; it has two saved users, but Switch User is
        // the driving account's.
        let b = Self.result(server: Self.otherServerID, user: Self.otherUserID, device: "device-b", token: "tok-b")
        try await service.linkJellyfinAccount(b)
        let accountB = try #require(factory.directory.account(forServer: Self.otherServerID))
        accountB.add(Self.result(server: Self.otherServerID, user: Self.userID, device: "device-b2", token: "tok-b2", name: "family"))
        #expect(service.drivingSession === accountA.userSession)
        #expect(service.activeProfileID == a.record.id)
        #expect(service.profiles.map(\.id) == [a.record.id])
        #expect(!service.canSwitchProfiles)
        #expect(service.accountRows.map(\.id) == [accountA.account.id, accountB.account.id])

        // Another user of a server in Dusk is that account's Switch User.
        await #expect(throws: JellyfinSignInFlow.Failure.serverAlreadyAdded) {
            try await service.linkJellyfinAccount(Self.result(user: Self.otherUserID, device: "device-a2", token: "tok-2"))
        }

        // The driving account leaves: the next one drives, the scope stays.
        await service.removeAccount(accountA.account.id)
        #expect(service.drivingSession === accountB.userSession)
        #expect(service.activeProfileID == a.record.id)
        #expect(service.canSwitchProfiles)
        #expect(JellyfinAccountStore.server(Self.serverID, defaults: defaults) == nil)

        await service.signOutOfEverything()
        #expect(service.sessionState == .signedOut)
        #expect(JellyfinAccountStore.loadServers(defaults: defaults).isEmpty)
    }

    // MARK: Fixtures

    nonisolated private static let otherServerID = "0d1c2b3a49586776a5b4c3d2e1f00f1e"
    nonisolated private static let otherUserID = "7e6d5c4b3a2918f7e6d5c4b3a2918f7e"

    nonisolated static func record(
        server: String = serverID,
        user: String = userID,
        device: String = "device-a",
        name: String = "duskcompare",
        baseURL: String = "http://jellyfin-demo"
    ) -> JellyfinAccountRecord {
        JellyfinAccountRecord(
            serverID: server,
            serverName: "Demo",
            serverVersion: "12.4.0",
            userID: user,
            userName: name,
            baseURL: URL(string: baseURL)!,
            localAddress: URL(string: "http://172.19.0.31:8096"),
            deviceID: device,
            policy: .serverDefaults,
            hasPrimaryImage: false
        )
    }

    nonisolated static func result(
        server: String = serverID,
        user: String = userID,
        device: String = "device-a",
        token: String = "tok",
        name: String = "duskcompare",
        baseURL: String = "http://jellyfin-demo"
    ) -> JellyfinSignInFlow.Result {
        JellyfinSignInFlow.Result(
            record: record(server: server, user: user, device: device, name: name, baseURL: baseURL),
            accessToken: token
        )
    }

    nonisolated static func seed(_ server: String) -> ServerSessionSeed {
        ServerSessionSeed(serverID: server, name: "Demo", version: nil, owned: true, sourceTitle: nil)
    }

    /// A launch's factory on `storage`.
    static func factory(_ storage: AccountStorage, stubbed: Bool = false) -> JellyfinProviderFactory {
        JellyfinProviderFactory(
            sessions: stubbed ? JellyfinSessions(urlProtocolClasses: [JellyfinStubURLProtocol.self]) : .standard,
            storage: storage
        )
    }

    /// A scratch defaults domain and an in-memory Keychain.
    static func withStorage<T>(_ body: (AccountStorage) throws -> T) throws -> T {
        let suite = "JellyfinAccountTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        return try body(AccountStorage(secrets: InMemorySecretStore(), defaults: defaults))
    }

    static func withStorage<T>(_ body: (AccountStorage) async throws -> T) async throws -> T {
        let suite = "JellyfinAccountTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        return try await body(AccountStorage(secrets: InMemorySecretStore(), defaults: defaults))
    }

    nonisolated static func publicInfo(id: String) -> String {
        #"{"LocalAddress":"http://172.19.0.31:8096","ServerName":"Demo","Version":"12.4.0","ProductName":"Jellyfin Server","Id":"\#(id)","StartupWizardCompleted":true}"#
    }

    nonisolated static func user(id: String) -> String {
        #"{"Id":"\#(id)","Name":"duskcompare"}"#
    }

    nonisolated static func policy(_ json: String) throws -> JellyfinPolicySnapshot {
        JellyfinPolicySnapshot(try JSONDecoder().decode(JellyfinUserPolicyDTO.self, from: Data(json.utf8)))
    }
}

/// Answers by path, `404` for anything else.
struct JellyfinRoutingTransport: JellyfinTransport {
    let routes: [String: (Int, String)]

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let (status, body) = routes[request.url?.path ?? ""] ?? (404, "")
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (Data(body.utf8), response)
    }
}

/// Serves `JellyfinSessions(urlProtocolClasses:)` from per-host handlers; a
/// host without one, or a handler answering nil, cannot be connected to.
final class JellyfinStubURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (Int, String)?

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]

    static func register(host: String, handler: @escaping Handler) {
        lock.withLock { handlers[host] = handler }
    }

    static func unregister(host: String) {
        lock.withLock { handlers[host] = nil; failures[host] = nil }
    }

    nonisolated(unsafe) private static var failures: [String: URLError] = [:]

    /// Every request to `host` fails with `error`.
    static func register(host: String, failing error: URLError) {
        lock.withLock { failures[host] = error }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let failure = Self.lock.withLock({ Self.failures[request.url?.host ?? ""] }) {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        let handler = Self.lock.withLock { Self.handlers[request.url?.host ?? ""] }
        guard let url = request.url, let (status, body) = handler?(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// T-0644: `sign_in_failed` / `jf_signin` reports arrived as `other 0` — the
/// bridged `Failure` domain fails the sanitizer and `unreachable(String)`'s
/// code is its case tag. They now carry the case name as `kind` and the
/// transport error's domain/code, never its text or URL.
@Suite("Jellyfin sign-in error reports", .serialized)
@MainActor
struct JellyfinSignInErrorReportTests {
    private static func wire(_ report: AnalyticsErrorReport) -> [String: String] {
        report.properties.mapValues { value in
            switch value {
            case let .string(text): text
            case let .int(number): String(number)
            }
        }
    }

    private static func tlsError(host: String) -> URLError {
        let url = URL(string: "https://\(host)/System/Info/Public")!
        let underlying = NSError(domain: kCFErrorDomainCFNetwork as String, code: -1200, userInfo: [
            NSURLErrorFailingURLErrorKey: url,
            "_kCFStreamErrorDomainKey": 3,
            "_kCFStreamErrorCodeKey": -9802,
        ])
        return URLError(.secureConnectionFailed, userInfo: [
            NSUnderlyingErrorKey: underlying,
            NSURLErrorFailingURLErrorKey: url,
            NSURLErrorFailingURLStringErrorKey: url.absoluteString,
            NSLocalizedDescriptionKey: "An SSL error has occurred; \(host) is unreachable.",
        ])
    }

    /// The bug as shipped: the bridged error says nothing.
    @Test func bridgedFailureIsOtherZero() {
        let bridged = JellyfinSignInFlow.Failure.unreachable("x") as NSError
        #expect(bridged.code == 0)
        #expect(AnalyticsErrorSanitizer.domain(bridged.domain) == "other")
    }

    @Test func unreachableCarriesTheTransportCause() {
        let host = "jellyfin.example.com"
        let failure = JellyfinSignInFlow.Failure.unreachable(
            "An SSL error has occurred; \(host) is unreachable.",
            cause: AnalyticsErrorCause(error: Self.tlsError(host: host))
        )
        var report = AnalyticsErrorReport(.signInFailed, reason: .jellyfinSignIn, error: failure)
        report.provider = .jellyfin
        let wire = Self.wire(report)
        #expect(wire == [
            "message": "jf_signin · unreachable · NSURLErrorDomain -1200 · ← kCFErrorDomainCFNetwork -1200",
            "reason": "jf_signin",
            "kind": "unreachable",
            "domain": "NSURLErrorDomain",
            "code": "-1200",
            "underlying_domain": "kCFErrorDomainCFNetwork",
            "underlying_code": "-1200",
            "provider": "jellyfin",
        ])
        #expect(!wire.values.contains { $0.contains("example") || $0.contains("SSL") })
    }

    @Test(arguments: [
        (JellyfinSignInFlow.Failure.notJellyfin, "not_jellyfin"),
        (.userUnavailable, "user_unavailable"),
        (.wrongPassword, "wrong_password"),
        (.unreachable("Could not reach this server."), "unreachable"),
    ])
    func failureCaseNameIsTheKind(_ failure: JellyfinSignInFlow.Failure, _ kind: String) {
        let wire = Self.wire(AnalyticsErrorReport(.signInFailed, reason: .jellyfinSignIn, error: failure))
        #expect(wire["kind"] == kind)
        #expect(wire["domain"] == nil)
        #expect(wire["code"] == nil)
    }

    @Test func jellyfinErrorsReportStatusAndTransport() {
        let server = Self.wire(AnalyticsErrorReport(.signInFailed, reason: .jellyfinSignIn,
                                                    error: JellyfinError.httpStatus(502)))
        #expect(server["http_status"] == "502")
        #expect(server["kind"] == "http_5xx")
        #expect(server["domain"] == nil)

        let timedOut = Self.wire(AnalyticsErrorReport(.signInFailed, reason: .jellyfinQuickConnect,
                                                      error: JellyfinError.transport(code: -1001, description: "x")))
        #expect(timedOut["domain"] == "NSURLErrorDomain")
        #expect(timedOut["code"] == "-1001")
        #expect(timedOut["kind"] == "timeout")
    }

    /// End to end: the URLError a server's TLS failure throws survives
    /// `JellyfinClient` → address probe → `Failure.unreachable`.
    @Test func connectKeepsTheTLSCause() async throws {
        let host = "tls-\(UUID().uuidString.prefix(8).lowercased()).test"
        JellyfinStubURLProtocol.register(host: host, failing: Self.tlsError(host: host))
        defer { JellyfinStubURLProtocol.unregister(host: host) }
        let account = JellyfinAccountProvider(sessions: JellyfinSessions(urlProtocolClasses: [JellyfinStubURLProtocol.self]))

        let thrown = await #expect(throws: JellyfinSignInFlow.Failure.self) {
            _ = try await JellyfinSignInFlow(account: account).connect(to: host)
        }
        let failure = try #require(thrown)
        guard case .unreachable = failure else {
            Issue.record("expected unreachable, got \(failure)")
            return
        }
        let wire = Self.wire(AnalyticsErrorReport(.signInFailed, reason: .jellyfinSignIn, error: failure))
        #expect(wire["kind"] == "unreachable")
        #expect(wire["domain"] == "NSURLErrorDomain")
        #expect(wire["code"] == "-1200")
        #expect(!wire.values.contains { $0.contains(host) })
    }
}
