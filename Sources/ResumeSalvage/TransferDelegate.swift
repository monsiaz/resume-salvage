import Foundation
import Synchronization

final class TransferDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    private struct State {
        var reportedBytes: [Int: Int64] = [:]
        /// Tasks stopped on purpose, whose end is not an event.
        var silenced: Set<Int> = []
    }

    private static let progressStep: Int64 = 1 << 20

    let events: AsyncStream<TransferEvent>
    private let continuation: AsyncStream<TransferEvent>.Continuation
    private let workspace: Workspace
    private let state = Mutex(State())

    init(workspace: Workspace) {
        self.workspace = workspace
        (events, continuation) = AsyncStream.makeStream(of: TransferEvent.self)
    }

    func silence(_ task: URLSessionTask) {
        state.withLock { _ = $0.silenced.insert(task.taskIdentifier) }
    }

    func urlSession(
        _: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData _: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let key = downloadTask.taskDescription else { return }
        let isTail = (downloadTask.response as? HTTPURLResponse)?.statusCode == 206
        let head = isTail ? PartialHead(continuedBy: downloadTask.originalRequest)?.offset ?? 0 : 0
        let bytes = head + totalBytesWritten
        let declaredSize = downloadTask.countOfBytesClientExpectsToReceive
        if declaredSize > 0, bytes > declaredSize {
            abort(downloadTask, key: key)
            return
        }
        let isDue = state.withLock { state in
            let last = state.reportedBytes[downloadTask.taskIdentifier] ?? 0
            guard bytes - last >= Self.progressStep || totalBytesWritten == totalBytesExpectedToWrite else {
                return false
            }
            state.reportedBytes[downloadTask.taskIdentifier] = bytes
            return true
        }
        if isDue { continuation.yield(.progress(key: key, bytes: bytes)) }
    }

    private func abort(_ task: URLSessionDownloadTask, key: String) {
        let isFirstReport = state.withLock { $0.silenced.insert(task.taskIdentifier).inserted }
        guard isFirstReport else { return }
        task.cancel()
        continuation.yield(.failed(key: key, error: DownloadError.exceededDeclaredSize, resumeData: nil))
    }

    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let isSilenced = state.withLock { $0.silenced.contains(downloadTask.taskIdentifier) }
        guard !isSilenced, let key = downloadTask.taskDescription else { return }
        let response = downloadTask.response as? HTTPURLResponse
        if let status = response?.statusCode, !(200 ..< 300).contains(status) {
            continuation.yield(.failed(key: key, error: DownloadError.http(status: status), resumeData: nil))
            return
        }
        do {
            try stage(location, answering: PartialHead(continuedBy: downloadTask.originalRequest), with: response,
                      key: key)
            continuation.yield(.staged(key: key))
        } catch {
            continuation.yield(.failed(key: key, error: error, resumeData: nil))
        }
    }

    private func stage(_ body: URL, answering asked: PartialHead?, with response: HTTPURLResponse?,
                       key: String) throws
    {
        let staged = workspace.stagedFile(key)
        let head = workspace.headFile(key)
        try? FileManager.default.removeItem(at: staged)
        guard let asked else { return try FileManager.default.moveItem(at: body, to: staged) }
        defer { try? FileManager.default.removeItem(at: head) }
        switch TailAnswer(response, asked: asked, headSize: fileSize(of: head)) {
        case .wholeFile:
            try FileManager.default.moveItem(at: body, to: staged)
        case .mismatch:
            throw DownloadError.resumeMismatch
        case .tail:
            try FileManager.default.moveItem(at: head, to: staged)
            let writer = try FileHandle(forWritingTo: staged)
            let reader = try FileHandle(forReadingFrom: body)
            defer { try? writer.close(); try? reader.close() }
            try writer.seekToEnd()
            while let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty {
                try writer.write(contentsOf: chunk)
            }
        }
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let wasSilenced = state.withLock { state in
            state.reportedBytes[task.taskIdentifier] = nil
            return state.silenced.remove(task.taskIdentifier) != nil
        }
        guard !wasSilenced, let error, let key = task.taskDescription else { return }
        let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        continuation.yield(.failed(key: key, error: error, resumeData: resumeData))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        continuation.yield(.backgroundEventsDelivered)
    }
}
