import Foundation
import Testing
@testable import Dusk

@Suite("Error report sanitizing")
struct AnalyticsErrorSanitizingTests {
    @Test func frameworkAndTypeDomainsPass() {
        #expect(AnalyticsErrorSanitizer.domain("NSURLErrorDomain") == "NSURLErrorDomain")
        #expect(AnalyticsErrorSanitizer.domain("CoreMediaErrorDomain") == "CoreMediaErrorDomain")
        #expect(AnalyticsErrorSanitizer.domain("kCFErrorDomainCFNetwork") == "kCFErrorDomainCFNetwork")
        #expect(AnalyticsErrorSanitizer.domain("Dusk.PlexServiceError") == "Dusk.PlexServiceError")
    }

    /// Error reports send the service error's NSError domain; it keeps the
    /// name it had before the type became `MediaServiceError` (P0-19).
    @Test func serviceErrorKeepsItsReportedDomain() {
        #expect((MediaServiceError.unauthorized as NSError).domain == "Dusk.PlexServiceError")
        #expect((MediaServiceError.networkError("x") as NSError).domain == "Dusk.PlexServiceError")
        #expect(AnalyticsErrorCause(error: MediaServiceError.noServerConnected).domain == "Dusk.PlexServiceError")
    }

    @Test(arguments: [
        "plex.example.com",
        "192.168.1.20",
        "https://10.0.0.2:32400/library?X-Plex-Token=secret",
        "Marvins Plex Error",
        "user@example.com",
        "/var/mobile/Containers/Data/Movie.mkv",
        "",
        String(repeating: "A", count: 70) + "Error",
    ])
    func anythingElseBecomesOther(_ raw: String) {
        #expect(AnalyticsErrorSanitizer.domain(raw) == "other")
    }

    @Test func codecsAndContainersAreAllowlisted() {
        #expect(AnalyticsErrorSanitizer.container("MKV") == "mkv")
        #expect(AnalyticsErrorSanitizer.container("Some Movie (2020)") == "other")
        #expect(AnalyticsErrorSanitizer.container(nil) == nil)
        #expect(AnalyticsErrorSanitizer.videoCodec("hevc") == "hevc")
        #expect(AnalyticsErrorSanitizer.videoCodec("x-custom") == "other")
        #expect(AnalyticsErrorSanitizer.audioCodec("pcm_s24le") == "pcm")
        #expect(AnalyticsErrorSanitizer.audioCodec("truehd") == "truehd")
        #expect(AnalyticsErrorSanitizer.audioCodec("") == nil)
    }

    @Test func resolutionAndCountsAreBucketed() {
        #expect(AnalyticsErrorSanitizer.resolution(height: 480) == "sd")
        #expect(AnalyticsErrorSanitizer.resolution(height: 720) == "720p")
        #expect(AnalyticsErrorSanitizer.resolution(height: 1080) == "1080p")
        #expect(AnalyticsErrorSanitizer.resolution(height: 1608) == "4k")
        #expect(AnalyticsErrorSanitizer.resolution(height: 2160) == "4k")
        #expect(AnalyticsErrorSanitizer.resolution(height: nil) == nil)
        #expect(AnalyticsErrorSanitizer.bucket(7) == 7)
        #expect(AnalyticsErrorSanitizer.bucket(57) == 50)
        #expect(AnalyticsErrorSanitizer.bucket(1_234) == 1_000)
        #expect(AnalyticsErrorSanitizer.bucket(-3) == 0)
    }

    @Test func positionIsWholeMinutes() {
        #expect(AnalyticsErrorSanitizer.positionMinutes(0) == 0)
        #expect(AnalyticsErrorSanitizer.positionMinutes(59.9) == 0)
        #expect(AnalyticsErrorSanitizer.positionMinutes(545) == 9)
        #expect(AnalyticsErrorSanitizer.positionMinutes(100_000) == 600)
        #expect(AnalyticsErrorSanitizer.positionMinutes(-1) == nil)
        #expect(AnalyticsErrorSanitizer.positionMinutes(.nan) == nil)
        #expect(AnalyticsErrorSanitizer.positionMinutes(nil) == nil)

        var report = AnalyticsErrorReport(.droppedFrames, reason: .lateFramesReseek, count: 130)
        report.positionMinutes = 9
        guard case let .int(minutes)? = report.properties["position_min"],
              case let .string(reason)? = report.properties["reason"] else {
            Issue.record("position_min / reason missing")
            return
        }
        #expect(minutes == 9)
        #expect(reason == "late_frames_reseek")
        var other = report
        other.positionMinutes = 21
        #expect(report.signature == other.signature)
    }

    @Test func positionMinutesAreSentWhenEnabled() {
        var report = AnalyticsErrorReport(.droppedFrames, reason: .lateFramesReseek, count: 130)
        report.positionMinutes = 9
        report.includesPositionMinutes = true
        guard case let .int(minutes)? = report.properties["position_min"] else {
            Issue.record("position_min missing")
            return
        }
        #expect(minutes == 9)
    }

    @Test func positionMinutesAreOmittedWhenDisabled() {
        var report = AnalyticsErrorReport(.droppedFrames, reason: .lateFramesReseek, count: 130)
        report.positionMinutes = 9
        report.includesPositionMinutes = false
        #expect(report.properties["position_min"] == nil)
        guard case let .string(reason)? = report.properties["reason"] else {
            Issue.record("reason missing")
            return
        }
        #expect(reason == "late_frames_reseek")
    }

    @Test func hdrFormatComesFromSignallingOnly() throws {
        func stream(_ json: String) throws -> MediaStream {
            try JSONDecoder().decode(MediaStream.self, from: Data(json.utf8))
        }
        #expect(AnalyticsErrorSanitizer.hdr(of: try stream(#"{"id":1,"streamType":1,"codec":"hevc","DOVIProfile":8,"DOVIBLCompatID":1}"#)) == "dv8.1")
        #expect(AnalyticsErrorSanitizer.hdr(of: try stream(#"{"id":1,"streamType":1,"codec":"hevc","DOVIProfile":5}"#)) == "dv5")
        #expect(AnalyticsErrorSanitizer.hdr(of: try stream(#"{"id":1,"streamType":1,"codec":"hevc","colorTrc":"smpte2084"}"#)) == "hdr10")
        #expect(AnalyticsErrorSanitizer.hdr(of: try stream(#"{"id":1,"streamType":1,"codec":"hevc","colorTrc":"arib-std-b67"}"#)) == "hlg")
        #expect(AnalyticsErrorSanitizer.hdr(of: try stream(#"{"id":1,"streamType":1,"codec":"h264","colorTrc":"bt709"}"#)) == "sdr")
    }

    /// The point of the whole design: nothing from `localizedDescription` or
    /// `userInfo` can reach the wire, even when it holds a URL and a token.
    @Test func capturedErrorsKeepOnlyDomainAndCode() {
        let underlying = NSError(domain: NSOSStatusErrorDomain, code: -12_938, userInfo: [
            NSLocalizedDescriptionKey: "plex.example.com refused /library/parts/1/file.mkv",
        ])
        let error = NSError(domain: AVFoundationErrorDomainForTests, code: -11_800, userInfo: [
            NSLocalizedDescriptionKey: "Failed https://10.0.0.2:32400/x?X-Plex-Token=secret",
            NSURLErrorFailingURLStringErrorKey: "https://10.0.0.2:32400/x?X-Plex-Token=secret",
            NSUnderlyingErrorKey: underlying,
        ])
        let report = AnalyticsErrorReport(.playbackEngineFailed, reason: .itemFailed, error: error)

        #expect(report.domain == "AVFoundationErrorDomain")
        #expect(report.code == -11_800)
        #expect(report.underlyingDomain == "NSOSStatusErrorDomain")
        #expect(report.underlyingCode == -12_938)
        let text = Self.flatten(report.properties)
        for leak in ["secret", "10.0.0.2", "plex.example.com", "file.mkv", "X-Plex-Token", "/library"] {
            #expect(!text.contains(leak), "leaked \(leak)")
        }
    }

    @Test func playbackErrorsReportTheirCaseNotTheirText() {
        let error = PlaybackError.networkError("https://my-server.example:32400/?X-Plex-Token=secret")
        let report = AnalyticsErrorReport(.playbackEngineFailed, reason: .engineError, error: error)
        #expect(report.kind == "network")
        #expect(report.domain == nil)
        #expect(!Self.flatten(report.properties).contains("secret"))
        #expect(!Self.flatten(report.properties).contains("my-server"))
    }

    @Test func messageIsBuiltFromSanitizedFields() {
        var report = AnalyticsErrorReport(.playbackStreamError)
        report.domain = AnalyticsErrorSanitizer.domain("CoreMediaErrorDomain")
        report.code = 404
        #expect(report.message == "playback_stream_error · CoreMediaErrorDomain 404")
    }

    @Test func signatureIgnoresTheMediaProfile() {
        var first = AnalyticsErrorReport(.droppedFrames, count: 300)
        first.media.engine = "vlckit"
        first.media.container = "mkv"
        var second = AnalyticsErrorReport(.droppedFrames, count: 900)
        second.media.engine = "vlckit"
        second.media.container = "mp4"
        #expect(first.signature == second.signature)
        var otherEngine = second
        otherEngine.media.engine = "avplayer"
        #expect(otherEngine.signature != first.signature)
    }

    /// Rybbit's `error` type rejects the event unless `properties` is a JSON
    /// string under 4 KB with a string `message`; it also takes only flat
    /// strings and numbers.
    @MainActor
    @Test func encodedPropertiesMatchRybbitsErrorSchema() throws {
        var report = AnalyticsErrorReport(
            .playbackStartFailed,
            reason: .allCandidatesFailed,
            error: URLError(.timedOut),
            count: 3
        )
        report.media = AnalyticsMediaProfile(
            engine: "avplayer", delivery: "remux", network: "remote", container: "mkv",
            videoCodec: "hevc", audioCodec: "eac3", hdr: "dv8.1", resolution: "4k"
        )
        let encoded = try #require(AnalyticsClient.encodedErrorProperties(for: report))
        #expect(encoded.utf8.count <= 4096)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any])
        #expect(object["message"] is String)
        #expect(object.values.allSatisfy { $0 is String || $0 is NSNumber })

        let allowed: Set<String> = [
            "message", "reason", "kind", "domain", "code", "underlying_domain", "underlying_code",
            "count", "engine", "delivery", "network", "container", "video_codec", "audio_codec",
            "hdr", "resolution", "app_version", "platform", "os_version", "device_model",
            "http_status", "outcome", "server_version", "tried", "failed", "position_min",
        ]
        #expect(Set(object.keys).isSubset(of: allowed))
        #expect(object["domain"] as? String == "NSURLErrorDomain")
        #expect(object["code"] as? Int == URLError.timedOut.rawValue)
    }

    private static func flatten(_ properties: [String: AnalyticsValue]) -> String {
        properties.map { key, value in
            switch value {
            case let .string(string): "\(key)=\(string)"
            case let .int(int): "\(key)=\(int)"
            }
        }
        .joined(separator: " ")
    }
}

private let AVFoundationErrorDomainForTests = "AVFoundationErrorDomain"

@Suite("Error report rate limit")
struct AnalyticsErrorRateLimiterTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    @Test func theSameErrorGoesOutOncePerInterval() {
        var limiter = AnalyticsErrorRateLimiter(repeatInterval: 600, window: 3600, maxPerWindow: 20)
        do { let allowed = limiter.allow("a", now: start); #expect(allowed) }
        do { let allowed = limiter.allow("a", now: start.addingTimeInterval(1)); #expect(!allowed) }
        do { let allowed = limiter.allow("a", now: start.addingTimeInterval(599)); #expect(!allowed) }
        do { let allowed = limiter.allow("a", now: start.addingTimeInterval(600)); #expect(allowed) }
    }

    @Test func differentErrorsAreIndependent() {
        var limiter = AnalyticsErrorRateLimiter()
        do { let allowed = limiter.allow("a", now: start); #expect(allowed) }
        do { let allowed = limiter.allow("b", now: start); #expect(allowed) }
        do { let allowed = limiter.allow("a", now: start); #expect(!allowed) }
    }

    /// A loop that varies its error (a new code per retry) still cannot flood.
    @Test func everythingTogetherIsCappedPerWindow() {
        var limiter = AnalyticsErrorRateLimiter(repeatInterval: 600, window: 3600, maxPerWindow: 20)
        let sent = (0..<500).filter { limiter.allow("loop-\($0)", now: start.addingTimeInterval(Double($0))) }
        #expect(sent.count == 20)
        do { let allowed = limiter.allow("fresh", now: start.addingTimeInterval(3599)); #expect(!allowed) }
        // The window slides: the first report has aged out an hour later.
        do { let allowed = limiter.allow("fresh", now: start.addingTimeInterval(3600)); #expect(allowed) }
    }
}

@Suite("Dropped frame threshold")
struct DroppedFrameThresholdTests {
    @Test func needsBothAbsoluteCountAndRatio() {
        #expect(!DroppedFrameThreshold.isExceeded(dropped: 100, displayed: 100))
        #expect(!DroppedFrameThreshold.isExceeded(dropped: 200, displayed: 10_000))
        #expect(DroppedFrameThreshold.isExceeded(dropped: 200, displayed: 1_000))
    }

    @Test func avPlayerEstimatesFromWatchedTime() {
        // 60 s at 24 fps ≈ 1440 frames; 150 dropped ≈ 10 %.
        #expect(DroppedFrameThreshold.isExceeded(dropped: 150, watchedSeconds: 60))
        // An hour with 150 dropped is noise.
        #expect(!DroppedFrameThreshold.isExceeded(dropped: 150, watchedSeconds: 3600))
        #expect(!DroppedFrameThreshold.isExceeded(dropped: 500, watchedSeconds: 0))
    }
}

@Suite("Error report causes and new fields")
@MainActor
struct AnalyticsErrorCauseTests {
    private func value(_ report: AnalyticsErrorReport, _ key: String) -> String? {
        switch report.properties[key] {
        case let .string(string): string
        case let .int(int): String(int)
        case nil: nil
        }
    }

    @Test func loadFailuresKeepTheirCauseNextToThePlaybackError() {
        let underlying = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [
            NSURLErrorFailingURLStringErrorKey: "https://10.0.0.2:32400/library/parts/1/file.mkv?X-Plex-Token=secret",
        ])
        let error = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [
            NSUnderlyingErrorKey: underlying,
            NSLocalizedDescriptionKey: "Couldn't open Movie (2020).mkv",
        ])
        let report = AnalyticsErrorReport(
            .playbackEngineFailed, reason: .loadFailed,
            playbackError: .unknown("Couldn't open Movie (2020).mkv"),
            cause: AnalyticsErrorCause(error: error)
        )
        #expect(report.domain == "AVFoundationErrorDomain")
        #expect(report.code == -11800)
        #expect(report.underlyingDomain == NSURLErrorDomain)
        #expect(report.underlyingCode == NSURLErrorTimedOut)
        // -11800 says nothing; the underlying timeout does.
        #expect(report.kind == "timeout")
        let encoded = AnalyticsClient.encodedErrorProperties(for: report) ?? ""
        #expect(!encoded.contains("Movie"))
        #expect(!encoded.contains("10.0.0.2"))
        #expect(!encoded.contains("secret"))
    }

    @Test func anHTTPStatusRefinesAnUnknownKind() {
        let report = AnalyticsErrorReport(
            .playbackEngineFailed, reason: .loadFailed,
            playbackError: .unknown("<html>Service Unavailable on plex.example.com</html>"),
            cause: .http(503)
        )
        #expect(report.kind == "http_5xx")
        #expect(report.httpStatus == 503)
        #expect(value(report, "http_status") == "503")
        #expect(report.message == "load_failed · http_5xx · HTTP 503")
        #expect(AnalyticsErrorSanitizer.kind(of: .http(404)) == .http4xx)
        #expect(AnalyticsErrorSanitizer.kind(of: .http(302)) == .httpOther)
    }

    @Test func aKnownPlaybackErrorCaseIsNotOverridden() {
        let report = AnalyticsErrorReport(
            .playbackEngineFailed, reason: .loadFailed,
            playbackError: .sourceUnavailable, cause: .http(404)
        )
        #expect(report.kind == "source_unavailable")
        #expect(report.httpStatus == 404)
    }

    @Test func thePathsOwnKindWins() {
        let keyError = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        let report = AnalyticsErrorReport(
            .playbackEngineFailed, reason: .loadFailed,
            playbackError: .unknown("FairPlay license server said no"),
            cause: AnalyticsErrorCause(error: keyError, kind: .drm)
        )
        #expect(report.kind == "drm")
        #expect(report.domain == NSURLErrorDomain)
    }

    @Test func wellKnownCodesMapToKinds() {
        func kind(_ domain: String, _ code: Int) -> AnalyticsErrorKind? {
            AnalyticsErrorSanitizer.kind(of: AnalyticsErrorCause(domain: domain, code: code))
        }
        #expect(kind(NSURLErrorDomain, NSURLErrorServerCertificateUntrusted) == .tls)
        #expect(kind(NSURLErrorDomain, NSURLErrorAppTransportSecurityRequiresSecureConnection) == .transportPolicy)
        #expect(kind(NSURLErrorDomain, NSURLErrorCannotConnectToHost) == .network)
        #expect(kind("AVFoundationErrorDomain", -11821) == .decode)
        #expect(kind("AVFoundationErrorDomain", -11828) == .unsupportedMedia)
        #expect(kind("AVFoundationErrorDomain", -11819) == .mediaServicesReset)
        #expect(kind("AVFoundationErrorDomain", -11800) == nil)
        #expect(kind("CoreMediaErrorDomain", -12938) == nil)
    }

    @Test func aCauseSanitizesItsDomains() {
        let cause = AnalyticsErrorCause(domain: "plex.example.com", code: 1, underlyingDomain: "192.168.1.2", underlyingCode: 2)
        #expect(cause.domain == "other")
        #expect(cause.underlyingDomain == "other")
        #expect(AnalyticsErrorCause(error: PlaybackError.unknown("x")).domain == nil)
    }

    @Test(arguments: [
        ("1.43.0.10162-a1b2c3d4e", "1.43.0"),
        ("1.41.9.9961-46083195d", "1.41.9"),
        ("1.32.5", "1.32.5"),
        ("01.040.003.1", "1.40.3"),
    ])
    func serverVersionKeepsMajorMinorPatchOnly(_ raw: String, _ expected: String) {
        #expect(AnalyticsErrorSanitizer.serverVersion(raw) == expected)
    }

    @Test func anythingElseIsNotAServerVersion() {
        #expect(AnalyticsErrorSanitizer.serverVersion(nil) == nil)
        #expect(AnalyticsErrorSanitizer.serverVersion("  ") == nil)
        #expect(AnalyticsErrorSanitizer.serverVersion("Marvins Server 1.43.0") == "other")
        #expect(AnalyticsErrorSanitizer.serverVersion("1.43") == "other")
        #expect(AnalyticsErrorSanitizer.serverVersion("1.43.0abc") == "other")
        #expect(AnalyticsErrorSanitizer.serverVersion("1234.1.1") == "other")
    }

    @Test func streamOutcomeDecision() {
        #expect(AnalyticsStreamOutcome.evaluate(failed: true, advanced: 30, wantsToPlay: true) == .fatal)
        #expect(AnalyticsStreamOutcome.evaluate(failed: false, advanced: 9.5, wantsToPlay: true) == .recovered)
        #expect(AnalyticsStreamOutcome.evaluate(failed: false, advanced: 0.2, wantsToPlay: true) == .stalled)
        #expect(AnalyticsStreamOutcome.evaluate(failed: false, advanced: 0, wantsToPlay: false) == .paused)
    }

    @Test func streamOutcomeIsSentAndPartOfTheSignature() {
        var recovered = AnalyticsErrorReport(.playbackStreamError)
        recovered.domain = "CoreMediaErrorDomain"
        recovered.code = -12938
        var fatal = recovered
        recovered.outcome = .recovered
        fatal.outcome = .fatal
        #expect(value(recovered, "outcome") == "recovered")
        #expect(recovered.signature != fatal.signature)
        #expect(fatal.message == "playback_stream_error · CoreMediaErrorDomain -12938 · fatal")
    }

    @Test func connectionClassesAreBucketsOnly() {
        #expect(AnalyticsErrorSanitizer.connectionClass(locality: .local, isSecure: true, host: "192-168-1-2.abcdef.plex.direct") == "lan_plex_direct_https")
        #expect(AnalyticsErrorSanitizer.connectionClass(locality: .tailnet, isSecure: false, host: "storage") == "tailscale_http")
        #expect(AnalyticsErrorSanitizer.connectionClass(locality: .remote, isSecure: true, host: "plex.example.com") == "remote_https")
        #expect(AnalyticsErrorSanitizer.connectionClass(locality: .relay, isSecure: true, host: nil) == "relay_https")
        #expect(AnalyticsErrorSanitizer.connectionClasses(["remote_https", "lan_http", "remote_https"]) == "lan_http,remote_https")
        #expect(AnalyticsErrorSanitizer.connectionClasses([]) == nil)
    }

    @Test func connectionFailedReportsClassesAndTheBestRankedFailure() throws {
        func entry(_ id: Int, _ url: String, _ locality: ConnectionLocality, _ outcome: ConnectionProbeOutcome) throws -> ConnectionReport.Entry {
            let url = try #require(URL(string: url))
            return ConnectionReport.Entry(
                id: id, url: url, locality: locality, isSecure: url.scheme == "https",
                source: .plex, outcome: outcome, isChosen: false
            )
        }
        let refused = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)
        let timedOut = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        let selection = ConnectionReport(
            serverID: "abcdef0123456789", serverName: "Marvins Plex", trigger: "Connect",
            startedAt: .now, duration: 1,
            entries: [
                try entry(0, "https://82-1-2-3.abcdef.plex.direct:32400", .remote, .failed("Timed out", cause: AnalyticsErrorCause(error: timedOut))),
                try entry(1, "https://192-168-1-2.abcdef.plex.direct:32400", .local, .failed("Connection refused", cause: AnalyticsErrorCause(error: refused))),
                try entry(2, "http://192.168.1.2:32400", .local, .failed("HTTP 503", cause: .http(503))),
                try entry(3, "https://relay.abcdef.plex.direct:8443", .relay, .wrongServer(nil)),
            ],
            chosenURL: nil, result: "Nothing reachable"
        )
        let report = selection.errorReport(reason: .unreachable, serverVersion: "1.43.0.10162-a1b2c3d4e")
        #expect(report.count == 4)
        #expect(report.triedConnections == "lan_http,lan_plex_direct_https,relay_plex_direct_https,remote_plex_direct_https")
        #expect(report.failedConnections == report.triedConnections)
        // LAN https outranks LAN http, remote and the relay.
        #expect(report.domain == NSURLErrorDomain)
        #expect(report.code == NSURLErrorCannotConnectToHost)
        #expect(report.kind == "network")
        #expect(report.serverVersion == "1.43.0")

        let encoded = try #require(AnalyticsClient.encodedErrorProperties(for: report))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any])
        #expect(object.values.allSatisfy { $0 is String || $0 is NSNumber })
        #expect(object["tried"] as? String == report.triedConnections)
        #expect(object["server_version"] as? String == "1.43.0")
        #expect(!encoded.contains("192"))
        #expect(!encoded.contains("abcdef"))
        #expect(!encoded.contains("Marvins"))
        #expect(!encoded.contains("10162"))
    }

    @Test func aConnectionWhoseOnlyFailuresAreHTTPReportsTheStatus() throws {
        let url = try #require(URL(string: "https://plex.example.com"))
        let selection = ConnectionReport(
            serverID: "x", serverName: "x", trigger: "Connect", startedAt: .now, duration: 1,
            entries: [ConnectionReport.Entry(
                id: 0, url: url, locality: .remote, isSecure: true, source: .plex,
                outcome: .failed("HTTP 502", cause: .http(502)), isChosen: false
            )],
            chosenURL: nil, result: "Nothing reachable"
        )
        let report = selection.errorReport(reason: .unreachable, serverVersion: nil)
        #expect(report.httpStatus == 502)
        #expect(report.kind == "http_5xx")
        #expect(report.domain == nil)
        #expect(report.serverVersion == nil)
        #expect(report.failedConnections == "remote_https")
    }
}

@Suite("Download failures on error reports")
@MainActor
struct AnalyticsDownloadErrorTests {
    /// The whole report per case: nothing but these properties is sent, so no
    /// `other` domain, enum ordinal, content type or byte count.
    @Test(arguments: [
        (DownloadManagerError.insufficientStorage(requiredBytes: 987_654_321, availableBytes: 123_456_789, reserveBytes: 555_555_555),
         "insufficient_storage", nil),
        (.invalidDownloadStatus(statusCode: 404), "http_4xx", 404),
        (.invalidDownloadStatus(statusCode: 503), "http_5xx", 503),
        (.invalidDownloadStatus(statusCode: 302), "http_other", 302),
        (.invalidDownloadContentType("text/html; name=plex.example.com"), "wrong_content_type", nil),
        (.emptyDownloadedFile, "empty_file", nil),
        (.incompleteDownloadedFile(expectedBytes: 987_654_321, actualBytes: 123_456_789), "incomplete_file", nil),
        (.unexpectedDownloadedPayload, "unexpected_payload", nil),
    ] as [(DownloadManagerError, String, Int?)])
    func eachCaseReportsItsKind(_ error: DownloadManagerError, kind: String, status: Int?) {
        let report = AnalyticsErrorReport(.downloadFailed, reason: .finalize, error: error)
        var expected: [String: AnalyticsValue] = [
            "message": .string("finalize · \(kind)" + (status.map { " · HTTP \($0)" } ?? "")),
            "reason": .string("finalize"),
            "kind": .string(kind),
        ]
        if let status { expected["http_status"] = .int(status) }
        #expect(report.properties.mapValues { "\($0)" } == expected.mapValues { "\($0)" })
    }

    private nonisolated static let serverText = "Marvins Movie.mkv on plex.example.com"

    /// The whole report per preparation failure: none of the server's text,
    /// domain or enum ordinal.
    @Test(arguments: [
        (.wrongProfile, "wrong_profile", nil),
        (.expired, "conversion_expired", nil),
        (.invalidResponse(serverText), "invalid_response", nil),
        (.preparationFailed(serverText, .serverTooOld), "server_too_old", nil),
        (.preparationFailed(serverText, .conversionFailed(decisionCode: 4005)), "conversion_failed", 4005),
        (.preparationFailed(serverText, .conversionFailed(decisionCode: nil)), "conversion_failed", nil),
        (.preparationFailed(serverText, .conversionUnavailable), "conversion_unavailable", nil),
        (.preparationFailed(serverText, .wrongOutput), "wrong_output", nil),
    ] as [(DownloadPreparationError, String, Int?)])
    func eachPreparationFailureReportsItsKind(_ error: DownloadPreparationError, kind: String, code: Int?) {
        for (version, reported) in [("1.41.8.9834-abcdef123", "1.41.8"), (nil, nil)] as [(String?, String?)] {
            let report = AnalyticsErrorReport.downloadPreparation(error: error, serverVersion: version)
            var expected: [String: AnalyticsValue] = [
                "message": .string("prepare · \(kind)" + (code.map { " · decision \($0)" } ?? "")),
                "reason": .string("prepare"),
                "kind": .string(kind),
            ]
            if let code { expected["decision_code"] = .int(code) }
            if let reported { expected["server_version"] = .string(reported) }
            #expect(report.properties.mapValues { "\($0)" } == expected.mapValues { "\($0)" })
        }
    }

    @Test(arguments: [-1, 0, 999, 10_000, 1_234_567_890])
    func aNumberThatIsNoDecisionCodeIsLeftOut(_ code: Int) {
        #expect(AnalyticsErrorCause(kind: .conversionFailed, decisionCode: code).decisionCode == nil)
    }

    @Test func differentDecisionCodesAreDifferentErrors() {
        func signature(_ code: Int?) -> String {
            AnalyticsErrorReport.downloadPreparation(
                error: DownloadPreparationError.preparationFailed("", .conversionFailed(decisionCode: code)), serverVersion: nil
            ).signature
        }
        #expect(Set([signature(4005), signature(2006), signature(nil)]).count == 3)
    }

    @Test func otherPreparationErrorsReportAsBefore() {
        let report = AnalyticsErrorReport.downloadPreparation(error: URLError(.timedOut), serverVersion: "1.43.0")
        #expect(report == AnalyticsErrorReport(.downloadFailed, reason: .prepare, error: URLError(.timedOut)))
    }
}

@Suite("Playback diagnostics on error reports")
struct AnalyticsPlaybackDiagnosticsTests {
    private func text(_ value: AnalyticsValue?) -> String? {
        switch value {
        case let .string(string)?: string
        case let .int(number)?: String(number)
        case nil: nil
        }
    }

    @Test func diagnosticsAreSanitizedOnTheWire() {
        var report = AnalyticsErrorReport(.droppedFrames, count: 3_400)
        report.includesPositionMinutes = false
        report.positionMinutes = 41
        report.diagnostics = AnalyticsPlaybackDiagnostics(
            decoder: "avcodec",
            hardwareDecoderFailures: 2,
            thermalState: .serious,
            surface: "metal",
            scan: "interlaced",
            frameRate: 29.97,
            secondsSinceOpen: 41 * 60 + 30,
            lostFramesLastMinute: 1_234
        )
        let properties = report.properties
        #expect(text(properties["decoder"]) == "avcodec")
        #expect(text(properties["vt_failures"]) == "2")
        #expect(text(properties["thermal"]) == "serious")
        #expect(text(properties["surface"]) == "metal")
        #expect(text(properties["scan"]) == "interlaced")
        #expect(text(properties["fps"]) == "29.97")
        #expect(text(properties["open_min"]) == "41")
        #expect(text(properties["lost_1m"]) == "1000")
        // The position stays a TestFlight/debug field; time since open does not.
        #expect(text(properties["position_min"]) == nil)
    }

    @Test func unknownTokensBecomeOtherAndEmptyStateIsOmitted() {
        var report = AnalyticsErrorReport(.droppedFrames)
        report.diagnostics = AnalyticsPlaybackDiagnostics(decoder: "/Users/someone/plugin", hardwareDecoderFailures: 0)
        let properties = report.properties
        #expect(text(properties["decoder"]) == "other")
        for key in ["vt_failures", "thermal", "surface", "scan", "fps", "open_min", "lost_1m"] {
            #expect(text(properties[key]) == nil)
        }
    }

    @Test func frameRatesAreStandardOrWhole() {
        #expect(AnalyticsErrorSanitizer.frameRate(23.976) == "23.976")
        #expect(AnalyticsErrorSanitizer.frameRate(25) == "25")
        #expect(AnalyticsErrorSanitizer.frameRate(59.94) == "59.94")
        #expect(AnalyticsErrorSanitizer.frameRate(17.3) == "17")
        #expect(AnalyticsErrorSanitizer.frameRate(1_000) == "240")
        #expect(AnalyticsErrorSanitizer.frameRate(0) == nil)
        #expect(AnalyticsErrorSanitizer.frameRate(nil) == nil)
    }

    @Test func lostFrameWindowCountsTheLastMinute() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var window = LostFrameWindow()
        #expect(window.lostInWindow == nil)
        window.record(lost: 0, at: start)
        #expect(window.lostInWindow == nil)
        // A clean hour, then a freeze: only the last minute counts.
        for second in stride(from: 2, through: 3_600, by: 2) {
            window.record(lost: 10, at: start.addingTimeInterval(TimeInterval(second)))
        }
        #expect(window.lostInWindow == 0)
        for second in stride(from: 3_602, through: 3_640, by: 2) {
            window.record(lost: 10 + (second - 3_600) * 24, at: start.addingTimeInterval(TimeInterval(second)))
        }
        #expect(window.lostInWindow == 40 * 24)
    }

    @Test func lostFrameWindowStartsOverWhenTheInputIsReopened() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var window = LostFrameWindow()
        window.record(lost: 500, at: start)
        window.record(lost: 900, at: start.addingTimeInterval(2))
        #expect(window.lostInWindow == 400)
        // libvlc's counters restart with the reopened input.
        window.record(lost: 3, at: start.addingTimeInterval(4))
        #expect(window.lostInWindow == nil)
        window.record(lost: 8, at: start.addingTimeInterval(6))
        #expect(window.lostInWindow == 5)
    }

    @Test func interlaceSignsAreRecognised() {
        #expect(VLCHardwareDecoderRecovery.isInterlacedVideoSign("Detected interlaced video"))
        #expect(VLCHardwareDecoderRecovery.isInterlacedVideoSign("VT decoder doesn't handle deinterlacing on iOS, aborting..."))
        #expect(!VLCHardwareDecoderRecovery.isInterlacedVideoSign("Detected progressive video"))
    }
}
