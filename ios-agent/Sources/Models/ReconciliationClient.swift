import Foundation
import CoreFoundation
import CryptoKit
import InventoryCore

struct ReconciliationFolder: Decodable, Equatable, Identifiable, Sendable {
    struct Coverage: Decodable, Equatable, Sendable {
        let state: String
        let lastCompleteScanAt: String?
        let activeScanId: String?
    }
    let folderId: Int
    let state: String
    let displayName: String?
    let reason: String?
    let coverage: Coverage
    var id: Int { folderId }
    var isAvailable: Bool { state == "available" }
    var lastCompleteDate: Date? { coverage.lastCompleteScanAt.flatMap(ISO8601DateFormatter().date(from:)) }
    var expiresAt: Date? { lastCompleteDate?.addingTimeInterval(24 * 60 * 60) }
    var isNegativeCoverageFresh: Bool {
        coverage.state == "complete" && (expiresAt.map { Date() < $0 } ?? false)
    }
}

struct ReconciliationConfiguration: Equatable, Sendable {
    let folderIDs: [Int]
    init(folderIDs: [Int]) { self.folderIDs = Array(Set(folderIDs)).sorted() }
    var isValid: Bool { !folderIDs.isEmpty && folderIDs.count <= 20 && folderIDs.allSatisfy { $0 > 0 } }
}

enum ReconciliationFallbackChoice: Sendable { case retry, upload, cancel, technicalCancellation }

struct ReconciliationPrompt: Equatable, Sendable {
    let message: String
    let allowsRetry: Bool
}

enum ReconciliationMatchDecision: Equatable, Sendable {
    case exactMatch
    case upload
    case unverified(String)
    case unverifiedRequiresFreshInventory(String)

    var unverifiedMessage: String? {
        switch self {
        case .unverified(let message), .unverifiedRequiresFreshInventory(let message): message
        case .exactMatch, .upload: nil
        }
    }

    var allowsRetryWithCurrentBatch: Bool {
        if case .unverifiedRequiresFreshInventory = self { return false }
        return true
    }
}

struct ReconciliationBatchItem: Codable, Equatable, Sendable {
    let assetID: String
    let uploadID: String
    let bytes: Int64
    let sha256: String
}

struct ReconciliationBatchMember: Codable, Equatable, Sendable {
    let assetID: String
    let uploadID: String
}

struct IOSReconciliationBatchManifest: Codable, Equatable, Sendable {
    let signature: String
    let members: [ReconciliationBatchMember]
    var idempotencyKey: UUID
    var items: [ReconciliationBatchItem]?
    var stagedRelativePaths: [String]
    var updatedAt: Date
    var terminalState: String?
}

/// Durable, protected staging for one bounded reconciliation batch. It persists
/// membership and the request key before HTTP so a relaunch can reconstruct and
/// replay the same batch after re-exporting the selected PhotoKit resources.
actor IOSReconciliationBatchJournal {
    static let maximumAssetCount = 10
    static let maximumPersistedStagedAssetCount = 10
    static let fileProtection: FileProtectionType = .completeUntilFirstUserAuthentication
    static let shared = IOSReconciliationBatchJournal()
    private let rootURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(directoryURL: URL? = nil) {
        let base = directoryURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ApplePhotosConnector", isDirectory: true)
            .appendingPathComponent("reconciliation-staging-v1", isDirectory: true)
        rootURL = base
        encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
        decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
    }

    static func signature(sourceID: String, runID: String, folderIDs: [Int], members: [ReconciliationBatchMember]) -> String {
        let memberText = members.map { "\($0.assetID):\($0.uploadID)" }.joined(separator: "\n")
        let canonical = "\(sourceID)\n\(runID)\n\(Array(Set(folderIDs)).sorted().map(String.init).joined(separator: ","))\n\(memberText)"
        return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func prepare(signature: String, members: [ReconciliationBatchMember]) throws -> IOSReconciliationBatchManifest {
        guard !members.isEmpty, members.count <= Self.maximumAssetCount,
              Set(members.map(\.assetID)).count == members.count,
              members.allSatisfy({ !$0.assetID.isEmpty && !$0.uploadID.isEmpty }) else {
            throw ReconciliationClientError.invalidResponse
        }
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.protectionKey: Self.fileProtection], ofItemAtPath: rootURL.path)
        let url = manifestURL(signature)
        if FileManager.default.fileExists(atPath: url.path) {
            guard let data = try? Data(contentsOf: url),
                  let stored = try? decoder.decode(IOSReconciliationBatchManifest.self, from: data),
                  stored.signature == signature, stored.members == members,
                  stored.terminalState == nil else {
                throw ReconciliationClientError.pendingBatchConflict
            }
            return stored
        }
        let requestedAssetIDs = Set(members.map(\.assetID))
        let manifests = (try? FileManager.default.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil)) ?? []
        for candidateURL in manifests where candidateURL.pathExtension == "json" && candidateURL.lastPathComponent != "\(signature).json" {
            guard let data = try? Data(contentsOf: candidateURL),
                  let pending = try? decoder.decode(IOSReconciliationBatchManifest.self, from: data) else {
                throw ReconciliationClientError.pendingBatchConflict
            }
            if pending.terminalState == "aborted" { continue }
            if !requestedAssetIDs.isDisjoint(with: Set(pending.members.map(\.assetID))) {
                throw ReconciliationClientError.pendingBatchConflict
            }
        }
        let manifest = IOSReconciliationBatchManifest(signature: signature, members: members, idempotencyKey: UUID(),
            items: nil, stagedRelativePaths: [], updatedAt: Date(), terminalState: nil)
        try save(manifest)
        return manifest
    }

    func stage(signature: String, index: Int, sourceURL: URL) throws -> URL {
        guard let manifest = load(signature), manifest.members.indices.contains(index) else { throw ReconciliationClientError.invalidResponse }
        let directory = batchDirectory(signature)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.protectionKey: Self.fileProtection], ofItemAtPath: directory.path)
        let destination = directory.appendingPathComponent(String(format: "asset-%02d.payload", index))
        if !FileManager.default.fileExists(atPath: destination.path),
           stagedFileCount() >= Self.maximumPersistedStagedAssetCount {
            throw ReconciliationClientError.stagingCapacityReached
        }
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.moveItem(at: sourceURL, to: destination)
        try FileManager.default.setAttributes([.protectionKey: Self.fileProtection], ofItemAtPath: destination.path)
        var updated = manifest
        let relative = destination.lastPathComponent
        if updated.stagedRelativePaths.count < manifest.members.count {
            updated.stagedRelativePaths = Array(repeating: "", count: manifest.members.count)
        }
        updated.stagedRelativePaths[index] = relative
        updated.updatedAt = Date()
        try save(updated)
        return destination
    }

    func persistRequest(signature: String, items: [ReconciliationBatchItem]) throws -> UUID {
        guard var manifest = load(signature), items.count == manifest.members.count,
              items.map(\.assetID) == manifest.members.map(\.assetID),
              manifest.stagedRelativePaths.count == manifest.members.count,
              manifest.stagedRelativePaths.allSatisfy({ !$0.isEmpty }) else { throw ReconciliationClientError.invalidResponse }
        if let persistedItems = manifest.items {
            // Once the request might have reached the server, its key is bound
            // to the exact request data. Never rotate the key or silently send
            // changed fingerprints for the same pending logical batch.
            guard persistedItems == items else { throw ReconciliationClientError.pendingBatchConflict }
        } else {
            // The key was created with the batch manifest; first persistence
            // records the request under that same key before any HTTP call.
            manifest.items = items
        }
        manifest.updatedAt = Date()
        try save(manifest)
        return manifest.idempotencyKey
    }

    func manifest(signature: String) -> IOSReconciliationBatchManifest? { load(signature) }
    func stagedFileCount() -> Int {
        guard let enumerator = FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return 0 }
        var count = 0
        for case let url as URL in enumerator where url.pathExtension == "payload" {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            count += 1
        }
        return count
    }
    func stagedFileCount(signature: String) -> Int {
        let directory = batchDirectory(signature)
        return (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))?.count ?? 0
    }

    func complete(signature: String) throws {
        let directory = batchDirectory(signature)
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        let manifest = manifestURL(signature)
        if FileManager.default.fileExists(atPath: manifest.path) { try FileManager.default.removeItem(at: manifest) }
    }

    /// Persist terminal intent immediately after the user's explicit choice.
    /// Do not remove payloads here: workers may still be using them.
    func markUserAbort(signature: String) throws {
        guard var manifest = load(signature) else { return }
        manifest.terminalState = "aborted"
        manifest.updatedAt = Date()
        try save(manifest)
    }

    /// Called only after the worker group has joined. Release the local files
    /// only when the durable manifest confirms the user-aborted terminal state.
    func releaseUserAbortedStaging(signature: String) throws {
        guard load(signature)?.terminalState == "aborted" else { return }
        let directory = batchDirectory(signature)
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    func confirmUserAbort(signature: String) throws {
        try markUserAbort(signature: signature)
        try releaseUserAbortedStaging(signature: signature)
    }

    private func load(_ signature: String) -> IOSReconciliationBatchManifest? {
        guard let data = try? Data(contentsOf: manifestURL(signature)) else { return nil }
        return try? decoder.decode(IOSReconciliationBatchManifest.self, from: data)
    }
    private func save(_ manifest: IOSReconciliationBatchManifest) throws {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let url = manifestURL(manifest.signature)
        try encoder.encode(manifest).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.protectionKey: Self.fileProtection], ofItemAtPath: url.path)
    }
    private func manifestURL(_ signature: String) -> URL { rootURL.appendingPathComponent("\(signature).json") }
    private func batchDirectory(_ signature: String) -> URL { rootURL.appendingPathComponent(signature, isDirectory: true) }
}

enum IOSReconciliationBatchPlanning {
    static let maximumAssetCount = IOSReconciliationBatchJournal.maximumAssetCount
    static let maximumConcurrentUploadCount = 2

    static func chunks<T>(of values: [T], maximum: Int = maximumAssetCount) -> [[T]] {
        guard maximum > 0 else { return [] }
        return stride(from: 0, to: values.count, by: maximum).map { Array(values[$0..<min($0 + maximum, values.count)]) }
    }
}

enum ReconciliationClientError: Error, Equatable {
    case incompatibleServer
    case invalidResponse
    case unavailable
    case scanFailed
    case stagingCapacityReached
    case pendingBatchConflict
}

struct DAVSelectableFolder: Equatable, Identifiable, Sendable {
    let folderID: Int
    let name: String
    let relativePath: String
    var id: Int { folderID }
}

/// Client for the versioned API implemented by server commit 32af9c9.
/// It never logs request bodies, filenames, or fingerprints.
struct IOSReconciliationClient: Sendable {
    let connection: ConnectorConnection
    let transport: any DAVTransport
    private let api = ["index.php", "apps", "apple_photos_connector", "api", "v1"]

    init(connection: ConnectorConnection, transport: any DAVTransport) {
        self.connection = connection
        self.transport = transport
    }

    func requireCapability() async throws {
        let response = try await send(path: api + ["status"], method: "GET")
        guard (200..<300).contains(response.status),
              let object = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              let protocols = object["protocols"] as? [String: Any],
              (protocols["exactContentReconciliation"] as? Int ?? 0) >= 1 else {
            throw ReconciliationClientError.incompatibleServer
        }
    }

    func folders() async throws -> [ReconciliationFolder] {
        let response = try await send(path: api + ["reconciliation-folders"], method: "GET")
        guard (200..<300).contains(response.status),
              let object = try? JSONDecoder().decode(FolderList.self, from: response.data) else { throw ReconciliationClientError.invalidResponse }
        return object.folders
    }

    func addFolder(_ folderID: Int) async throws {
        let response = try await jsonRequest(path: api + ["reconciliation-folders"], method: "POST", body: ["folderId": folderID])
        guard (200..<300).contains(response.status) else { throw ReconciliationClientError.unavailable }
    }

    func removeFolder(_ folderID: Int) async throws {
        let response = try await send(path: api + ["reconciliation-folders", String(folderID)], method: "DELETE")
        guard (200..<300).contains(response.status) else { throw ReconciliationClientError.unavailable }
    }

    func selectableFolders(at path: String = "") async throws -> (current: DAVSelectableFolder, children: [DAVSelectableFolder]) {
        let components = path.split(separator: "/").map(String.init)
        var request = connection.request(path: ["remote.php", "dav", "files", connection.user] + components, method: "PROPFIND")
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("<d:propfind xmlns:d=\"DAV:\" xmlns:nc=\"http://nextcloud.org/ns\"><d:prop><d:resourcetype/><nc:fileid/></d:prop></d:propfind>".utf8)
        let response = try await transport.send(request, file: nil)
        guard response.status == 207 else { throw ReconciliationClientError.unavailable }
        let parsed = try DAVFolderIDParser.parse(response.data, basePath: path)
        guard let current = parsed.first(where: { $0.relativePath == path }) else { throw ReconciliationClientError.invalidResponse }
        return (current, parsed.filter { $0.relativePath != path })
    }

    func scan(_ folderID: Int, waitLimit: TimeInterval = 300) async throws -> Bool {
        var request = connection.request(path: api + ["reconciliation-scans"], method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(UUID().uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["folderId": folderID])
        let start = try await transport.send(request, file: nil)
        guard start.status == 202,
              let envelope = try? JSONDecoder().decode(ScanEnvelope.self, from: start.data) else { throw ReconciliationClientError.scanFailed }
        let deadline = Date().addingTimeInterval(waitLimit)
        while Date() < deadline {
            try Task.checkCancellation()
            let poll = try await send(path: api + ["reconciliation-scans", envelope.scan.scanId], method: "GET")
            guard (200..<300).contains(poll.status),
                  let status = try? JSONDecoder().decode(ScanEnvelope.self, from: poll.data) else { throw ReconciliationClientError.scanFailed }
            switch status.scan.state {
            case "completed": return true
            case "incomplete", "failed": return false
            default: try await Task.sleep(for: .seconds(2))
            }
        }
        return false
    }

    func deleteData(folderID: Int?, idempotencyKey: UUID = UUID(), waitLimit: TimeInterval = 300) async throws {
        let body: [String: Any] = folderID.map { ["scope": "folder", "folderId": $0] } ?? ["scope": "all"]
        var request = connection.request(path: api + ["reconciliation-data", "deletions"], method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(idempotencyKey.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        // Idempotency requires byte-identical replay after an ambiguous timeout.
        // Sorting all JSON object keys makes re-serialization deterministic.
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let started: DAVResponse
        do { started = try await transport.send(request, file: nil) }
        catch { started = try await transport.send(request, file: nil) }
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

    func reconcile(sourceID: String, runID: String, assetID: String, uploadID: String,
                   bytes: Int64, sha256: String, folderIDs: [Int], idempotencyKey: UUID = UUID()) async throws -> ReconciliationMatchDecision {
        let item = ReconciliationBatchItem(assetID: assetID, uploadID: uploadID, bytes: bytes, sha256: sha256)
        return try await reconcileBatch(sourceID: sourceID, runID: runID, items: [item], folderIDs: folderIDs, idempotencyKey: idempotencyKey)[assetID]
            ?? .unverified("Der Server lieferte kein gültiges Prüfergebnis.")
    }

    /// One idempotent HTTP request covers at most ten assets. Any malformed envelope or item set
    /// invalidates the whole response, so no partial/ambiguous result can skip.
    func reconcileBatch(sourceID: String, runID: String, items: [ReconciliationBatchItem],
                        folderIDs: [Int], idempotencyKey: UUID = UUID()) async throws -> [String: ReconciliationMatchDecision] {
        let unsafe = items.reduce(into: [String: ReconciliationMatchDecision]()) { result, item in
            result[item.assetID] = .unverified("Die Antwort konnte nicht sicher geprüft werden.")
        }
        guard !items.isEmpty, items.count <= IOSReconciliationBatchPlanning.maximumAssetCount, Set(items.map(\.assetID)).count == items.count,
              !folderIDs.isEmpty, folderIDs.count <= 20,
              items.allSatisfy({ !$0.assetID.isEmpty && !$0.uploadID.isEmpty && $0.uploadID.utf8.count <= 128 && $0.bytes >= 0 && $0.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil }) else { return unsafe }
        let body: [String: Any] = ["protocol": 1, "sourceId": sourceID, "runId": runID,
                                   "items": items.map { ["assetId": $0.assetID, "uploadId": $0.uploadID, "bytes": $0.bytes, "sha256": $0.sha256] as [String: Any] },
                                   "mode": "skipExactMatches", "folderIds": Array(Set(folderIDs)).sorted()]
        var request = connection.request(path: api + ["uploads", "reconcile"], method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(idempotencyKey.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        // Idempotency requires byte-identical replay after an ambiguous timeout.
        // Sorting all JSON object keys makes re-serialization deterministic.
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        var response: DAVResponse
        do { response = try await transport.send(request, file: nil) }
        catch {
            try Task.checkCancellation()
            // Replay the identical request and key once after an ambiguous transport failure.
            do { response = try await transport.send(request, file: nil) }
            catch {
                try Task.checkCancellation()
                return unsafe
            }
        }
        guard (200..<300).contains(response.status),
              let envelope = try? JSONDecoder().decode(MatchEnvelope.self, from: response.data),
              envelope.protocolVersion == 1, envelope.results.count == items.count,
              Set(envelope.results.map(\.assetId)) == Set(items.map(\.assetID)) else {
            return unsafe
        }
        var decisions: [String: ReconciliationMatchDecision] = [:]
        for result in envelope.results {
            switch result.decision {
            case "match" where result.reason == "exact_match" && result.linked == true:
                decisions[result.assetId] = .exactMatch
            case "no_match" where result.reason == "no_exact_match" && result.hasCompleteCurrentCoverage:
                decisions[result.assetId] = .upload
            case "unverified" where result.reason == "upload_ticket_unavailable":
                decisions[result.assetId] = .unverifiedRequiresFreshInventory(Self.reason(result.reason))
            case "unverified": decisions[result.assetId] = .unverified(Self.reason(result.reason))
            default: decisions[result.assetId] = .unverified("Die Abdeckung oder Verknüpfung wurde nicht bestätigt.")
            }
        }
        return decisions.count == items.count ? decisions : unsafe
    }

    private static func reason(_ value: String?) -> String {
        switch value {
        case "catalog_expired": "Der letzte vollständige Scan ist älter als 24 Stunden."
        case "catalog_incomplete", "catalog_failed", "catalog_not_ready": "Der Scan ist noch nicht vollständig."
        case "catalog_stale": "Der Ordnerinhalt hat sich seit dem Scan geändert."
        case "candidate_changed": "Eine passende Datei hat sich seit der Indexierung geändert."
        case "candidate_limit": "Zu viele mögliche Treffer konnten nicht sicher geprüft werden."
        case "upload_ticket_unavailable": "Das gespeicherte Uploadticket ist abgelaufen oder ungültig; ein Skip ist ausgeschlossen. ‚Mit Upload fortfahren‘ nutzt den normalen Uploadpfad und kann mit diesem Ticket ebenfalls scheitern. Für neue Tickets den Import abbrechen und anschließend neu starten."
        default: "Die Dateien konnten nicht sicher abgeglichen werden."
        }
    }

    private func send(path: [String], method: String) async throws -> DAVResponse {
        try await transport.send(connection.request(path: path, method: method), file: nil)
    }

    private func jsonRequest(path: [String], method: String, body: [String: Any]) async throws -> DAVResponse {
        var request = connection.request(path: path, method: method)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await transport.send(request, file: nil)
    }

    private struct FolderList: Decodable { let folders: [ReconciliationFolder] }
    private struct ScanEnvelope: Decodable { let scan: Scan
        struct Scan: Decodable { let scanId: String; let state: String }
    }
    private struct DeletionEnvelope: Decodable { let deletion: Deletion
        struct Deletion: Decodable { let deletionId: String; let state: String; let confirmed: Bool? }
    }
    private struct MatchEnvelope: Decodable { let protocolVersion: Int; let results: [MatchResult]
        enum CodingKeys: String, CodingKey { case protocolVersion = "protocol"; case results }
    }
    private struct MatchResult: Decodable {
        struct Coverage: Decodable { let folders: [FolderCoverage] }
        struct FolderCoverage: Decodable { let folderId: Int; let state: String }
        let assetId: String; let decision: String; let reason: String?; let linked: Bool?; let coverage: Coverage?
        var hasCompleteCurrentCoverage: Bool {
            guard let folders = coverage?.folders, !folders.isEmpty else { return false }
            return folders.allSatisfy { $0.state == "complete-current" }
        }
    }
}

/// Sends one already staged, deterministic group. Staging is performed before
/// this call and the upload scheduler remains independently capped at two.
actor IOSReconciliationBatcher {
    private let client: IOSReconciliationClient
    private let sourceID: String
    private let runID: String
    private let folderIDs: [Int]
    private let journal: IOSReconciliationBatchJournal

    init(client: IOSReconciliationClient, sourceID: String, runID: String, folderIDs: [Int], journal: IOSReconciliationBatchJournal) {
        self.client = client
        self.sourceID = sourceID
        self.runID = runID
        self.folderIDs = folderIDs
        self.journal = journal
    }

    func reconcile(items: [ReconciliationBatchItem], signature: String) async throws -> [String: ReconciliationMatchDecision] {
        guard !items.isEmpty, items.count <= IOSReconciliationBatchPlanning.maximumAssetCount,
              Set(items.map(\.assetID)).count == items.count else { throw ReconciliationClientError.invalidResponse }
        let key = try await journal.persistRequest(signature: signature, items: items)
        return try await client.reconcileBatch(sourceID: sourceID, runID: runID, items: items,
            folderIDs: folderIDs, idempotencyKey: key)
    }
}

private enum DAVFolderIDParser {
    static func parse(_ data: Data, basePath: String) throws -> [DAVSelectableFolder] {
        let delegate = Delegate(basePath: basePath)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { throw ReconciliationClientError.invalidResponse }
        return delegate.folders
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        let basePath: String
        var folders: [DAVSelectableFolder] = []
        private var href = ""
        private var fileID = ""
        private var current = ""
        private var isCollection = false
        init(basePath: String) { self.basePath = basePath }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
            current = (qName ?? name).lowercased()
            if current.hasSuffix("href") { href = "" }
            if current.hasSuffix("fileid") { fileID = "" }
            if current.hasSuffix("collection") { isCollection = true }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if current.hasSuffix("href") { href += string }
            if current.hasSuffix("fileid") { fileID += string }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
            guard (qName ?? name).lowercased().hasSuffix("response") else { return }
            defer { href = ""; fileID = ""; isCollection = false }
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
