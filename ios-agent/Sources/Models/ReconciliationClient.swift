import Foundation
import CoreFoundation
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

enum ReconciliationFallbackChoice: Sendable { case retry, upload, cancel }

struct ReconciliationPrompt: Equatable, Sendable {
    let message: String
}

enum ReconciliationMatchDecision: Equatable, Sendable {
    case exactMatch
    case upload
    case unverified(String)
}

enum ReconciliationClientError: Error, Equatable {
    case incompatibleServer
    case invalidResponse
    case unavailable
    case scanFailed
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
        guard !folderIDs.isEmpty, folderIDs.count <= 20, bytes >= 0,
              sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { return .unverified("Die Antwort konnte nicht sicher geprüft werden.") }
        let body: [String: Any] = ["protocol": 1, "sourceId": sourceID, "runId": runID,
                                   "items": [["assetId": assetID, "uploadId": uploadID, "bytes": bytes, "sha256": sha256]],
                                   "mode": "skipExactMatches", "folderIds": Array(Set(folderIDs)).sorted()]
        var request = connection.request(path: api + ["uploads", "reconcile"], method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(idempotencyKey.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        var response: DAVResponse
        do { response = try await transport.send(request, file: nil) }
        catch {
            // Replay the identical request and key once after an ambiguous transport failure.
            do { response = try await transport.send(request, file: nil) }
            catch { return .unverified("Die Verbindung zur Abgleichsprüfung ist unklar.") }
        }
        guard (200..<300).contains(response.status),
              let envelope = try? JSONDecoder().decode(MatchEnvelope.self, from: response.data),
              envelope.protocolVersion == 1,
              let result = envelope.results.first, result.assetId == assetID else {
            return .unverified("Der Server lieferte kein gültiges Prüfergebnis.")
        }
        switch result.decision {
        case "match" where result.reason == "exact_match" && result.linked == true:
            return .exactMatch
        case "no_match" where result.reason == "no_exact_match" && result.hasCompleteCurrentCoverage:
            return .upload
        case "unverified": return .unverified(Self.reason(result.reason))
        default: return .unverified("Die Abdeckung oder Verknüpfung wurde nicht bestätigt.")
        }
    }

    private static func reason(_ value: String?) -> String {
        switch value {
        case "catalog_expired": "Der letzte vollständige Scan ist älter als 24 Stunden."
        case "catalog_incomplete", "catalog_failed", "catalog_not_ready": "Der Scan ist noch nicht vollständig."
        case "catalog_stale": "Der Ordnerinhalt hat sich seit dem Scan geändert."
        case "candidate_changed": "Eine passende Datei hat sich seit der Indexierung geändert."
        case "candidate_limit": "Zu viele mögliche Treffer konnten nicht sicher geprüft werden."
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
