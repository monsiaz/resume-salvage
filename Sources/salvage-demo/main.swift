import CryptoKit
import FaultServer
import Foundation
import ResumeSalvage

struct SignedLinks: FreshURLProvider {
    let server: FaultServer
    let base: URL

    func freshURL(for file: RemoteFile) -> URL {
        server.signedURL(for: String(file.url.path.dropFirst()), under: base)
    }
}

let usage = """
Usage: swift run salvage-demo [pause|drop] [--background]

Downloads an 8 MB file from a local server whose signed links expire mid-transfer,
then prints the requests the server received.

  pause         the download is paused at 5 MB, the links expire, the download continues (default)
  drop          the connection drops at 5 MB, the links expire, the transfer is tried again
  --background  use a background URLSession instead of a foreground one
"""

let arguments = CommandLine.arguments.dropFirst()
let scenario = arguments.first { !$0.hasPrefix("-") } ?? "pause"
guard ["pause", "drop"].contains(scenario), arguments.allSatisfy({ !$0.hasPrefix("-") || $0 == "--background" }) else {
    print(usage)
    exit(arguments.contains("--help") || arguments.contains("-h") ? 0 : 2)
}
let isBackground = arguments.contains("--background")

let path = "maps/region.bin"
let body = Data((0 ..< 8_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
let server = try FaultServer(files: [path: body], requiresSignature: true)
let base = try await server.start()
let folder = FileManager.default.temporaryDirectory.appending(path: "salvage-demo-\(UUID().uuidString)")
let downloader = SalvagingDownloader(
    directory: folder.appending(path: "work"),
    configuration: isBackground
        ? SalvagingDownloader.backgroundConfiguration(identifier: "salvage-demo.\(UUID().uuidString)")
        : .ephemeral,
    links: SignedLinks(server: server, base: base)
)
let file = RemoteFile(
    url: base.appending(path: path),
    size: Int64(body.count),
    sha256: SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
)
let destination = folder.appending(path: "region.bin")

print("\(path): \(body.count) bytes behind signed links, \(isBackground ? "background" : "foreground") session")
if scenario == "pause" {
    server.inject(.stall(afterBytes: 5_000_000), on: path)
    for await status in await downloader.download(file, to: destination) {
        if case let .progress(bytes, _) = status, bytes >= 4_000_000 { break }
    }
    try await Task.sleep(for: .milliseconds(300))
    await downloader.pause(downloadTo: destination)
    server.expireSignedLinks()
    print("paused after the server stalled at 5000000 bytes, then every link expired\n")
} else {
    server.inject(.drop(afterBytes: 5_000_000), on: path)
    Task {
        while server.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        server.expireSignedLinks()
    }
    print("connection dropped at 5000000 bytes, then every link expired\n")
}

var outcome = "no outcome"
var isInstalled = false
for await status in await downloader.download(file, to: destination) {
    switch status {
    case .progress, .paused:
        continue
    case let .finished(installed):
        let size = try installed.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        outcome = "installed \(installed.lastPathComponent): \(size) bytes, SHA-256 verified"
        isInstalled = true
    case let .failed(error):
        outcome = "failed: \(error)"
    }
}

var signatures: [String] = []
for request in server.requests {
    let signature = request.signature ?? ""
    if !signatures.contains(signature) { signatures.append(signature) }
    let link = "link \(signatures.firstIndex(of: signature).map { $0 + 1 } ?? 0)"
    let range = request.range.map { "Range: \($0)" } ?? "whole file"
    print("GET \(link)  \(range.padding(toLength: 22, withPad: " ", startingAt: 0))  \(request.status)")
}
print("\n\(outcome)")
server.stop()
try? FileManager.default.removeItem(at: folder)
exit(isInstalled ? 0 : 1)
