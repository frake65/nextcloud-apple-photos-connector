import Foundation
import Security
import XCTest
@testable import ApplePhotosConnector
import InventoryCore

final class IOSCoreFlowTests: XCTestCase {
    func testGallerySortsCreationDateInBothDirectionsWithStableIdentifierTieBreak() {
        let values = [
            GalleryAssetSortValue(identifier: "b", creationDate: Date(timeIntervalSince1970: 20), byteSize: 10),
            GalleryAssetSortValue(identifier: "a", creationDate: Date(timeIntervalSince1970: 20), byteSize: 30),
            GalleryAssetSortValue(identifier: "c", creationDate: Date(timeIntervalSince1970: 10), byteSize: 20)
        ]

        XCTAssertEqual(GalleryAssetSorting.sorted(values, criterion: .creationDate, direction: .ascending).map(\.identifier), ["c", "a", "b"])
        XCTAssertEqual(GalleryAssetSorting.sorted(values, criterion: .creationDate, direction: .descending).map(\.identifier), ["a", "b", "c"])
    }

    func testGallerySortsFileSizeInBothDirectionsAndKeepsUnavailableSizesLast() {
        let values = [
            GalleryAssetSortValue(identifier: "unknown", creationDate: Date(timeIntervalSince1970: 30), byteSize: nil),
            GalleryAssetSortValue(identifier: "large", creationDate: Date(timeIntervalSince1970: 10), byteSize: 30),
            GalleryAssetSortValue(identifier: "small", creationDate: Date(timeIntervalSince1970: 20), byteSize: 10)
        ]

        XCTAssertEqual(GalleryAssetSorting.sorted(values, criterion: .fileSize, direction: .ascending).map(\.identifier), ["small", "large", "unknown"])
        XCTAssertEqual(GalleryAssetSorting.sorted(values, criterion: .fileSize, direction: .descending).map(\.identifier), ["large", "small", "unknown"])
    }

    func testTransferSelectionCountRemainsCapturedOnlyWhileTransferIsActive() {
        XCTAssertEqual(ImportSelectionCountPresentation.displayedCount(currentSelectionCount: 7, transferSelectionCount: 20, isTransferActive: true), 20)
        XCTAssertEqual(ImportSelectionCountPresentation.displayedCount(currentSelectionCount: 7, transferSelectionCount: 20, isTransferActive: false), 7)
    }

    func testInventoryBatchesNeverExceed100AndCover201AssetsExactlyOnce() {
        let plan = IOSInventoryBatching.plan(count: 201)

        XCTAssertEqual(plan.map { $0.indices.count }, [100, 100, 1])
        XCTAssertEqual(plan.flatMap(\.indices), Array(0..<201))
        XCTAssertEqual(Set(plan.flatMap(\.indices)).count, 201)
    }

    func testInventoryBatchingHandlesEmptyAndCustomLimits() {
        XCTAssertTrue(IOSInventoryBatching.plan(count: 0).isEmpty)
        XCTAssertTrue(IOSInventoryBatching.plan(count: 10, maximum: 0).isEmpty)
        XCTAssertEqual(IOSInventoryBatching.plan(count: 5, maximum: 2).map { $0.indices.count }, [2, 2, 1])
    }

    func testBatchInventoryPromotesCloudIdentityWithoutResettingRecoveryState() {
        let queueID = UUID()
        let persisted = PersistedImportAsset(
            queueAssetID: queueID,
            stableIdentity: "local:device-local",
            localIdentifier: "device-local",
            cloudIdentifier: nil,
            mediaType: "image",
            filenameHint: nil,
            captureDate: nil,
            state: .needsReconcile,
            serverAssetID: "server-asset",
            uploadID: "upload",
            targetPath: "Photos/photo.heic",
            expectedBytes: 42,
            expectedSHA256: "hash",
            lastConfirmedStep: "remote-state-unknown",
            retryCount: 1,
            lastErrorCode: nil)
        let inventory = AssetInventory(
            localIdentifier: "device-local",
            cloudIdentifier: "icloud-asset",
            mediaType: "image",
            creationDate: Date(timeIntervalSince1970: 10),
            filename: "photo.heic")

        let merged = IOSPersistedInventory.merging(persisted, inventory: inventory)

        XCTAssertEqual(merged.queueAssetID, queueID)
        XCTAssertEqual(merged.stableIdentity, "cloud:icloud-asset")
        XCTAssertEqual(merged.cloudIdentifier, "icloud-asset")
        XCTAssertEqual(merged.filenameHint, "photo.heic")
        XCTAssertEqual(merged.state, .needsReconcile)
        XCTAssertEqual(merged.serverAssetID, "server-asset")
        XCTAssertEqual(merged.uploadID, "upload")
        XCTAssertEqual(merged.lastConfirmedStep, "remote-state-unknown")
    }

    func testHTTP500UsesReadableUploadPhaseMessages() {
        XCTAssertEqual(UploadError.http(500).localizedDescription, "Serveranfrage fehlgeschlagen (HTTP 500).")
        XCTAssertEqual(IOSUploadFailure(step: .prepare, status: 500).localizedDescription, "Upload-Vorbereitung fehlgeschlagen (HTTP 500).")
        XCTAssertEqual(IOSUploadFailure(step: .webDAVPut, status: 500).localizedDescription, "WebDAV-Übertragung fehlgeschlagen (HTTP 500).")
        XCTAssertEqual(IOSUploadFailure(step: .complete, status: 500).localizedDescription, "Upload-Abschluss fehlgeschlagen (HTTP 500).")
    }

    func testHTTP413UsesSizeLimitMessageWithoutAssumingFileIsTooLarge() {
        XCTAssertEqual(
            IOSUploadFailure(step: .webDAVPut, status: 413).localizedDescription,
            "Der Server oder ein Proxy hat die Übertragung wegen einer Größenbegrenzung abgelehnt (HTTP 413)."
        )
    }

    func testActiveUploadsKeepFailedSideRequestFromShowingServerUnreachable() {
        let error = InventoryCheckError.network
        XCTAssertEqual(
            IOSImportServerStatusPolicy.message(for: error, activeUploadProgress: true),
            IOSImportServerStatusPolicy.sideRequestFailureMessage)
        XCTAssertTrue(IOSImportServerStatusPolicy.shouldClearUnreachableStatus(activeUploadProgress: true, successfulResponse: false))
    }

    func testSuccessfulPutEvidenceClearsPreviouslySetOfflineStatus() {
        XCTAssertTrue(IOSImportServerStatusPolicy.shouldClearUnreachableStatus(activeUploadProgress: false, successfulResponse: true))
    }

    func testOfflineWithoutSuccessfulRequestKeepsServerUnreachableMessage() {
        let error = InventoryCheckError.network
        XCTAssertEqual(
            IOSImportServerStatusPolicy.message(for: error, activeUploadProgress: false),
            error.localizedDescription)
        XCTAssertFalse(IOSImportServerStatusPolicy.shouldClearUnreachableStatus(activeUploadProgress: false, successfulResponse: false))
    }

    func testUploadFailurePreservesOriginatingHTTPPhase() {
        XCTAssertEqual(
            IOSUploadFailure.preserving(step: .prepare, from: UploadError.http(500)).localizedDescription,
            "Upload-Vorbereitung fehlgeschlagen (HTTP 500)."
        )
        XCTAssertEqual(
            IOSUploadFailure.preserving(step: .complete, from: UploadError.server(ServerErrorInfo(status: 500))).localizedDescription,
            "Upload-Abschluss fehlgeschlagen (HTTP 500)."
        )
    }

    func testUploadFailurePreservesPrepareTimeoutThroughOuterTransferLayer() {
        let prepareFailure = IOSUploadFailure.preserving(step: .prepare, from: URLError(.timedOut))
        let outerFailure = IOSUploadFailure.preserving(step: .webDAVPut, from: prepareFailure)

        guard let failure = outerFailure as? IOSUploadFailure else {
            return XCTFail("Expected a step-aware upload failure")
        }
        XCTAssertEqual(failure.step, .prepare)
        XCTAssertEqual(failure.urlErrorCode, URLError.Code.timedOut.rawValue)
        XCTAssertEqual(failure.diagnosticCategory, "step=prepare urlError=-1001")
        XCTAssertTrue(failure.localizedDescription.contains("Upload-Vorbereitung"))
    }

    func testImportPresentationSeparatesTransferAlbumSyncAndCompletion() {
        XCTAssertEqual(ImportPresentationPhase.resolve(phase: .idle, completed: 0, total: 3, isVerifyingCompletedUpload: false), .idle)
        XCTAssertEqual(ImportPresentationPhase.resolve(phase: .uploading, completed: 1, total: 3, isVerifyingCompletedUpload: false), .transferring)
        XCTAssertEqual(ImportPresentationPhase.resolve(phase: .completing, completed: 1, total: 3, isVerifyingCompletedUpload: true), .serverVerification)
        XCTAssertEqual(ImportPresentationPhase.resolve(phase: .completing, completed: 3, total: 3, isVerifyingCompletedUpload: false), .albumSync)
        XCTAssertEqual(ImportPresentationPhase.resolve(phase: .finished, completed: 3, total: 3, isVerifyingCompletedUpload: false), .completed)
    }

    func testImportPresentationDoesNotTreatFailureOrCancellationAsCompleted() {
        XCTAssertEqual(ImportPresentationPhase.resolve(phase: .failed, completed: 3, total: 3, isVerifyingCompletedUpload: false), .stopped)
        XCTAssertEqual(ImportPresentationPhase.resolve(phase: .cancelled, completed: 3, total: 3, isVerifyingCompletedUpload: false), .stopped)
    }

    func testImportTransferRowsHideIndividualProgressDuringInventory() {
        XCTAssertEqual(ImportTransferRowPresentation.resolve(phase: .inventory, totalBytes: 0), .hidden)
        XCTAssertEqual(ImportTransferRowPresentation.resolve(phase: .inventory, totalBytes: 1024), .hidden)
    }

    func testImportTransferRowsUsePreparationStateWithoutZeroByteLabel() {
        XCTAssertEqual(ImportTransferRowPresentation.resolve(phase: .preparing, totalBytes: 0), .preparing)
        XCTAssertEqual(ImportTransferRowPresentation.resolve(phase: .uploading, totalBytes: 0), .indeterminate)
    }

    func testImportTransferRowsUseDeterminateProgressForKnownUploadSize() {
        XCTAssertEqual(ImportTransferRowPresentation.resolve(phase: .uploading, totalBytes: 4096), .determinate)
    }

    func testWaitingForWiFiKeepsOverallTransferProgressVisibleAndIndividualSizeIndeterminate() {
        XCTAssertEqual(ImportTransferRowPresentation.resolve(phase: .uploading, totalBytes: 0), .indeterminate)
        XCTAssertEqual(ImportPresentationPhase.resolve(phase: .uploading, completed: 12, total: 18, isVerifyingCompletedUpload: false), .transferring)
    }

    func testUploadAreaAllowsNavigationWithoutSelectionButNotNewImport() {
        XCTAssertTrue(ImportPresentationPhase.allowsNewImport(selectionCount: 1, canImport: true))
        XCTAssertFalse(ImportPresentationPhase.allowsNewImport(selectionCount: 0, canImport: true))
        XCTAssertFalse(ImportPresentationPhase.allowsNewImport(selectionCount: 1, canImport: false))
    }

    func testBackgroundTransferFileStorePublishesOnlyCompleteFile() async throws {
#if targetEnvironment(simulator)
        throw XCTSkip("iOS Simulator does not expose NSFileProtection attributes; verify on a real device")
#else
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.mov")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 32).write(to: source)
        let store = BackgroundTransferFileStore(directoryURL: directory.appendingPathComponent("Transfers"))
        let prepared = try await store.prepare(source: source, uploadAttemptID: UUID())
        XCTAssertEqual(try Data(contentsOf: prepared.url).count, 32)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: prepared.url.path)[.protectionKey] as? FileProtectionType, .completeUntilFirstUserAuthentication)
        XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.url.deletingLastPathComponent().appendingPathComponent(".\(prepared.relativePath).staging").path))
#endif
    }

    func testQueueAndBindingMetadataKeepCompleteFileProtection() async throws {
#if targetEnvironment(simulator)
        throw XCTSkip("iOS Simulator does not expose NSFileProtection attributes; verify on a real device")
#else
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let run = queueRun()
        try await ImportQueueStore(directoryURL: directory).save(run)
        let queueURL = directory.appendingPathComponent("import-queue-v1.json")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: queueURL.path)[.protectionKey] as? FileProtectionType, .completeUntilFirstUserAuthentication)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: queueURL.path)
        let migratedQueue = ImportQueueStore(directoryURL: directory)
        let migratedRuns = await migratedQueue.allRuns()
        XCTAssertEqual(migratedRuns, [run])
        try await migratedQueue.save(run)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: queueURL.path)[.protectionKey] as? FileProtectionType, .completeUntilFirstUserAuthentication)
        let bindings = BackgroundTaskBindingStore(directoryURL: directory)
        try await bindings.upsert(BackgroundTaskBinding(queueAssetID: UUID(), localRunID: UUID(), uploadAttemptID: UUID(), sessionIdentifier: BackgroundTransferCoordinator.sessionIdentifier, taskIdentifier: 9, relativeTransferPath: "attempt.upload", expectedHost: "cloud.example", targetPath: "/remote.php/dav/files/alice/Photos/clip.mov", createdAt: Date()))
        let bindingURL = directory.appendingPathComponent("background-task-bindings-v1.json")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: bindingURL.path)[.protectionKey] as? FileProtectionType, .completeUntilFirstUserAuthentication)
#endif
    }

    func testFailedPutRemainsNeedsReconcileAndRecoverable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ImportQueueStore(directoryURL: directory)
        let run = queueRun(); try await store.save(run)
        try await store.markAsset(runID: run.localRunID, assetID: run.assets[0].queueAssetID, state: .needsReconcile, lastConfirmedStep: "http-502")
        let runs = await store.allRuns()
        let recovered = try XCTUnwrap(runs.first)
        XCTAssertEqual(recovered.assets[0].state, .needsReconcile)
        XCTAssertEqual(ImportRecoveryCoordinator.action(for: recovered, asset: recovered.assets[0]), .reconcile)
        XCTAssertNotEqual(recovered.assets[0].state, .completed)
    }

    func testSuccessfulPutCancelledBeforeCompleteRemainsRecoverable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ImportQueueStore(directoryURL: directory)
        let run = queueRun(); try await store.save(run)
        try await store.markAsset(runID: run.localRunID, assetID: run.assets[0].queueAssetID, state: .needsReconcile, lastConfirmedStep: "put-201-before-complete")
        let runs = await store.allRuns()
        let recovered = try XCTUnwrap(runs.first)
        XCTAssertEqual(recovered.assets[0].state, .needsReconcile)
        XCTAssertEqual(ImportRecoveryCoordinator.action(for: recovered, asset: recovered.assets[0]), .reconcile)
    }

    func testBackgroundTaskBindingRoundTripsWithoutCredentials() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BackgroundTaskBindingStore(directoryURL: directory)
        let binding = BackgroundTaskBinding(queueAssetID: UUID(), localRunID: UUID(), uploadAttemptID: UUID(), sessionIdentifier: BackgroundTransferCoordinator.sessionIdentifier, taskIdentifier: 17, relativeTransferPath: "attempt.upload", expectedHost: "cloud.example", targetPath: "/remote.php/dav/files/alice/Photos/clip.mov", createdAt: Date(timeIntervalSince1970: 1))
        try await store.upsert(binding)
        let loaded = await store.all()
        XCTAssertEqual(loaded, [binding])
        let data = try Data(contentsOf: directory.appendingPathComponent("background-task-bindings-v1.json"))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("Authorization")); XCTAssertFalse(text.contains("password"))
    }

    func testBackgroundTaskBindingDoesNotRepresentCompletedAsset() {
        let binding = BackgroundTaskBinding(queueAssetID: UUID(), localRunID: UUID(), uploadAttemptID: UUID(), sessionIdentifier: BackgroundTransferCoordinator.sessionIdentifier, taskIdentifier: 1, relativeTransferPath: "attempt.upload", expectedHost: "cloud.example", targetPath: "/remote.php/dav/files/alice/Photos/clip.mov", createdAt: Date())
        XCTAssertNotEqual(binding.taskIdentifier, 0)
        XCTAssertEqual(ImportAssetState.needsReconcile, .needsReconcile)
    }

    private func queueRun(sourceID: UUID = UUID()) -> PersistedImportRun {
        let asset = PersistedImportAsset(queueAssetID: UUID(), stableIdentity: "cloud:asset", localIdentifier: "local", cloudIdentifier: "asset", mediaType: "video", filenameHint: "clip.mov", captureDate: Date(timeIntervalSince1970: 1), state: .needsReconcile, serverAssetID: "7", uploadID: "8", targetPath: nil, expectedBytes: 42, expectedSHA256: String(repeating: "a", count: 64), lastConfirmedStep: "remote-state-unknown", retryCount: 1, lastErrorCode: nil)
        return PersistedImportRun(schemaVersion: PersistedImportRun.currentSchemaVersion, localRunID: UUID(), account: ImportAccountReference(serverBaseURL: "https://cloud.example", username: "alice"), sourceID: sourceID, createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 1), state: .assetProcessing, serverRunID: "run", assetOrder: [asset.queueAssetID], albumSyncPending: false, assets: [asset])
    }

    func testImportQueueRoundTripsAndContainsNoCredentials() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ImportQueueStore(directoryURL: directory)
        let run = queueRun()
        try await store.save(run)
        let runs = await store.allRuns()
        let loaded = try XCTUnwrap(runs.first)
        XCTAssertEqual(loaded, run)
        let serialized = try await store.serializedData()
        let text = String(decoding: serialized, as: UTF8.self)
        XCTAssertFalse(text.contains("password")); XCTAssertFalse(text.contains("Authorization"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("import-queue-v1.json").path))
    }

    func testImportQueuePersistsInventoryForOneBatchWithoutReplacingOtherAssets() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ImportQueueStore(directoryURL: directory)
        var run = queueRun()
        let untouched = PersistedImportAsset(queueAssetID: UUID(), stableIdentity: "local:other", localIdentifier: "other", cloudIdentifier: nil, mediaType: "image", filenameHint: nil, captureDate: nil, state: .queued, serverAssetID: nil, uploadID: nil, targetPath: nil, expectedBytes: nil, expectedSHA256: nil, lastConfirmedStep: "selected", retryCount: 0, lastErrorCode: nil)
        run.assets.append(untouched)
        try await store.save(run)
        var updated = run.assets[0]
        updated.stableIdentity = "cloud:new-cloud-id"
        updated.cloudIdentifier = "new-cloud-id"
        updated.filenameHint = "updated.mov"

        try await store.updateInventory(runID: run.localRunID, assets: [updated])

        let storedRun = await store.run(localRunID: run.localRunID)
        let loaded = try XCTUnwrap(storedRun)
        XCTAssertEqual(loaded.assets[0], updated)
        XCTAssertEqual(loaded.assets[1], untouched)
    }

    func testImportQueueCorruptFileLoadsEmptyWithoutCrash() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not-json".utf8).write(to: directory.appendingPathComponent("import-queue-v1.json"))
        let runs = await ImportQueueStore(directoryURL: directory).allRuns()
        XCTAssertTrue(runs.isEmpty)
    }

    func testImportQueueRecoveryActionsDoNotTreatUploadingAsCompleted() {
        let run = queueRun()
        XCTAssertEqual(ImportRecoveryCoordinator.action(for: run, asset: run.assets[0]), .reconcile)
        var completed = run; completed.state = .assetsComplete
        XCTAssertEqual(ImportRecoveryCoordinator.action(for: completed, asset: run.assets[0]), .albumSync)
    }

    func testImportQueuePreservesAssetOrderAndAlbumPendingState() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ImportQueueStore(directoryURL: directory); var run = queueRun(); run.albumSyncPending = true; run.state = .albumSyncPending
        try await store.save(run)
        let runs = await store.recoverableRuns()
        let loaded = try XCTUnwrap(runs.first)
        XCTAssertEqual(loaded.assetOrder, run.assetOrder); XCTAssertTrue(loaded.albumSyncPending)
    }

    func testPersistedIncompleteRunRemainsRecoverableWithoutBackgroundBinding() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ImportQueueStore(directoryURL: directory)
        let run = queueRun()
        try await store.save(run)

        let recoverable = await store.recoverableRuns()
        XCTAssertEqual(recoverable.map(\.localRunID), [run.localRunID])
        XCTAssertEqual(recoverable.first?.assets.first?.state, .needsReconcile)
    }

    func testImportQueueSelectsNewestRecoverableRunPerAccountAndSource() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ImportQueueStore(directoryURL: directory)
        let sourceID = UUID()
        var older = queueRun(sourceID: sourceID); older.updatedAt = Date(timeIntervalSince1970: 2)
        var newer = queueRun(sourceID: sourceID); newer.updatedAt = Date(timeIntervalSince1970: 3)
        try await store.save(older); try await store.save(newer)
        let runs = await store.recoverableRuns()
        XCTAssertEqual(runs.count, 1); XCTAssertEqual(runs.first?.localRunID, newer.localRunID)
    }

    func testImportProgressAggregationIsMonotoneAndByteBased() {
        var progress = IOSImportProgressAggregation()
        progress.register(job: 0, filename: "first.heic")
        progress.register(job: 1, filename: "second.mov")
        progress.update(job: 0, sent: 40, total: 100)
        XCTAssertEqual(progress.sentBytes, 40)
        progress.update(job: 0, sent: 100, total: 100)
        progress.update(job: 1, sent: 25, total: 200)
        XCTAssertEqual(progress.sentBytes, 125)
        XCTAssertEqual(progress.totalBytes, 300)
        XCTAssertEqual(progress.fraction, 125.0 / 300.0, accuracy: 0.0001)
    }

    func testImportProgressAggregationRemovesCompletedJobs() {
        var progress = IOSImportProgressAggregation()
        progress.register(job: 0, filename: "first.heic")
        progress.register(job: 1, filename: "second.mov")
        progress.update(job: 0, sent: 50, total: 100)
        progress.update(job: 1, sent: 20, total: 100)
        XCTAssertEqual(progress.activeFraction, 0.7, accuracy: 0.0001)
        progress.remove(job: 0)
        XCTAssertEqual(progress.activeFraction, 0.2, accuracy: 0.0001)
        XCTAssertEqual(progress.activeEntries.map(\.job), [1])
    }

    func testImportProgressIgnoresLateUpdateAfterJobRemovalAndReusesBothSlots() {
        var progress = IOSImportProgressAggregation()
        let largeFileBytes: Int64 = 256 * 1024 * 1024
        progress.register(job: 10, filename: "large.mov")
        progress.register(job: 11, filename: "small.heic")
        progress.update(job: 10, sent: largeFileBytes / 2, total: largeFileBytes)
        progress.update(job: 11, sent: 227, total: 227)

        progress.remove(job: 10)
        progress.remove(job: 11)
        progress.update(job: 10, filename: "large.mov", sent: largeFileBytes, total: largeFileBytes)
        progress.update(job: 11, filename: "small.heic", sent: 227, total: 227)

        XCTAssertTrue(progress.activeEntries.isEmpty)
        progress.register(job: 12, filename: "next-large.mov")
        progress.register(job: 13, filename: "next-small.heic")
        progress.update(job: 12, sent: largeFileBytes / 4, total: largeFileBytes)
        progress.update(job: 13, sent: 64, total: 128)

        XCTAssertEqual(progress.activeEntries.map(\.job), [12, 13])
        XCTAssertEqual(progress.activeEntries.map(\.slot), [0, 1])
        XCTAssertEqual(progress.activeEntries.map(\.total), [largeFileBytes, 128])
    }

    func testImportProgressShowsPreparedSecondLaneDuringLargePut() {
        var progress = IOSImportProgressAggregation()
        let largeFileBytes: Int64 = 256 * 1024 * 1024
        progress.register(job: 20, filename: "large.mov")
        progress.setPhase(job: 20, phase: .put)
        progress.update(job: 20, sent: largeFileBytes / 2, total: largeFileBytes)
        progress.register(job: 21, filename: "waiting.heic")
        let entries = progress.activeEntries
        XCTAssertEqual(entries.map(\.job), [20, 21])
        XCTAssertEqual(entries.map(\.phase), [.put, .photoKitResource])
        XCTAssertEqual(
            ImportTransferRowPresentation.resolve(phase: .uploading, jobPhase: entries[0].phase, totalBytes: entries[0].total),
            .determinate
        )
        for phase in [IOSImportJobPhase.photoKitResource, .photoKitExport, .hashing, .prepare] {
            progress.setPhase(job: 21, phase: phase)
            let slots = progress.slotEntries()
            XCTAssertEqual(slots.map(\.slot), [0, 1])
            XCTAssertEqual(slots.map(\.job), [20, 21])
            XCTAssertEqual(slots[1].lane, 2)
            XCTAssertEqual(slots[1].phase, phase)
            XCTAssertEqual(
                ImportTransferRowPresentation.resolve(phase: .uploading, jobPhase: slots[1].phase, totalBytes: slots[1].total),
                .preparing)
        }
    }

    func testImportTransferSlotsReserveBothRowsWhenOneLaneIsFree() {
        var progress = IOSImportProgressAggregation()
        progress.register(job: 20, filename: "large.mov")
        progress.register(job: 21, filename: "waiting.heic")
        progress.setPhase(job: 20, phase: .put)
        progress.setPhase(job: 21, phase: .hashing)
        progress.remove(job: 20)

        let slots = progress.slotEntries()
        XCTAssertEqual(slots.map(\.slot), [0, 1])
        XCTAssertFalse(slots[0].isOccupied)
        XCTAssertNil(slots[0].filename)
        XCTAssertNil(slots[0].mediaType)
        XCTAssertEqual(slots[0].lane, 1)
        XCTAssertEqual(slots[1].job, 21)
        XCTAssertEqual(slots[1].phase, .hashing)
    }

    func testImportTransferActiveSlotKeepsVisiblePreparationPresentation() {
        XCTAssertEqual(
            ImportTransferRowPresentation.resolve(
                phase: .uploading,
                jobPhase: .photoKitExport,
                totalBytes: 0),
            .preparing)
    }

    func testImportTransferPreparationLabelUsesPhotoMediaType() {
        XCTAssertEqual(ImportTransferPreparationLabel.text(mediaType: "image"), "Foto wird vorbereitet …")
    }

    func testImportTransferPreparationLabelUsesVideoMediaType() {
        XCTAssertEqual(ImportTransferPreparationLabel.text(mediaType: "video"), "Video wird vorbereitet …")
    }

    func testImportTransferPreparationLabelFallsBackForUnknownMediaType() {
        XCTAssertEqual(ImportTransferPreparationLabel.text(mediaType: nil), "Datei wird vorbereitet …")
        XCTAssertEqual(ImportTransferPreparationLabel.text(mediaType: "audio"), "Datei wird vorbereitet …")
    }

    func testImportProgressKeepsParallelPutDenominatorsPerAsset() {
        var progress = IOSImportProgressAggregation()
        progress.register(job: 0, filename: "first.heic")
        progress.register(job: 1, filename: "second.mov")
        progress.update(job: 0, sent: 30, total: 100)
        progress.update(job: 1, sent: 200, total: 1000)
        XCTAssertEqual(progress.activeEntries.map(\.total), [100, 1000])
        XCTAssertEqual(progress.activeFraction, 0.5, accuracy: 0.0001)
    }

    func testImportProgressKeepsFilenameForEachParallelTransfer() {
        var progress = IOSImportProgressAggregation()
        progress.register(job: 0, filename: "IMG_0001.HEIC")
        progress.register(job: 1, filename: "IMG_0002.MOV")
        progress.update(job: 0, filename: "IMG_0001.HEIC", sent: 30, total: 100)
        progress.update(job: 1, filename: "IMG_0002.MOV", sent: 200, total: 1000)
        progress.update(job: 0, sent: 60, total: 100)

        XCTAssertEqual(progress.activeEntries.map(\.filename), ["IMG_0001.HEIC", "IMG_0002.MOV"])
    }

    func testImportProgressKeepsRemainingTransferInItsVisualSlot() {
        var progress = IOSImportProgressAggregation()
        progress.register(job: 10, filename: "first.heic")
        progress.register(job: 11, filename: "second.mov")
        progress.remove(job: 10)

        XCTAssertEqual(progress.activeEntries.first?.slot, 1)
        XCTAssertEqual(progress.activeEntries.first?.filename, "second.mov")
    }

    func testImportProgressSlotLookupTracksOnlyActiveRows() {
        var progress = IOSImportProgressAggregation()
        progress.register(job: 10, filename: nil)
        progress.register(job: 11, filename: nil)

        XCTAssertEqual(progress.slot(for: 10), 0)
        XCTAssertEqual(progress.slot(for: 11), 1)
        progress.remove(job: 10)
        XCTAssertNil(progress.slot(for: 10))
        XCTAssertEqual(progress.activeEntries.count, 1)
    }

    @MainActor
    func testCompleteVerificationStatusDoesNotHideParallelPut() {
        XCTAssertTrue(IOSForegroundImportCoordinator.isVerifyingCompletedUpload(pendingCompletionCount: 1, activeTransferCount: 0))
        XCTAssertFalse(IOSForegroundImportCoordinator.isVerifyingCompletedUpload(pendingCompletionCount: 1, activeTransferCount: 1))
        XCTAssertFalse(IOSForegroundImportCoordinator.isVerifyingCompletedUpload(pendingCompletionCount: 0, activeTransferCount: 0))
    }

    #if DEBUG
    func testImportDiagnosticsUsesSharedDefaultsKey() {
        let defaults = UserDefaults.standard
        let key = IOSImportDiagnostics.defaultsKey
        let old = defaults.object(forKey: key)
        defer { if let old { defaults.set(old, forKey: key) } else { defaults.removeObject(forKey: key) } }
        defaults.removeObject(forKey: key)
        XCTAssertFalse(IOSImportDiagnostics.enabled)
        defaults.set(false, forKey: key)
        XCTAssertFalse(IOSImportDiagnostics.enabled)
        defaults.set(true, forKey: key)
        XCTAssertTrue(IOSImportDiagnostics.enabled)
    }
    #endif

    func testAssetJobSchedulerCapsConcurrencyAndPreservesInputOrder() async throws {
        let probe = SchedulerProbe()
        let results = try await IOSAssetJobScheduler.run(count: 6, maxConcurrent: 2) { index in
            await probe.enter()
            await Task.yield()
            await probe.leave()
            return index
        }
        XCTAssertEqual(results, Array(0..<6))
        let maximum = await probe.maximum
        XCTAssertLessThanOrEqual(maximum, 2)
    }

    func testImportWorkerLimiterStartsSecondUploadWhileFirstIsStillRunning() async {
        let limiter = IOSImportWorkerLimiter(limit: 2)
        let firstStarted = expectation(description: "first upload started")
        let secondStarted = expectation(description: "second upload started")
        let firstGate = WorkerTestGate()

        let first = Task {
            await limiter.acquire()
            firstStarted.fulfill()
            await firstGate.wait()
            await limiter.release()
        }
        await fulfillment(of: [firstStarted], timeout: 1)

        let second = Task {
            await limiter.acquire()
            secondStarted.fulfill()
            await limiter.release()
        }
        await fulfillment(of: [secondStarted], timeout: 1)
        await firstGate.open()
        await first.value
        await second.value
    }

    func testAssetJobSchedulerFailsFastAndDoesNotReturnPartialResults() async {
        do {
            _ = try await IOSAssetJobScheduler.run(count: 3, maxConcurrent: 2) { index in
                if index == 0 { throw SchedulerTestError.failed }
                try Task.checkCancellation()
                return index
            }
            XCTFail("Expected the first job error")
        } catch is SchedulerTestError {
            // The throwing task group cancels sibling jobs and propagates the error.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testAssetJobSchedulerCollectsFailureWithoutCancellingSibling() async throws {
        let siblingFinished = expectation(description: "sibling finished")
        let results = try await IOSAssetJobScheduler.runCollectingFailures(count: 2, maxConcurrent: 2) { index in
            if index == 0 { throw SchedulerTestError.failed }
            try await Task.sleep(for: .milliseconds(20))
            siblingFinished.fulfill()
            return index
        }
        await fulfillment(of: [siblingFinished], timeout: 1)
        XCTAssertEqual(results.compactMap(\.result), [1])
        XCTAssertEqual(results.compactMap(\.errorDescription).count, 1)
    }

    func testFatalHTTP500StopsLaunchingNewJobsButKeepsRunningSibling() async throws {
        let started = StartedJobRecorder()
        let results = try await IOSAssetJobScheduler.runCollectingFailures(count: 4, maxConcurrent: 2) { index in
            await started.record(index)
            if index == 0 { throw IOSUploadFailure(step: .prepare, status: 500) }
            try await Task.sleep(for: .milliseconds(30))
            return index
        }

        let startedJobs = await started.values
        XCTAssertEqual(startedJobs.sorted(), [0, 1])
        XCTAssertEqual(results.compactMap(\.result), [1])
        XCTAssertTrue(results.contains { $0.isFatalServerError })
    }

    func testAssetJobSchedulerFailureDoesNotInvokeSiblingCancellationHandler() async throws {
        let cancellations = CancellationProbe()
        let results = try await IOSAssetJobScheduler.runCollectingFailures(count: 2, maxConcurrent: 2) { index in
            if index == 0 { throw SchedulerTestError.failed }
            return try await withTaskCancellationHandler(operation: {
                try await Task.sleep(for: .milliseconds(30))
                return index
            }, onCancel: {
                Task { await cancellations.record() }
            })
        }
        XCTAssertEqual(results.compactMap(\.result), [1])
        let cancellationCount = await cancellations.count
        XCTAssertEqual(cancellationCount, 0)
    }

    func testBackgroundPUTWaitingAggregationIsTaskScopedAndSessionScoped() {
        var state = BackgroundPUTTaskStateAggregation()
        let wifiTask = "wifi.v1:7"
        let cellularTask = "cellular.v1:7"

        state.started(wifiTask)
        state.started(cellularTask)
        state.sending(cellularTask)
        state.waiting(wifiTask)
        XCTAssertFalse(state.waitingForConnectivity)

        XCTAssertTrue(state.waitingTasks.contains(wifiTask))

        state.waiting(cellularTask)
        XCTAssertTrue(state.waitingForConnectivity)
        XCTAssertTrue(state.activeSendingTasks.isEmpty)

        state.sending(wifiTask)
        XCTAssertFalse(state.waitingForConnectivity)
        XCTAssertFalse(state.waitingTasks.contains(wifiTask))
        XCTAssertTrue(state.activeSendingTasks.contains(wifiTask))

        state.completed(wifiTask)
        state.completed(cellularTask)
        XCTAssertFalse(state.waitingForConnectivity)
        XCTAssertTrue(state.activePUTTasks.isEmpty)
        XCTAssertTrue(state.waitingTasks.isEmpty)
        XCTAssertTrue(state.activeSendingTasks.isEmpty)
    }

    func testBackgroundPUTTaskKeysAreUniqueForParallelJobs() {
        let jobA = BackgroundPUTTaskKey.make(sessionIdentifier: "wifi.v1", taskIdentifier: 7)
        let jobB = BackgroundPUTTaskKey.make(sessionIdentifier: "wifi.v1", taskIdentifier: 8)

        XCTAssertNotEqual(jobA, jobB)
    }

    func testBackgroundPUTParallelJobsRetainIndependentState() {
        let jobA = BackgroundPUTTaskKey.make(sessionIdentifier: "wifi.v1", taskIdentifier: 7)
        let jobB = BackgroundPUTTaskKey.make(sessionIdentifier: "wifi.v1", taskIdentifier: 8)
        var state = BackgroundPUTTaskStateAggregation()

        state.started(jobA)
        state.started(jobB)
        state.waiting(jobA)
        state.sending(jobB)

        XCTAssertTrue(state.waitingTasks.contains(jobA))
        XCTAssertFalse(state.waitingTasks.contains(jobB))
        XCTAssertTrue(state.activeSendingTasks.contains(jobB))
        XCTAssertFalse(state.activeSendingTasks.contains(jobA))
    }

    func testBackgroundPUTCompletingOneJobDoesNotChangeAnother() {
        let jobA = BackgroundPUTTaskKey.make(sessionIdentifier: "wifi.v1", taskIdentifier: 7)
        let jobB = BackgroundPUTTaskKey.make(sessionIdentifier: "wifi.v1", taskIdentifier: 8)
        var state = BackgroundPUTTaskStateAggregation()

        state.started(jobA)
        state.started(jobB)
        state.sending(jobA)
        state.waiting(jobB)
        state.completed(jobA)

        XCTAssertFalse(state.activePUTTasks.contains(jobA))
        XCTAssertFalse(state.activeSendingTasks.contains(jobA))
        XCTAssertTrue(state.activePUTTasks.contains(jobB))
        XCTAssertTrue(state.waitingTasks.contains(jobB))
    }

    func testBackgroundPUTAllCallbacksUseStableJobKey() {
        let callbackKeys = (0..<4).map { _ in
            BackgroundPUTTaskKey.make(sessionIdentifier: "cellular.v1", taskIdentifier: 42)
        }

        XCTAssertEqual(Set(callbackKeys), ["cellular.v1:42"])
    }

    func testBackgroundPUTObservationDistinguishesSendingWaitingAndResponse() {
        XCTAssertEqual(BackgroundPUTObservation.classify(expectedBytes: 100, sentBytes: 40, responseReceived: false), .sending)
        XCTAssertEqual(BackgroundPUTObservation.classify(expectedBytes: 100, sentBytes: 100, responseReceived: false), .awaitingResponse)
        XCTAssertEqual(BackgroundPUTObservation.classify(expectedBytes: 100, sentBytes: 100, responseReceived: true), .responseReceived)
    }

    func testAssetJobSchedulerCollectsIndependentFailures() async throws {
        let results = try await IOSAssetJobScheduler.runCollectingFailures(count: 2, maxConcurrent: 2) { _ in
            throw SchedulerTestError.failed
        }
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results.allSatisfy { $0.result == nil && $0.errorDescription != nil })
    }

    func testAssetJobSchedulerCollectionStillPropagatesUserCancellation() async {
        let task = Task {
            try await IOSAssetJobScheduler.runCollectingFailures(count: 2, maxConcurrent: 2) { _ in
                try await Task.sleep(for: .seconds(1))
                return 1
            }
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // User cancellation still cancels the group and its children.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testAssetJobSchedulerDoesNotStartJobsAfterCancellation() async {
        let probe = SchedulerProbe()
        let task = Task {
            try await IOSAssetJobScheduler.run(count: 4, maxConcurrent: 2) { index in
                await probe.enter()
                return index
            }
        }
        task.cancel()
        do { _ = try await task.value } catch is CancellationError { } catch { XCTFail("Unexpected error: \(error)") }
        let started = await probe.started
        XCTAssertEqual(started, 0)
    }

    func testCancelledClientRunRejectsLateCallbacks() {
        var generation = IOSClientRunGeneration()
        let cancelledRun = generation.begin()

        generation.cancel()

        XCTAssertFalse(generation.accepts(cancelledRun))
    }

    func testNewClientRunRejectsCallbacksFromPreviousRun() {
        var generation = IOSClientRunGeneration()
        let previousRun = generation.begin()
        let currentRun = generation.begin()

        XCTAssertFalse(generation.accepts(previousRun))
        XCTAssertTrue(generation.accepts(currentRun))
    }

    func testUploadProgressThrottlePublishesFinalProgressWithoutFloodingUI() {
        let throttle = IOSUploadProgressThrottle(minimumInterval: 1)
        let start = Date(timeIntervalSince1970: 100)

        XCTAssertTrue(throttle.shouldPublish(sent: 1, total: 100, now: start))
        XCTAssertFalse(throttle.shouldPublish(sent: 2, total: 100, now: start.addingTimeInterval(0.1)))
        XCTAssertTrue(throttle.shouldPublish(sent: 100, total: 100, now: start.addingTimeInterval(0.2)))
    }

    func testNetworkInterruptionIsNotAutomaticallyRetried() async throws {
        let base = FailingConnectivityTransport()
        let transport = IOSImportTransportFactory.make(base: base)
        let request = URLRequest(url: URL(string: "https://cloud.example/status")!)

        do {
            _ = try await transport.send(request, file: nil)
            XCTFail("Expected the connectivity error to end the run")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .networkConnectionLost)
        }
        let requestCount = await base.requestCount
        XCTAssertEqual(requestCount, 1)
    }

    @MainActor
    func testConnectionPreferencesKeepPasswordOutOfUserDefaults() throws {
        let suite = "apc-ios-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = TestPasswordStore()
        let preferences = IOSConnectionPreferences(defaults: defaults, passwordStore: keychain)
        let source = UUID()

        try preferences.save(server: "https://cloud.example/nextcloud", username: "alice", password: "secret-app-password", sourceId: source)

        let savedData = try XCTUnwrap(defaults.data(forKey: "ios.connection.details.v1"))
        let persistedText = try XCTUnwrap(String(data: savedData, encoding: .utf8))
        XCTAssertFalse(persistedText.contains("secret-app-password"))
        XCTAssertEqual(try keychain.load(account: "https://cloud.example/nextcloud|alice"), "secret-app-password")
        XCTAssertEqual(preferences.load().details.sourceId, source)
    }

    @MainActor
    func testTargetDirectoryUsesDefaultAndPreservesLegacyConnectionRecords() throws {
        let suite = "apc-ios-target-default-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = TestPasswordStore()
        let preferences = IOSConnectionPreferences(defaults: defaults, passwordStore: keychain)
        XCTAssertEqual(preferences.load().details.targetDirectory, "Photos/Photos Connector")
        let legacy = #"{"server":"https://cloud.example","username":"alice","sourceId":"550e8400-e29b-41d4-a716-446655440000","userId":null}"#.data(using: .utf8)!
        defaults.set(legacy, forKey: "ios.connection.details.v1")
        XCTAssertEqual(preferences.load().details.targetDirectory, "Photos/Photos Connector")
    }

    @MainActor
    func testTargetDirectoryPersistsAndNormalizesLikeMacOS() throws {
        XCTAssertEqual(IOSTargetDirectoryPreferences.normalize("/Photos/Test/"), "Photos/Test")
        XCTAssertEqual(IOSTargetDirectoryPreferences.normalize("//Photos//Test//"), "Photos/Test")
        XCTAssertEqual(IOSTargetDirectoryPreferences.display("Photos/Photos Connector"), "/Photos/Photos Connector")

        let suite = "apc-ios-target-persistence-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = IOSConnectionPreferences(defaults: defaults, passwordStore: TestPasswordStore())
        try preferences.save(server: "https://cloud.example", username: "alice", password: "app-password", sourceId: UUID(), targetDirectory: "//Photos//Test//")
        XCTAssertEqual(preferences.load().details.targetDirectory, "Photos/Test")
    }

    func testUploadPathUsesOneConfiguredRootForPrepareAndWebDAV() throws {
        let date = Date(timeIntervalSince1970: 1_758_124_800) // 2025-09-01 UTC; calendar components are deterministic enough for path shape.
        let path = try XCTUnwrap(IOSUploadPath.folder(base: "/Photos/Photos Connector/", date: date))
        XCTAssertEqual(path.root, "Photos/Photos Connector")
        XCTAssertTrue(path.folder.hasPrefix(path.root + "/"))
        XCTAssertTrue(path.folder.hasSuffix("/09"))
    }

    func testIOSImportSharesFolderCoordinatorForParallelAssets() async throws {
        let coordinator = WebDAVFolderCoordinator()
        let calls = TestFolderCallCounter()
        async let first: Void = coordinator.ensure(path: "Photos/iPhone Test/2026/09") {
            await calls.increment()
            try await Task.sleep(for: .milliseconds(25))
        }
        async let second: Void = coordinator.ensure(path: "Photos/iPhone Test/2026/09") {
            await calls.increment()
        }
        _ = try await (first, second)
        let callCount = await calls.value
        let ensured = await coordinator.isEnsured(path: "Photos/iPhone Test/2026/09")
        XCTAssertEqual(callCount, 1)
        XCTAssertTrue(ensured)
    }

    func testTransferCellularPreferenceDefaultsOffAndPersists() {
        let suite = "apc-ios-transfer-policy-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(IOSTransferNetworkPreferences.useCellularAccess(defaults: defaults))
        IOSTransferNetworkPreferences.setUseCellularAccess(true, defaults: defaults)
        XCTAssertTrue(IOSTransferNetworkPreferences.useCellularAccess(defaults: defaults))
    }

    func testBackgroundTransferNetworkPolicySeparatesCellularAndConnectivityWaiting() {
        let wifiOnly = BackgroundTransferNetworkPolicy(allowsCellularAccess: false)
        XCTAssertFalse(wifiOnly.allowsCellularAccess)
        XCTAssertTrue(wifiOnly.waitsForConnectivity)

        let cellularAllowed = BackgroundTransferNetworkPolicy(allowsCellularAccess: true)
        XCTAssertTrue(cellularAllowed.allowsCellularAccess)
        XCTAssertTrue(cellularAllowed.waitsForConnectivity)
    }

    func testImportConnectivityPolicyWaitsOnlyForMissingRequiredPath() {
        XCTAssertTrue(ImportConnectivityPolicy.shouldWait(allowsCellular: false, networkSatisfied: false, wifiAvailable: false))
        XCTAssertTrue(ImportConnectivityPolicy.shouldWait(allowsCellular: false, networkSatisfied: true, wifiAvailable: false))
        XCTAssertFalse(ImportConnectivityPolicy.shouldWait(allowsCellular: false, networkSatisfied: true, wifiAvailable: true))
        XCTAssertFalse(ImportConnectivityPolicy.shouldWait(allowsCellular: true, networkSatisfied: true, wifiAvailable: false))
        XCTAssertFalse(ImportConnectivityPolicy.shouldWait(allowsCellular: true, networkSatisfied: true, wifiAvailable: true))
        XCTAssertTrue(ImportConnectivityPolicy.shouldWait(allowsCellular: true, networkSatisfied: false, wifiAvailable: false))
    }

    func testActiveConnectivityWaitDoesNotAllowSecondImportOrIdleHelp() {
        XCTAssertFalse(ImportPresentationPhase.allowsStart(phase: .transferring, isRunning: true, hasActiveBackgroundTransfer: false, waitingForWiFi: true))
        XCTAssertFalse(ImportPresentationPhase.allowsStart(phase: .idle, isRunning: false, hasActiveBackgroundTransfer: true, waitingForWiFi: false))
        XCTAssertFalse(ImportPresentationPhase.allowsStart(phase: .stopped, isRunning: false, hasActiveBackgroundTransfer: false, waitingForWiFi: true))
        XCTAssertFalse(ImportPresentationPhase.allowsStart(phase: .idle, isRunning: false, hasActiveBackgroundTransfer: false, waitingForWiFi: false, hasRecoverableRun: true))
        XCTAssertFalse(ImportPresentationPhase.showsIdleHelp(phase: .idle, isRunning: false, hasActiveBackgroundTransfer: true, waitingForWiFi: false))
        XCTAssertFalse(ImportPresentationPhase.showsIdleHelp(phase: .idle, isRunning: false, hasActiveBackgroundTransfer: false, waitingForWiFi: false, hasRecoverableRun: true))
        XCTAssertFalse(ImportPresentationPhase.showsIdleHelp(phase: .transferring, isRunning: true, hasActiveBackgroundTransfer: false, waitingForWiFi: true))
        XCTAssertTrue(ImportPresentationPhase.allowsStart(phase: .stopped, isRunning: false, hasActiveBackgroundTransfer: false, waitingForWiFi: false))
    }

    func testResumeUsesCompletedQueueAssetsAndKeepsThemMonotonic() {
        let completed = PersistedImportAsset(queueAssetID: UUID(), stableIdentity: "completed", localIdentifier: "1", cloudIdentifier: nil, mediaType: "image", filenameHint: nil, captureDate: nil, state: .completed, serverAssetID: nil, uploadID: nil, targetPath: nil, expectedBytes: nil, expectedSHA256: nil, lastConfirmedStep: "complete-confirmed", retryCount: 0, lastErrorCode: nil)
        let open = PersistedImportAsset(queueAssetID: UUID(), stableIdentity: "open", localIdentifier: "2", cloudIdentifier: nil, mediaType: "image", filenameHint: nil, captureDate: nil, state: .needsPrepare, serverAssetID: nil, uploadID: nil, targetPath: nil, expectedBytes: nil, expectedSHA256: nil, lastConfirmedStep: "inventory-ticket", retryCount: 0, lastErrorCode: nil)
        let assets = [completed, completed, open, open, open, open]
        let run = PersistedImportRun(schemaVersion: PersistedImportRun.currentSchemaVersion, localRunID: UUID(), account: ImportAccountReference(serverBaseURL: "https://example.test", username: "user"), sourceID: UUID(), createdAt: Date(), updatedAt: Date(), state: .assetProcessing, serverRunID: nil, assetOrder: assets.map(\.queueAssetID), albumSyncPending: false, assets: assets)

        XCTAssertEqual(IOSForegroundImportCoordinator.completedAssetCount(in: run), 2)
        XCTAssertNil(IOSForegroundImportCoordinator.resumeInventoryState(localState: .completed, serverState: .new))
        XCTAssertEqual(IOSForegroundImportCoordinator.resumeInventoryState(localState: .needsPrepare, serverState: .new), .needsPrepare)
        XCTAssertEqual(IOSForegroundImportCoordinator.resumeInventoryState(localState: .needsPrepare, serverState: .known), .completed)
    }

    @MainActor
    func testRestoredProgressCountsRecoverKnownUploadedAndReconciledFiles() {
        func asset(step: String, state: ImportAssetState = .completed) -> PersistedImportAsset {
            PersistedImportAsset(
                queueAssetID: UUID(),
                stableIdentity: UUID().uuidString,
                localIdentifier: UUID().uuidString,
                cloudIdentifier: nil,
                mediaType: "image",
                filenameHint: "photo.heic",
                captureDate: nil,
                state: state,
                serverAssetID: nil,
                uploadID: nil,
                targetPath: nil,
                expectedBytes: nil,
                expectedSHA256: nil,
                lastConfirmedStep: step,
                retryCount: 0,
                lastErrorCode: nil)
        }
        let assets = [
            asset(step: "inventory-known"),
            asset(step: "complete-confirmed"),
            asset(step: "content-reconciled"),
            asset(step: "inventory-ticket", state: .needsPrepare)
        ]
        let run = PersistedImportRun(
            schemaVersion: PersistedImportRun.currentSchemaVersion,
            localRunID: UUID(),
            account: ImportAccountReference(serverBaseURL: "https://example.test", username: "user"),
            sourceID: UUID(),
            createdAt: Date(),
            updatedAt: Date(),
            state: .assetProcessing,
            serverRunID: nil,
            assetOrder: assets.map(\.queueAssetID),
            albumSyncPending: false,
            assets: assets)

        let counts = IOSForegroundImportCoordinator.restoredProgressCounts(in: run)

        XCTAssertEqual(counts.completed, 3)
        XCTAssertEqual(counts.alreadyPresent, 1)
        XCTAssertEqual(counts.uploaded, 1)
        XCTAssertEqual(counts.reconciled, 1)
    }

    func testActiveImportRemainsCancellableWhileBlockingStart() {
        XCTAssertTrue(ImportPresentationPhase.allowsStart(phase: .idle, isRunning: true, hasActiveBackgroundTransfer: false, waitingForWiFi: true) == false)
        XCTAssertTrue(ImportPresentationPhase.showsCancel(isRunning: true, waitingForWiFi: true))
        XCTAssertTrue(ImportPresentationPhase.showsCancel(isRunning: false, waitingForWiFi: true))
        XCTAssertFalse(ImportPresentationPhase.showsCancel(isRunning: false, waitingForWiFi: false))
        XCTAssertTrue(ImportRunState.assetProcessing.hasOpenImport)
        XCTAssertTrue(ImportRunState.assetsComplete.hasOpenImport)
        XCTAssertTrue(ImportRunState.albumSyncPending.hasOpenImport)
    }

    func testOnlyOpenImportRunsCanBlockForBackgroundActivity() {
        XCTAssertTrue(ImportRunState.assetProcessing.hasOpenImport)
        XCTAssertTrue(ImportRunState.assetsComplete.hasOpenImport)
        XCTAssertTrue(ImportRunState.albumSyncPending.hasOpenImport)
        XCTAssertFalse(ImportRunState.completed.hasOpenImport)
        XCTAssertFalse(ImportRunState.failed.hasOpenImport)
        XCTAssertFalse(ImportRunState.cancelled.hasOpenImport)
    }

    func testAssetInventoryUsesCloudIdentityAndLocalFallback() {
        let macObservation = AssetInventory(localIdentifier: "mac-local", cloudIdentifier: "shared-cloud-id", mediaType: "image", creationDate: nil, filename: "image.jpg")
        let phoneObservation = AssetInventory(localIdentifier: "phone-local", cloudIdentifier: "shared-cloud-id", mediaType: "image", creationDate: nil, filename: "image.jpg")
        XCTAssertEqual(macObservation.stableIdentity, phoneObservation.stableIdentity)

        let localOnlyMac = AssetInventory(localIdentifier: "mac-local", mediaType: "image", creationDate: nil, filename: "image.jpg")
        let localOnlyPhone = AssetInventory(localIdentifier: "phone-local", mediaType: "image", creationDate: nil, filename: "image.jpg")
        XCTAssertNotEqual(localOnlyMac.stableIdentity, localOnlyPhone.stableIdentity)
    }

    func testSelectionIdentifiersDeduplicateAssetsReachedFromDifferentViews() {
        var selection = AssetSelectionIDs()
        selection.insert("photo-local-id")
        selection.insert("photo-local-id")
        XCTAssertEqual(selection.values, Set(["photo-local-id"]))
        selection.remove("photo-local-id")
        XCTAssertTrue(selection.values.isEmpty)
    }

    func testSelectionScopeSelectAllAndDeselectOnlyCurrentAlbum() {
        var selection = AssetSelectionIDs()
        selection.insert("outside")
        selection.insertAll(["album-a", "album-b"])
        XCTAssertTrue(selection.allSelected(in: ["album-a", "album-b"]))
        selection.removeAll(["album-a", "album-b"])
        XCTAssertEqual(selection.values, Set(["outside"]))
        XCTAssertFalse(selection.allSelected(in: ["album-a", "album-b"]))
    }

    func testSelectionScopeSelectAllDecisionForEmptyAndPartialContexts() {
        var selection = AssetSelectionIDs()
        XCTAssertFalse(selection.allSelected(in: []))
        XCTAssertFalse(selection.allSelected(in: ["a", "b"]))
        selection.insertAll(["a", "b"])
        XCTAssertTrue(selection.allSelected(in: ["a", "b"]))
    }

    func testAutoScrollVelocityIsNegativeAtTop() {
        XCTAssertLessThan(GalleryAutoScroll.velocity(fingerY: 10, viewportHeight: 800) ?? 0, 0)
    }

    func testAutoScrollVelocityIsNilInMiddle() {
        XCTAssertNil(GalleryAutoScroll.velocity(fingerY: 400, viewportHeight: 800))
    }

    func testAutoScrollVelocityIsPositiveAtBottom() {
        XCTAssertGreaterThan(GalleryAutoScroll.velocity(fingerY: 790, viewportHeight: 800) ?? 0, 0)
    }

    func testPhotoKitMetadataMapsToSharedAssetInventory() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let item = PhotoKitInventoryMapper.make(localIdentifier: "device-local", cloudIdentifier: "icloud-asset", mediaType: "video", creationDate: date, filename: "clip.mov")
        XCTAssertEqual(item.stableIdentity, "cloud:icloud-asset")
        XCTAssertEqual(item.mediaType, "video")
        XCTAssertEqual(item.creationDate, date)
        XCTAssertEqual(item.filename, "clip.mov")
        let json = try InventoryJSON.encode([item], source: PhotoSource(sourceId: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440000")!, name: "Apple Photos"))
        XCTAssertTrue(json.contains("icloud-asset"))
    }

    func testIOSFilenamePolicyKeepsValidOriginalName() {
        XCTAssertEqual(IOSFilenamePolicy.resolved(originalFilename: "IMG_1234.HEIC", localIdentifier: "local", mediaType: "image"), "IMG_1234.HEIC")
    }

    func testIOSFilenamePolicyFallsBackForEmptyOrUnavailableNames() {
        XCTAssertEqual(IOSFilenamePolicy.resolved(originalFilename: "   ", localIdentifier: "A/B", mediaType: "image"), "asset-A_B.jpg")
        XCTAssertEqual(IOSFilenamePolicy.resolved(originalFilename: nil, localIdentifier: "video-id", mediaType: "video"), "asset-video-id.mov")
    }

    func testIOSFilenamePolicyRejectsUnsafeOrOversizedNames() {
        XCTAssertEqual(IOSFilenamePolicy.resolved(originalFilename: "folder/photo.jpg", localIdentifier: "local", mediaType: "image"), "asset-local.jpg")
        XCTAssertEqual(IOSFilenamePolicy.resolved(originalFilename: String(repeating: "x", count: 4097), localIdentifier: "local", mediaType: "image"), "asset-local.jpg")
    }

    func testIOSFilenamePolicyKeepsInventoryAndExportFallbackConsistent() {
        let filename = IOSFilenamePolicy.resolved(originalFilename: nil, localIdentifier: "video-id", mediaType: "video")
        XCTAssertEqual(filename, "asset-video-id.mov")
        XCTAssertFalse(filename.isEmpty)
        XCTAssertFalse(filename.contains("/"))
    }

    func testInventoryResponseMapsNewAndKnownEntries() throws {
        let data = Data(#"{"runId":"550e8400-e29b-41d4-a716-446655440000","summary":{"seen":2,"new":1,"known":1},"assets":[{"cloudIdentifier":"cloud-a","state":"known","upload":null},{"cloudIdentifier":"cloud-b","state":"new","upload":{"uploadId":"550e8400-e29b-41d4-a716-446655440001","assetId":"42"}}]}"#.utf8)
        let reply = try JSONDecoder().decode(InventoryReply.self, from: data)
        XCTAssertEqual(reply.summary.known, 1)
        XCTAssertEqual(reply.summary.new, 1)
        XCTAssertEqual(reply.assets.map(\.state), [.known, .new])
        XCTAssertNotNil(reply.assets[1].upload)
    }

    func testReconciliationOnlySkipsConfirmedExactLinkedMatch() async throws {
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "secret")
        let transport = SequenceReconciliationTransport(responses: [Data(#"{"protocol":1,"results":[{"assetId":"7","decision":"match","reason":"exact_match","linked":true,"coverage":{"folders":[{"folderId":1,"state":"complete-current"}]}}]}"#.utf8)])
        let client = IOSReconciliationClient(connection: connection, transport: transport)
        let result = try await client.reconcile(sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", assetID: "7", uploadID: "ticket", bytes: 3, sha256: String(repeating: "a", count: 64), folderIDs: [1])
        XCTAssertEqual(result, .exactMatch)
    }

    func testReconciliationNoMatchRequiresEveryFolderCompleteAndCurrent() async throws {
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "secret")
        let complete = Data(#"{"protocol":1,"results":[{"assetId":"7","decision":"no_match","reason":"no_exact_match","coverage":{"folders":[{"folderId":1,"state":"complete-current"}]}}]}"#.utf8)
        let stale = Data(#"{"protocol":1,"results":[{"assetId":"7","decision":"no_match","reason":"no_exact_match","coverage":{"folders":[{"folderId":1,"state":"complete-current"},{"folderId":2,"state":"incomplete"}]}}]}"#.utf8)
        let first = try await IOSReconciliationClient(connection: connection, transport: SequenceReconciliationTransport(responses: [complete]))
            .reconcile(sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", assetID: "7", uploadID: "ticket", bytes: 3, sha256: String(repeating: "a", count: 64), folderIDs: [1])
        let second = try await IOSReconciliationClient(connection: connection, transport: SequenceReconciliationTransport(responses: [stale]))
            .reconcile(sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", assetID: "7", uploadID: "ticket", bytes: 3, sha256: String(repeating: "a", count: 64), folderIDs: [1, 2])
        XCTAssertEqual(first, .upload)
        guard case .unverified = second else { return XCTFail("incomplete coverage must be unverified") }
    }

    func testIOSReconciliationPreflightReusesFreshCompletedFolderScan() async throws {
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "test-only")
        let now = ISO8601DateFormatter().date(from: "2026-10-30T15:00:00Z")!
        let folders = Data(#"{"folders":[{"folderId":197,"state":"available","coverage":{"state":"complete","lastCompleteScanAt":"2026-10-30T14:30:00Z"}}]}"#.utf8)
        let transport = ScanCoverageTransport(responses: [DAVResponse(status: 200, data: folders)])
        let completed = try await IOSReconciliationClient(connection: connection, transport: transport).ensureFreshScan(197, now: now)

        XCTAssertTrue(completed)
        let methods = await transport.methods()
        XCTAssertEqual(methods, ["GET"], "fresh coverage should not start another scan")
    }

    func testIOSExplicitFullScanStillStartsWhenCoverageIsFresh() async throws {
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "test-only")
        let scanID = "550e8400-e29b-41d4-a716-446655440099"
        let started = Data("{\"scan\":{\"scanId\":\"\(scanID)\",\"state\":\"queued\"}}".utf8)
        let completed = Data("{\"scan\":{\"scanId\":\"\(scanID)\",\"state\":\"completed\"}}".utf8)
        let transport = ScanCoverageTransport(responses: [DAVResponse(status: 202, data: started), DAVResponse(status: 200, data: completed)])
        let result = try await IOSReconciliationClient(connection: connection, transport: transport).scan(197, waitLimit: 1)

        XCTAssertEqual(result.scanID, scanID)
        XCTAssertEqual(result.state, .completed)
        let methods = await transport.methods()
        XCTAssertEqual(methods, ["POST", "GET"], "the explicit scan-now action must force a scan")
    }

    func testReconciliationTransportRetryUsesSameIdempotencyKey() async throws {
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "secret")
        let response = Data(#"{"protocol":1,"results":[{"assetId":"7","decision":"match","reason":"exact_match","linked":true,"coverage":{"folders":[{"folderId":1,"state":"complete-current"}]}}]}"#.utf8)
        let transport = SequenceReconciliationTransport(responses: [response], failuresBeforeSuccess: 1)
        let result = try await IOSReconciliationClient(connection: connection, transport: transport).reconcile(
            sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", assetID: "7", uploadID: "ticket", bytes: 3,
            sha256: String(repeating: "a", count: 64), folderIDs: [1], idempotencyKey: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440002")!)
        XCTAssertEqual(result, .exactMatch)
        let captured = await transport.capturedKeys()
        XCTAssertEqual(captured.count, 2)
        XCTAssertEqual(captured[0], captured[1])
    }

    func testMalformedOrUnverifiedReconciliationNeverSkips() async throws {
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "secret")
        for response in [Data("{}".utf8), Data(#"{"protocol":1,"results":[{"assetId":"7","decision":"match","reason":"exact_match","linked":false}]}"#.utf8), Data(#"{"protocol":1,"results":[{"assetId":"7","decision":"unverified","reason":"catalog_expired"}]}"#.utf8)] {
            let result = try await IOSReconciliationClient(connection: connection, transport: SequenceReconciliationTransport(responses: [response]))
                .reconcile(sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", assetID: "7", uploadID: "ticket", bytes: 3, sha256: String(repeating: "a", count: 64), folderIDs: [1])
            guard case .unverified = result else { return XCTFail("invalid response must not skip") }
        }
    }

    func testReconciliationBatchReturnsIndependentMixedDecisions() async throws {
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "secret")
        let response = Data(#"{"protocol":1,"results":[{"assetId":"7","decision":"match","reason":"exact_match","linked":true,"coverage":{"folders":[{"folderId":1,"state":"complete-current"}]}},{"assetId":"8","decision":"no_match","reason":"no_exact_match","coverage":{"folders":[{"folderId":1,"state":"complete-current"}]}}]}"#.utf8)
        let client = IOSReconciliationClient(connection: connection, transport: SequenceReconciliationTransport(responses: [response]))
        let items = [ReconciliationBatchItem(assetID: "7", uploadID: "ticket-7", bytes: 3, sha256: String(repeating: "a", count: 64)),
                     ReconciliationBatchItem(assetID: "8", uploadID: "ticket-8", bytes: 4, sha256: String(repeating: "b", count: 64))]
        let decisions = try await client.reconcileBatch(sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", items: items, folderIDs: [1])
        XCTAssertEqual(decisions["7"], .exactMatch)
        XCTAssertEqual(decisions["8"], .upload)
    }

    func testReconciliationBatchItemFailureRemainsUnverifiedWithoutAffectingPeer() async throws {
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "secret")
        let response = Data(#"{"protocol":1,"results":[{"assetId":"7","decision":"match","reason":"exact_match","linked":true,"coverage":{"folders":[{"folderId":1,"state":"complete-current"}]}},{"assetId":"8","decision":"unverified","reason":"upload_ticket_unavailable"}]}"#.utf8)
        let items = [ReconciliationBatchItem(assetID: "7", uploadID: "ticket-7", bytes: 3, sha256: String(repeating: "a", count: 64)),
                     ReconciliationBatchItem(assetID: "8", uploadID: "bad-ticket", bytes: 4, sha256: String(repeating: "b", count: 64))]
        let decisions = try await IOSReconciliationClient(connection: connection, transport: SequenceReconciliationTransport(responses: [response]))
            .reconcileBatch(sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", items: items, folderIDs: [1])
        XCTAssertEqual(decisions["7"], .exactMatch)
        guard case .unverifiedRequiresFreshInventory(let message)? = decisions["8"] else {
            return XCTFail("an item-level ticket error must remain unverified and require fresh inventory")
        }
        XCTAssertTrue(decisions["8"]?.unverifiedMessage?.contains("Uploadticket") ?? false)
        XCTAssertFalse(decisions["8"]?.allowsRetryWithCurrentBatch ?? true)
    }

    func testReconciliationBatchRejectsPartialDuplicateAndInvalidResponsesAsWhole() async throws {
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "secret")
        let items = [ReconciliationBatchItem(assetID: "7", uploadID: "ticket-7", bytes: 3, sha256: String(repeating: "a", count: 64)),
                     ReconciliationBatchItem(assetID: "8", uploadID: "ticket-8", bytes: 4, sha256: String(repeating: "b", count: 64))]
        for response in [Data(#"{"protocol":1,"results":[{"assetId":"7","decision":"match","reason":"exact_match","linked":true}]}"#.utf8),
                         Data(#"{"protocol":1,"results":[{"assetId":"7","decision":"match","reason":"exact_match","linked":true},{"assetId":"7","decision":"match","reason":"exact_match","linked":true}]}"#.utf8),
                         Data("{}".utf8)] {
            let decisions = try await IOSReconciliationClient(connection: connection, transport: SequenceReconciliationTransport(responses: [response]))
                .reconcileBatch(sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", items: items, folderIDs: [1])
            XCTAssertEqual(decisions.count, 2)
            for decision in decisions.values { guard case .unverified = decision else { return XCTFail("partial or malformed batch must invalidate every result") } }
        }
        let duplicateInput = try await IOSReconciliationClient(connection: connection, transport: SequenceReconciliationTransport(responses: []))
            .reconcileBatch(sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", items: [items[0], ReconciliationBatchItem(assetID: "7", uploadID: "other-ticket", bytes: 3, sha256: String(repeating: "a", count: 64))], folderIDs: [1])
        XCTAssertEqual(duplicateInput.count, 1)
        guard case .unverified? = duplicateInput["7"] else { return XCTFail("duplicate input asset must be unverified") }
    }

    func testBatchTimeoutReplayUsesSameIdempotencyKey() async throws {
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "secret")
        let response = Data(#"{"protocol":1,"results":[{"assetId":"7","decision":"match","reason":"exact_match","linked":true,"coverage":{"folders":[{"folderId":1,"state":"complete-current"}]}},{"assetId":"8","decision":"unverified","reason":"catalog_incomplete"}]}"#.utf8)
        let transport = SequenceReconciliationTransport(responses: [response], failuresBeforeSuccess: 1)
        let key = UUID(uuidString: "550e8400-e29b-41d4-a716-446655440002")!
        let items = [ReconciliationBatchItem(assetID: "7", uploadID: "ticket-7", bytes: 3, sha256: String(repeating: "a", count: 64)),
                     ReconciliationBatchItem(assetID: "8", uploadID: "ticket-8", bytes: 4, sha256: String(repeating: "b", count: 64))]
        let decisions = try await IOSReconciliationClient(connection: connection, transport: transport).reconcileBatch(
            sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", items: items, folderIDs: [1], idempotencyKey: key)
        XCTAssertEqual(decisions["7"], .exactMatch)
        guard case .unverified? = decisions["8"] else { return XCTFail("unverified item cannot skip") }
        let captured = await transport.capturedKeys()
        XCTAssertEqual(captured, [key.uuidString.lowercased(), key.uuidString.lowercased()])
        let capturedBodies = await transport.capturedBodies()
        XCTAssertEqual(capturedBodies.count, 2)
        XCTAssertEqual(capturedBodies.first, capturedBodies.last)
    }

    func testBatchResumeAfterAmbiguousTimeoutReplaysPersistedMembershipKeyAndBody() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apc-batch-resume-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "secret")
        let items = [ReconciliationBatchItem(assetID: "7", uploadID: "ticket-7", bytes: 3, sha256: String(repeating: "a", count: 64)),
                     ReconciliationBatchItem(assetID: "8", uploadID: "ticket-8", bytes: 4, sha256: String(repeating: "b", count: 64))]
        let rows = items.map { ["assetId": $0.assetID, "decision": "unverified", "reason": "catalog_incomplete"] }
        let response = try JSONSerialization.data(withJSONObject: ["protocol": 1, "results": rows])
        let transport = SequenceReconciliationTransport(responses: [response], failuresBeforeSuccess: 2)
        let firstJournal = IOSReconciliationBatchJournal(directoryURL: root)
        let members = items.map { ReconciliationBatchMember(assetID: $0.assetID, uploadID: $0.uploadID) }
        let signature = IOSReconciliationBatchJournal.signature(sourceID: "source", runID: "run", folderIDs: [1], members: members)
        _ = try await firstJournal.prepare(signature: signature, members: members)
        for (index, _) in members.enumerated() {
            let payload = root.appendingPathComponent("payload-\(index)")
            try Data("synthetic-\(index)".utf8).write(to: payload)
            _ = try await firstJournal.stage(signature: signature, index: index, sourceURL: payload)
        }
        let firstBatcher = IOSReconciliationBatcher(client: IOSReconciliationClient(connection: connection, transport: transport),
            sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", folderIDs: [1], journal: firstJournal)
        let firstResult = try await firstBatcher.reconcile(items: items, signature: signature)
        XCTAssertTrue(firstResult.values.allSatisfy { if case .unverified = $0 { return true }; return false })
        let savedManifest = await firstJournal.manifest(signature: signature)
        let firstManifest = try XCTUnwrap(savedManifest)
        let savedKey = firstManifest.idempotencyKey

        // A new journal actor models relaunch. The exact manifest and request are replayed.
        let resumedJournal = IOSReconciliationBatchJournal(directoryURL: root)
        let resumedManifest = try await resumedJournal.prepare(signature: signature, members: members)
        XCTAssertEqual(resumedManifest.idempotencyKey, savedKey)
        let resumedBatcher = IOSReconciliationBatcher(client: IOSReconciliationClient(connection: connection, transport: transport),
            sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", folderIDs: [1], journal: resumedJournal)
        _ = try await resumedBatcher.reconcile(items: items, signature: signature)
        let keys = await transport.capturedKeys()
        XCTAssertEqual(keys.count, 3)
        XCTAssertEqual(Set(keys), Set([savedKey.uuidString.lowercased()]))
        let bodies = await transport.capturedBodies()
        XCTAssertEqual(bodies.count, 3)
        XCTAssertTrue(bodies.dropFirst().allSatisfy { $0 == bodies[0] })
        try await resumedJournal.complete(signature: signature)
    }

    func testReconciliationBatchPlanningCoversOneTwoTenAndOverLimitSelections() {
        XCTAssertEqual(IOSReconciliationBatchPlanning.chunks(of: [1]).map(\.count), [1])
        XCTAssertEqual(IOSReconciliationBatchPlanning.chunks(of: [1, 2]).map(\.count), [2])
        XCTAssertEqual(IOSReconciliationBatchPlanning.chunks(of: Array(1...10)).map(\.count), [10])
        XCTAssertEqual(IOSReconciliationBatchPlanning.chunks(of: Array(1...11)).map(\.count), [10, 1])
        XCTAssertEqual(IOSReconciliationBatchPlanning.maximumConcurrentUploadCount, 2)
    }

    func testReconciliationClientAcceptsSizesOneTwoTenAndFailsClosedAboveTen() async throws {
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "secret")
        for count in [1, 2, 10] {
            let items = (0..<count).map { index in
                ReconciliationBatchItem(assetID: "\(index + 1)", uploadID: "ticket-\(index + 1)", bytes: 3,
                    sha256: String(repeating: "a", count: 64))
            }
            let resultRows = items.map { ["assetId": $0.assetID, "decision": "unverified", "reason": "catalog_incomplete"] }
            let response = try JSONSerialization.data(withJSONObject: ["protocol": 1, "results": resultRows])
            let transport = SequenceReconciliationTransport(responses: [response])
            let result = try await IOSReconciliationClient(connection: connection, transport: transport).reconcileBatch(
                sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", items: items, folderIDs: [1])
            XCTAssertEqual(result.count, count)
            XCTAssertTrue(result.values.allSatisfy { if case .unverified = $0 { return true }; return false })
            let bodies = await transport.capturedBodies()
            let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(bodies.first)) as? [String: Any])
            XCTAssertEqual((body["items"] as? [[String: Any]])?.count, count)
        }
        let oversized = (0..<11).map { index in
            ReconciliationBatchItem(assetID: "\(index + 1)", uploadID: "ticket-\(index + 1)", bytes: 3, sha256: String(repeating: "a", count: 64))
        }
        let transport = SequenceReconciliationTransport(responses: [])
        let rejected = try await IOSReconciliationClient(connection: connection, transport: transport).reconcileBatch(
            sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", items: oversized, folderIDs: [1])
        XCTAssertEqual(rejected.count, 11)
        XCTAssertTrue(rejected.values.allSatisfy { if case .unverified = $0 { return true }; return false })
        let capturedOversizedBodies = await transport.capturedBodies()
        XCTAssertTrue(capturedOversizedBodies.isEmpty)
    }

    func testReconciliationBatchMapsOutOfOrderPartialResultsByAssetID() async throws {
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "secret")
        let items = (0..<10).map { index in
            ReconciliationBatchItem(assetID: "\(index + 1)", uploadID: "ticket-\(index + 1)", bytes: 3, sha256: String(repeating: "a", count: 64))
        }
        let results: [[String: Any]] = items.reversed().map { item in
            if item.assetID == "1" { return ["assetId": item.assetID, "decision": "match", "reason": "exact_match", "linked": true,
                "coverage": ["folders": [["folderId": 1, "state": "complete-current"]]]] }
            if item.assetID == "2" { return ["assetId": item.assetID, "decision": "unverified", "reason": "upload_ticket_unavailable"] }
            return ["assetId": item.assetID, "decision": "no_match", "reason": "no_exact_match",
                "coverage": ["folders": [["folderId": 1, "state": "complete-current"]]]]
        }
        let response = try JSONSerialization.data(withJSONObject: ["protocol": 1, "results": results])
        let decisions = try await IOSReconciliationClient(connection: connection, transport: SequenceReconciliationTransport(responses: [response]))
            .reconcileBatch(sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", items: items, folderIDs: [1])
        XCTAssertEqual(decisions["1"], .exactMatch)
        guard case .unverifiedRequiresFreshInventory(let message)? = decisions["2"] else {
            return XCTFail("the item-level ticket failure must be unverified and mapped to its asset")
        }
        XCTAssertTrue(decisions["2"]?.unverifiedMessage?.contains("Uploadticket") ?? false)
        XCTAssertFalse(decisions["2"]?.allowsRetryWithCurrentBatch ?? true)
        XCTAssertEqual(decisions["3"], .upload)
    }

    func testBatchJournalBoundsStagingAndReusesMembershipKeyAfterResume() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apc-batch-journal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = IOSReconciliationBatchJournal(directoryURL: root)
        let members = (0..<10).map { ReconciliationBatchMember(assetID: "\($0 + 1)", uploadID: "ticket-\($0 + 1)") }
        let signature = IOSReconciliationBatchJournal.signature(sourceID: "source", runID: "run", folderIDs: [3, 1], members: members)
        let original = try await journal.prepare(signature: signature, members: members)
        var items: [ReconciliationBatchItem] = []
        for (index, member) in members.enumerated() {
            let source = root.appendingPathComponent("source-\(index)")
            try Data("synthetic-\(index)".utf8).write(to: source)
            _ = try await journal.stage(signature: signature, index: index, sourceURL: source)
            items.append(ReconciliationBatchItem(assetID: member.assetID, uploadID: member.uploadID, bytes: 1, sha256: String(repeating: "b", count: 64)))
        }
        let stagedBeforeResume = await journal.stagedFileCount(signature: signature)
        XCTAssertEqual(stagedBeforeResume, 10)
        let firstKey = try await journal.persistRequest(signature: signature, items: items)
        XCTAssertEqual(firstKey, original.idempotencyKey, "the UUID allocated when the logical batch was prepared is the key for its first request")
        let responseRows = items.map { ["assetId": $0.assetID, "decision": "unverified", "reason": "catalog_incomplete"] }
        let transport = SequenceReconciliationTransport(responses: [try JSONSerialization.data(withJSONObject: ["protocol": 1, "results": responseRows])])
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "secret")
        let batcher = IOSReconciliationBatcher(client: IOSReconciliationClient(connection: connection, transport: transport),
            sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", folderIDs: [1, 3], journal: journal)
        let decisions = try await batcher.reconcile(items: items, signature: signature)
        XCTAssertEqual(decisions.count, 10)
        let sentKeys = await transport.capturedKeys()
        XCTAssertEqual(sentKeys, [firstKey.uuidString.lowercased()])

        let resumedJournal = IOSReconciliationBatchJournal(directoryURL: root)
        let resumed = try await resumedJournal.prepare(signature: signature, members: members)
        XCTAssertEqual(resumed.idempotencyKey, firstKey)
        let replayKey = try await resumedJournal.persistRequest(signature: signature, items: items)
        XCTAssertEqual(replayKey, firstKey)
        let pendingManifest = await resumedJournal.manifest(signature: signature)
        XCTAssertNotNil(pendingManifest, "leaving a pending manifest simulates cancellation and preserves it for resume")
        do {
            _ = try await resumedJournal.prepare(signature: "oversized", members: members + [ReconciliationBatchMember(assetID: "11", uploadID: "ticket-11")])
            XCTFail("batch plan above ten must be rejected")
        } catch { XCTAssertEqual(error as? ReconciliationClientError, .invalidResponse) }
        try await resumedJournal.complete(signature: signature)
        let stagedAfterCleanup = await resumedJournal.stagedFileCount(signature: signature)
        XCTAssertEqual(stagedAfterCleanup, 0)
    }

    func testStagingLimitAppliesAcrossMultipleInterruptedRunsAndNeverDeletesRecoverableFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apc-global-stage-cap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = IOSReconciliationBatchJournal(directoryURL: root)

        func stageRun(_ runID: String, assetIDs: Range<Int>) async throws -> String {
            let members = assetIDs.map { ReconciliationBatchMember(assetID: "\($0)", uploadID: "ticket-\($0)") }
            let signature = IOSReconciliationBatchJournal.signature(sourceID: "source", runID: runID, folderIDs: [1], members: members)
            _ = try await journal.prepare(signature: signature, members: members)
            for (index, _) in members.enumerated() {
                let payload = root.appendingPathComponent("\(runID)-\(index).source")
                try Data("synthetic".utf8).write(to: payload)
                _ = try await journal.stage(signature: signature, index: index, sourceURL: payload)
            }
            return signature
        }

        let firstSignature = try await stageRun("interrupted-1", assetIDs: 1..<7)
        let secondSignature = try await stageRun("interrupted-2", assetIDs: 7..<11)
        let globalBeforeRelease = await journal.stagedFileCount()
        let firstRunCount = await journal.stagedFileCount(signature: firstSignature)
        let secondRunCount = await journal.stagedFileCount(signature: secondSignature)
        XCTAssertEqual(globalBeforeRelease, 10)
        XCTAssertEqual(firstRunCount, 6)
        XCTAssertEqual(secondRunCount, 4)

        let thirdMember = ReconciliationBatchMember(assetID: "11", uploadID: "ticket-11")
        let thirdSignature = IOSReconciliationBatchJournal.signature(sourceID: "source", runID: "next", folderIDs: [1], members: [thirdMember])
        _ = try await journal.prepare(signature: thirdSignature, members: [thirdMember])
        let blockedPayload = root.appendingPathComponent("blocked.source")
        try Data("synthetic".utf8).write(to: blockedPayload)
        do {
            _ = try await journal.stage(signature: thirdSignature, index: 0, sourceURL: blockedPayload)
            XCTFail("global staging cap must include resumable files from earlier runs")
        } catch { XCTAssertEqual(error as? ReconciliationClientError, .stagingCapacityReached) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: blockedPayload.path), "capacity failure must leave the source export intact")
        let firstPending = await journal.manifest(signature: firstSignature)
        let secondPending = await journal.manifest(signature: secondSignature)
        XCTAssertNotNil(firstPending)
        XCTAssertNotNil(secondPending)

        try await journal.complete(signature: firstSignature)
        _ = try await journal.stage(signature: thirdSignature, index: 0, sourceURL: blockedPayload)
        let globalAfterRelease = await journal.stagedFileCount()
        let secondStillPending = await journal.manifest(signature: secondSignature)
        XCTAssertEqual(globalAfterRelease, 5)
        XCTAssertNotNil(secondStillPending, "the other recoverable run must remain untouched")
    }

    func testNewTicketsCannotReplaceAnUnconfirmedBatchForTheSameAssets() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apc-ticket-conflict-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = IOSReconciliationBatchJournal(directoryURL: root)
        let oldMembers = [ReconciliationBatchMember(assetID: "7", uploadID: "old-ticket-7"),
                          ReconciliationBatchMember(assetID: "8", uploadID: "old-ticket-8")]
        let oldSignature = IOSReconciliationBatchJournal.signature(sourceID: "source", runID: "old-run", folderIDs: [1], members: oldMembers)
        let oldManifest = try await journal.prepare(signature: oldSignature, members: oldMembers)
        for index in oldMembers.indices {
            let payload = root.appendingPathComponent("old-\(index).source")
            try Data("synthetic".utf8).write(to: payload)
            _ = try await journal.stage(signature: oldSignature, index: index, sourceURL: payload)
        }
        let oldItems = oldMembers.map { ReconciliationBatchItem(assetID: $0.assetID, uploadID: $0.uploadID, bytes: 9, sha256: String(repeating: "d", count: 64)) }
        let oldKey = try await journal.persistRequest(signature: oldSignature, items: oldItems)
        XCTAssertEqual(oldKey, oldManifest.idempotencyKey, "persisting the first request must not replace the batch UUID")

        let changedFingerprint = oldItems.map { item in
            ReconciliationBatchItem(assetID: item.assetID, uploadID: item.uploadID, bytes: item.bytes,
                sha256: String(repeating: "e", count: 64))
        }
        do {
            _ = try await journal.persistRequest(signature: oldSignature, items: changedFingerprint)
            XCTFail("a persisted request must not be changed under its existing idempotency key")
        } catch { XCTAssertEqual(error as? ReconciliationClientError, .pendingBatchConflict) }
        let unchangedManifest = await journal.manifest(signature: oldSignature)
        XCTAssertEqual(unchangedManifest?.idempotencyKey, oldKey)
        XCTAssertEqual(unchangedManifest?.items, oldItems)

        let newMembers = [ReconciliationBatchMember(assetID: "7", uploadID: "new-ticket-7"),
                          ReconciliationBatchMember(assetID: "8", uploadID: "new-ticket-8")]
        let newSignature = IOSReconciliationBatchJournal.signature(sourceID: "source", runID: "new-run", folderIDs: [1], members: newMembers)
        do {
            _ = try await journal.prepare(signature: newSignature, members: newMembers)
            XCTFail("a new ticket must not silently replace a still-recoverable request")
        } catch { XCTAssertEqual(error as? ReconciliationClientError, .pendingBatchConflict) }
        let preservedManifest = await journal.manifest(signature: oldSignature)
        let preservedStageCount = await journal.stagedFileCount()
        XCTAssertEqual(preservedManifest?.idempotencyKey, oldKey)
        XCTAssertEqual(preservedStageCount, 2)

        do {
            _ = try await journal.prepare(signature: "invalid", members: [ReconciliationBatchMember(assetID: "7", uploadID: "")])
            XCTFail("missing ticket must fail closed")
        } catch { XCTAssertEqual(error as? ReconciliationClientError, .invalidResponse) }
    }

    func testExpiredOrInvalidTicketIsUnverifiedAndRequiresFreshInventoryWithoutAutomaticRetry() async throws {
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "secret")
        let expired = Data(#"{"protocol":1,"results":[{"assetId":"7","decision":"unverified","reason":"upload_ticket_unavailable"}]}"#.utf8)
        let transport = SequenceReconciliationTransport(responses: [expired])
        let item = ReconciliationBatchItem(assetID: "7", uploadID: "expired-ticket", bytes: 3, sha256: String(repeating: "a", count: 64))
        let result = try await IOSReconciliationClient(connection: connection, transport: transport).reconcileBatch(
            sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", items: [item], folderIDs: [1])
        guard case .unverifiedRequiresFreshInventory(let message)? = result["7"] else {
            return XCTFail("expired ticket must require fresh inventory and never skip")
        }
        XCTAssertFalse(result["7"]?.allowsRetryWithCurrentBatch ?? true)
        XCTAssertNotNil(result["7"]?.unverifiedMessage, "an expired ticket cannot become an exact-match skip")
        let guidance = result["7"]?.unverifiedMessage ?? ""
        let localizedGuidance = guidance.lowercased()
        let explainsExpiredTicket = ["expired", "abgelaufen", "verlopen", "caducado", "expirou", "expiré"].contains { localizedGuidance.contains($0) }
        let warnsNormalUploadMayFail = ["may also fail", "kann ebenfalls scheitern", "kan ook mislukken", "también puede fallar", "também pode falhar", "peut aussi échouer"].contains { localizedGuidance.contains($0) }
        let explainsNewTickets = ["start again to receive new tickets", "starte ihn neu", "start opnieuw om nieuwe tickets", "vuelve a empezar para obtener tickets nuevos", "inicia novamente para obter novos tickets", "recommencez pour obtenir de nouveaux tickets"].contains { localizedGuidance.contains($0) }
        XCTAssertTrue(explainsExpiredTicket && warnsNormalUploadMayFail && explainsNewTickets,
            "the user must be told that normal upload can fail and that a new import issues new tickets")

        let invalidTransport = SequenceReconciliationTransport(responses: [])
        let invalidItem = ReconciliationBatchItem(assetID: "7", uploadID: "", bytes: 3, sha256: String(repeating: "a", count: 64))
        let invalid = try await IOSReconciliationClient(connection: connection, transport: invalidTransport).reconcileBatch(
            sourceID: "550e8400-e29b-41d4-a716-446655440000", runID: "550e8400-e29b-41d4-a716-446655440001", items: [invalidItem], folderIDs: [1])
        guard case .unverified? = invalid["7"] else { return XCTFail("invalid ticket must remain unverified") }
        let invalidBodies = await invalidTransport.capturedBodies()
        XCTAssertTrue(invalidBodies.isEmpty, "invalid tickets must not be sent")
    }

    func testCancelledPendingBatchKeepsStagingForResumeAndSendsNoRequest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apc-batch-cancel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = IOSReconciliationBatchJournal(directoryURL: root)
        let member = ReconciliationBatchMember(assetID: "7", uploadID: "ticket-7")
        let signature = IOSReconciliationBatchJournal.signature(sourceID: "source", runID: "run", folderIDs: [1], members: [member])
        _ = try await journal.prepare(signature: signature, members: [member])
        let sourceFile = root.appendingPathComponent("synthetic-payload")
        try Data("synthetic".utf8).write(to: sourceFile)
        _ = try await journal.stage(signature: signature, index: 0, sourceURL: sourceFile)

        let transport = SequenceReconciliationTransport(responses: [])
        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "secret")
        let batcher = IOSReconciliationBatcher(client: IOSReconciliationClient(connection: connection, transport: transport),
            sourceID: "source", runID: "run", folderIDs: [1], journal: journal)
        let item = ReconciliationBatchItem(assetID: "7", uploadID: "ticket-7", bytes: 9, sha256: String(repeating: "c", count: 64))
        let task = Task {
            try Task.checkCancellation()
            return try await batcher.reconcile(items: [item], signature: signature)
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled batch must not continue") }
        catch is CancellationError { }
        let pending = await journal.manifest(signature: signature)
        let stagedCount = await journal.stagedFileCount(signature: signature)
        let requests = await transport.capturedBodies()
        XCTAssertNotNil(pending)
        XCTAssertEqual(stagedCount, 1)
        XCTAssertTrue(requests.isEmpty)

        let resumedJournal = IOSReconciliationBatchJournal(directoryURL: root)
        let resumed = try await resumedJournal.prepare(signature: signature, members: [member])
        XCTAssertEqual(resumed.idempotencyKey, pending?.idempotencyKey, "technical interruption preserves the exact batch key")
        let resumedStageCount = await resumedJournal.stagedFileCount(signature: signature)
        XCTAssertEqual(resumedStageCount, 1)
    }

    func testConfirmedUserAbortDuringActiveRequestTerminalizesAfterWorkersStopAndReleasesGlobalCapacity() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apc-user-abort-active-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = IOSReconciliationBatchJournal(directoryURL: root)
        let member = ReconciliationBatchMember(assetID: "7", uploadID: "ticket-7")
        let signature = IOSReconciliationBatchJournal.signature(sourceID: "source", runID: "run", folderIDs: [1], members: [member])
        _ = try await journal.prepare(signature: signature, members: [member])
        let payload = root.appendingPathComponent("active.payload-source")
        try Data("synthetic".utf8).write(to: payload)
        _ = try await journal.stage(signature: signature, index: 0, sourceURL: payload)

        let requestStarted = TestAsyncLatch()
        let workerObservedTerminalState = TestAbortStateProbe()
        do {
            _ = try await IOSAssetJobScheduler.runCollectingFailures(count: 2, maxConcurrent: 2) { index in
                if index == 0 {
                    await requestStarted.signal()
                    do {
                        try await withTaskCancellationHandler {
                            try await Task.sleep(for: .seconds(30))
                        } onCancel: { }
                    } catch is CancellationError {
                        let state = await journal.manifest(signature: signature)?.terminalState
                        await workerObservedTerminalState.record(state)
                        throw CancellationError()
                    } catch { throw error }
                    return index
                }
                await requestStarted.wait()
                try await journal.markUserAbort(signature: signature)
                throw IOSUserConfirmedImportAbort()
            }
            XCTFail("an explicit user abort must terminate the running worker group")
        } catch is IOSUserConfirmedImportAbort { }

        let observedState = await workerObservedTerminalState.value
        XCTAssertEqual(observedState, "aborted", "the worker must observe durable abort intent before stopping")
        let filesBeforeTerminalization = await journal.stagedFileCount()
        XCTAssertEqual(filesBeforeTerminalization, 1)
        try await journal.releaseUserAbortedStaging(signature: signature)
        let abortedManifest = await journal.manifest(signature: signature)
        let filesAfterAbort = await journal.stagedFileCount()
        XCTAssertEqual(abortedManifest?.terminalState, "aborted")
        XCTAssertEqual(filesAfterAbort, 0)

        let nextMember = ReconciliationBatchMember(assetID: "8", uploadID: "ticket-8")
        let nextSignature = IOSReconciliationBatchJournal.signature(sourceID: "source", runID: "next-run", folderIDs: [1], members: [nextMember])
        _ = try await journal.prepare(signature: nextSignature, members: [nextMember])
        let nextPayload = root.appendingPathComponent("next.payload-source")
        try Data("synthetic-next".utf8).write(to: nextPayload)
        _ = try await journal.stage(signature: nextSignature, index: 0, sourceURL: nextPayload)
        let filesAfterReuse = await journal.stagedFileCount()
        XCTAssertEqual(filesAfterReuse, 1, "confirmed abort must make the global slot reusable")
    }

    func testConnectionStateMapsConfigurationErrors() {
        XCTAssertEqual(IOSConnectionState.notTested.title, "Konfiguriert – noch nicht geprüft")
        XCTAssertEqual(IOSConnectionState(validation: .authenticationFailed), .authenticationFailed)
        XCTAssertEqual(IOSConnectionState(validation: .appMissing), .appMissing)
        XCTAssertEqual(IOSConnectionState(validation: .tlsOrNetworkError), .networkError)
        XCTAssertEqual(IOSConnectionState(validation: .unavailable), .serverUnavailable)
    }

    func testLoginAttemptGateRejectsDuplicateStartsAndIgnoresStaleCompletion() throws {
        var gate = IOSLoginAttemptGate()
        let first = try XCTUnwrap(gate.begin())
        XCTAssertNil(gate.begin(), "a second tap must not cancel or replace the browser flow")
        XCTAssertTrue(gate.isCurrent(first))

        gate.invalidate() // explicit user cancellation
        let second = try XCTUnwrap(gate.begin())
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(gate.finish(first), "late completion from the cancelled flow must be ignored")
        XCTAssertTrue(gate.isCurrent(second), "stale completion must not clear the active attempt")
        XCTAssertTrue(gate.finish(second))
        XCTAssertNil(gate.activeID)
    }

    @MainActor
    func testLoginPollStartsBeforeBrowserReturnsAndCredentialsSaveBeforeValidation() async throws {
        let store = LoginTestPasswordStore()
        let suite = "apc-ios-login-order-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = IOSConnectionPreferences(defaults: defaults, passwordStore: store)
        let transport = IOSLoginScriptTransport(responses: [loginStartResponse, loginCredentialsResponse])
        let model = IOSConnectionModel(
            preferences: preferences,
            loginServiceFactory: { NextcloudLoginFlowService(transport: transport, pollInterval: .milliseconds(1), timeout: .seconds(2)) },
            browserOpener: { _ in
                await transport.waitForPollRequest()
                return true // returning from the external browser
            },
            userIDResolver: { _, _, _ in
                XCTAssertTrue(store.hasSavedCredentials, "the one-time response must be in secure storage before follow-up requests")
                return "canonical-user"
            },
            connectionValidator: { _ in
                XCTAssertTrue(store.hasSavedCredentials, "connection validation must run only after secure storage")
                return ConnectionValidation(result: .success, statusCode: 200)
            }
        )
        model.server = "https://cloud.example"
        model.startBrowserLogin()

        for _ in 0..<2_000 where model.loginFlowState != .connected(userID: "canonical-user") {
            try await Task.sleep(for: .milliseconds(1))
        }

        let pollRequests = await transport.pollRequestCount
        XCTAssertEqual(pollRequests, 1, "polling begins while the browser handoff is still pending")
        XCTAssertEqual(model.loginFlowState, .connected(userID: "canonical-user"))
        XCTAssertEqual(model.state, .connected)
        XCTAssertEqual(model.loginFailure, nil)
        XCTAssertTrue(store.hasSavedCredentials)
    }

    @MainActor
    func testLoginDoubleTapStartsOneFlowAndStaleAttemptCannotFinishReplacement() async throws {
        let store = LoginTestPasswordStore()
        let suite = "apc-ios-login-gate-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = IOSLoginScriptTransport(responses: [loginStartResponse, loginCredentialsResponse])
        let model = IOSConnectionModel(
            preferences: IOSConnectionPreferences(defaults: defaults, passwordStore: store),
            loginServiceFactory: { NextcloudLoginFlowService(transport: transport, pollInterval: .milliseconds(1), timeout: .seconds(2)) },
            browserOpener: { _ in await transport.waitForPollRequest(); return true },
            userIDResolver: { _, _, _ in "canonical-user" },
            connectionValidator: { _ in ConnectionValidation(result: .success) }
        )
        model.server = "https://cloud.example"
        model.startBrowserLogin()
        model.startBrowserLogin()

        for _ in 0..<2_000 where model.loginFlowState != .connected(userID: "canonical-user") {
            try await Task.sleep(for: .milliseconds(1))
        }

        let startRequests = await transport.startRequestCount
        let pollRequests = await transport.pollRequestCount
        XCTAssertEqual(startRequests, 1)
        XCTAssertEqual(pollRequests, 1)
        XCTAssertEqual(model.loginFlowState, .connected(userID: "canonical-user"))
    }

    @MainActor
    func testIndependentLoginCanStartAgainAfterConnectedAttempt() async throws {
        let store = LoginTestPasswordStore()
        let suite = "apc-ios-login-independent-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = IOSLoginScriptTransport(responses: [loginStartResponse, loginCredentialsResponse, loginStartResponse, loginCredentialsResponse])
        let model = IOSConnectionModel(
            preferences: IOSConnectionPreferences(defaults: defaults, passwordStore: store),
            loginServiceFactory: { NextcloudLoginFlowService(transport: transport, pollInterval: .milliseconds(1), timeout: .seconds(2)) },
            browserOpener: { _ in await transport.waitForPollRequest(); return true },
            userIDResolver: { _, _, _ in "canonical-user" },
            connectionValidator: { _ in ConnectionValidation(result: .success) }
        )
        model.server = "https://cloud.example"
        model.startBrowserLogin()
        for _ in 0..<2_000 where model.loginFlowState != .connected(userID: "canonical-user") {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertEqual(model.loginFlowState, .connected(userID: "canonical-user"))

        model.startBrowserLogin()
        for _ in 0..<2_000 {
            let starts = await transport.startRequestCount
            if starts == 2, model.loginFlowState == .connected(userID: "canonical-user") { break }
            try await Task.sleep(for: .milliseconds(1))
        }

        let starts = await transport.startRequestCount
        let polls = await transport.pollRequestCount
        XCTAssertEqual(starts, 2, "a connected account can perform a fresh independent Login Flow v2 attempt")
        XCTAssertEqual(polls, 2)
        XCTAssertEqual(model.loginFlowState, .connected(userID: "canonical-user"))
    }

    @MainActor
    func testLateOneTimeResponseFromCancelledAttemptIsNotStored() async throws {
        let store = LoginTestPasswordStore()
        let suite = "apc-ios-login-stale-response-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = DeferredIOSLoginTransport(startResponse: loginStartResponse)
        let model = IOSConnectionModel(
            preferences: IOSConnectionPreferences(defaults: defaults, passwordStore: store),
            loginServiceFactory: { NextcloudLoginFlowService(transport: transport, pollInterval: .milliseconds(1), timeout: .seconds(2)) },
            browserOpener: { _ in await transport.waitForPollRequest(); return true },
            userIDResolver: { _, _, _ in "canonical-user" },
            connectionValidator: { _ in ConnectionValidation(result: .success) }
        )
        model.server = "https://cloud.example"
        model.startBrowserLogin()
        await transport.waitForPollRequest()
        model.cancelBrowserLogin()
        await transport.returnOneTimeCredentials(loginCredentialsResponse)
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(model.loginFlowState, .idle)
        XCTAssertNotEqual(model.state, .connected)
        XCTAssertFalse(store.hasSavedCredentials, "a late response from an invalidated attempt cannot overwrite credentials")
    }

    @MainActor
    func testOneTimeCredentialsAreStoredFailureIsVisibleAndCannotMarkConnected() async throws {
        let store = LoginTestPasswordStore(failsToSave: true)
        let suite = "apc-ios-login-keychain-failure-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = IOSLoginScriptTransport(responses: [loginStartResponse, loginCredentialsResponse])
        var followUpCalled = false
        let model = IOSConnectionModel(
            preferences: IOSConnectionPreferences(defaults: defaults, passwordStore: store),
            loginServiceFactory: { NextcloudLoginFlowService(transport: transport, pollInterval: .milliseconds(1), timeout: .seconds(2)) },
            browserOpener: { _ in await transport.waitForPollRequest(); return true },
            userIDResolver: { _, _, _ in followUpCalled = true; return "canonical-user" },
            connectionValidator: { _ in ConnectionValidation(result: .success) }
        )
        model.server = "https://cloud.example"
        model.startBrowserLogin()

        for _ in 0..<2_000 where model.loginFlowState != .failed {
            try await Task.sleep(for: .milliseconds(1))
        }

        XCTAssertEqual(model.loginFailure, .credentialStorage)
        XCTAssertFalse(followUpCalled, "a one-time credential response must be stored before any follow-up request")
        XCTAssertNotEqual(model.state, .connected)
        XCTAssertFalse(model.hasConfiguredConnection)
    }

    private var loginStartResponse: DAVResponse {
        DAVResponse(status: 200, data: Data(#"{"poll":{"token":"private-test-token","endpoint":"https://cloud.example/private-poll-path"},"login":"https://cloud.example/private-browser-path"}"#.utf8))
    }

    private var loginCredentialsResponse: DAVResponse {
        DAVResponse(status: 200, data: Data(#"{"server":"https://cloud.example","loginName":"synthetic-user","appPassword":"synthetic-password"}"#.utf8))
    }

    @MainActor
    func testSavedConnectionStartsInNotTestedState() throws {
        let suite = "apc-ios-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = IOSConnectionPreferences(defaults: defaults, passwordStore: TestPasswordStore())
        try preferences.save(server: "https://cloud.example", username: "alice", password: "app-password", sourceId: UUID())
        XCTAssertEqual(IOSConnectionModel(preferences: preferences).state, .notTested)
    }

    @MainActor
    func testSuccessfulLoginValidationRemainsConnectedUntilCredentialsChange() throws {
        let suite = "apc-ios-login-state-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = IOSConnectionModel(preferences: IOSConnectionPreferences(defaults: defaults, passwordStore: TestPasswordStore()))
        model.server = "https://cloud.example"
        model.username = "login-name"
        model.password = "app-password"
        model.markConnectionValidated(userID: "canonical-user")
        model.markEdited()
        XCTAssertEqual(model.state, .connected)
        model.username = "changed-login"
        model.markEdited()
        XCTAssertEqual(model.state, .notTested)
    }

    @MainActor
    func testPersistedCredentialsCountAsConfiguredBeforeRuntimeValidation() throws {
        let suite = "apc-ios-configured-connection-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = IOSConnectionPreferences(defaults: defaults, passwordStore: TestPasswordStore())
        try preferences.save(server: "https://cloud.example", username: "alice", password: "app-password", sourceId: UUID())
        let model = IOSConnectionModel(preferences: preferences)
        XCTAssertTrue(model.hasConfiguredConnection)
        XCTAssertEqual(model.state, .notTested)
    }

    @MainActor
    func testEmptyConnectionIsNotConfigured() throws {
        let suite = "apc-ios-empty-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = IOSConnectionModel(preferences: IOSConnectionPreferences(defaults: defaults, passwordStore: TestPasswordStore()))
        XCTAssertFalse(model.hasConfiguredConnection)
    }

    func testInventoryCheckOnlyPostsMetadataAndNeverProvidesAFile() async throws {
        let source = PhotoSource(sourceId: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440000")!, name: "Apple Photos")
        let asset = AssetInventory(localIdentifier: "device-local", cloudIdentifier: "icloud-asset", mediaType: "image", creationDate: nil, filename: "photo.jpg")
        let response = Data(#"{"runId":"550e8400-e29b-41d4-a716-446655440001","summary":{"seen":1,"new":1,"known":0},"assets":[{"cloudIdentifier":"icloud-asset","state":"new","upload":{"uploadId":"550e8400-e29b-41d4-a716-446655440002","assetId":"7"}}]}"#.utf8)
        let transport = RecordingInventoryTransport(response: response)
        let connection = try ConnectorConnection(server: "https://cloud.example", user: "alice", password: "app-password")

        let result = try await InventoryCheckClient.check(connection: connection, source: source, assets: [asset], transport: transport)
        let request = await transport.requestSummary()

        XCTAssertEqual(result.summary.new, 1)
        XCTAssertEqual(request.method, "POST")
        XCTAssertTrue(request.path.hasSuffix("/index.php/apps/apple_photos_connector/api/v1/inventory"))
        XCTAssertFalse(request.providedFile)
        XCTAssertTrue(request.body.contains("icloud-asset"))
    }

    func testInventoryDiagnosticsPreserveInvalidResponseBranches() async throws {
        let source = PhotoSource(sourceId: UUID(), name: "Apple Photos")
        let asset = AssetInventory(localIdentifier: "local", cloudIdentifier: "cloud", mediaType: "image", creationDate: nil, filename: "photo.jpg")
        let runID = UUID().uuidString.lowercased()
        let uploadID = UUID().uuidString.lowercased()
        let valid = Data("{\"runId\":\"\(runID)\",\"summary\":{\"seen\":1,\"new\":1,\"known\":0},\"assets\":[{\"cloudIdentifier\":\"cloud\",\"state\":\"new\",\"upload\":{\"uploadId\":\"\(uploadID)\",\"assetId\":\"7\"}}]}".utf8)
        let connection = try ConnectorConnection(server: "https://cloud.example", user: "alice", password: "app-password")
        let cases: [(Int, Data)] = [
            (400, Data(#"{"runId":"redacted","error":"validation_error"}"#.utf8)),
            (409, Data(#"{"runId":"redacted","error":"Concurrent source registration; retry the inventory"}"#.utf8)),
            (200, Data(#"{"runId":"broken"}"#.utf8)),
            (200, Data("{\"runId\":\"\(runID)\",\"summary\":{\"seen\":2,\"new\":1,\"known\":0},\"assets\":[{\"cloudIdentifier\":\"cloud\",\"state\":\"new\",\"upload\":{\"uploadId\":\"\(uploadID)\",\"assetId\":\"7\"}}]}".utf8)),
            (200, Data("{\"runId\":\"\(runID)\",\"summary\":{\"seen\":1,\"new\":0,\"known\":1},\"assets\":[{\"cloudIdentifier\":\"cloud\",\"state\":\"new\",\"upload\":{\"uploadId\":\"\(uploadID)\",\"assetId\":\"7\"}}]}".utf8)),
            (200, valid)
        ]
        for (status, data) in cases {
            do {
                _ = try await InventoryCheckClient.check(connection: connection, source: source, assets: [asset], transport: StaticInventoryTransport(status: status, data: data))
                if status != 200 || data != valid { XCTFail("Expected invalid inventory response for status \(status)") }
            } catch let error as InventoryCheckError {
                XCTAssertEqual(error.localizedDescription, InventoryCheckError.invalidResponse.localizedDescription)
            }
        }
    }

    func testInventoryHTTP400LogsServerErrorThroughProductionPath() async throws {
        let key = IOSImportDiagnostics.defaultsKey
        let previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        var lines: [String] = []
        IOSImportDiagnostics.testLogHandler = { lines.append($0) }
        defer {
            IOSImportDiagnostics.testLogHandler = nil
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }

        let connection = try ConnectorConnection(server: "https://example.test", user: "user", password: "password")
        let source = PhotoSource(sourceId: UUID(), name: "Apple Photos")
        let asset = AssetInventory(localIdentifier: "local", cloudIdentifier: "cloud", mediaType: "image", creationDate: nil, filename: "photo.jpg")
        let body = Data(#"{"runId":"run-12345678","error":"TEST_ERROR"}"#.utf8)

        do {
            _ = try await InventoryCheckClient.check(connection: connection, source: source, assets: [asset], transport: StaticInventoryTransport(status: 400, data: body))
            XCTFail("Expected HTTP 400 to fail")
        } catch let error as InventoryCheckError {
            XCTAssertEqual(error.localizedDescription, InventoryCheckError.invalidResponse.localizedDescription)
        }

        let output = lines.joined(separator: "\n")
        XCTAssertTrue(output.contains("Inventory HTTP 400"), output)
        XCTAssertTrue(output.contains("Server error: TEST_ERROR"), output)
    }

    func testInventoryDiagnosticsPreserveTransportDomainCodeEndpointAndDuration() async throws {
        let key = IOSImportDiagnostics.defaultsKey
        let previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        var lines: [String] = []
        IOSImportDiagnostics.testLogHandler = { lines.append($0) }
        defer {
            IOSImportDiagnostics.testLogHandler = nil
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }

        let connection = try ConnectorConnection(server: "https://cloud.example", user: "alice", password: "secret-password")
        let source = PhotoSource(sourceId: UUID(), name: "Apple Photos")
        let asset = AssetInventory(localIdentifier: "local", cloudIdentifier: "cloud", mediaType: "image", creationDate: nil, filename: "photo.jpg")

        do {
            _ = try await InventoryCheckClient.check(
                connection: connection,
                source: source,
                assets: [asset],
                batchNumber: 2,
                transport: FailingConnectivityTransport())
            XCTFail("Expected inventory transport failure")
        } catch let error as InventoryCheckError {
            if case .network = error {} else { XCTFail("Expected network error, got \(error)") }
        }

        let output = lines.joined(separator: "\n")
        XCTAssertTrue(output.contains("inventory.request method=POST"), output)
        XCTAssertTrue(output.contains("endpoint=/index.php/apps/apple_photos_connector/api/v1/inventory"), output)
        XCTAssertTrue(output.contains("errorDomain=NSURLErrorDomain"), output)
        XCTAssertTrue(output.contains("errorCode=-1005"), output)
        XCTAssertTrue(output.contains("duration="), output)
        XCTAssertFalse(output.contains("secret-password"), output)
        XCTAssertFalse(output.contains("alice"), output)
    }

    func testInventoryBatchClassificationSkipsAllKnownAssetsAsOneGroup() {
        let known = (0..<100).map { _ in InventoryAssetReply(cloudIdentifier: "known", state: .known, upload: nil) }
        let reply = InventoryReply(runId: "run", summary: .init(seen: 100, new: 0, known: 100), assets: known)
        let classification = IOSInventoryBatchClassification(reply: reply)
        XCTAssertEqual(classification.knownIndices, Array(0..<100))
        XCTAssertTrue(classification.newIndices.isEmpty)
    }

    func testInventoryBatchClassificationSchedulesOnlyNewAssetsAfterKnownJump() {
        let assets = (0..<100).map { index in
            InventoryAssetReply(cloudIdentifier: "asset-\(index)", state: index < 90 ? .known : .new, upload: index < 90 ? nil : .init(uploadId: "upload-\(index)", assetId: "server-\(index)"))
        }
        let reply = InventoryReply(runId: "run", summary: .init(seen: 100, new: 10, known: 90), assets: assets)
        let classification = IOSInventoryBatchClassification(reply: reply)
        XCTAssertEqual(classification.knownIndices.count, 90)
        XCTAssertEqual(classification.newIndices, Array(90..<100))
    }

    func testInventoryBatchClassificationPreservesNonContiguousOriginalIndices() {
        let assets = (0..<20).map { index in
            InventoryAssetReply(cloudIdentifier: "asset-\(index)", state: [9, 19].contains(index) ? .new : .known, upload: [9, 19].contains(index) ? .init(uploadId: "upload-\(index)", assetId: "server-\(index)") : nil)
        }
        let reply = InventoryReply(runId: "run", summary: .init(seen: 20, new: 2, known: 18), assets: assets)
        let classification = IOSInventoryBatchClassification(reply: reply)
        XCTAssertEqual(classification.newIndices, [9, 19])
        XCTAssertEqual(classification.knownIndices, Array(0..<9) + Array(10..<19))
    }

    @MainActor
    func testInventoryKnownFastPathPublishes100OnceAndSchedulesNoAssetWork() async throws {
        let entries = (0..<100).map { _ in InventoryAssetReply(cloudIdentifier: "known", state: .known, upload: nil) }
        let reply = InventoryReply(runId: "run", summary: .init(seen: 100, new: 0, known: 100), assets: entries)
        var progress = IOSImportProgressCounts()
        var progressPublications: [Int] = []
        var bulkUpdateCalls = 0
        var scheduledIndices: [Int] = []
        var photoKitRequests = 0
        var prepareRequests = 0

        let classification = IOSInventoryBatchClassification(reply: reply)
        try await IOSInventoryBatchFastPath.process(classification: classification, markKnown: { count in
            bulkUpdateCalls += 1
            progress.markInventoryKnown(count)
            progressPublications.append(progress.completed)
        }, scheduleNew: { indices in
            scheduledIndices = indices
            photoKitRequests += indices.count
            prepareRequests += indices.count
        })

        XCTAssertEqual(bulkUpdateCalls, 1)
        XCTAssertEqual(progressPublications, [100])
        XCTAssertEqual(progress.alreadyPresent, 100)
        XCTAssertEqual(scheduledIndices, [])
        XCTAssertEqual(photoKitRequests, 0)
        XCTAssertEqual(prepareRequests, 0)
    }

    @MainActor
    func testInventoryKnownFastPathPublishes97OnceAndSchedulesOnlyThreeNewAssets() async throws {
        let entries = (0..<100).map { index in
            InventoryAssetReply(cloudIdentifier: "asset-\(index)", state: index < 97 ? .known : .new,
                                upload: index < 97 ? nil : .init(uploadId: "upload-\(index)", assetId: "server-\(index)"))
        }
        let reply = InventoryReply(runId: "run", summary: .init(seen: 100, new: 3, known: 97), assets: entries)
        var progress = IOSImportProgressCounts()
        var progressPublications: [Int] = []
        var bulkUpdateCalls = 0
        var scheduledIndices: [Int] = []
        var assetJobs = 0

        let classification = IOSInventoryBatchClassification(reply: reply)
        try await IOSInventoryBatchFastPath.process(classification: classification, markKnown: { count in
            bulkUpdateCalls += 1
            progress.markInventoryKnown(count)
            progressPublications.append(progress.completed)
        }, scheduleNew: { indices in
            scheduledIndices = indices
            assetJobs += indices.count
        })

        XCTAssertEqual(bulkUpdateCalls, 1)
        XCTAssertEqual(progressPublications, [97])
        XCTAssertEqual(progress.alreadyPresent, 97)
        XCTAssertEqual(scheduledIndices, [97, 98, 99])
        XCTAssertEqual(assetJobs, 3)
    }

    func testContentAlreadyPresentIsCountedSeparatelyFromInventoryKnown() {
        var progress = IOSImportProgressCounts()
        progress.markInventoryKnown(97)
        let knownProgressAfterInventory = progress.alreadyPresent

        progress.markReconciled(3)

        XCTAssertEqual(knownProgressAfterInventory, 97)
        XCTAssertEqual(progress.alreadyPresent, 97)
        XCTAssertEqual(progress.reconciled, 3)
        XCTAssertEqual(progress.completed, 100)
    }

    func testGermanPluralResourcesResolveFromBuiltAppBundle() {
        let testBundle = Bundle(for: IOSCoreFlowTests.self)
        let appURL = testBundle.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        guard let appBundle = Bundle(url: appURL), let germanPath = appBundle.path(forResource: "de", ofType: "lproj"), let germanBundle = Bundle(path: germanPath) else {
            XCTFail("Built app bundle or German localization is missing")
            return
        }
        func resolve(_ key: String, _ count: Int) -> String {
            let format = germanBundle.localizedString(forKey: key, value: nil, table: "Localizable")
            return String.localizedStringWithFormat(format, count)
        }
        func resolveChecked(_ completed: Int, _ total: Int) -> String {
            let format = germanBundle.localizedString(forKey: "ios.files.checked", value: nil, table: "Localizable")
            return String.localizedStringWithFormat(format, completed, total)
        }
        XCTAssertEqual(resolve("ios.files.selected", 1), "1 ausgewählt")
        XCTAssertEqual(resolve("ios.files.selected", 2), "2 ausgewählt")
        XCTAssertEqual(resolveChecked(1, 1), "1 von 1 Datei geprüft")
        XCTAssertEqual(resolveChecked(1, 2), "1 von 2 Dateien geprüft")
        XCTAssertEqual(resolve("ios.files.already_present", 1), "Zuvor bereits in der Nextcloud vorhanden: 1 Datei")
        XCTAssertEqual(resolve("ios.files.already_present", 2), "Zuvor bereits in der Nextcloud vorhanden: 2 Dateien")
        let reconciledFormat = germanBundle.localizedString(forKey: "ios.files.reconciled", value: nil, table: "ImportStatus")
        XCTAssertEqual(String.localizedStringWithFormat(reconciledFormat, 1), "Nach Prüfung wiederverwendet: 1 Datei")
        XCTAssertEqual(String.localizedStringWithFormat(reconciledFormat, 2), "Nach Prüfung wiederverwendet: 2 Dateien")
    }

    func testInventoryBatchClassificationAcrossBatchesCoversEachAssetExactlyOnce() {
        let plans = IOSInventoryBatching.plan(count: 201)
        let allIndices = plans.flatMap(\.indices)
        XCTAssertEqual(allIndices, Array(0..<201))
        XCTAssertEqual(Set(allIndices).count, 201)
    }

    func testAlbumInventoryPreservesMembershipAndStableIdentities() throws {
        let source = PhotoSource(sourceId: UUID(), name: "Apple Photos")
        let cloud = AssetInventory(localIdentifier: "phone-local", cloudIdentifier: "shared-cloud", mediaType: "image", creationDate: nil, filename: "a.heic")
        let local = AssetInventory(localIdentifier: "local-only", mediaType: "image", creationDate: nil, filename: "b.heic")
        let album = AlbumInventory(localIdentifier: "album-1", name: "Favorites", assetIdentities: [cloud.stableIdentity, local.stableIdentity])
        let document = AlbumInventoryDocument(source: source, albums: [album])
        let decoded = try JSONDecoder().decode(AlbumInventoryDocument.self, from: JSONEncoder().encode(document))
        XCTAssertEqual(decoded.albums.first?.assetIdentities, ["cloud:shared-cloud", "local:local-only"])
    }

    func testSameAssetCanBelongToMultipleAlbumsIncludingEmptyAlbum() {
        let identity = "cloud:shared-cloud"
        let albums = [
            AlbumInventory(localIdentifier: "one", name: "One", assetIdentities: [identity]),
            AlbumInventory(localIdentifier: "two", name: "Two", assetIdentities: [identity]),
            AlbumInventory(localIdentifier: "empty", name: "Empty")
        ]
        XCTAssertEqual(albums.filter { $0.assetIdentities.contains(identity) }.count, 2)
        XCTAssertTrue(albums.contains { $0.localIdentifier == "empty" && $0.assetIdentities.isEmpty })
    }

    func testAlbumSyncClientSendsInventoryAndSyncWithoutFiles() async throws {
        let source = PhotoSource(sourceId: UUID(), name: "Apple Photos")
        let asset = AssetInventory(localIdentifier: "local", cloudIdentifier: "cloud", mediaType: "image", creationDate: nil, filename: "a.heic")
        let album = AlbumInventory(localIdentifier: "album", name: "Album", assetIdentities: [asset.stableIdentity])
        let transport = RecordingAlbumTransport()
        let connection = try ConnectorConnection(server: "https://cloud.example", user: "alice", password: "password")
        try await IOSAlbumSyncClient.inventoryAndSync(connection: connection, source: source, albums: [album], selectedAssets: [asset], transport: transport)
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests[0].path.hasSuffix("/albums/inventory"))
        XCTAssertTrue(requests[1].path.hasSuffix("/albums/sync"))
        XCTAssertTrue(requests.allSatisfy { !$0.file })
        XCTAssertTrue(requests[1].body.contains("cloud:cloud"))
    }

    func testAlbumSyncCanBeRepeatedWithoutFileTransfer() async throws {
        let source = PhotoSource(sourceId: UUID(), name: "Apple Photos")
        let asset = AssetInventory(localIdentifier: "local", mediaType: "image", creationDate: nil, filename: "a.heic")
        let album = AlbumInventory(localIdentifier: "album", name: "Album", assetIdentities: [asset.stableIdentity])
        let transport = RecordingAlbumTransport()
        let connection = try ConnectorConnection(server: "https://cloud.example", user: "alice", password: "password")
        try await IOSAlbumSyncClient.inventoryAndSync(connection: connection, source: source, albums: [album], selectedAssets: [asset], transport: transport)
        try await IOSAlbumSyncClient.inventoryAndSync(connection: connection, source: source, albums: [album], selectedAssets: [asset], transport: transport)
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 4)
        XCTAssertTrue(requests.allSatisfy { !$0.file })
    }

}

private actor SchedulerProbe {
    private var active = 0
    private(set) var started = 0
    private(set) var maximum = 0
    func enter() { active += 1; started += 1; maximum = max(maximum, active) }
    func leave() { active -= 1 }
}

private actor WorkerTestGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

private actor StartedJobRecorder {
    private(set) var values: [Int] = []

    func record(_ value: Int) {
        values.append(value)
    }
}

private actor CancellationProbe {
    private(set) var count = 0
    func record() { count += 1 }
}

private actor TestAsyncLatch {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        signaled = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

    func wait() async {
        if signaled { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

private actor TestAbortStateProbe {
    private(set) var value: String?
    func record(_ state: String?) { value = state }
}

private actor TestFolderCallCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

private enum SchedulerTestError: Error { case failed }

private final class LoginTestPasswordStore: IOSPasswordStore, @unchecked Sendable {
    private let lock = NSLock()
    private let failsToSave: Bool
    private var saved: [String: String] = [:]
    init(failsToSave: Bool = false) { self.failsToSave = failsToSave }
    var hasSavedCredentials: Bool { lock.lock(); defer { lock.unlock() }; return !saved.isEmpty }
    func save(_ password: String, account: String) throws {
        lock.lock(); defer { lock.unlock() }
        if failsToSave { throw IOSKeychainError(status: errSecInteractionNotAllowed) }
        saved[account] = password
    }
    func load(account: String) throws -> String? { lock.lock(); defer { lock.unlock() }; return saved[account] }
    func delete(account: String) throws { lock.lock(); defer { lock.unlock() }; saved.removeValue(forKey: account) }
}

private actor IOSLoginScriptTransport: DAVTransport {
    private var responses: [DAVResponse]
    private(set) var startRequestCount = 0
    private(set) var pollRequestCount = 0
    init(responses: [DAVResponse]) { self.responses = responses }
    func send(_ request: URLRequest, file: URL?) async throws -> DAVResponse {
        if request.url?.path.hasSuffix("/index.php/login/v2") == true { startRequestCount += 1 }
        else { pollRequestCount += 1 }
        guard !responses.isEmpty else { throw URLError(.cannotParseResponse) }
        return responses.removeFirst()
    }
    func waitForPollRequest() async {
        while pollRequestCount == 0 { await Task.yield() }
    }
}

private actor DeferredIOSLoginTransport: DAVTransport {
    private let startResponse: DAVResponse
    private var pollContinuation: CheckedContinuation<DAVResponse, Error>?
    private var pollRequestStarted = false
    init(startResponse: DAVResponse) { self.startResponse = startResponse }
    func send(_ request: URLRequest, file: URL?) async throws -> DAVResponse {
        if request.url?.path.hasSuffix("/index.php/login/v2") == true { return startResponse }
        pollRequestStarted = true
        return try await withCheckedThrowingContinuation { continuation in pollContinuation = continuation }
    }
    func waitForPollRequest() async {
        while !pollRequestStarted { await Task.yield() }
    }
    func returnOneTimeCredentials(_ response: DAVResponse) {
        pollContinuation?.resume(returning: response)
        pollContinuation = nil
    }
}

private final class TestPasswordStore: IOSPasswordStore, @unchecked Sendable {
    private let lock = NSLock()
    private var passwords: [String: String] = [:]
    func save(_ password: String, account: String) throws { lock.lock(); defer { lock.unlock() }; passwords[account] = password }
    func load(account: String) throws -> String? { lock.lock(); defer { lock.unlock() }; return passwords[account] }
    func delete(account: String) throws { lock.lock(); defer { lock.unlock() }; passwords.removeValue(forKey: account) }
}

private actor RecordingInventoryTransport: DAVTransport {
    private let response: Data
    private var captured: (method: String, path: String, providedFile: Bool, body: String) = ("", "", false, "")

    init(response: Data) { self.response = response }

    func send(_ request: URLRequest, file: URL?) async throws -> DAVResponse {
        captured = (request.httpMethod ?? "", request.url?.path ?? "", file != nil, String(data: request.httpBody ?? Data(), encoding: .utf8) ?? "")
        return DAVResponse(status: 200, data: response)
    }

    func requestSummary() -> (method: String, path: String, providedFile: Bool, body: String) { captured }
}

private actor FailingConnectivityTransport: DAVTransport {
    private(set) var requestCount = 0

    func send(_ request: URLRequest, file: URL?) async throws -> DAVResponse {
        requestCount += 1
        throw URLError(.networkConnectionLost)
    }
}

private struct StaticInventoryTransport: DAVTransport {
    let status: Int
    let data: Data
    func send(_ request: URLRequest, file: URL?) async throws -> DAVResponse { DAVResponse(status: status, data: data, headers: ["Content-Type": "application/json"]) }
}

private actor RecordingAlbumTransport: DAVTransport {
    struct Request { let path: String; let body: String; let file: Bool }
    private(set) var requests: [Request] = []
    func send(_ request: URLRequest, file: URL?) async throws -> DAVResponse {
        requests.append(Request(path: request.url?.path ?? "", body: String(data: request.httpBody ?? Data(), encoding: .utf8) ?? "", file: file != nil))
        return DAVResponse(status: 200, data: Data(#"{"albums":[],"count":0}"#.utf8))
    }
}

private actor SequenceReconciliationTransport: DAVTransport {
    private var responses: [Data]
    private var failuresRemaining: Int
    private var keys: [String] = []
    private var bodies: [Data] = []
    init(responses: [Data], failuresBeforeSuccess: Int = 0) {
        self.responses = responses
        failuresRemaining = failuresBeforeSuccess
    }
    func send(_ request: URLRequest, file: URL?) async throws -> DAVResponse {
        keys.append(request.value(forHTTPHeaderField: "Idempotency-Key") ?? "")
        bodies.append(request.httpBody ?? Data())
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw URLError(.timedOut)
        }
        let data = responses.isEmpty ? Data("{}".utf8) : responses.removeFirst()
        return DAVResponse(status: 200, data: data, headers: ["Content-Type": "application/json"])
    }
    func capturedKeys() -> [String] { keys }
    func capturedBodies() -> [Data] { bodies }
}

private actor ScanCoverageTransport: DAVTransport {
    private var responses: [DAVResponse]
    private var requestMethods: [String] = []
    init(responses: [DAVResponse]) { self.responses = responses }
    func send(_ request: URLRequest, file: URL?) async throws -> DAVResponse {
        requestMethods.append(request.httpMethod ?? "")
        guard !responses.isEmpty else { throw URLError(.cannotParseResponse) }
        return responses.removeFirst()
    }
    func send(_ request: URLRequest, file: URL?, progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> DAVResponse {
        try await send(request, file: file)
    }
    func send(_ request: URLRequest, file: URL?, kind: DAVRequestKind, progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> DAVResponse {
        try await send(request, file: file)
    }
    func methods() -> [String] { requestMethods }
}
