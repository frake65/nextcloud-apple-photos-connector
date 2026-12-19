import Foundation
import CryptoKit

/// Server-owned comparison-folder state. Kept in InventoryCore so iOS and macOS
/// consume the same response contract and freshness rules.
public struct ReconciliationFolder: Decodable, Equatable, Identifiable, Sendable {
    public struct Coverage: Decodable, Equatable, Sendable {
        public let state: String
        public let lastCompleteScanAt: String?
        public let activeScanId: String?
        public init(state: String, lastCompleteScanAt: String? = nil, activeScanId: String? = nil) {
            self.state = state; self.lastCompleteScanAt = lastCompleteScanAt; self.activeScanId = activeScanId
        }
    }

    public let folderId: Int
    public let state: String
    public let displayName: String?
    public let reason: String?
    public let coverage: Coverage
    public var id: Int { folderId }
    public var isAvailable: Bool { state == "available" }
    public var lastCompleteDate: Date? { coverage.lastCompleteScanAt.flatMap(Self.parseServerDate) }
    public var expiresAt: Date? { lastCompleteDate?.addingTimeInterval(Self.coverageLifetime) }
    public static let coverageLifetime: TimeInterval = 24 * 60 * 60
    public var isNegativeCoverageFresh: Bool { isNegativeCoverageFresh(at: Date()) }
    public func isNegativeCoverageFresh(at now: Date = Date()) -> Bool {
        coverage.state == "complete" && (expiresAt.map { now < $0 } ?? false)
    }
    private static func parseServerDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

public enum FingerprintScanState: String, Codable, Equatable, Sendable {
    case queued, running, completed, incomplete, failed, timedOut, unknown

    public var isTerminal: Bool {
        self == .completed || self == .incomplete || self == .failed
    }

    fileprivate static func serverValue(_ value: String) -> Self {
        switch value.lowercased() {
        case "queued": .queued
        case "running": .running
        case "completed": .completed
        case "incomplete": .incomplete
        case "failed": .failed
        default: .unknown
        }
    }
}

public enum FingerprintCoverageState: String, Codable, Equatable, Sendable {
    case complete, completeCurrent, incomplete, partial, stale, unknown

    fileprivate static func serverValue(_ value: String) -> Self {
        switch value.lowercased() {
        case "complete": .complete
        case "complete-current", "complete_current": .completeCurrent
        case "incomplete": .incomplete
        case "partial": .partial
        case "stale": .stale
        default: .unknown
        }
    }
}

/// Only recognized server error identifiers are retained or shown. Arbitrary
/// server text is discarded so filenames, paths, and other details cannot leak.
public enum FingerprintScanErrorCode: String, Codable, Equatable, Sendable {
    case folderUnavailable = "folder_unavailable"
    case fileChanged = "file_changed"
    case fileUnreadable = "file_unreadable"
    case unsupportedFile = "unsupported_file"
    case leaseLost = "lease_lost"
    case workerFailed = "worker_failed"
    case scanInterrupted = "scan_interrupted"
    case cursorInvalid = "cursor_invalid"
    case resourceLimit = "resource_limit"
    case permissionDenied = "permission_denied"
    case unknown

    fileprivate static func serverValue(_ value: String?) -> Self? {
        guard let value, !value.isEmpty else { return nil }
        return Self(rawValue: value) ?? .unknown
    }
}

public struct FingerprintScanCoverage: Codable, Equatable, Sendable {
    public let state: FingerprintCoverageState
    public let processedCount: Int?
    public let totalCount: Int?
    public let indexedCount: Int?
    public let unsupportedCount: Int?
    public let unreadableCount: Int?

    public init(state: FingerprintCoverageState = .unknown, processedCount: Int? = nil,
                totalCount: Int? = nil, indexedCount: Int? = nil,
                unsupportedCount: Int? = nil, unreadableCount: Int? = nil) {
        self.state = state
        self.processedCount = Self.nonnegative(processedCount)
        self.totalCount = Self.nonnegative(totalCount)
        self.indexedCount = Self.nonnegative(indexedCount)
        self.unsupportedCount = Self.nonnegative(unsupportedCount)
        self.unreadableCount = Self.nonnegative(unreadableCount)
    }

    public var summary: String {
        var parts: [String] = []
        switch state {
        case .complete, .completeCurrent: parts.append("Abdeckung vollständig")
        case .incomplete: parts.append("Abdeckung unvollständig")
        case .partial: parts.append("Abdeckung teilweise")
        case .stale: parts.append("Abdeckung veraltet")
        case .unknown: break
        }
        if let processedCount, let totalCount { parts.append("\(processedCount) von \(totalCount) Dateien verarbeitet") }
        else if let indexedCount { parts.append("\(indexedCount) Dateien indexiert") }
        if let unsupportedCount, unsupportedCount > 0 { parts.append("\(unsupportedCount) nicht unterstützt") }
        if let unreadableCount, unreadableCount > 0 { parts.append("\(unreadableCount) nicht lesbar") }
        return parts.isEmpty ? "Abdeckungsdetails vom Server nicht verfügbar" : parts.joined(separator: " · ")
    }

    private enum CodingKeys: String, CodingKey {
        case state, processedCount, processedFiles, processed, totalCount, totalFiles, total
        case indexedCount, indexedFiles, indexed, unsupportedCount, unsupportedFiles, unreadableCount, unreadableFiles
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawState = try container.decodeIfPresent(String.self, forKey: .state) ?? ""
        state = FingerprintCoverageState.serverValue(rawState)
        processedCount = Self.firstInt(in: container, keys: [.processedCount, .processedFiles, .processed])
        totalCount = Self.firstInt(in: container, keys: [.totalCount, .totalFiles, .total])
        indexedCount = Self.firstInt(in: container, keys: [.indexedCount, .indexedFiles, .indexed])
        unsupportedCount = Self.firstInt(in: container, keys: [.unsupportedCount, .unsupportedFiles])
        unreadableCount = Self.firstInt(in: container, keys: [.unreadableCount, .unreadableFiles])
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(state.rawValue, forKey: .state)
        try container.encodeIfPresent(processedCount, forKey: .processedCount)
        try container.encodeIfPresent(totalCount, forKey: .totalCount)
        try container.encodeIfPresent(indexedCount, forKey: .indexedCount)
        try container.encodeIfPresent(unsupportedCount, forKey: .unsupportedCount)
        try container.encodeIfPresent(unreadableCount, forKey: .unreadableCount)
    }

    private static func firstInt(in container: KeyedDecodingContainer<CodingKeys>, keys: [CodingKeys]) -> Int? {
        for key in keys where container.contains(key) {
            if let value = try? container.decode(Int.self, forKey: key), value >= 0 { return value }
        }
        return nil
    }

    private static func nonnegative(_ value: Int?) -> Int? { value.flatMap { $0 >= 0 ? $0 : nil } }
}

public struct FingerprintScanStatus: Codable, Equatable, Sendable {
    public let scanID: String
    public let state: FingerprintScanState
    /// The last server state is retained when the local polling window expires.
    public let lastServerState: FingerprintScanState?
    public let coverage: FingerprintScanCoverage
    public let errorCode: FingerprintScanErrorCode?

    public init(scanID: String, state: FingerprintScanState, lastServerState: FingerprintScanState? = nil,
                coverage: FingerprintScanCoverage = FingerprintScanCoverage(), errorCode: FingerprintScanErrorCode? = nil) {
        self.scanID = scanID
        self.state = state
        self.lastServerState = lastServerState
        self.coverage = coverage
        self.errorCode = errorCode
    }

    public var isTerminal: Bool { state.isTerminal }

    public var userMessage: String {
        switch state {
        case .queued: return "Scan ist vorgemerkt. " + coverage.summary
        case .running: return "Scan läuft. " + coverage.summary
        case .completed: return "Scan abgeschlossen. " + coverage.summary
        case .incomplete: return "Scan unvollständig. " + coverage.summary + errorSuffix
        case .failed: return "Scan fehlgeschlagen. " + coverage.summary + errorSuffix
        case .timedOut:
            let lastState = lastServerState.map(Self.stateLabel) ?? "unbekannt"
            return "Die Statusabfrage wurde nach fünf Minuten beendet; der Scan kann weiterlaufen (letzter Serverstatus: \(lastState)). " + coverage.summary
        case .unknown: return "Der Serverstatus ist unbekannt. " + coverage.summary
        }
    }

    private var errorSuffix: String {
        guard let errorCode else { return "" }
        return " Fehlercode: \(errorCode.rawValue)."
    }

    private static func stateLabel(_ state: FingerprintScanState) -> String {
        switch state {
        case .queued: "vorgemerkt"
        case .running: "läuft"
        case .completed: "abgeschlossen"
        case .incomplete: "unvollständig"
        case .failed: "fehlgeschlagen"
        case .timedOut: "Zeitlimit erreicht"
        case .unknown: "unbekannt"
        }
    }

    fileprivate func timedOut() -> Self {
        Self(scanID: scanID, state: .timedOut,
             lastServerState: state == .timedOut ? lastServerState : state,
             coverage: coverage, errorCode: errorCode)
    }
}

public struct ReconciliationConfiguration: Equatable, Sendable {
    public let folderIDs: [Int]
    public init(folderIDs: [Int]) { self.folderIDs = Array(Set(folderIDs)).sorted() }
    public var isValid: Bool { !folderIDs.isEmpty && folderIDs.count <= ReconciliationBatchPolicy.maximumFolderCount && folderIDs.allSatisfy { $0 > 0 } }
}

/// A decision can skip only when the shared validator returns `exactMatch`.
public enum ReconciliationMatchDecision: Equatable, Sendable {
    case exactMatch
    case upload
    case unverified(String)
    case unverifiedRequiresFreshInventory(String)

    public var maySkipUpload: Bool {
        if case .exactMatch = self { return true }
        return false
    }
    public var allowsRetryWithCurrentBatch: Bool {
        if case .unverifiedRequiresFreshInventory = self { return false }
        return true
    }
}

public struct ReconciliationBatchItem: Codable, Equatable, Sendable {
    public let assetID: String
    public let uploadID: String
    public let bytes: Int64
    public let sha256: String
    public init(assetID: String, uploadID: String, bytes: Int64, sha256: String) {
        self.assetID = assetID; self.uploadID = uploadID; self.bytes = bytes; self.sha256 = sha256
    }
}

public struct ReconciliationBatchMember: Codable, Equatable, Sendable {
    public let assetID: String
    public let uploadID: String
    public init(assetID: String, uploadID: String) { self.assetID = assetID; self.uploadID = uploadID }
}

public enum ReconciliationBatchPolicy {
    /// The installed APC server accepts 20. Keep the client at the measured,
    /// lower limit of ten until a new benchmark justifies changing it.
    public static let maximumAssetCount = 10
    public static let maximumFolderCount = 20
    /// Stable identity for persisted client-side batches. The canonical format
    /// intentionally matches the iOS journal's pre-Shared implementation.
    public static func signature(sourceID: String, runID: String, folderIDs: [Int], members: [ReconciliationBatchMember]) -> String {
        let memberText = members.map { "\($0.assetID):\($0.uploadID)" }.joined(separator: "\n")
        let canonical = "\(sourceID)\n\(runID)\n\(Array(Set(folderIDs)).sorted().map(String.init).joined(separator: ","))\n\(memberText)"
        return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public static func chunks<Element>(of values: [Element], maximum: Int = maximumAssetCount) -> [[Element]] {
        guard maximum > 0 else { return [] }
        return stride(from: 0, to: values.count, by: maximum).map { Array(values[$0..<min($0 + maximum, values.count)]) }
    }
}

public enum ReconciliationClientError: Error, Equatable, Sendable {
    case incompatibleServer
    case invalidResponse
    case unavailable
    case scanFailed
    case stagingCapacityReached
    case pendingBatchConflict
}

public struct DAVSelectableFolder: Equatable, Identifiable, Sendable {
    public let folderID: Int
    public let name: String
    public let relativePath: String
    public var id: Int { folderID }
    public init(folderID: Int, name: String, relativePath: String) {
        self.folderID = folderID; self.name = name; self.relativePath = relativePath
    }
}

/// Safe, identifier-free reconciliation diagnostics. It intentionally contains
/// only the four response fields approved for local debug/test capture.
public struct ReconciliationResponseDiagnostic: Equatable, Sendable {
    public let httpStatus: Int
    public let resultStatus: String
    public let matchType: String?
    public let linked: Bool?

    public init(httpStatus: Int, resultStatus: String, matchType: String?, linked: Bool?) {
        self.httpStatus = httpStatus
        self.resultStatus = resultStatus
        self.matchType = matchType
        self.linked = linked
    }
}

/// Portable APC API client shared by iOS and macOS. Its only positive skip
/// decision is a server-confirmed exact match with an active external link.
public struct ReconciliationAPIClient: Sendable {
    private let connection: ConnectorConnection
    private let transport: any DAVTransport
    private let diagnosticSink: (@Sendable (ReconciliationResponseDiagnostic) -> Void)?
    private let api = ["index.php", "apps", "apple_photos_connector", "api", "v1"]

    public init(connection: ConnectorConnection, transport: any DAVTransport,
                diagnosticSink: (@Sendable (ReconciliationResponseDiagnostic) -> Void)? = nil) {
        self.connection = connection; self.transport = transport; self.diagnosticSink = diagnosticSink
    }

    private func emitDiagnostic(_ diagnostic: ReconciliationResponseDiagnostic) {
        #if DEBUG
        diagnosticSink?(diagnostic)
        #endif
    }

    public func requireCapability() async throws {
        let response = try await send(path: api + ["status"], method: "GET")
        guard (200..<300).contains(response.status),
              let object = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              let protocols = object["protocols"] as? [String: Any],
              (protocols["exactContentReconciliation"] as? Int ?? 0) >= 1 else {
            throw ReconciliationClientError.incompatibleServer
        }
    }

    public func folders() async throws -> [ReconciliationFolder] {
        let response = try await send(path: api + ["reconciliation-folders"], method: "GET")
        guard (200..<300).contains(response.status),
              let object = try? JSONDecoder().decode(FolderList.self, from: response.data) else { throw ReconciliationClientError.invalidResponse }
        return object.folders
    }

    /// Reuses a complete, current folder scan. A forced scan remains available
    /// through `scan(_:)` for the explicit “scan now” action.
    public func ensureFreshScan(_ folderID: Int, folderStatuses: [ReconciliationFolder]? = nil,
                                now: Date = Date(), idempotencyKey: UUID = UUID(),
                                waitLimit: TimeInterval = 300) async throws -> Bool {
        let statuses: [ReconciliationFolder]
        if let folderStatuses { statuses = folderStatuses }
        else { statuses = try await folders() }
        guard let folder = statuses.first(where: { $0.folderId == folderID }), folder.isAvailable else {
            throw ReconciliationClientError.unavailable
        }
        if folder.isNegativeCoverageFresh(at: now) { return true }
        return try await scan(folderID, idempotencyKey: idempotencyKey, waitLimit: waitLimit).state == .completed
    }

    public func addFolder(_ folderID: Int) async throws {
        let response = try await jsonRequest(path: api + ["reconciliation-folders"], method: "POST", body: ["folderId": folderID])
        guard (200..<300).contains(response.status) else { throw ReconciliationClientError.unavailable }
    }

    public func removeFolder(_ folderID: Int) async throws {
        let response = try await send(path: api + ["reconciliation-folders", String(folderID)], method: "DELETE")
        guard (200..<300).contains(response.status) else { throw ReconciliationClientError.unavailable }
    }

    public func selectableFolders(at path: String = "") async throws -> (current: DAVSelectableFolder, children: [DAVSelectableFolder]) {
        let components = path.split(separator: "/").map(String.init)
        var request = connection.request(path: ["remote.php", "dav", "files", connection.user] + components, method: "PROPFIND")
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        // Nextcloud currently serves file IDs in the ownCloud DAV namespace.
        request.httpBody = Data("<d:propfind xmlns:d=\"DAV:\" xmlns:oc=\"http://owncloud.org/ns\"><d:prop><d:resourcetype/><oc:fileid/></d:prop></d:propfind>".utf8)
        let response = try await transport.send(request, file: nil)
        guard response.status == 207 else { throw ReconciliationClientError.unavailable }
        let parsed = try DAVSelectableFolderParser.parse(response.data, basePath: path)
        guard let current = parsed.first(where: { $0.relativePath == path }) else { throw ReconciliationClientError.invalidResponse }
        return (current, parsed.filter { $0.relativePath != path })
    }

    /// Starts a bounded server scan. The caller can persist `scanID` before
    /// polling, then resume it later with `scanStatus(_:)` without another POST.
    public func startScan(_ folderID: Int, idempotencyKey: UUID = UUID()) async throws -> FingerprintScanStatus {
        var request = connection.request(path: api + ["reconciliation-scans"], method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(idempotencyKey.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["folderId": folderID], options: [.sortedKeys])
        let start: DAVResponse
        do { start = try await transport.send(request, file: nil) }
        catch {
            try Task.checkCancellation()
            start = try await transport.send(request, file: nil)
        }
        guard start.status == 202, let envelope = try? JSONDecoder().decode(ScanEnvelope.self, from: start.data) else { throw ReconciliationClientError.scanFailed }
        guard UUID(uuidString: envelope.scan.scanId) != nil else { throw ReconciliationClientError.invalidResponse }
        return envelope.scan.status
    }

    /// Reads one existing scan. This is a GET only and never creates or resumes
    /// work on the server.
    public func scanStatus(_ scanID: String) async throws -> FingerprintScanStatus {
        guard UUID(uuidString: scanID) != nil else { throw ReconciliationClientError.invalidResponse }
        let response = try await send(path: api + ["reconciliation-scans", scanID], method: "GET")
        guard (200..<300).contains(response.status),
              let envelope = try? JSONDecoder().decode(ScanEnvelope.self, from: response.data) else {
            throw ReconciliationClientError.scanFailed
        }
        return envelope.scan.status
    }

    /// Polls the same scan until terminal state or a local wait limit. A timeout
    /// is a local observation, not a server-side state transition.
    public func waitForScan(_ initialStatus: FingerprintScanStatus, waitLimit: TimeInterval = 300) async throws -> FingerprintScanStatus {
        let deadline = Date().addingTimeInterval(max(0, waitLimit))
        var latest = initialStatus
        while !latest.isTerminal {
            try Task.checkCancellation()
            guard Date() < deadline else { return latest.timedOut() }
            latest = try await scanStatus(latest.scanID)
            if latest.isTerminal { return latest }
            let remaining = deadline.timeIntervalSinceNow
            if remaining > 0 { try await Task.sleep(for: .seconds(min(2, remaining))) }
        }
        return latest
    }

    /// Convenience for callers that intentionally start a new scan and wait.
    /// UI callers should use `startScan` and persist its ID before polling.
    public func scan(_ folderID: Int, idempotencyKey: UUID = UUID(), waitLimit: TimeInterval = 300) async throws -> FingerprintScanStatus {
        let started = try await startScan(folderID, idempotencyKey: idempotencyKey)
        return try await waitForScan(started, waitLimit: waitLimit)
    }

    /// Returns only after the server confirms deletion completion. Retries reuse
    /// the exact URLRequest (including the same key and serialized body).
    public func deleteData(folderID: Int?, idempotencyKey: UUID = UUID(), waitLimit: TimeInterval = 300) async throws {
        let body: [String: Any] = folderID.map { ["scope": "folder", "folderId": $0] } ?? ["scope": "all"]
        var request = connection.request(path: api + ["reconciliation-data", "deletions"], method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(idempotencyKey.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let started: DAVResponse
        do { started = try await transport.send(request, file: nil) }
        catch { try Task.checkCancellation(); started = try await transport.send(request, file: nil) }
        guard started.status == 202, let envelope = try? JSONDecoder().decode(DeletionEnvelope.self, from: started.data) else { throw ReconciliationClientError.unavailable }
        let deadline = Date().addingTimeInterval(waitLimit)
        while Date() < deadline {
            try Task.checkCancellation()
            let response = try await send(path: api + ["reconciliation-data", "deletions", envelope.deletion.deletionId], method: "GET")
            guard (200..<300).contains(response.status), let status = try? JSONDecoder().decode(DeletionEnvelope.self, from: response.data) else { throw ReconciliationClientError.unavailable }
            switch status.deletion.state {
            case "completed" where status.deletion.confirmed == true: return
            case "completed": throw ReconciliationClientError.invalidResponse
            case "failed": throw ReconciliationClientError.unavailable
            default: try await Task.sleep(for: .seconds(2))
            }
        }
        throw ReconciliationClientError.unavailable
    }

    public func reconcile(sourceID: String, runID: String, assetID: String, uploadID: String,
                          bytes: Int64, sha256: String, folderIDs: [Int], idempotencyKey: UUID = UUID()) async throws -> ReconciliationMatchDecision {
        let item = ReconciliationBatchItem(assetID: assetID, uploadID: uploadID, bytes: bytes, sha256: sha256)
        return try await reconcileBatch(sourceID: sourceID, runID: runID, items: [item], folderIDs: folderIDs, idempotencyKey: idempotencyKey)[assetID]
            ?? .unverified("invalid_response")
    }

    /// At most ten assets per request (server limit: twenty). Any malformed or
    /// incomplete envelope makes every asset unverified, so it cannot skip.
    public func reconcileBatch(sourceID: String, runID: String, items: [ReconciliationBatchItem],
                               folderIDs: [Int], idempotencyKey: UUID = UUID()) async throws -> [String: ReconciliationMatchDecision] {
        let unsafe = items.reduce(into: [String: ReconciliationMatchDecision]()) { $0[$1.assetID] = .unverified("invalid_response") }
        guard !items.isEmpty, items.count <= ReconciliationBatchPolicy.maximumAssetCount,
              Set(items.map(\.assetID)).count == items.count,
              !folderIDs.isEmpty, folderIDs.count <= ReconciliationBatchPolicy.maximumFolderCount,
              Set(folderIDs).count == folderIDs.count, folderIDs.allSatisfy({ $0 > 0 }),
              UUID(uuidString: sourceID) != nil, UUID(uuidString: runID) != nil,
              items.allSatisfy({ Int($0.assetID).map { $0 > 0 } == true && !$0.uploadID.isEmpty && $0.uploadID.utf8.count <= 128 && $0.bytes >= 0 && $0.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil }) else { return unsafe }

        let body: [String: Any] = ["protocol": 1, "sourceId": sourceID.lowercased(), "runId": runID.lowercased(),
                                   "items": items.map { ["assetId": $0.assetID, "uploadId": $0.uploadID, "bytes": $0.bytes, "sha256": $0.sha256] as [String: Any] },
                                   "mode": "skipExactMatches", "folderIds": folderIDs.sorted()]
        var request = connection.request(path: api + ["uploads", "reconcile"], method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(idempotencyKey.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let response: DAVResponse
        do { response = try await transport.send(request, file: nil) }
        catch {
            try Task.checkCancellation()
            do { response = try await transport.send(request, file: nil) }
            catch { try Task.checkCancellation(); return unsafe }
        }
        guard (200..<300).contains(response.status),
              let envelope = try? JSONDecoder().decode(MatchEnvelope.self, from: response.data),
              envelope.protocolVersion == 1, envelope.results.count == items.count,
              Set(envelope.results.map(\.assetId)) == Set(items.map(\.assetID)) else {
            emitDiagnostic(ReconciliationResponseDiagnostic(httpStatus: response.status,
                resultStatus: "invalid_response", matchType: nil, linked: nil))
            return unsafe
        }
        for result in envelope.results {
            emitDiagnostic(ReconciliationResponseDiagnostic(httpStatus: response.status,
                resultStatus: result.decision, matchType: result.reason, linked: result.linked))
        }
        var decisions: [String: ReconciliationMatchDecision] = [:]
        let selectedFolders = Set(folderIDs)
        for result in envelope.results {
            switch result.decision {
            case "match" where result.reason == "exact_match" && result.linked == true:
                decisions[result.assetId] = .exactMatch
            case "no_match" where result.reason == "no_exact_match" && result.hasCompleteCurrentCoverage(matching: selectedFolders):
                decisions[result.assetId] = .upload
            case "unverified" where result.reason == "upload_ticket_unavailable":
                decisions[result.assetId] = .unverifiedRequiresFreshInventory("upload_ticket_unavailable")
            case "unverified": decisions[result.assetId] = .unverified(result.reason ?? "unverified")
            default: decisions[result.assetId] = .unverified("invalid_response")
            }
        }
        return decisions.count == items.count ? decisions : unsafe
    }

    private func send(path: [String], method: String) async throws -> DAVResponse {
        try await transport.send(connection.request(path: path, method: method), file: nil)
    }
    private func jsonRequest(path: [String], method: String, body: [String: Int]) async throws -> DAVResponse {
        var request = connection.request(path: path, method: method)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return try await transport.send(request, file: nil)
    }

    private struct FolderList: Decodable { let folders: [ReconciliationFolder] }
    private struct ScanEnvelope: Decodable {
        let scan: Scan
        struct Scan: Decodable {
            let scanId: String
            let state: String
            let coverage: FingerprintScanCoverage?
            let lastErrorCode: String?
            let errorCode: String?

            enum CodingKeys: String, CodingKey { case scanId, state, coverage, lastErrorCode, errorCode }

            var status: FingerprintScanStatus {
                let parsedState = FingerprintScanState.serverValue(state)
                return FingerprintScanStatus(scanID: scanId, state: parsedState,
                    lastServerState: parsedState, coverage: coverage ?? FingerprintScanCoverage(),
                    errorCode: FingerprintScanErrorCode.serverValue(lastErrorCode ?? errorCode))
            }
        }
    }
    private struct DeletionEnvelope: Decodable { let deletion: Deletion; struct Deletion: Decodable { let deletionId: String; let state: String; let confirmed: Bool? } }
    private struct MatchEnvelope: Decodable {
        let protocolVersion: Int; let results: [MatchResult]
        enum CodingKeys: String, CodingKey { case protocolVersion = "protocol"; case results }
    }
    private struct MatchResult: Decodable {
        struct Coverage: Decodable { let folders: [FolderCoverage] }
        struct FolderCoverage: Decodable { let folderId: Int; let state: String }
        let assetId: String; let decision: String; let reason: String?; let linked: Bool?; let coverage: Coverage?
        func hasCompleteCurrentCoverage(matching selected: Set<Int>) -> Bool {
            guard let folders = coverage?.folders, folders.count == selected.count,
                  Set(folders.map(\.folderId)) == selected else { return false }
            return folders.allSatisfy { $0.state == "complete-current" }
        }
    }
}

public enum DAVSelectableFolderParser {
    public static func parse(_ data: Data, basePath: String) throws -> [DAVSelectableFolder] {
        let delegate = Delegate(basePath: basePath)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        guard parser.parse() else { throw ReconciliationClientError.invalidResponse }
        return delegate.folders
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        let basePath: String
        var folders: [DAVSelectableFolder] = []
        private var href = ""
        private var fileID = ""
        private var capture: String?
        private var isCollection = false
        init(basePath: String) { self.basePath = basePath }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
            switch name.lowercased() {
            case "href": href = ""; capture = "href"
            case "fileid":
                guard namespaceURI == "http://owncloud.org/ns" || namespaceURI == "http://nextcloud.org/ns" else { capture = nil; return }
                fileID = ""; capture = "fileid"
            case "collection": isCollection = true
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if capture == "href" { href += string }
            else if capture == "fileid" { fileID += string }
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
            let element = name.lowercased()
            if element == "href" || element == "fileid" { capture = nil }
            guard element == "response" else { return }
            defer { href = ""; fileID = ""; isCollection = false; capture = nil }
            guard isCollection, let id = Int(fileID.trimmingCharacters(in: .whitespacesAndNewlines)), id > 0,
                  let url = URL(string: href.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
            let decoded = url.path.removingPercentEncoding ?? url.path
            let pieces = decoded.split(separator: "/").map(String.init)
            guard let marker = pieces.firstIndex(of: "files"), pieces.count >= marker + 2 else { return }
            let relative = pieces.dropFirst(marker + 2).joined(separator: "/")
            let name = relative.split(separator: "/").last.map(String.init) ?? "Alle Dateien"
            folders.append(DAVSelectableFolder(folderID: id, name: name, relativePath: relative))
        }
    }
}
