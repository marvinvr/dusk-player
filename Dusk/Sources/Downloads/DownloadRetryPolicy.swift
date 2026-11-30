import Foundation

/// Why a download failed, as far as retrying is concerned. Persisted on the
/// record (`DownloadedMediaRecord.failureKind`) because the error itself is
/// gone once only its message is stored.
enum DownloadFailureKind: String, Codable, Sendable {
    /// The device ran out of space. Retried once there is room for the file.
    case storage
    /// Network or server trouble that usually clears up by itself.
    case transient
    /// The item is gone, access was refused, or the server cannot provide the
    /// file. Only the user retries these.
    case permanent
}

/// Automatic retries of failed downloads, kept pure for tests. The manager
/// runs a retry pass where Keep Next N refills (foreground, after playback,
/// a server coming back, the background task), not on a timer, so the delays
/// below are minimums between attempts rather than a schedule.
enum DownloadRetryPolicy {
    /// Automatic attempts per failure streak; a manual retry starts a new one.
    static let maximumTransientAttempts = 5
    /// Storage retries only run when the file fits right now, so they need no
    /// delay; the cap stops a loop when the space vanishes again mid-transfer.
    static let maximumStorageAttempts = 10
    /// Minimum wait after the n-th transient failure (index = attempts so far).
    static let transientDelays: [TimeInterval] = [60, 5 * 60, 15 * 60, 60 * 60, 3 * 60 * 60]

    static func maximumAttempts(for kind: DownloadFailureKind) -> Int {
        switch kind {
        case .storage: maximumStorageAttempts
        case .transient: maximumTransientAttempts
        case .permanent: 0
        }
    }

    /// Whether automatic retries are still left for this failure.
    static func hasAttemptsLeft(kind: DownloadFailureKind?, attempts: Int) -> Bool {
        guard let kind else { return false }
        return attempts < maximumAttempts(for: kind)
    }

    /// Whether a failed download may be retried automatically now. Storage
    /// failures additionally need the free-space check (`DownloadQueuePolicy.hasRoom`).
    static func isDue(kind: DownloadFailureKind?, attempts: Int, failedAt: Date?, now: Date) -> Bool {
        guard let kind, hasAttemptsLeft(kind: kind, attempts: attempts) else { return false }
        switch kind {
        case .storage:
            return true
        case .transient:
            let delay = transientDelays[min(max(attempts, 0), transientDelays.count - 1)]
            guard let failedAt else { return true }
            return now.timeIntervalSince(failedAt) >= delay
        case .permanent:
            return false
        }
    }

    // MARK: - Classification

    /// HTTP status of a failed download request or downloaded response.
    static func classify(httpStatus: Int) -> DownloadFailureKind {
        switch httpStatus {
        case 408, 425, 429, 500...599:
            return .transient
        default:
            return .permanent
        }
    }

    static func classify(_ error: MediaServiceError) -> DownloadFailureKind {
        switch error {
        case .noServerConnected, .networkError:
            return .transient
        case let .httpError(statusCode):
            return classify(httpStatus: statusCode)
        default:
            return .permanent
        }
    }

    /// System errors: out-of-space anywhere in the underlying chain (a disk
    /// that fills mid-transfer surfaces as a URL error wrapping ENOSPC), then
    /// connectivity. Anything unknown is left to the user.
    static func classify(nsError: NSError) -> DownloadFailureKind {
        if isOutOfSpace(nsError) { return .storage }
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorTimedOut,
                 NSURLErrorNetworkConnectionLost,
                 NSURLErrorNotConnectedToInternet,
                 NSURLErrorCannotConnectToHost,
                 NSURLErrorCannotFindHost,
                 NSURLErrorDNSLookupFailed,
                 NSURLErrorInternationalRoamingOff,
                 NSURLErrorDataNotAllowed,
                 NSURLErrorCallIsActive,
                 NSURLErrorBackgroundSessionWasDisconnected,
                 NSURLErrorCannotLoadFromNetwork,
                 NSURLErrorResourceUnavailable,
                 NSURLErrorBadServerResponse:
                return .transient
            case NSURLErrorCannotWriteToFile, NSURLErrorCannotCreateFile:
                // Without an underlying ENOSPC this is still almost always a
                // full disk on iOS; the free-space gate keeps it from looping.
                return .storage
            default:
                return .permanent
            }
        }
        return .permanent
    }

    static func isOutOfSpace(_ error: NSError) -> Bool {
        var current: NSError? = error
        var depth = 0
        while let candidate = current, depth < 8 {
            if candidate.domain == NSCocoaErrorDomain, candidate.code == NSFileWriteOutOfSpaceError { return true }
            if candidate.domain == NSPOSIXErrorDomain, candidate.code == Int(ENOSPC) || candidate.code == Int(EDQUOT) {
                return true
            }
            current = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }
}
