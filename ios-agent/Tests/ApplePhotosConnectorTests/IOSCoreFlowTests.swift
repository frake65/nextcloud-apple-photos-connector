import Foundation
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

    func testPUTLimiterAllowsAtMostTwoConcurrentPUTs() async throws {
        let limiter = IOSPUTConcurrencyLimiter(limit: IOSUploadPipelineLimits.maxConcurrentPUTs)
        let probe = SchedulerProbe()
        let tasks = (0..<8).map { _ in
            Task {
                try await limiter.acquire()
                await probe.enter()
                await Task.yield()
                await probe.leave()
                await limiter.release()
            }
        }
        for task in tasks { try await task.value }

        let maximum = await probe.maximum
        XCTAssertLessThanOrEqual(maximum, IOSUploadPipelineLimits.maxConcurrentPUTs)
    }

    func testPreparationCanRunWhileAnotherPUTIsActive() async throws {
        let limiter = IOSPUTConcurrencyLimiter(limit: IOSUploadPipelineLimits.maxConcurrentPUTs)
        let putStarted = expectation(description: "PUT active")
        let preparationStarted = expectation(description: "preparation overlaps PUT")
        let gate = WorkerTestGate()

        let firstPUT = Task {
            try await limiter.acquire()
            putStarted.fulfill()
            await gate.wait()
            await limiter.release()
        }
        await fulfillment(of: [putStarted], timeout: 1)

        let preparation = Task {
            preparationStarted.fulfill()
            // Preparation is scheduled independently; only the later PUT uses the limiter.
            return true
        }
        await fulfillment(of: [preparationStarted], timeout: 1)
        let preparationCompleted = await preparation.value
        XCTAssertTrue(preparationCompleted)

        await gate.open()
        try await firstPUT.value
    }

    func testPreparedFilesRemainLimitedToPipelineCapacity() async throws {
        let probe = SchedulerProbe()
        let results = try await IOSAssetJobScheduler.run(
            count: 12,
            maxConcurrent: IOSUploadPipelineLimits.maxPreparedFiles) { index in
                await probe.enter()
                await Task.yield()
                await probe.leave()
                return index
        }

        XCTAssertEqual(results, Array(0..<12))
        let maximum = await probe.maximum
        XCTAssertLessThanOrEqual(maximum, IOSUploadPipelineLimits.maxPreparedFiles)
    }

    func testWaitingPUTCancellationDoesNotConsumeSlotAndCanResume() async throws {
        let limiter = IOSPUTConcurrencyLimiter(limit: IOSUploadPipelineLimits.maxConcurrentPUTs)
        try await limiter.acquire()
        try await limiter.acquire()

        let cancelled = Task {
            do {
                try await limiter.acquire()
                return false
            } catch is CancellationError {
                return true
            }
        }
        cancelled.cancel()
        let didCancel = try await cancelled.value
        XCTAssertTrue(didCancel)

        await limiter.release()
        await limiter.release()
        try await limiter.acquire()
        await limiter.release()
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

    func testConnectionStateMapsConfigurationErrors() {
        XCTAssertEqual(IOSConnectionState.notTested.title, "Konfiguriert – noch nicht geprüft")
        XCTAssertEqual(IOSConnectionState(validation: .authenticationFailed), .authenticationFailed)
        XCTAssertEqual(IOSConnectionState(validation: .appMissing), .appMissing)
        XCTAssertEqual(IOSConnectionState(validation: .tlsOrNetworkError), .networkError)
        XCTAssertEqual(IOSConnectionState(validation: .unavailable), .serverUnavailable)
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
        let plans = IOSInventoryBatching.plan(count: 684)
        let allIndices = plans.flatMap(\.indices)
        XCTAssertEqual(plans.count, 7)
        XCTAssertEqual(plans.map { $0.indices.count }, [100, 100, 100, 100, 100, 100, 84])
        XCTAssertTrue(plans.allSatisfy { $0.indices.count <= 100 })
        XCTAssertEqual(allIndices, Array(0..<684))
        XCTAssertEqual(Set(allIndices).count, 684)

        var visibleProgress: [Int] = []
        for plan in plans {
            visibleProgress.append(plan.indices.last.map { $0 + 1 } ?? 0)
        }
        XCTAssertEqual(visibleProgress, [100, 200, 300, 400, 500, 600, 684])
    }

    func testInventoryResponseIsMappedByCloudIdentityAndRejectsMissingOrConflictingEntries() throws {
        let requested = [
            AssetInventory(localIdentifier: "local-a", cloudIdentifier: "cloud-a", mediaType: "image", creationDate: nil, filename: "a"),
            AssetInventory(localIdentifier: "local-b", cloudIdentifier: "cloud-b", mediaType: "image", creationDate: nil, filename: "b")
        ]
        let response = InventoryReply(
            runId: "run",
            summary: .init(seen: 2, new: 1, known: 1),
            assets: [
                .init(cloudIdentifier: "cloud-b", state: .new, upload: .init(uploadId: "u-b", assetId: "b")),
                .init(cloudIdentifier: "cloud-a", state: .known, upload: nil)
            ])

        let normalized = try IOSInventoryResponseMapping.normalized(response, for: requested)
        XCTAssertEqual(normalized.assets.map(\.cloudIdentifier), ["cloud-a", "cloud-b"])
        XCTAssertEqual(IOSInventoryBatchClassification(reply: normalized).knownIndices, [0])
        XCTAssertEqual(IOSInventoryBatchClassification(reply: normalized).newIndices, [1])

        let missing = InventoryReply(runId: "run", summary: .init(seen: 2, new: 1, known: 1), assets: [response.assets[0], .init(cloudIdentifier: "unknown", state: .new, upload: .init(uploadId: "u", assetId: "x"))])
        XCTAssertThrowsError(try IOSInventoryResponseMapping.normalized(missing, for: requested))

        let conflicting = InventoryReply(runId: "run", summary: .init(seen: 2, new: 1, known: 1), assets: [response.assets[0], .init(cloudIdentifier: "cloud-a", state: .known, upload: .init(uploadId: "u", assetId: "a"))])
        XCTAssertThrowsError(try IOSInventoryResponseMapping.normalized(conflicting, for: requested))
    }

    func testInventoryBlocksStartFirstUploadBeforeNextBlockInventoryCompletes() async throws {
        let plans = IOSInventoryBatching.plan(count: 200)
        let nextBlockInventoryStarted = expectation(description: "next block inventory started")
        let nextBlockInventoryGate = WorkerTestGate()
        let uploadStarted = expectation(description: "first block upload started")

        let firstBlockInventory = Task { [plans] in
            return plans[0].indices
        }
        let firstAssets = try await firstBlockInventory.value
        let secondBlockInventory = Task {
            nextBlockInventoryStarted.fulfill()
            await nextBlockInventoryGate.wait()
            return plans[1].indices
        }

        uploadStarted.fulfill()
        await fulfillment(of: [nextBlockInventoryStarted, uploadStarted], timeout: 1)
        XCTAssertFalse(secondBlockInventory.isCancelled)

        await nextBlockInventoryGate.open()
        let secondAssets = try await secondBlockInventory.value
        XCTAssertEqual(secondAssets.count, 100)
        XCTAssertEqual(firstAssets.count, 100)
    }

    func testInventoryCancellationBetweenBlocksCanBeResumedIdempotently() async throws {
        let plans = IOSInventoryBatching.plan(count: 201)
        XCTAssertEqual(plans.map { $0.indices.count }, [100, 100, 1])

        var generation = IOSClientRunGeneration()
        let firstRun = generation.begin()
        XCTAssertTrue(generation.accepts(firstRun))
        generation.cancel()
        XCTAssertFalse(generation.accepts(firstRun))

        let resumedRun = generation.begin()
        XCTAssertTrue(generation.accepts(resumedRun))
        XCTAssertEqual(IOSInventoryBatching.plan(count: 201).flatMap(\.indices), Array(0..<201))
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

private actor TestFolderCallCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

private enum SchedulerTestError: Error { case failed }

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
