import CryptoKit
import FaultServer
import Foundation
@testable import ResumeSalvage

/// A server holding one 8 MB file, a downloader on a foreground session and the folders they use.
struct Fixture {
    static let path = "maps/region.bin"
    static let body: Data = {
        var body = Data(count: 8_000_000)
        body.withUnsafeMutableBytes { bytes in
            for index in bytes.indices { bytes[index] = UInt8(truncatingIfNeeded: index &* 31 &+ index >> 11) }
        }
        return body
    }()

    let server: FaultServer
    let base: URL
    let folder: URL
    let downloader: SalvagingDownloader

    var destination: URL { folder.appending(path: "installed/region.bin") }
    var workspace: Workspace { Workspace(directory: folder.appending(path: "work")) }
    var file: RemoteFile { Self.file(at: base.appending(path: Self.path)) }

    static func file(at url: URL, body: Data = body) -> RemoteFile {
        RemoteFile(url: url, size: Int64(body.count), sha256: sha256Hex(body))
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    init(
        requiresSignature: Bool = false,
        retryDelay: Duration = .zero,
        partialFileDirectories: [URL] = PartialHead.systemDirectories
    ) async throws {
        server = try FaultServer(files: [Self.path: Self.body], requiresSignature: requiresSignature)
        base = try await server.start()
        folder = FileManager.default.temporaryDirectory.appending(path: "resume-salvage-\(UUID().uuidString)")
        downloader = Self.downloader(
            in: folder, links: SignedLinks(server: server, base: base, isSigning: requiresSignature),
            retryDelay: retryDelay, partialFileDirectories: partialFileDirectories
        )
    }

    static func downloader(
        in folder: URL,
        links: any FreshURLProvider = DirectLinks(),
        retryDelay: Duration = .zero,
        partialFileDirectories: [URL] = PartialHead.systemDirectories
    ) -> SalvagingDownloader {
        SalvagingDownloader(
            directory: folder.appending(path: "work"), configuration: .ephemeral, links: links,
            retryDelay: retryDelay, partialFileDirectories: partialFileDirectories
        )
    }

    func cleanUp() async {
        await downloader.shutDown()
        server.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Runs the download to its end and returns how it ended.
    func outcome(of file: RemoteFile? = nil, with downloader: SalvagingDownloader? = nil) async -> DownloadStatus? {
        let statuses = await (downloader ?? self.downloader).download(file ?? self.file, to: destination)
        var last: DownloadStatus?
        for await status in statuses { last = status }
        return last
    }
}

/// Signs a new link at each call, as a storage service does behind an API.
struct SignedLinks: FreshURLProvider {
    let server: FaultServer
    let base: URL
    let isSigning: Bool

    func freshURL(for file: RemoteFile) -> URL {
        let path = String(file.url.path.dropFirst())
        return isSigning ? server.signedURL(for: path, under: base) : file.url
    }
}

extension DownloadStatus {
    var installed: URL? {
        if case let .finished(url) = self { url } else { nil }
    }

    var failure: (any Error)? {
        if case let .failed(error) = self { error } else { nil }
    }
}

func waitUntil(_ condition: () async -> Bool) async -> Bool {
    for _ in 0 ..< 1000 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}
