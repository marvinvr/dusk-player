import Foundation
import Testing
@testable import Dusk

/// Where a collection's titles are read from. Plex answers a smart collection
/// only on its own path, and sorts only on the metadata path (#95).
@MainActor
@Suite("Collection items", .serialized)
struct CollectionItemsTests {
    private let serverID = "collection-items-server"

    @Test("Opens through the collection's own path, paged")
    func ownPath() async throws {
        let page = try await items("smart", start: 50)
        #expect(page.totalSize == 246)
        #expect(page.hasMore)
        #expect(CollectionStubProtocol.requests == [
            "/library/collections/smart/children?X-Plex-Container-Start=50&X-Plex-Container-Size=50",
        ])
    }

    @Test("A manual collection is sorted by the server")
    func manualSort() async throws {
        let page = try await items("manual", sort: .titleDescending)
        #expect(page.items.count == 1)
        #expect(CollectionStubProtocol.requests == [
            "/library/metadata/manual/children?X-Plex-Container-Start=0&X-Plex-Container-Size=50&sort=titleSort:desc",
        ])
    }

    @Test("A sorted smart collection falls back to its own path")
    func smartSort() async throws {
        let page = try await items("smart", sort: .titleAscending)
        #expect(page.totalSize == 246)
        #expect(CollectionStubProtocol.requests.count == 2)
        #expect(CollectionStubProtocol.requests.last?.hasPrefix("/library/collections/smart/children?") == true)
    }

    private func items(_ itemID: String, start: Int = 0, sort: LibrarySortOption? = nil) async throws -> MediaItemPage {
        CollectionStubProtocol.reset()
        let service = MediaService(urlProtocolClasses: [CollectionStubProtocol.self])
        let server = try JSONDecoder().decode(AccountServer.self, from: Data("""
            {"name":"\(serverID)","clientIdentifier":"\(serverID)","provides":"server","owned":true,"presence":true,"connections":[]}
            """.utf8))
        service.pool.adopt(
            server: server,
            baseURL: URL(string: "https://collections.invalid:32400")!,
            token: "token",
            connection: nil
        )
        return try await service.getCollectionItems(
            itemID: itemID,
            start: start,
            sort: sort,
            serverID: serverID
        )
    }
}

/// Answers like PMS 1.43: the metadata path is empty for a smart collection.
private final class CollectionStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var recorded: [String] = []

    static var requests: [String] { lock.withLock { recorded } }
    static func reset() { lock.withLock { recorded = [] } }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "collections.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let isCollectionRequest = url.path.hasSuffix("/children")
        if isCollectionRequest {
            Self.lock.withLock { Self.recorded.append("\(url.path)?\(url.query ?? "")") }
        }
        let body = url.path == "/library/metadata/smart/children"
            ? #"{"MediaContainer":{"size":0,"totalSize":0}}"#
            : #"{"MediaContainer":{"size":1,"totalSize":246,"Metadata":[{"ratingKey":"1","key":"/library/metadata/1","type":"show","title":"One"}]}}"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
