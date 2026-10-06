import Foundation
import InventoryCore
import MacAgentSupport

actor UploadCoordinator {
    enum DisplayStatus: String, Sendable {
        case uploading, uploaded, alreadyInCloud, failed, open
        var label: String {
            switch self {
            case .uploading: L10n.text("uploadRunning")
            case .uploaded: L10n.text("assetUploaded")
            case .alreadyInCloud: L10n.text("assetAlreadyInCloud")
            case .failed: L10n.text("failed")
            case .open: L10n.text("assetOpen")
            }
        }
    }
    struct DisplayItem: Identifiable, Sendable {
        let id: String
        let filename: String
        let source: String
        let target: String?
        let status: DisplayStatus
        let error: UploadFailure?
    }
    struct RunSummary: Sendable {
        let uploadedImages: Int; let uploadedVideos: Int; let uploadedOther: Int
        let alreadyInCloudImages: Int; let alreadyInCloudVideos: Int; let alreadyInCloudOther: Int
        let failed: Int
        let finalProgress: Progress
        var shouldCloseProgressSheet: Bool { failed == 0 }
    }
    struct Progress: Sendable {
        let completed: Int; let total: Int; let filename: String?; let failed: Bool
        let cancelled: Bool
        let items: [DisplayItem]
        var finished: Bool { completed >= total }
        var activityLabelKey: String {
            if total == 0 { return "noNewUploads" }
            if !finished { return "preparingUploads" }
            return failed ? "uploadFailureUnknown" : "uploadComplete"
        }
        var summaryText: String {
            let uploaded = items.filter { $0.status == .uploaded }.count
            let known = items.filter { $0.status == .alreadyInCloud }.count
            let failed = items.filter { $0.status == .failed }.count
            let summary = L10n.format("importRunSummary", uploaded, items.count, known, failed)
            guard cancelled else { return summary }
            let notProcessed = max(0, items.count - uploaded - known - failed)
            return "\(summary) \(L10n.format("notProcessedCount", notProcessed))"
        }
        func markingCancelled() -> Progress {
            Progress(completed: completed, total: total, filename: filename, failed: false, cancelled: true,
                items: items.map { item in
                    guard item.status == .uploading else { return item }
                    return DisplayItem(id: item.id, filename: item.filename, source: item.source,
                        target: item.target, status: .open, error: nil)
                })
        }
    }
    static let maxConcurrentUploads = 3
    private struct UploadJob: Sendable { let index: Int; let entry: InventoryReply.Entry }
    private struct UploadOutcome: Sendable { let job: UploadJob; let result: SingleUploadResult }
    private actor DisplayProgressState {
        var items: [DisplayItem]; var completed: Int; let total: Int
        init(items: [DisplayItem], completed: Int, total: Int) { self.items = items; self.completed = completed; self.total = total }
        func updateStatus(index: Int, status: DisplayStatus, target: String? = nil, error: UploadFailure? = nil) {
            let old = items[index]
            items[index] = DisplayItem(id: old.id, filename: old.filename, source: old.source,
                target: target ?? old.target, status: status, error: error)
        }
        func complete() { completed += 1 }
        func snapshot(filename: String? = nil, failed: Bool = false) -> Progress {
            Progress(completed: completed, total: total, filename: filename, failed: failed || items.contains { $0.status == .failed }, cancelled: false, items: items)
        }
    }
    enum SingleUploadResult: Sendable {
        case success(path: String, filename: String, contentAlreadyPresent: Bool)
        case failed(filename: String?, error: UploadFailure)
        case cancelled
    }
    private struct Targets: UploadTargetProvider {
        let owner: UploadCoordinator
        let sourceId: String
        let runId: String
        let uploadId: String
        let assetId: String
        let folder: String
        let connection: ConnectorConnection
        let debug: (@Sendable (String) -> Void)?
        func prepare(identity: ContentIdentity) async throws -> UploadTarget {
            debug?("upload.prepare.start")
            UploadDiagnostics.trace(action: "prepare.begin", runID: runId, uploadID: uploadId, assetID: assetId)
            do {
                let data = try await owner.post(["sourceId": sourceId, "runId": runId, "uploadId": uploadId,
                                            "bytes": identity.bytes, "sha256": identity.sha256, "folder": folder], endpoint: "uploads/prepare", connection: connection)
                debug?("Response uploads/prepare · responseBytes=\(data.count)")
                UploadDiagnostics.trace(action: "prepare.end", runID: runId, uploadID: uploadId, assetID: assetId, http: 200, code: nil)
                return try JSONDecoder().decode(UploadTarget.self, from: data)
            } catch is CancellationError { throw CancellationError() }
            catch {
                let details = UploadCoordinator.serverErrorDetails(error)
                UploadDiagnostics.trace(action: "prepare.end", runID: runId, uploadID: uploadId, assetID: assetId,
                                        http: details.status, code: details.code)
                throw UploadFailure.capture(error, stage: .target)
            }
        }
    }
    struct InventoryReply: Decodable {
        struct Entry: Decodable, Sendable {
            struct Ticket: Decodable, Sendable { let uploadId: String; let assetId: String }
            let state: String
            let upload: Ticket?
        }
        let runId: String
        let assets: [Entry]
    }
    struct Receipt: Codable {
        let server: String
        let user: String
        let sourceId: String
        let runId: String
        let uploadId: String
        let assetId: String?
        let path: String
    }
    enum RunError: Error { case alreadyRunning }
    private var running = false
    private let gate: SettingsWorkGate
    private let exporter: any PhotoOriginalExporting
    private let transport: any DAVTransport
    private let receiptURL: URL
    private let inventoryAttemptStore: InventoryAttemptStore

    private func debugLog(_ message: String) { debugSink?(message) }
    private var debugSink: (@Sendable (String) -> Void)?
    init(exporter: any PhotoOriginalExporting = PhotoOriginalExporter(), transport: any DAVTransport = NetworkTransport(), gate: SettingsWorkGate = .shared, receiptURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Apple Photos Connector/upload-receipts.json"), inventoryAttemptStore: InventoryAttemptStore = InventoryAttemptStore()) {
        self.receiptURL = receiptURL
        self.inventoryAttemptStore = inventoryAttemptStore
        self.gate = gate
        self.exporter = exporter
        self.transport = transport
    }
    private struct UploadTraceContext: Sendable {
        let runID: String
        let uploadID: String
        let assetID: String
    }

    private func post(_ body: [String: Any], endpoint: String, connection: ConnectorConnection,
                      trace: UploadTraceContext? = nil) async throws -> Data {
        var request = connection.request(path: ["index.php", "apps", "apple_photos_connector", "api", "v1"] + endpoint.split(separator: "/").map(String.init), method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        debugLog("Request POST · endpoint=/\(endpoint) · payloadBytes=\(request.httpBody?.count ?? 0)")
        if endpoint == "inventory" { debugLog("inventory.request.sent") }
        var response: DAVResponse
        var attempt = 0
        while true {
        UploadDiagnostics.log("inventory.request.begin", count: (body["assets"] as? [[String: Any]])?.count)
        do {
            debugLog("NETWORK_REQUEST_BEGIN kind=\(endpoint) url=/\(endpoint) attempt=\(attempt + 1)")
            response = try await transport.send(request, file: nil)
            UploadDiagnostics.log("inventory.response.received", bytes: Int64(response.data.count), retry: attempt, status: response.status)
            debugLog("NETWORK_REQUEST_END kind=\(endpoint) status=\(response.status)")
        } catch let error as CancellationError {
            if endpoint == "inventory" { debugLog("inventory.request.cancelled") }
            throw error
        } catch {
            let nsError = error as NSError
            if case let UploadError.http(status) = error {
                debugLog("NETWORK_HTTP_ERROR kind=\(endpoint) status=\(status)")
            } else if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut {
                debugLog("NETWORK_TIMEOUT kind=\(endpoint)")
            } else {
                debugLog("NETWORK_ERROR kind=\(endpoint) error=\(nsError.domain):\(nsError.code)")
            }
            if endpoint == "inventory" {
                if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut {
                    debugLog("inventory.request.timeout")
                }
                debugLog("inventory.request.error category=network")
            }
            if let trace {
                let details = Self.serverErrorDetails(error)
                UploadDiagnostics.trace(action: Self.traceEndAction(for: endpoint), runID: trace.runID, uploadID: trace.uploadID,
                                        assetID: trace.assetID, http: details.status, code: details.code)
            }
            throw error
        }
        debugLog("Response POST · endpoint=/\(endpoint) · status=\(response.status) · responseBytes=\(response.data.count)")
        if endpoint == "inventory" {
            debugLog("inventory.response.received")
            debugLog("inventory.request.status=\(response.status)")
        }
        if endpoint == "uploads/prepare" { debugLog("upload.prepare.status=\(response.status)") }
        if endpoint == "uploads/complete" { debugLog("upload.complete.status=\(response.status)") }
        if response.status != 200 {
            let retryable = response.status == 503 || (response.status == 409 && endpoint == "inventory")
            if retryable, attempt == 0,
               (endpoint == "inventory" || endpoint == "uploads/prepare" || endpoint == "uploads/complete") {
                attempt += 1
                UploadDiagnostics.log("inventory.retry", retry: attempt, status: response.status)
                try await Task.sleep(for: .milliseconds(150))
                continue
            }
            if endpoint == "inventory" { debugLog("inventory.request.error category=http") }
            if endpoint == "uploads/prepare", let object = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any], let code = object["code"] as? String,
               ["invalid_folder", "content_changed", "invalid_ticket", "target_conflict", "invalid_request", "unknown"].contains(code) {
                debugLog("upload.prepare.error=\(code)")
            }
            debugLog("Response error · endpoint=/\(endpoint) · responseBytes=\(response.data.count)")
            if endpoint == "uploads/complete" { debugLog("upload.complete.error category=http") }
            let object = (try? JSONDecoder().decode(ServerErrorBody.self, from: response.data))
            if let trace {
                UploadDiagnostics.trace(action: Self.traceEndAction(for: endpoint), runID: trace.runID, uploadID: trace.uploadID,
                                        assetID: trace.assetID, http: response.status, code: object?.code)
            }
            throw UploadError.server(ServerErrorInfo(status: response.status, message: object?.error, code: object?.code, runId: object?.runId))
        }
        if let trace {
            UploadDiagnostics.trace(action: Self.traceEndAction(for: endpoint), runID: trace.runID, uploadID: trace.uploadID,
                                    assetID: trace.assetID, http: response.status, code: nil)
        }
        if endpoint == "uploads/complete" { debugLog("upload.complete.http.success") }
        return response.data
        }
    }

    private func requireInventoryProtocolV2(connection: ConnectorConnection) async throws {
        var request = connection.request(path: ["index.php", "apps", "apple_photos_connector", "api", "v1", "status"], method: "GET")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let response: DAVResponse
        do { response = try await transport.send(request, file: nil) }
        catch let error as UploadError {
            guard case let .http(status) = error else { throw error }
            if status == 401 || status == 403 { throw UploadError.http(status) }
            if status == 404 { throw UploadError.unsupportedServerProtocol }
            throw error
        } catch { throw error }
        guard (200..<300).contains(response.status) else {
            if response.status == 401 || response.status == 403 { throw UploadError.http(response.status) }
            if response.status == 404 { throw UploadError.unsupportedServerProtocol }
            throw UploadError.http(response.status)
        }
        guard let status = try? JSONDecoder().decode(APCStatusResponse.self, from: response.data), status.supportsIdempotentInventory else {
            throw UploadError.unsupportedServerProtocol
        }
    }

    private func postInventoryV2(_ attempt: PersistedInventoryAttempt, connection: ConnectorConnection, assetCount: Int) async throws -> Data {
        var request = connection.request(path: ["index.php", "apps", "apple_photos_connector", "api", "v2", "inventory"], method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(attempt.idempotencyKey.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = attempt.payload
        let runPrefix = String(attempt.idempotencyKey.uuidString.prefix(8))
        let started = ContinuousClock.now
        let payload = (try? JSONSerialization.jsonObject(with: attempt.payload) as? [String: Any])
        let actualCount = (payload?["assets"] as? [[String: Any]])?.count ?? assetCount
        debugLog("inventory.v2.request.start assets=\(actualCount) bytes=\(attempt.payload.count) run=\(runPrefix)")
        UploadDiagnostics.log("inventory.v2.request.begin", bytes: Int64(attempt.payload.count), count: actualCount)
        do {
            let response = try await transport.send(request, file: nil)
            guard (200..<300).contains(response.status) else {
                if response.status == 408 || response.status >= 500 { throw UploadError.inventoryOutcomeUnknown }
                throw UploadError.http(response.status)
            }
            try await inventoryAttemptStore.saveResponse(response.data, for: attempt.idempotencyKey)
            debugLog("inventory.v2.request.end status=\(response.status) duration=\(started.duration(to: .now)) responseBytes=\(response.data.count) run=\(runPrefix)")
            UploadDiagnostics.log("inventory.v2.response.end", bytes: Int64(response.data.count), status: response.status)
            return response.data
        } catch let UploadError.http(status) where status == 408 || status >= 500 {
            debugLog("inventory.v2.request.unknown status=\(status) duration=\(started.duration(to: .now)) run=\(runPrefix)")
            throw UploadError.inventoryOutcomeUnknown
        } catch let error as URLError where Self.isTransientConnectivity(error) {
            debugLog("inventory.v2.request.unknown category=transport duration=\(started.duration(to: .now)) run=\(runPrefix)")
            throw UploadError.inventoryOutcomeUnknown
        } catch is CancellationError { throw CancellationError() }
        catch { throw error }
    }

    private static func isTransientConnectivity(_ error: URLError) -> Bool {
        [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .dnsLookupFailed].contains(error.code)
    }

    private struct ServerErrorBody: Decodable { let error: String?; let code: String?; let runId: String? }
    private func save(_ receipts: [Receipt]) throws {
        try FileManager.default.createDirectory(at: receiptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(receipts).write(to: receiptURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: receiptURL.path)
    }
    private func confirm(_ receipt: Receipt, connection: ConnectorConnection) async throws {
        UploadDiagnostics.trace(action: "complete.begin", runID: receipt.runId, uploadID: receipt.uploadId,
                                assetID: receipt.assetId ?? "none", result: "uploaded")
        _ = try await post(["sourceId": receipt.sourceId, "runId": receipt.runId, "uploadId": receipt.uploadId,
                           "status": "uploaded", "path": receipt.path], endpoint: "uploads/complete", connection: connection,
                           trace: UploadTraceContext(runID: receipt.runId, uploadID: receipt.uploadId, assetID: receipt.assetId ?? "none"))
    }

    private func uploadAsset(index: Int, entry: InventoryReply.Entry, assetsData: Data, sourceId: String,
                             connection: ConnectorConnection, targetRoot: String, runId: String, debug: (@Sendable (String) -> Void)?,
                             displayState: DisplayProgressState, folderCoordinator: WebDAVFolderCoordinator, progress: (@Sendable (Progress) -> Void)?) async -> SingleUploadResult {
        var currentFilename: String?
        var stage: UploadFailure.Stage = .preparation
        do {
            try Task.checkCancellation()
            guard let assets = try JSONSerialization.jsonObject(with: assetsData) as? [[String: Any]],
                  let local = assets[index]["localIdentifier"] as? String,
                  let filename = assets[index]["filename"] as? String else { throw UploadError.invalidFilename }
            currentFilename = filename
            debug?("PREPARE_START assetID=\(local) file=\(filename)")
            try await gate.checkpoint()
            try Task.checkCancellation()
            debug?("upload.export.start")
            UploadDiagnostics.log("photo-export.begin")
            stage = .export
            let resource = try await exporter.export(localIdentifier: local)
            let exportedBytes = (try? FileManager.default.attributesOfItem(atPath: resource.url.path)[.size] as? NSNumber)?.int64Value
            UploadDiagnostics.log("photo-export.end", bytes: exportedBytes)
            try Task.checkCancellation()
            stage = .preparation
            debug?("upload.export.success")
            defer { try? FileManager.default.removeItem(at: resource.url.deletingLastPathComponent()) }
            guard resource.filename == filename else { throw UploadError.invalidFilename }
            let assetDate = (assets[index]["creationDate"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
            let resolution = await CaptureDateResolver().resolve(file: resource.url, assetDate: assetDate)
            let calendar = Calendar(identifier: .gregorian)
            let year = calendar.component(.year, from: resolution.date)
            let month = calendar.component(.month, from: resolution.date)
            let baseFolder = targetRoot
            let targets = Targets(owner: self, sourceId: sourceId.lowercased(), runId: runId, uploadId: entry.upload!.uploadId,
                                  assetId: entry.upload!.assetId,
                                  folder: "\(baseFolder)/\(String(format: "%04d", year))/\(String(format: "%02d", month))",
                                  connection: connection, debug: debug)
            try await gate.checkpoint()
            try Task.checkCancellation()
            let uploadDebug: (@Sendable (String) -> Void)? = { message in
                debug?(message)
                if message == "upload.put.start" {
                    UploadDiagnostics.log("webdav-put.begin")
                    UploadDiagnostics.trace(action: "transfer.begin", runID: runId, uploadID: entry.upload!.uploadId, assetID: entry.upload!.assetId)
                }
                if message.hasPrefix("upload.put.status=") {
                    UploadDiagnostics.log("webdav-put.end")
                    let statusText = String(message.dropFirst("upload.put.status=".count))
                    let status = Int(statusText)
                    UploadDiagnostics.trace(action: "transfer.end", runID: runId, uploadID: entry.upload!.uploadId,
                                            assetID: entry.upload!.assetId, result: status.map { (200..<300).contains($0) ? "uploaded" : "failed" } ?? "failed")
                }
            }
            let prepared = try await WebDAVUploader(connection: connection, transport: UploadDisplayTransport(base: transport), debug: uploadDebug)
                .uploadWithTarget(file: resource.url, filename: filename, assetId: entry.upload!.assetId, captureDate: resolution.date, targets: targets, targetRoot: baseFolder, folderCoordinator: folderCoordinator,
                    contentIdentityDiagnostics: { event in
                        switch event {
                        case .begin: UploadDiagnostics.log("content-hash.begin")
                        case .progress(let bytes): UploadDiagnostics.log("content-hash.progress", bytes: bytes)
                        case .end: UploadDiagnostics.log("content-hash.end")
                        }
                    })
            debug?("upload.put.success")
            let alreadyPresent = prepared.state == "contentAlreadyPresent"
            if alreadyPresent {
                UploadDiagnostics.trace(action: "transfer.end", runID: runId, uploadID: entry.upload!.uploadId,
                                        assetID: entry.upload!.assetId, result: "already-present")
            }
            return .success(path: prepared.path, filename: filename, contentAlreadyPresent: alreadyPresent)
        } catch is CancellationError {
            debug?("upload.put.cancelled")
            return .cancelled
        } catch {
            let ns = error as NSError
            let category: String
            if case UploadError.http = error { category = "http" }
            else if ns.domain == NSURLErrorDomain { category = "transport" }
            else if error is UploadError { category = "unexpected-response" }
            else { category = "filesystem" }
            debug?("upload.put.failed category=\(category)")
            if case let UploadError.http(status) = error { debug?("upload.put.http.status=\(status)") }
            debug?("upload.put.error.domain=\(ns.domain)")
            debug?("upload.put.error.code=\(ns.code)")
            return .failed(filename: currentFilename, error: UploadFailure.capture(error, stage: stage))
        }
    }

    func run(json: String, connection: ConnectorConnection, targetRoot: String? = nil, progress: (@Sendable (Progress) -> Void)? = nil, debug: (@Sendable (String) -> Void)? = nil, onUploaded: (@Sendable (String) -> Void)? = nil) async throws -> RunSummary {
        guard !running else { throw RunError.alreadyRunning }
        do {
            return try await performRun(json: json, connection: connection, targetRoot: targetRoot, progress: progress, debug: debug, onUploaded: onUploaded)
        } catch is CancellationError { throw CancellationError() }
        catch {
            // Inventory/receipt failures happen before per-asset jobs exist.
            // Keep every selected medium visible even when that early stage fails.
            if let document = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
               let assets = document["assets"] as? [[String: Any]] {
                let outcomeUnknown: Bool
                if case UploadError.inventoryOutcomeUnknown = error { outcomeUnknown = true } else { outcomeUnknown = false }
                let failure = outcomeUnknown ? nil : UploadFailure.capture(error, stage: .inventory)
                let items = assets.enumerated().map { index, asset in
                    let filename = asset["filename"] as? String ?? L10n.text("file")
                    return DisplayItem(id: String(index), filename: filename, source: filename, target: nil, status: outcomeUnknown ? .open : .failed, error: failure)
                }
                progress?(Progress(completed: outcomeUnknown ? 0 : items.count, total: items.count, filename: nil, failed: !outcomeUnknown, cancelled: false, items: items))
            }
            throw error
        }
    }

    private func performRun(json: String, connection: ConnectorConnection, targetRoot: String?, progress: (@Sendable (Progress) -> Void)?, debug: (@Sendable (String) -> Void)?, onUploaded: (@Sendable (String) -> Void)?) async throws -> RunSummary {
        guard !running else { throw RunError.alreadyRunning }
        running = true
        defer { running = false }
        UploadDiagnostics.log("upload.enter")
        try await gate.checkpoint()
        let targetRoot = targetRoot ?? TargetDirectoryPreferences().path
        UploadDiagnostics.log("inventory.encode.begin", bytes: Int64(json.utf8.count))
        let canonicalJSON = try InventoryJSON.deduplicating(json).json
        UploadDiagnostics.log("inventory.encode.end", bytes: Int64(canonicalJSON.utf8.count))
        debugSink = debug
        debug?("upload.coordinator.entered")
        var receipts = FileManager.default.fileExists(atPath: receiptURL.path)
            ? try JSONDecoder().decode([Receipt].self, from: Data(contentsOf: receiptURL)) : []
        var reconciledReceiptUploadIDs = Set<String>()
        // Reconcile successful PUTs before asking for new work; no second upload after a lost ACK response.
        for receipt in receipts where receipt.server == connection.base.absoluteString && receipt.user == connection.user {
            do {
                try await confirm(receipt, connection: connection)
                reconciledReceiptUploadIDs.insert(receipt.uploadId)
                receipts.removeAll { $0.uploadId == receipt.uploadId }
                try save(receipts)
            } catch let error as UploadError where Self.isStaleReceiptError(error) {
                debug?("upload.receipt.stale target-missing")
                receipts.removeAll { $0.uploadId == receipt.uploadId }
                try save(receipts)
            }
        }
        guard let document = try JSONSerialization.jsonObject(with: Data(canonicalJSON.utf8)) as? [String: Any],
              let source = document["source"] as? [String: Any], let sourceId = source["sourceId"] as? String,
              let assets = document["assets"] as? [[String: Any]] else { throw UploadError.invalidResponse }
        let inventoryDocument = document
        debug?("inventory.payload.assets=\(assets.count)")
        if assets.isEmpty { debug?("upload.outcome=empty-inventory") }
        let requestData = try JSONSerialization.data(withJSONObject: inventoryDocument)
        let attempt = try await inventoryAttemptStore.prepare(server: connection.base.absoluteString, username: connection.user,
            sourceID: sourceId.lowercased(), payload: requestData)
        try await requireInventoryProtocolV2(connection: connection)
        try await gate.checkpoint()
        let inventoryData: Data
        if let savedResponse = attempt.response {
            inventoryData = savedResponse
            debug?("inventory.v2.response.restored run=\(attempt.idempotencyKey.uuidString.prefix(8)) bytes=\(savedResponse.count)")
        } else {
            inventoryData = try await postInventoryV2(attempt, connection: connection, assetCount: assets.count)
        }
        debug?("Response inventory v2 · responseBytes=\(inventoryData.count)")
        debug?("inventory.response.decode.start")
        UploadDiagnostics.log("inventory.response.decode.begin", bytes: Int64(inventoryData.count))
        let reply: InventoryReply
        do {
            reply = try JSONDecoder().decode(InventoryReply.self, from: inventoryData)
        } catch {
            debug?("inventory.response.decode.error")
            throw error
        }
        debug?("inventory.response.decode.success")
        UploadDiagnostics.log("inventory.response.decode.end", count: reply.assets.count)
        guard reply.assets.count == assets.count else {
            debug?("inventory.response.validation.error reason=count")
            throw UploadError.invalidResponse
        }
        guard reply.assets.allSatisfy({ ($0.state == "new" && $0.upload != nil) || ($0.state == "known" && $0.upload == nil) }) else {
            debug?("inventory.response.validation.error reason=state_ticket")
            debug?("upload.queue.skipped reason=invalid_response")
            throw UploadError.invalidResponse
        }
        for entry in reply.assets {
            if let ticket = entry.upload, reconciledReceiptUploadIDs.contains(ticket.uploadId) {
                _ = await inventoryAttemptStore.markAssetCompleted(ticket.assetId, for: attempt.idempotencyKey)
            }
        }
        var completedAssetIDs = await inventoryAttemptStore.completedAssets(for: attempt.idempotencyKey)
        let jobs: [UploadJob] = reply.assets.enumerated().compactMap { index, entry in
            debug?("inventory.response.state=\(entry.state)")
            debug?("inventory.response.ticket=\(entry.upload != nil)")
            guard entry.state == "new", entry.upload != nil else {
                debug?("upload.queue.skipped reason=\(entry.state == "known" ? "known" : "no_ticket")")
                return nil
            }
            if let assetID = entry.upload?.assetId, completedAssetIDs.contains(assetID) {
                debug?("upload.queue.skipped reason=locally-confirmed")
                return nil
            }
            debug?("upload.queue.added")
            return UploadJob(index: index, entry: entry)
        }
        let totalUploads = reply.assets.filter { $0.state == "new" }.count
        let assetMetadata = assets.map { asset in
            (mediaType: asset["mediaType"] as? String, cloudIdentifier: asset["cloudIdentifier"] as? String,
             localIdentifier: asset["localIdentifier"] as? String)
        }
        let completedAssetIndices = Set(reply.assets.enumerated().compactMap { index, entry -> Int? in
            guard let ticket = entry.upload, completedAssetIDs.contains(ticket.assetId) else { return nil }
            return index
        })
        var completedUploads = completedAssetIndices.count
        var uploaded = completedUploads
        var uploadedImages = completedAssetIndices.filter { assetMetadata[$0].mediaType == "image" }.count
        var uploadedVideos = completedAssetIndices.filter { assetMetadata[$0].mediaType == "video" }.count
        var uploadedOther = completedUploads - uploadedImages - uploadedVideos
        var alreadyInCloudImages = 0
        var alreadyInCloudVideos = 0
        var alreadyInCloudOther = 0
        var failed = 0
        let displayItems: [DisplayItem] = reply.assets.enumerated().map { index, entry in
            let filename = assets[index]["filename"] as? String ?? L10n.text("file")
            if entry.state == "known" {
                return DisplayItem(id: String(index), filename: filename,
                    source: filename, target: nil, status: .alreadyInCloud, error: nil)
            }
            if let ticket = entry.upload, completedAssetIDs.contains(ticket.assetId) {
                return DisplayItem(id: String(index), filename: filename,
                    source: filename, target: nil, status: .uploaded, error: nil)
            }
            return DisplayItem(id: String(index), filename: filename,
                source: filename, target: nil, status: .uploading, error: nil)
        }
        let displayState = DisplayProgressState(items: displayItems, completed: completedUploads, total: totalUploads)
        let folderCoordinator = WebDAVFolderCoordinator()
        progress?(await displayState.snapshot())

        var nextJob = 0
        let assetsData = try JSONSerialization.data(withJSONObject: assets)
        await withTaskGroup(of: UploadOutcome.self) { group in
            var active = 0
            func scheduleNext() {
                guard nextJob < jobs.count else { return }
                let job = jobs[nextJob]
                nextJob += 1
                active += 1
                UploadDiagnostics.trace(action: "ticket", runID: reply.runId, uploadID: job.entry.upload!.uploadId,
                                        assetID: job.entry.upload!.assetId, state: "new")
                group.addTask { [self] in
                    let outcome = await uploadAsset(index: job.index, entry: job.entry, assetsData: assetsData,
                        sourceId: sourceId, connection: connection, targetRoot: targetRoot, runId: reply.runId, debug: debug,
                        displayState: displayState, folderCoordinator: folderCoordinator, progress: progress)
                    return UploadOutcome(job: job, result: outcome)
                }
            }
            while nextJob < jobs.count || active > 0 {
                // Drain completed jobs (and persist receipts) even while paused.
                // Only an empty group waits for resumption, then refills once.
                if active == 0 {
                    do { try await gate.checkpoint() }
                    catch { group.cancelAll(); break }
                }
                while active < Self.maxConcurrentUploads && nextJob < jobs.count
                    && !gate.isPaused && !Task.isCancelled {
                    scheduleNext()
                }
                guard active > 0 else {
                    if Task.isCancelled { break }
                    continue
                }
                guard let outcome = await group.next() else { break }
                active -= 1
                let ticket = outcome.job.entry.upload!
                switch outcome.result {
                case .cancelled:
                    UploadDiagnostics.trace(action: "client.final", runID: reply.runId, uploadID: ticket.uploadId,
                                            assetID: ticket.assetId, result: "cancelled")
                    group.cancelAll()
                    break
                case let .success(path, filename, contentAlreadyPresent):
                    if contentAlreadyPresent {
                        if await inventoryAttemptStore.markAssetCompleted(ticket.assetId, for: attempt.idempotencyKey) {
                            completedAssetIDs.insert(ticket.assetId)
                        }
                        let mediaType = assetMetadata[outcome.job.index].mediaType
                        if mediaType == "image" { alreadyInCloudImages += 1 }
                        else if mediaType == "video" { alreadyInCloudVideos += 1 }
                        else { alreadyInCloudOther += 1 }
                        completedUploads += 1
                        await displayState.updateStatus(index: outcome.job.index, status: .alreadyInCloud, target: path)
                        await displayState.complete()
                        progress?(await displayState.snapshot(filename: filename))
                        continue
                    }
                    let receipt = Receipt(server: connection.base.absoluteString, user: connection.user,
                        sourceId: sourceId.lowercased(), runId: reply.runId, uploadId: ticket.uploadId, assetId: ticket.assetId, path: path)
                    var completionStage: UploadFailure.Stage = .receipt
                    do {
                        debug?("upload.complete.request.status=success")
                        receipts.append(receipt)
                        try save(receipts)
                        completionStage = .completion
                        try await confirm(receipt, connection: connection)
                        completionStage = .receipt
                        guard await inventoryAttemptStore.markAssetCompleted(ticket.assetId, for: attempt.idempotencyKey) else {
                            throw UploadError.invalidResponse
                        }
                        completedAssetIDs.insert(ticket.assetId)
                        receipts.removeAll { $0.uploadId == ticket.uploadId }
                        try save(receipts)
                        uploaded += 1
                        if let identity = assetMetadata[outcome.job.index].cloudIdentifier {
                            onUploaded?(identity)
                        } else if let identity = assetMetadata[outcome.job.index].localIdentifier {
                            onUploaded?("local:\(identity)")
                        }
                        let mediaType = assetMetadata[outcome.job.index].mediaType
                        if mediaType == "image" { uploadedImages += 1 }
                        else if mediaType == "video" { uploadedVideos += 1 }
                        else { uploadedOther += 1 }
                        completedUploads += 1
                        await displayState.updateStatus(index: outcome.job.index, status: .uploaded, target: path)
                        await displayState.complete()
                        progress?(await displayState.snapshot(filename: filename))
                        UploadDiagnostics.trace(action: "client.final", runID: reply.runId, uploadID: ticket.uploadId,
                                                assetID: ticket.assetId, result: "uploaded")
                    } catch is CancellationError {
                        group.cancelAll()
                        break
                    } catch {
                        failed += 1
                        completedUploads += 1
                        let failure = UploadFailure.capture(error, stage: completionStage)
                        await displayState.updateStatus(index: outcome.job.index, status: .failed, target: path, error: failure)
                        await displayState.complete()
                        debug?("Upload completion failed · \(failure.technicalDetail)")
                        progress?(await displayState.snapshot(filename: filename, failed: true))
                        UploadDiagnostics.trace(action: "client.final", runID: reply.runId, uploadID: ticket.uploadId,
                                                assetID: ticket.assetId, result: "failed")
                    }
                case let .failed(filename, error):
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    do {
                        debug?("upload.complete.request.status=failed")
                        UploadDiagnostics.trace(action: "complete.begin", runID: reply.runId, uploadID: ticket.uploadId,
                                                assetID: ticket.assetId, result: "failed")
                        _ = try await post(["sourceId": sourceId.lowercased(), "runId": reply.runId,
                            "uploadId": ticket.uploadId, "status": "failed"], endpoint: "uploads/complete", connection: connection,
                            trace: UploadTraceContext(runID: reply.runId, uploadID: ticket.uploadId, assetID: ticket.assetId))
                    } catch is CancellationError {
                        group.cancelAll()
                        break
                    } catch { debug?("Upload failure acknowledgement failed · error=\(error.localizedDescription)") }
                    failed += 1
                    completedUploads += 1
                    await displayState.updateStatus(index: outcome.job.index, status: .failed, error: error)
                    await displayState.complete()
                    debug?("Upload failed · error=\(error)")
                    progress?(await displayState.snapshot(filename: filename, failed: true))
                    UploadDiagnostics.trace(action: "client.final", runID: reply.runId, uploadID: ticket.uploadId,
                                            assetID: ticket.assetId, result: "failed")
                }
            }
        }
        try Task.checkCancellation()
        let newCount = reply.assets.filter { $0.state == "new" }.count
        let knownCount = reply.assets.filter { $0.state == "known" }.count
        for (index, entry) in reply.assets.enumerated() where entry.state == "known" {
            switch assetMetadata[index].mediaType {
            case "image": alreadyInCloudImages += 1
            case "video": alreadyInCloudVideos += 1
            default: alreadyInCloudOther += 1
            }
        }
        debug?("Inventory decoded · assets=\(reply.assets.count) · new=\(newCount) · known=\(knownCount) · uploadTickets=\(totalUploads)")
        debug?("upload.counter.uploaded=\(uploaded)")
        debug?("upload.outcome=\(failed > 0 ? "failed" : (uploaded > 0 ? "success" : "nothingToDo"))")
        let summary = RunSummary(uploadedImages: uploadedImages, uploadedVideos: uploadedVideos, uploadedOther: uploadedOther,
            alreadyInCloudImages: alreadyInCloudImages, alreadyInCloudVideos: alreadyInCloudVideos, alreadyInCloudOther: alreadyInCloudOther, failed: failed, finalProgress: await displayState.snapshot())
        if failed == 0 { try await inventoryAttemptStore.remove(attempt.idempotencyKey) }
        return summary
    }

    private static func isStaleReceiptError(_ error: UploadError) -> Bool {
        guard case let .server(info) = error else { return false }
        return info.code == "upload_target_missing"
    }

    private static func serverErrorDetails(_ error: any Error) -> (status: Int?, code: String?) {
        switch error {
        case let UploadError.server(info): return (info.status, info.code)
        case let UploadError.http(status): return (status, nil)
        default: return (nil, nil)
        }
    }

    private static func traceEndAction(for endpoint: String) -> String {
        switch endpoint {
        case "uploads/prepare": return "prepare.end"
        case "uploads/complete": return "complete.end"
        default: return "\(endpoint).end"
        }
    }
}

enum ImportProgressLifecycle {
    static func shouldClearAfterImport(_ progress: UploadCoordinator.Progress, albumSyncSucceeded: Bool) -> Bool {
        progress.finished && !progress.failed && albumSyncSucceeded
    }
}
