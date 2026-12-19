import Foundation
import InventoryCore

typealias ReconciliationFolder = InventoryCore.ReconciliationFolder
typealias ReconciliationConfiguration = InventoryCore.ReconciliationConfiguration
typealias ReconciliationMatchDecision = InventoryCore.ReconciliationMatchDecision
typealias ReconciliationBatchItem = InventoryCore.ReconciliationBatchItem
typealias ReconciliationBatchMember = InventoryCore.ReconciliationBatchMember
typealias ReconciliationClientError = InventoryCore.ReconciliationClientError
typealias DAVSelectableFolder = InventoryCore.DAVSelectableFolder
typealias IOSReconciliationClient = InventoryCore.ReconciliationAPIClient

enum IOSReconciliationDiagnostics {
    static func sink() -> (@Sendable (ReconciliationResponseDiagnostic) -> Void)? {
        #if DEBUG
        return { diagnostic in
            let result = ["match", "no_match", "unverified"].contains(diagnostic.resultStatus)
                ? diagnostic.resultStatus : "other"
            let matchType = ["exact_match", "no_exact_match"].contains(diagnostic.matchType ?? "")
                ? diagnostic.matchType! : "other"
            let linked = diagnostic.linked.map(String.init) ?? "unknown"
            print("APC RECONCILIATION httpStatus=\(diagnostic.httpStatus) resultStatus=\(result) matchType=\(matchType) linked=\(linked)")
        }
        #else
        return nil
        #endif
    }
}

extension ReconciliationMatchDecision {
    var unverifiedMessage: String? {
        switch self {
        case .unverified(let reason): NSLocalizedString(messageKey(for: reason), comment: "Reconciliation could not be safely verified")
        case .unverifiedRequiresFreshInventory(let reason): NSLocalizedString(messageKey(for: reason), comment: "A new inventory is required before retrying reconciliation")
        case .exactMatch, .upload: nil
        }
    }

    private func messageKey(for reason: String) -> String {
        switch reason {
        case "catalog_expired": "Fehlende Treffer sind bis zu einem vollständigen, aktuellen Scan unsicher."
        case "catalog_incomplete", "catalog_failed", "catalog_not_ready": "Der Hintergrundscan kann einige Zeit dauern. Unvollständige Ergebnisse führen niemals automatisch zum Überspringen."
        case "catalog_stale": "Kein fehlender Treffer wird aus einem alten, unvollständigen oder unklaren Scan abgeleitet. Mit Upload fortfahren lädt nur die ungeklärten Dateien normal hoch."
        case "candidate_changed": "Nur eine bestätigte Bytegleichheit darf übersprungen werden. Unsichere Dateien werden erst nach deiner Entscheidung normal hochgeladen."
        case "candidate_limit": "Der Hintergrundscan kann einige Zeit dauern. Unvollständige Ergebnisse führen niemals automatisch zum Überspringen."
        case "upload_ticket_unavailable": "Das gespeicherte Uploadticket ist abgelaufen oder ungültig. Ein Überspringen ist ausgeschlossen; der normale Uploadpfad kann ebenfalls scheitern. Brich den Import ab und starte ihn neu, damit neue Tickets ausgestellt werden."
        case "invalid_response", "unverified": "Kein fehlender Treffer wird aus einem alten, unvollständigen oder unklaren Scan abgeleitet. Mit Upload fortfahren lädt nur die ungeklärten Dateien normal hoch."
        default: reason
        }
    }
}

enum ReconciliationFallbackChoice: Sendable { case retry, upload, cancel, technicalCancellation }

struct ReconciliationPrompt: Equatable, Sendable {
    let message: String
    let allowsRetry: Bool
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
        ReconciliationBatchPolicy.signature(sourceID: sourceID, runID: runID, folderIDs: folderIDs, members: members)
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
    static let maximumAssetCount = ReconciliationBatchPolicy.maximumAssetCount
    static let maximumConcurrentUploadCount = 2

    static func chunks<T>(of values: [T], maximum: Int = maximumAssetCount) -> [[T]] {
        ReconciliationBatchPolicy.chunks(of: values, maximum: maximum)
    }
}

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
