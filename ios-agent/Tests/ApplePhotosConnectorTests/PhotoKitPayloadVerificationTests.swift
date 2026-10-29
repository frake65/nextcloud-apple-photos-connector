import Foundation
import XCTest
import Photos
import Security
import CryptoKit
@testable import ApplePhotosConnector
import InventoryCore

final class PhotoKitPayloadVerificationTests: XCTestCase {
    func testProgressOverloadDispatchesExactlyOnce() async throws {
        let url = try XCTUnwrap(URL(string: "https://127.0.0.1:443/collection"))
        let transport = try PinnedCaptureDAVTransport(captureURL: "https://127.0.0.1:443", certificateSHA256: String(repeating: "0", count: 64))
        var request = URLRequest(url: url)
        request.httpMethod = "MKCOL"

        // Exercise the protocol witness used by WebDAVUploader. If the concrete
        // progress overload is missing, DAVTransport's two default methods recurse.
        let davTransport: any DAVTransport = transport
        let response = try await davTransport.send(request, file: nil, progress: nil)
        let calls = transport.callCounts()

        XCTAssertEqual(response.status, 201)
        XCTAssertEqual(calls.progress, 1)
        XCTAssertEqual(calls.concreteHandler, 1)
        XCTAssertEqual(calls.legacy, 0)
        XCTAssertEqual(calls.kind, 0)
    }

    func testPhotoKitProductionExportHashMatchesReceivedWebDAVPut() async throws {
        guard let captureURL = ProcessInfo.processInfo.environment["APC_CAPTURE_URL"],
              let certificateSHA256 = ProcessInfo.processInfo.environment["APC_CAPTURE_CERT_SHA256"] else {
            throw XCTSkip("Run scripts/run_reconciliation_photo_verification.sh to enable the local pinned-TLS capture test.")
        }
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
            XCTFail("Simulator Photos access must be granted before running this test.")
            return
        }
        print("APC_PHOTOKIT_TEST stage=photos-authorized")
        let allFixtures = [
            ("APC_PhotoKit_JPEG.jpg", PHAssetMediaType.image, "photo"),
            ("APC_PhotoKit_HEIC.heic", PHAssetMediaType.image, "photo"),
            ("APC_PhotoKit_MOV.mov", PHAssetMediaType.video, "video")
        ]
        let requestedFixture = ProcessInfo.processInfo.environment["APC_PHOTOKIT_FIXTURE"]
        guard let fixture = allFixtures.first(where: { $0.0 == requestedFixture }) else {
            XCTFail("APC_PHOTOKIT_FIXTURE must name exactly one synthetic fixture")
            return
        }
        let fixtures = [fixture]
        let fetched = PHAsset.fetchAssets(with: nil)
        print("APC_PHOTOKIT_TEST stage=asset-enumeration count=\(fetched.count)")
        var assetsByName: [String: PHAsset] = [:]
        fetched.enumerateObjects { asset, _, _ in
            let resources = PHAssetResource.assetResources(for: asset)
            for resource in resources where fixtures.contains(where: { resource.originalFilename == $0.0 }) {
                assetsByName[resource.originalFilename] = asset
            }
        }
        let library = await PhotoLibraryModel()
        let connection = try ConnectorConnection(server: captureURL, user: "synthetic-test", password: "synthetic-test")
        let pinning = try XCTUnwrap(SHA256.hexFromEnvironment(certificateSHA256))
        let transport = try PinnedCaptureDAVTransport(captureURL: captureURL, certificateSHA256: pinning)
        let uploader = WebDAVUploader(connection: connection, transport: transport)

        for (offset, fixture) in fixtures.enumerated() {
            let (name, mediaType, expectedResourceType) = fixture
            print("APC_PHOTOKIT_TEST stage=fixture-begin index=\(offset + 1) mediaType=\(expectedResourceType)")
            let asset = try XCTUnwrap(assetsByName[name], "Synthetic fixture \(name) must be present in the simulator Photos library")
            XCTAssertEqual(asset.mediaType, mediaType)
            let exported = try await library.exportOriginal(for: GalleryAsset(asset: asset))
            print("APC_PHOTOKIT_TEST stage=export-complete index=\(offset + 1)")
            defer { try? FileManager.default.removeItem(at: exported.url.deletingLastPathComponent()) }
            let observedType: String
            switch exported.resourceType {
            case .photo: observedType = "photo"
            case .video: observedType = "video"
            default: observedType = "other"
            }
            XCTAssertEqual(observedType, expectedResourceType)
            let stagedIdentity = try ContentIdentity.read(exported.url)
            print("APC_PHOTOKIT_TEST stage=staging-hash-complete index=\(offset + 1)")
            let assetID = String(7 + offset)
            let filename = try WebDAVUploader.filename(exported.filename, assetId: assetID, attempt: 0)
            let provider = VerificationTargetProvider(assetID: assetID, path: "Photos/Apple Photos Connector/\(filename)")
            print("APC_PHOTOKIT_TEST stage=uploader-begin index=\(offset + 1)")
            let result = try await uploader.uploadWithTarget(file: exported.url, filename: exported.filename, assetId: assetID,
                captureDate: asset.creationDate ?? Date(timeIntervalSince1970: 1), targets: provider,
                targetRoot: "Photos/Apple Photos Connector", contentIdentity: stagedIdentity)
            print("APC_PHOTOKIT_TEST stage=put-complete index=\(offset + 1)")
            XCTAssertEqual(result.state, "missing")
            let received = try XCTUnwrap(transport.lastReceipt())
            XCTAssertEqual(received.bytes, stagedIdentity.bytes, "byte count differs for \(expectedResourceType)")
            XCTAssertEqual(received.sha256, stagedIdentity.sha256, "staging and WebDAV PUT SHA-256 differ for \(expectedResourceType)")
            let calls = transport.callCounts()
            XCTAssertEqual(calls.putProgress, 1, "the uploader's PUT must dispatch through the progress overload exactly once")
            XCTAssertEqual(calls.concreteHandler, calls.progress + calls.legacy + calls.kind)
            XCTAssertEqual(calls.kind, 0, "the test transport must not fall back to protocol default overload delegation")
            let attachment = XCTAttachment(string: "fixtureType=\(expectedResourceType)\nbytes=\(received.bytes)\nresult=byte-identical")
            attachment.name = "PhotoKit \(expectedResourceType) payload check"
            add(attachment)
        }
    }
}

private struct VerificationReceipt: Decodable {
    let bytes: Int64
    let sha256: String
}

private struct TransportCallCounts {
    let progress: Int
    let putProgress: Int
    let legacy: Int
    let kind: Int
    let concreteHandler: Int
}

private struct VerificationTargetProvider: UploadTargetProvider {
    let assetID: String
    let path: String
    func prepare(identity: ContentIdentity) async throws -> UploadTarget {
        UploadTarget(assetId: assetID, path: path, identity: identity, state: "missing")
    }
}

private final class PinnedCaptureDAVTransport: NSObject, DAVTransport, URLSessionDelegate, @unchecked Sendable {
    private let captureURL: URL
    private let certificateSHA256: String
    private let lock = NSLock()
    private var receipt: VerificationReceipt?
    private var progressCalls = 0
    private var putProgressCalls = 0
    private var legacyCalls = 0
    private var kindCalls = 0
    private var concreteHandlerCalls = 0
    init(captureURL: String, certificateSHA256: String) throws {
        guard let url = URL(string: captureURL), url.scheme == "https", url.host == "127.0.0.1" else { throw ReconciliationClientError.invalidResponse }
        self.captureURL = url
        self.certificateSHA256 = certificateSHA256.lowercased()
    }
    func lastReceipt() -> VerificationReceipt? { lock.lock(); defer { lock.unlock() }; return receipt }
    func callCounts() -> TransportCallCounts {
        lock.lock(); defer { lock.unlock() }
        return TransportCallCounts(progress: progressCalls, putProgress: putProgressCalls, legacy: legacyCalls,
                                   kind: kindCalls, concreteHandler: concreteHandlerCalls)
    }

    // This is the overload WebDAVUploader invokes for file PUTs. Keep its
    // implementation concrete; do not route it through DAVTransport defaults.
    func send(_ request: URLRequest, file: URL?, progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> DAVResponse {
        recordProgressCall(isPut: request.httpMethod == "PUT")
        return try await handle(request, file: file, progress: progress)
    }

    func send(_ request: URLRequest, file: URL?, kind: DAVRequestKind,
              progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> DAVResponse {
        recordKindCall()
        return try await send(request, file: file, progress: progress)
    }

    func send(_ request: URLRequest, file: URL?) async throws -> DAVResponse {
        recordLegacyCall()
        return try await handle(request, file: file, progress: nil)
    }

    private func handle(_ request: URLRequest, file: URL?, progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> DAVResponse {
        recordConcreteHandlerCall()
        guard request.httpMethod == "PUT", let file else {
            print("APC_PHOTOKIT_TEST stage=webdav-collection")
            return DAVResponse(status: 201, data: Data())
        }
        print("APC_PHOTOKIT_TEST stage=webdav-put-transport")
        var capture = URLRequest(url: captureURL)
        capture.httpMethod = "PUT"
        capture.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.upload(for: capture, fromFile: file)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(VerificationReceipt.self, from: data) else { throw ReconciliationClientError.invalidResponse }
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        let byteCount = (attributes?[.size] as? NSNumber)?.int64Value ?? decoded.bytes
        progress?(byteCount, byteCount)
        setReceipt(decoded)
        return DAVResponse(status: http.statusCode, data: data, headers: ["Content-Type": "application/json"])
    }
    private func recordProgressCall(isPut: Bool) {
        lock.lock(); defer { lock.unlock() }
        progressCalls += 1
        if isPut { putProgressCalls += 1 }
    }
    private func recordKindCall() { lock.lock(); defer { lock.unlock() }; kindCalls += 1 }
    private func recordLegacyCall() { lock.lock(); defer { lock.unlock() }; legacyCalls += 1 }
    private func recordConcreteHandlerCall() { lock.lock(); defer { lock.unlock() }; concreteHandlerCalls += 1 }
    private func setReceipt(_ value: VerificationReceipt) { lock.lock(); defer { lock.unlock() }; receipt = value }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let certificate = SecTrustGetCertificateAtIndex(trust, 0) else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        let digest = SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02x", $0) }.joined()
        guard digest == certificateSHA256 else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        SecTrustSetAnchorCertificates(trust, [certificate] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        var error: CFError?
        guard SecTrustEvaluateWithError(trust, &error) else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

private extension SHA256 {
    static func hexFromEnvironment(_ input: String) -> String? {
        let value = input.lowercased()
        guard value.count == 64, value.allSatisfy({ $0.isHexDigit }) else { return nil }
        return value
    }
}
