import Foundation

/// A server login: server URL, username and password. This is the player API
/// that most IPTV panels speak (the Xtream Codes API, a de-facto standard; the
/// UI never names it). The login is checked against `player_api.php`; the
/// source then loads like any M3U source, from the panel's `get.php`
/// (`m3u_plus`) playlist and `xmltv.php` guide, so live channels, the guide
/// and catch-up all take the normal path.
enum IPTVServerLogin {
    /// What the user typed as the server, normalized: `http://` when no
    /// scheme is given, query and fragment dropped, a pasted
    /// `player_api.php` / `get.php` / `xmltv.php` and trailing slashes
    /// dropped. A base path (`http://host/panel`) is kept. Nil unless it is
    /// an http(s) address with a host.
    static func serverURL(from text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        if !trimmed.contains("://") { trimmed = "http://" + trimmed }
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else { return nil }
        components.scheme = scheme
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        var parts = components.percentEncodedPath.split(separator: "/").map(String.init)
        if let last = parts.last?.lowercased(), Self.endpointNames.contains(last) {
            parts.removeLast()
        }
        components.percentEncodedPath = parts.isEmpty ? "" : "/" + parts.joined(separator: "/")
        return components.url
    }

    /// `player_api.php?username=…&password=…`: the account check.
    static func accountURL(server: URL, username: String, password: String) -> URL? {
        endpoint("player_api.php", server: server, query: credentials(username, password))
    }

    /// `get.php?…&type=m3u_plus&output=m3u8`: every live channel (plus the
    /// VOD catalogue, which the parser skips), with guide ids and logos, as
    /// HLS, which is what AVPlayer plays.
    static func playlistURL(server: URL, username: String, password: String) -> URL? {
        endpoint(
            "get.php",
            server: server,
            query: credentials(username, password) + [("type", "m3u_plus"), ("output", "m3u8")]
        )
    }

    /// `xmltv.php?…`: the panel's guide for the same channels.
    static func guideURL(server: URL, username: String, password: String) -> URL? {
        endpoint("xmltv.php", server: server, query: credentials(username, password))
    }

    // MARK: - Account check

    struct Account: Equatable, Sendable {
        var status: String?
        var expiresAt: Date?
    }

    enum LoginError: LocalizedError, Equatable {
        case wrongCredentials
        case expired(Date?)
        case disabled
        case inactive
        case notALoginServer
        case httpStatus(Int)
        case missingPassword

        var errorDescription: String? {
            switch self {
            case .wrongCredentials:
                "The username or password is wrong."
            case .expired(let date?):
                "This account expired on \(date.formatted(date: .abbreviated, time: .omitted))."
            case .expired(nil):
                "This account has expired."
            case .disabled:
                "This account is disabled."
            case .inactive:
                "This account isn’t active."
            case .notALoginServer:
                "This server doesn’t accept a login. Check the server URL."
            case .httpStatus(let status):
                "The server couldn’t check the login (HTTP \(status))."
            case .missingPassword:
                "Enter the password for this source again."
            }
        }
    }

    /// Checks the login with `player_api.php`. Succeeds only for an active,
    /// unexpired account.
    static func verify(
        server: URL,
        username: String,
        password: String,
        session: URLSession = .shared,
        now: Date = .now
    ) async throws -> Account {
        guard let url = accountURL(server: server, username: username, password: password) else {
            throw LoginError.notALoginServer
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            switch http.statusCode {
            case 401, 403: throw LoginError.wrongCredentials
            case 404: throw LoginError.notALoginServer
            default: throw LoginError.httpStatus(http.statusCode)
            }
        }
        return try account(from: data, now: now)
    }

    /// Reads `user_info` of a `player_api.php` answer. Panels disagree on
    /// types (`auth` as 1 or "1", `exp_date` as a Unix time string, a number
    /// or null), so the JSON is read loosely. A wrong login is
    /// `{"user_info":{"auth":0}}` on most panels and `[]` on some.
    static func account(from data: Data, now: Date = .now) throws -> Account {
        guard let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            throw LoginError.notALoginServer
        }
        if let array = json as? [Any], array.isEmpty { throw LoginError.wrongCredentials }
        guard let object = json as? [String: Any], let info = object["user_info"] as? [String: Any] else {
            throw LoginError.notALoginServer
        }
        guard integer(info["auth"]) == 1 else { throw LoginError.wrongCredentials }

        let status = (info["status"] as? String)?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        let expiresAt = integer(info["exp_date"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
        if let expiresAt, expiresAt <= now { throw LoginError.expired(expiresAt) }
        switch status?.lowercased() {
        case nil, "active":
            break
        case "expired":
            throw LoginError.expired(expiresAt)
        case "banned", "disabled":
            throw LoginError.disabled
        default:
            throw LoginError.inactive
        }
        return Account(status: status, expiresAt: expiresAt)
    }

    // MARK: - Helpers

    private static let endpointNames: Set<String> = ["player_api.php", "get.php", "xmltv.php", "panel_api.php"]

    private static func credentials(_ username: String, _ password: String) -> [(String, String)] {
        [("username", username), ("password", password)]
    }

    private static func endpoint(_ name: String, server: URL, query: [(String, String)]) -> URL? {
        guard var components = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return nil }
        let base = components.percentEncodedPath.hasSuffix("/")
            ? String(components.percentEncodedPath.dropLast())
            : components.percentEncodedPath
        components.percentEncodedPath = base + "/" + name
        // Strict encoding: a password with `&`, `+`, `=` or `#` must reach
        // the panel as written.
        components.percentEncodedQuery = query
            .map { "\(encode($0.0))=\(encode($0.1))" }
            .joined(separator: "&")
        return components.url
    }

    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    private static func integer(_ value: Any?) -> Int? {
        switch value {
        case let number as NSNumber: number.intValue
        case let string as String: Int(string.trimmingCharacters(in: .whitespaces))
            ?? Double(string.trimmingCharacters(in: .whitespaces)).map { Int($0) }
        default: nil
        }
    }
}
