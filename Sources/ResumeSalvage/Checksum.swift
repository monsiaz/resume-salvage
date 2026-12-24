import CryptoKit
import Foundation

enum Checksum {
    /// Throws unless `staged` has the size and SHA-256 declared for `file`.
    static func verify(_ staged: URL, against file: RemoteFile) async throws {
        guard fileSize(of: staged) == file.size else { throw DownloadError.sizeMismatch }
        guard try sha256Hex(of: staged) == file.sha256.lowercased() else { throw DownloadError.checksumMismatch }
    }

    static func sha256Hex(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
