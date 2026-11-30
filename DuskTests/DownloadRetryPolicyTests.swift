import Foundation
import Testing
@testable import Dusk

@Suite("Downloads: automatic retry policy")
struct DownloadRetryPolicyTests {
    private let failedAt = Date(timeIntervalSince1970: 1_000_000)

    // MARK: Classification

    @Test func outOfSpaceIsStorageAnywhereInTheChain() {
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let wrapped = NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown,
                              userInfo: [NSUnderlyingErrorKey: posix])
        #expect(DownloadRetryPolicy.classify(nsError: wrapped) == .storage)
        let cocoa = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        #expect(DownloadRetryPolicy.classify(nsError: cocoa) == .storage)
        #expect(DownloadRetryPolicy.classify(nsError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotWriteToFile)) == .storage)
    }

    @Test func connectivityErrorsAreTransient() {
        for code in [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet,
                     NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost] {
            #expect(DownloadRetryPolicy.classify(nsError: NSError(domain: NSURLErrorDomain, code: code)) == .transient)
        }
        #expect(DownloadRetryPolicy.classify(.networkError("lost")) == .transient)
        #expect(DownloadRetryPolicy.classify(.noServerConnected) == .transient)
    }

    @Test func serverErrorsRetryClientErrorsDoNot() {
        for status in [408, 429, 500, 502, 503, 504] {
            #expect(DownloadRetryPolicy.classify(httpStatus: status) == .transient)
        }
        for status in [400, 401, 403, 404, 410] {
            #expect(DownloadRetryPolicy.classify(httpStatus: status) == .permanent)
        }
        #expect(DownloadRetryPolicy.classify(.httpError(statusCode: 404)) == .permanent)
        #expect(DownloadRetryPolicy.classify(.httpError(statusCode: 503)) == .transient)
    }

    @Test func authAndMissingItemsArePermanent() {
        #expect(DownloadRetryPolicy.classify(.unauthorized) == .permanent)
        #expect(DownloadRetryPolicy.classify(.notAuthenticated) == .permanent)
        #expect(DownloadRetryPolicy.classify(.decodingError("gone")) == .permanent)
        #expect(DownloadRetryPolicy.classify(.invalidURL) == .permanent)
        #expect(DownloadRetryPolicy.classify(nsError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)) == .permanent)
        #expect(DownloadRetryPolicy.classify(nsError: NSError(domain: "Other", code: 1)) == .permanent)
    }

    // MARK: Due

    @Test func storageRetriesWithoutDelayUntilTheCap() {
        #expect(DownloadRetryPolicy.isDue(kind: .storage, attempts: 0, failedAt: failedAt, now: failedAt))
        #expect(DownloadRetryPolicy.isDue(kind: .storage, attempts: DownloadRetryPolicy.maximumStorageAttempts - 1,
                                          failedAt: failedAt, now: failedAt))
        #expect(!DownloadRetryPolicy.isDue(kind: .storage, attempts: DownloadRetryPolicy.maximumStorageAttempts,
                                           failedAt: failedAt, now: failedAt.addingTimeInterval(86_400)))
    }

    @Test func transientRetriesBackOff() {
        #expect(!DownloadRetryPolicy.isDue(kind: .transient, attempts: 0, failedAt: failedAt, now: failedAt.addingTimeInterval(30)))
        #expect(DownloadRetryPolicy.isDue(kind: .transient, attempts: 0, failedAt: failedAt, now: failedAt.addingTimeInterval(60)))
        #expect(!DownloadRetryPolicy.isDue(kind: .transient, attempts: 2, failedAt: failedAt, now: failedAt.addingTimeInterval(10 * 60)))
        #expect(DownloadRetryPolicy.isDue(kind: .transient, attempts: 2, failedAt: failedAt, now: failedAt.addingTimeInterval(15 * 60)))
        #expect(DownloadRetryPolicy.isDue(kind: .transient, attempts: 4, failedAt: failedAt, now: failedAt.addingTimeInterval(3 * 3600)))
    }

    @Test func transientRetriesStopAtTheCap() {
        let attempts = DownloadRetryPolicy.maximumTransientAttempts
        #expect(!DownloadRetryPolicy.hasAttemptsLeft(kind: .transient, attempts: attempts))
        #expect(!DownloadRetryPolicy.isDue(kind: .transient, attempts: attempts, failedAt: failedAt,
                                           now: failedAt.addingTimeInterval(7 * 86_400)))
    }

    @Test func permanentAndUnknownFailuresNeverRetry() {
        #expect(!DownloadRetryPolicy.isDue(kind: .permanent, attempts: 0, failedAt: failedAt, now: failedAt.addingTimeInterval(86_400)))
        // Failed before the kind was recorded (older builds).
        #expect(!DownloadRetryPolicy.isDue(kind: nil, attempts: 0, failedAt: nil, now: failedAt))
        #expect(!DownloadRetryPolicy.hasAttemptsLeft(kind: nil, attempts: 0))
    }

    // MARK: Persistence

    @Test func retryStateRoundTripsAndOldRecordsDecode() throws {
        let json = """
        {"serverID":"s","ratingKey":"1","type":"movie","title":"M","status":"failed","progress":0,
         "downloadedBytes":0,"addedAt":0,"updatedAt":0}
        """
        var record = try JSONDecoder().decode(DownloadedMediaRecord.self, from: Data(json.utf8))
        #expect(record.failureKind == nil)
        #expect(record.autoRetryCount == 0)

        record.failureKind = .storage
        record.failedAt = failedAt
        record.autoRetryCount = 3
        let decoded = try JSONDecoder().decode(DownloadedMediaRecord.self, from: JSONEncoder().encode(record))
        #expect(decoded.failureKind == .storage)
        #expect(decoded.failedAt == failedAt)
        #expect(decoded.autoRetryCount == 3)
    }
}
