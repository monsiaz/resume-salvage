import Foundation

/// The first bytes of a file, kept from a transfer that stopped, and the version of the file they belong to.
struct PartialHead: Codable, Equatable {
    let offset: Int64
    let entityTag: String
}

extension PartialHead {
    /// Where the system keeps the temporary file of a download: the process's temporary directory for a foreground
    /// session, a folder per app under the caches directory for a background one.
    static var systemDirectories: [URL] {
        let backgroundDownloads = URL.cachesDirectory.appending(path: "com.apple.nsurlsessiond/Downloads")
        let perApp = (try? FileManager.default.contentsOfDirectory(
            at: backgroundDownloads,
            includingPropertiesForKeys: nil
        )) ?? []
        return [FileManager.default.temporaryDirectory] + perApp
    }

    /// Copies the bytes `info` claims to `destination`, or returns nil when the temporary file is gone or shorter
    /// than claimed. A resume that the server refuses empties the system's file in place, so a hard link would be
    /// emptied with it: this is a clone where the volume can make one, which takes no space until the files differ.
    static func keep(_ info: ResumeInfo, from directories: [URL], at destination: URL) -> PartialHead? {
        let partial = directories.lazy.map { $0.appending(path: info.tempFileName) }.first { file in
            (fileSize(of: file) ?? 0) >= info.bytesReceived
        }
        guard let partial else { return nil }
        try? FileManager.default.removeItem(at: destination)
        do {
            if clonefile(partial.path, destination.path, 0) != 0 {
                try FileManager.default.copyItem(at: partial, to: destination)
            }
            let handle = try FileHandle(forWritingTo: destination)
            defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(info.bytesReceived))
        } catch {
            try? FileManager.default.removeItem(at: destination)
            return nil
        }
        return PartialHead(offset: info.bytesReceived, entityTag: info.entityTag)
    }

    /// The head a request asks to continue, read back from its `Range` and `If-Range` headers. A background task
    /// outlives the process, so the request it carries is the only record of what was asked.
    init?(continuedBy request: URLRequest?) {
        guard let range = request?.value(forHTTPHeaderField: "Range"), range.hasPrefix("bytes="),
              let offset = Int64(range.dropFirst("bytes=".count).prefix { $0.isNumber }),
              let entityTag = request?.value(forHTTPHeaderField: "If-Range")
        else { return nil }
        self.init(offset: offset, entityTag: entityTag)
    }

    func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        request.setValue(entityTag, forHTTPHeaderField: "If-Range")
        return request
    }
}

func fileSize(of file: URL) -> Int64? {
    (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
}
