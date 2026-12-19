import Foundation
import CryptoKit
import Darwin

public enum ContentIdentityError: Error, Sendable, Equatable {
    case notRegularFile
    case fileChangedDuringRead
    case byteCountMismatch
}

public struct ContentIdentity: Codable, Sendable, Equatable {
    public enum ReadDiagnosticEvent: Sendable {
        case begin
        case progress(bytes: Int64)
        case end
    }

    public let bytes: Int64
    public let sha256: String

    /// Hashes the immutable staging payload in bounded blocks. The same open file is
    /// checked before and after reading, and the path must still name that file.
    /// This prevents a fingerprint from describing bytes that changed while hashing.
    public static func read(_ url: URL) throws -> Self {
        try read(url, chunkSize: 1_048_576, cancellationCheck: { try Task.checkCancellation() }, diagnostics: nil)
    }

    static func read(_ url: URL, chunkSize: Int, cancellationCheck: () throws -> Void) throws -> Self {
        try read(url, chunkSize: chunkSize, cancellationCheck: cancellationCheck, diagnostics: nil)
    }

    #if DEBUG
    public static func read(_ url: URL, diagnostics: (@Sendable (ReadDiagnosticEvent) -> Void)?) throws -> Self {
        diagnostics?(.begin)
        defer { diagnostics?(.end) }
        return try read(url, chunkSize: 1_048_576, cancellationCheck: { try Task.checkCancellation() }, diagnostics: diagnostics)
    }
    #endif

    private struct FileSnapshot: Equatable {
        let device: UInt64
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int64
        let modifiedNanoseconds: Int64
        let changedSeconds: Int64
        let changedNanoseconds: Int64

        init(_ value: stat) throws {
            guard (value.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { throw ContentIdentityError.notRegularFile }
            device = UInt64(value.st_dev)
            inode = UInt64(value.st_ino)
            size = Int64(value.st_size)
            modifiedSeconds = Int64(value.st_mtimespec.tv_sec)
            modifiedNanoseconds = Int64(value.st_mtimespec.tv_nsec)
            changedSeconds = Int64(value.st_ctimespec.tv_sec)
            changedNanoseconds = Int64(value.st_ctimespec.tv_nsec)
        }
    }

    private static func read(_ url: URL, chunkSize: Int, cancellationCheck: () throws -> Void,
                             diagnostics: (@Sendable (ReadDiagnosticEvent) -> Void)?) throws -> Self {
        guard chunkSize > 0 else { throw ContentIdentityError.byteCountMismatch }
        var pathInfo = stat()
        guard lstat(url.path, &pathInfo) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        let pathBefore = try FileSnapshot(pathInfo)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let descriptorBefore = try descriptorSnapshot(handle.fileDescriptor)
        guard pathBefore == descriptorBefore else { throw ContentIdentityError.fileChangedDuringRead }

        var hash = SHA256()
        var bytes: Int64 = 0
        var nextProgress = Int64(64 * 1024 * 1024)
        while try autoreleasepool(invoking: { () throws -> Bool in
            try cancellationCheck()
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else { return false }
            hash.update(data: chunk)
            bytes += Int64(chunk.count)
            if bytes >= nextProgress {
                diagnostics?(.progress(bytes: bytes))
                repeat { nextProgress += Int64(64 * 1024 * 1024) } while nextProgress <= bytes
            }
            return true
        }) {}

        try cancellationCheck()
        let descriptorAfter = try descriptorSnapshot(handle.fileDescriptor)
        var finalPathInfo = stat()
        guard lstat(url.path, &finalPathInfo) == 0 else { throw ContentIdentityError.fileChangedDuringRead }
        let pathAfter = try FileSnapshot(finalPathInfo)
        guard descriptorBefore == descriptorAfter, descriptorBefore == pathAfter else {
            throw ContentIdentityError.fileChangedDuringRead
        }
        guard bytes == descriptorBefore.size else { throw ContentIdentityError.byteCountMismatch }
        return Self(bytes: bytes, sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    private static func descriptorSnapshot(_ descriptor: Int32) throws -> FileSnapshot {
        var value = stat()
        guard fstat(descriptor, &value) == 0 else { throw CocoaError(.fileReadUnknown) }
        return try FileSnapshot(value)
    }
}

/// Shared entry point for iOS PhotoKit staging files and macOS local-file staging.
public enum ContentFingerprintService {
    public static func hashImmutableStagingFile(at url: URL) throws -> ContentIdentity {
        try ContentIdentity.read(url)
    }

    #if DEBUG
    public static func hashImmutableStagingFile(at url: URL,
        diagnostics: (@Sendable (ContentIdentity.ReadDiagnosticEvent) -> Void)?) throws -> ContentIdentity {
        try ContentIdentity.read(url, diagnostics: diagnostics)
    }
    #endif
}

public struct UploadTarget: Decodable, Sendable {
    public let assetId: String
    public let path: String
    public let bytes: Int64
    public let sha256: String
    public let state: String
    public init(assetId: String, path: String, identity: ContentIdentity, state: String) {
        self.assetId = assetId; self.path = path; self.bytes = identity.bytes; self.sha256 = identity.sha256; self.state = state
    }
}

public protocol UploadTargetProvider: Sendable {
    /// Must persist the path before returning missing, and verify all bytes before returning present.
    func prepare(identity: ContentIdentity) async throws -> UploadTarget
}
