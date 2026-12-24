import Foundation

/// A file to fetch, with what its publisher declares about it.
public struct RemoteFile: Sendable, Codable, Equatable {
    public let url: URL
    /// Size in bytes. A transfer that delivers more is aborted.
    public let size: Int64
    /// Hex SHA-256 of the content, checked before the file is handed over.
    public let sha256: String

    public init(url: URL, size: Int64, sha256: String) {
        self.url = url
        self.size = size
        self.sha256 = sha256
    }
}
