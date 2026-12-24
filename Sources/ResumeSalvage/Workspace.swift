import CryptoKit
import Foundation

/// One download as it is kept on disk between launches.
struct DownloadRecord: Codable, Equatable {
    /// How the transfer now running for the file was started.
    enum Attempt: Codable, Equatable {
        case fresh
        /// From system resume data, with the head that was kept in case the server refuses.
        case resumed(head: PartialHead?)
        case continued(PartialHead)
    }

    let file: RemoteFile
    let destination: URL
    var attempt = Attempt.fresh
    var isPaused = false
}

/// The folder where the downloader keeps its records, resume data, kept heads and files waiting for verification.
struct Workspace: Sendable {
    let directory: URL

    /// Names every file kept for a download and the task that transfers it.
    static func key(for destination: URL) -> String {
        SHA256.hash(data: Data(destination.standardizedFileURL.path.utf8)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
    }

    func stagedFile(_ key: String) -> URL { directory.appending(path: "\(key).staged") }
    func headFile(_ key: String) -> URL { directory.appending(path: "\(key).head") }
    private func recordFile(_ key: String) -> URL { directory.appending(path: "\(key).json") }
    private func resumeDataFile(_ key: String) -> URL { directory.appending(path: "\(key).resume") }

    func record(_ key: String) -> DownloadRecord? {
        guard let data = try? Data(contentsOf: recordFile(key)) else { return nil }
        return try? JSONDecoder().decode(DownloadRecord.self, from: data)
    }

    func records() -> [String: DownloadRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let keys = files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }
        return Dictionary(uniqueKeysWithValues: keys.compactMap { key in record(key).map { (key, $0) } })
    }

    func save(_ record: DownloadRecord, as key: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: recordFile(key), options: .atomic)
    }

    func saveResumeData(_ data: Data, for key: String) {
        try? data.write(to: resumeDataFile(key), options: .atomic)
    }

    func takeResumeData(for key: String) -> Data? {
        defer { try? FileManager.default.removeItem(at: resumeDataFile(key)) }
        return try? Data(contentsOf: resumeDataFile(key))
    }

    func forget(_ key: String) {
        for file in [recordFile(key), resumeDataFile(key), headFile(key), stagedFile(key)] {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
