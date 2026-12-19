import Foundation
import InventoryCore

struct PersistedInventoryAttempt: Codable, Sendable {
    let idempotencyKey: UUID
    let server: String
    let username: String
    let sourceID: String
    let payload: Data
    var response: Data? = nil
    var completedAssetIDs: Set<String>? = nil
}

actor InventoryAttemptStore {
    private let fileURL: URL
    private var attempts: [PersistedInventoryAttempt]

    init(fileURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Apple Photos Connector/inventory-attempts-v1.json")) {
        self.fileURL = fileURL
        attempts = (try? JSONDecoder().decode([PersistedInventoryAttempt].self, from: Data(contentsOf: fileURL))) ?? []
    }

    func prepare(server: String, username: String, sourceID: String, payload: Data) throws -> PersistedInventoryAttempt {
        if let exact = attempts.first(where: { $0.server == server && $0.username == username && $0.sourceID == sourceID && $0.payload == payload }) { return exact }
        if attempts.contains(where: { $0.server == server && $0.username == username && $0.sourceID == sourceID && $0.response == nil }) {
            throw UploadError.inventoryOutcomeUnknown
        }
        let attempt = PersistedInventoryAttempt(idempotencyKey: UUID(), server: server, username: username, sourceID: sourceID, payload: payload)
        attempts.append(attempt); try persist(); return attempt
    }

    func saveResponse(_ response: Data, for key: UUID) throws {
        guard let index = attempts.firstIndex(where: { $0.idempotencyKey == key }) else { return }
        attempts[index].response = response
        try persist()
    }

    @discardableResult
    func markAssetCompleted(_ assetID: String, for key: UUID) -> Bool {
        guard let index = attempts.firstIndex(where: { $0.idempotencyKey == key }) else { return false }
        var completed = attempts[index].completedAssetIDs ?? []
        guard completed.insert(assetID).inserted else { return true }
        attempts[index].completedAssetIDs = completed
        do { try persist(); return true }
        catch { attempts[index].completedAssetIDs?.remove(assetID); return false }
    }

    func completedAssets(for key: UUID) -> Set<String> {
        attempts.first(where: { $0.idempotencyKey == key })?.completedAssetIDs ?? []
    }

    func remove(_ key: UUID) throws {
        attempts.removeAll { $0.idempotencyKey == key }
        try persist()
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(attempts).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
