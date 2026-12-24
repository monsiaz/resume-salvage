import Foundation

/// Where a link that works right now comes from. The downloader asks before the first request for a file and again
/// each time a server refuses to resume, so a link signed for a limited time can be signed again.
public protocol FreshURLProvider: Sendable {
    func freshURL(for file: RemoteFile) async throws -> URL
}

/// For links that do not expire: answers with the URL the file was declared with.
public struct DirectLinks: FreshURLProvider {
    public init() {}

    public func freshURL(for file: RemoteFile) -> URL { file.url }
}
