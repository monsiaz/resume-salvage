import Foundation

struct Transfer: Sendable {
    enum Source: Sendable {
        case resumeData(Data)
        case link(URL, continuing: PartialHead?)
    }

    let key: String
    let declaredSize: Int64
    let source: Source
}

enum TransferEvent: Sendable {
    case progress(key: String, bytes: Int64)
    /// The body is in the workspace's staged file, not yet verified.
    case staged(key: String)
    case failed(key: String, error: any Error, resumeData: Data?)
    /// The system has delivered every event it queued while the app was not running.
    case backgroundEventsDelivered
}

/// One download task per key on a `URLSession`. With a background configuration the tasks outlive the process and
/// are found again, by key, when a session with the same identifier is created.
final class TransferSession: Sendable {
    let events: AsyncStream<TransferEvent>
    private let session: URLSession
    private let delegate: TransferDelegate

    init(configuration: URLSessionConfiguration, workspace: Workspace) {
        delegate = TransferDelegate(workspace: workspace)
        events = delegate.events
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    func runningKeys() async -> Set<String> {
        await Set(session.allTasks.compactMap(\.taskDescription))
    }

    func start(_ transfer: Transfer) {
        let task = switch transfer.source {
        case let .resumeData(data): session.downloadTask(withResumeData: data)
        case let .link(url, head?): session.downloadTask(with: head.request(for: url))
        case let .link(url, nil): session.downloadTask(with: url)
        }
        task.taskDescription = transfer.key
        task.countOfBytesClientExpectsToReceive = transfer.declaredSize
        task.resume()
    }

    func cancel(_ keys: Set<String>) async {
        for task in await session.allTasks where keys.contains(task.taskDescription ?? "") {
            delegate.silence(task)
            task.cancel()
        }
    }

    /// Stops the transfer for `key` and returns the resume data the system produced for it.
    func pause(_ key: String) async -> Data? {
        let task = await session.allTasks.first { $0.taskDescription == key } as? URLSessionDownloadTask
        guard let task else { return nil }
        delegate.silence(task)
        return await task.cancelByProducingResumeData()
    }

    func invalidate() {
        session.invalidateAndCancel()
    }
}
