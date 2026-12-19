import Foundation
import CryptoKit
import XCTest
@testable import InventoryCore

final class ExactContentReconciliationTests: XCTestCase {
    func testReconciliationDiagnosticsExposeOnlyApprovedResponseFields() async throws {
        let transport = RecordingTransport(responses: [DAVResponse(status: 200, data: matchResponse(assetID: "7", folderIDs: [2]))])
        let recorder = ReconciliationDiagnosticRecorder()
        let connection = try ConnectorConnection(server: "https://cloud.example", user: "tester", password: "test-only")
        let client = ReconciliationAPIClient(connection: connection, transport: transport) { event in
            recorder.append(event)
        }

        let result = try await client.reconcileBatch(sourceID: "550e8400-e29b-41d4-a716-446655440000",
            runID: "550e8400-e29b-41d4-a716-446655440001", items: [item("7")], folderIDs: [2])

        XCTAssertTrue(result["7"]?.maySkipUpload == true)
        XCTAssertEqual(recorder.values, [ReconciliationResponseDiagnostic(httpStatus: 200,
            resultStatus: "match", matchType: "exact_match", linked: true)])
    }

    func testBatchSignatureIsStableAcrossFolderOrderingAndIncludesMembers() {
        let members = [ReconciliationBatchMember(assetID: "7", uploadID: "ticket-7"),
                       ReconciliationBatchMember(assetID: "8", uploadID: "ticket-8")]
        let first = ReconciliationBatchPolicy.signature(sourceID: "source", runID: "run", folderIDs: [4, 2], members: members)
        let reorderedFolders = ReconciliationBatchPolicy.signature(sourceID: "source", runID: "run", folderIDs: [2, 4], members: members)
        let changedMember = ReconciliationBatchPolicy.signature(sourceID: "source", runID: "run", folderIDs: [2, 4],
            members: [members[0], ReconciliationBatchMember(assetID: "8", uploadID: "new-ticket")])
        XCTAssertEqual(first, reorderedFolders)
        XCTAssertNotEqual(first, changedMember)
    }

    func testSharedClientSkipsOnlyLinkedExactMatchAndUsesServerCompatibleRequest() async throws {
        let response = matchResponse(assetID: "7", folderIDs: [2])
        let transport = RecordingTransport(responses: [DAVResponse(status: 200, data: response)])
        let client = try makeClient(transport)
        let key = UUID(uuidString: "550e8400-e29b-41d4-a716-446655440010")!
        let result = try await client.reconcileBatch(sourceID: "550e8400-e29b-41d4-a716-446655440000",
            runID: "550e8400-e29b-41d4-a716-446655440001",
            items: [item("7")], folderIDs: [2], idempotencyKey: key)

        XCTAssertTrue(result["7"]?.maySkipUpload == true)
        let requests = await transport.captures()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].method, "POST")
        XCTAssertEqual(requests[0].idempotencyKey, key.uuidString.lowercased())
        let body = try XCTUnwrap(requests[0].body)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["mode"] as? String, "skipExactMatches")
        XCTAssertEqual(object["folderIds"] as? [Int], [2])
    }

    func testNoMatchRequiresCompleteCurrentCoverageForEverySelectedFolder() async throws {
        let incomplete = noMatchResponse(assetID: "7", folderIDs: [2])
        let incompleteTransport = RecordingTransport(responses: [DAVResponse(status: 200, data: incomplete)])
        let incompleteResult = try await makeClient(incompleteTransport).reconcileBatch(
            sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001",
            items: [item("7")], folderIDs: [2, 3])
        XCTAssertFalse(incompleteResult["7"]?.maySkipUpload ?? true)
        if case .unverified = incompleteResult["7"] {} else { XCTFail("Missing selected-folder coverage must be unverified") }

        let complete = noMatchResponse(assetID: "7", folderIDs: [2, 3])
        let completeTransport = RecordingTransport(responses: [DAVResponse(status: 200, data: complete)])
        let completeResult = try await makeClient(completeTransport).reconcileBatch(
            sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001",
            items: [item("7")], folderIDs: [2, 3])
        XCTAssertEqual(completeResult["7"], .upload)
    }

    func testEnsureFreshScanReusesCompleteCoverageWithin24Hours() async throws {
        let transport = RecordingTransport(responses: [DAVResponse(status: 200, data: folderListResponse(
            folderID: 197, state: "complete", lastCompleteScanAt: "2026-10-30T14:30:00Z"))])
        let client = try makeClient(transport)
        let now = ISO8601DateFormatter().date(from: "2026-10-30T15:00:00Z")!
        let completed = try await client.ensureFreshScan(197, now: now)

        XCTAssertTrue(completed)
        let requests = await transport.captures()
        XCTAssertEqual(requests.map(\.method), ["GET"])
        XCTAssertFalse(requests.contains { $0.method == "POST" })
    }

    func testEnsureFreshScanStartsNewScanForExpiredOrServerStaleCoverage() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-10-30T15:00:00Z")!
        let scanID = "550e8400-e29b-41d4-a716-446655440099"
        let started = Data("{\"scan\":{\"scanId\":\"\(scanID)\",\"state\":\"queued\"}}".utf8)
        let completed = Data("{\"scan\":{\"scanId\":\"\(scanID)\",\"state\":\"completed\"}}".utf8)
        let cases: [(String, String)] = [
            ("complete", "2026-10-29T14:00:00Z"), // 25 hours old
            ("stale", "2026-10-30T14:59:00Z"),   // server invalidated the prior coverage
            ("never", "")
        ]

        for (coverageState, date) in cases {
            let transport = RecordingTransport(responses: [
                DAVResponse(status: 200, data: folderListResponse(folderID: 197, state: coverageState,
                    lastCompleteScanAt: date.isEmpty ? nil : date)),
                DAVResponse(status: 202, data: started),
                DAVResponse(status: 200, data: completed)
            ])
            let client = try makeClient(transport)
            let result = try await client.ensureFreshScan(197, now: now, waitLimit: 1)
            XCTAssertTrue(result, "A new scan should be awaited for coverage state \(coverageState)")
            let requests = await transport.captures()
            XCTAssertEqual(requests.map(\.method), ["GET", "POST", "GET"])
        }
    }

    func testExplicitFullScanAlwaysStartsEvenWhenCoverageWasRecentlyComplete() async throws {
        let scanID = "550e8400-e29b-41d4-a716-446655440099"
        let transport = RecordingTransport(responses: [
            DAVResponse(status: 202, data: Data("{\"scan\":{\"scanId\":\"\(scanID)\",\"state\":\"queued\"}}".utf8)),
            DAVResponse(status: 200, data: Data("{\"scan\":{\"scanId\":\"\(scanID)\",\"state\":\"completed\"}}".utf8))
        ])
        let client = try makeClient(transport)
        let result = try await client.scan(197, idempotencyKey: UUID(), waitLimit: 1)

        XCTAssertEqual(result.scanID, scanID)
        XCTAssertEqual(result.state, .completed)
        let requests = await transport.captures()
        XCTAssertEqual(requests.map(\.method), ["POST", "GET"])
    }

    func testScanStatusReturnsCoverageAndCompletedState() async throws {
        let scanID = "550e8400-e29b-41d4-a716-446655440099"
        let started = Data("{\"scan\":{\"scanId\":\"\(scanID)\",\"state\":\"queued\"}}".utf8)
        let completed = Data("{\"scan\":{\"scanId\":\"\(scanID)\",\"state\":\"completed\",\"coverage\":{\"state\":\"complete\",\"processedCount\":8,\"totalCount\":8,\"indexedCount\":7,\"unsupportedCount\":1}}}".utf8)
        let transport = RecordingTransport(responses: [DAVResponse(status: 202, data: started), DAVResponse(status: 200, data: completed)])
        let status = try await makeClient(transport).scan(197, waitLimit: 1)

        XCTAssertEqual(status.scanID, scanID)
        XCTAssertEqual(status.state, .completed)
        XCTAssertTrue(status.isTerminal)
        XCTAssertEqual(status.coverage.state, .complete)
        XCTAssertEqual(status.coverage.processedCount, 8)
        XCTAssertEqual(status.coverage.totalCount, 8)
        XCTAssertEqual(status.coverage.indexedCount, 7)
        XCTAssertEqual(status.coverage.unsupportedCount, 1)
        XCTAssertTrue(status.userMessage.contains("8 von 8"))
    }

    func testScanStatusPreservesIncompleteTerminalState() async throws {
        let scanID = "550e8400-e29b-41d4-a716-446655440099"
        let transport = RecordingTransport(responses: [
            DAVResponse(status: 202, data: scanResponse(scanID: scanID, state: "queued")),
            DAVResponse(status: 200, data: scanResponse(scanID: scanID, state: "incomplete", coverageState: "incomplete", processed: 3, total: 8))
        ])

        let status = try await makeClient(transport).scan(197, waitLimit: 1)

        XCTAssertEqual(status.scanID, scanID)
        XCTAssertEqual(status.state, .incomplete)
        XCTAssertTrue(status.isTerminal)
        XCTAssertEqual(status.coverage.state, .incomplete)
        XCTAssertEqual(status.coverage.processedCount, 3)
        XCTAssertEqual(status.coverage.totalCount, 8)
    }

    func testScanStatusPreservesFailureAndOnlySafeErrorCode() async throws {
        let scanID = "550e8400-e29b-41d4-a716-446655440099"
        let transport = RecordingTransport(responses: [
            DAVResponse(status: 202, data: scanResponse(scanID: scanID, state: "running")),
            DAVResponse(status: 200, data: scanResponse(scanID: scanID, state: "failed", coverageState: "incomplete",
                errorCode: "/private/Personal Photo.jpg token=hidden"))
        ])

        let status = try await makeClient(transport).scan(197, waitLimit: 1)

        XCTAssertEqual(status.state, .failed)
        XCTAssertEqual(status.errorCode, .unknown)
        XCTAssertTrue(status.isTerminal)
        XCTAssertFalse(status.userMessage.contains("Personal Photo.jpg"))
        XCTAssertFalse(status.userMessage.contains("hidden"))
    }

    func testScanTimeoutRetainsIDAndLaterStatusRefreshUsesGETForSameRun() async throws {
        let scanID = "550e8400-e29b-41d4-a716-446655440099"
        let transport = RecordingTransport(responses: [
            DAVResponse(status: 202, data: scanResponse(scanID: scanID, state: "queued", coverageState: "partial", processed: 2, total: 8)),
            DAVResponse(status: 200, data: scanResponse(scanID: scanID, state: "running", coverageState: "partial", processed: 4, total: 8))
        ])
        let client = try makeClient(transport)
        let started = try await client.startScan(197)
        let timedOut = try await client.waitForScan(started, waitLimit: 0)

        XCTAssertEqual(timedOut.scanID, scanID)
        XCTAssertEqual(timedOut.state, .timedOut)
        XCTAssertEqual(timedOut.lastServerState, .queued)
        XCTAssertFalse(timedOut.isTerminal)
        XCTAssertEqual(timedOut.coverage.processedCount, 2)

        let refreshed = try await client.scanStatus(timedOut.scanID)
        XCTAssertEqual(refreshed.scanID, scanID)
        XCTAssertEqual(refreshed.state, .running)
        XCTAssertEqual(refreshed.coverage.processedCount, 4)
        let requests = await transport.captures()
        XCTAssertEqual(requests.map(\.method), ["POST", "GET"])
        XCTAssertTrue(requests[1].url?.hasSuffix("/reconciliation-scans/\(scanID)") == true)
    }

    func testAmbiguousTimeoutReplaysIdenticalBodyAndIdempotencyKey() async throws {
        let transport = RecordingTransport(responses: [DAVResponse(status: 200, data: matchResponse(assetID: "7", folderIDs: [2]))], failFirst: true)
        let client = try makeClient(transport)
        let key = UUID(uuidString: "550e8400-e29b-41d4-a716-446655440011")!
        let result = try await client.reconcileBatch(sourceID: "550e8400-e29b-41d4-a716-446655440000",
            runID: "550e8400-e29b-41d4-a716-446655440001", items: [item("7")], folderIDs: [2], idempotencyKey: key)
        XCTAssertTrue(result["7"]?.maySkipUpload == true)
        let requests = await transport.captures()
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].idempotencyKey, key.uuidString.lowercased())
        XCTAssertEqual(requests[1].idempotencyKey, requests[0].idempotencyKey)
        XCTAssertEqual(requests[1].body, requests[0].body)
    }

    func testMalformedResponseNeverSkips() async throws {
        let transport = RecordingTransport(responses: [DAVResponse(status: 200, data: Data("{}".utf8))])
        let result = try await makeClient(transport).reconcileBatch(
            sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001",
            items: [item("7")], folderIDs: [2])
        XCTAssertFalse(result["7"]?.maySkipUpload ?? true)
    }

    func testSelectableFolderParserReadsNextcloudOwnCloudFileIDNamespace() throws {
        let xml = Data("""
        <d:multistatus xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns">
          <d:response><d:href>/remote.php/dav/files/tester/</d:href><d:propstat><d:prop>
            <d:resourcetype><d:collection/></d:resourcetype><oc:fileid>11</oc:fileid>
          </d:prop></d:propstat></d:response>
          <d:response><d:href>/remote.php/dav/files/tester/Photos/</d:href><d:propstat><d:prop>
            <d:resourcetype><d:collection/></d:resourcetype><oc:fileid>42</oc:fileid>
          </d:prop></d:propstat></d:response>
        </d:multistatus>
        """.utf8)
        let folders = try DAVSelectableFolderParser.parse(xml, basePath: "")
        XCTAssertEqual(folders.map(\.folderID), [11, 42])
        XCTAssertEqual(folders.map(\.relativePath), ["", "Photos"])
    }

    func testStreamingHashReportsExactIdentityAndHonorsCancellation() throws {
        let data = Data(repeating: 0x5a, count: 2_000_000)
        let url = try temporaryFile(data)
        defer { try? FileManager.default.removeItem(at: url) }

        let identity = try ContentFingerprintService.hashImmutableStagingFile(at: url)
        XCTAssertEqual(identity.bytes, Int64(data.count))
        XCTAssertEqual(identity.sha256, DigestHex.hex(data))
        XCTAssertThrowsError(try ContentIdentity.read(url, chunkSize: 1024, cancellationCheck: { throw CancellationError() }))
    }

    func testFileChangedDuringHashCannotProduceFingerprint() throws {
        let url = try temporaryFile(Data(repeating: 0x31, count: 64))
        defer { try? FileManager.default.removeItem(at: url) }
        var changed = false
        XCTAssertThrowsError(try ContentIdentity.read(url, chunkSize: 8, cancellationCheck: {
            if !changed {
                changed = true
                try Data(repeating: 0x32, count: 64).write(to: url, options: .atomic)
            }
        })) { error in
            XCTAssertEqual(error as? ContentIdentityError, .fileChangedDuringRead)
        }
    }

    private func makeClient(_ transport: any DAVTransport) throws -> ReconciliationAPIClient {
        ReconciliationAPIClient(connection: try ConnectorConnection(server: "https://cloud.example", user: "tester", password: "test-only"), transport: transport)
    }
    private func item(_ id: String) -> ReconciliationBatchItem {
        ReconciliationBatchItem(assetID: id, uploadID: "ticket-\(id)", bytes: 3, sha256: String(repeating: "a", count: 64))
    }
    private func matchResponse(assetID: String, folderIDs: [Int]) -> Data {
        response(assetID: assetID, decision: "match", reason: "exact_match", linked: true, folderIDs: folderIDs)
    }
    private func noMatchResponse(assetID: String, folderIDs: [Int]) -> Data {
        response(assetID: assetID, decision: "no_match", reason: "no_exact_match", linked: nil, folderIDs: folderIDs)
    }
    private func folderListResponse(folderID: Int, state: String, lastCompleteScanAt: String?) -> Data {
        var coverage: [String: Any] = ["state": state]
        coverage["lastCompleteScanAt"] = lastCompleteScanAt
        return try! JSONSerialization.data(withJSONObject: ["folders": [[
            "folderId": folderID, "state": "available", "coverage": coverage
        ]]])
    }
    private func scanResponse(scanID: String, state: String, coverageState: String? = nil,
                              processed: Int? = nil, total: Int? = nil, errorCode: String? = nil) -> Data {
        var scan: [String: Any] = ["scanId": scanID, "state": state]
        var coverage: [String: Any] = [:]
        if let coverageState { coverage["state"] = coverageState }
        if let processed { coverage["processedCount"] = processed }
        if let total { coverage["totalCount"] = total }
        if !coverage.isEmpty { scan["coverage"] = coverage }
        if let errorCode { scan["lastErrorCode"] = errorCode }
        return try! JSONSerialization.data(withJSONObject: ["scan": scan])
    }
    private func response(assetID: String, decision: String, reason: String, linked: Bool?, folderIDs: [Int]) -> Data {
        let folders = folderIDs.map { ["folderId": $0, "state": "complete-current"] as [String: Any] }
        var result: [String: Any] = ["assetId": assetID, "decision": decision, "reason": reason, "coverage": ["folders": folders]]
        if let linked { result["linked"] = linked }
        return try! JSONSerialization.data(withJSONObject: ["protocol": 1, "results": [result]])
    }
    private func temporaryFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url, options: .atomic)
        return url
    }
}

private final class ReconciliationDiagnosticRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ReconciliationResponseDiagnostic] = []
    var values: [ReconciliationResponseDiagnostic] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
    func append(_ value: ReconciliationResponseDiagnostic) {
        lock.lock(); defer { lock.unlock() }
        storage.append(value)
    }
}

fileprivate struct CapturedRequest: Sendable {
    let method: String?
    let idempotencyKey: String?
    let body: Data?
    let url: String?
}

private actor RecordingTransport: DAVTransport {
    private var responseQueue: [DAVResponse]
    private var captured: [CapturedRequest] = []
    private var failFirst: Bool
    init(responses: [DAVResponse], failFirst: Bool = false) { responseQueue = responses; self.failFirst = failFirst }
    fileprivate func captures() -> [CapturedRequest] { captured }
    func send(_ request: URLRequest, file: URL?) async throws -> DAVResponse {
        captured.append(CapturedRequest(method: request.httpMethod, idempotencyKey: request.value(forHTTPHeaderField: "Idempotency-Key"), body: request.httpBody,
                                        url: request.url?.absoluteString))
        if failFirst { failFirst = false; throw URLError(.timedOut) }
        guard !responseQueue.isEmpty else { throw URLError(.cannotParseResponse) }
        return responseQueue.removeFirst()
    }
    func send(_ request: URLRequest, file: URL?, progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> DAVResponse {
        try await send(request, file: file)
    }
    func send(_ request: URLRequest, file: URL?, kind: DAVRequestKind, progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> DAVResponse {
        try await send(request, file: file)
    }
}

private enum DigestHex {
    static func hex(_ data: Data) -> String {
        CryptoKit.SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
