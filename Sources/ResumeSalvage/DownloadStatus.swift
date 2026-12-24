import Foundation

/// What a download reports. Every case but `progress` ends the stream.
public enum DownloadStatus: Sendable {
    case progress(bytesReceived: Int64, of: Int64)
    /// The file is at this location, with the declared size and SHA-256.
    case finished(URL)
    /// Stopped by `pause`; `download` continues it.
    case paused
    case failed(any Error)
}

public enum DownloadError: Error, Equatable {
    case http(status: Int)
    /// The server answered a request for the end of the file with something that cannot be appended to the bytes
    /// already on disk.
    case resumeMismatch
    case exceededDeclaredSize
    case sizeMismatch
    case checksumMismatch
}
