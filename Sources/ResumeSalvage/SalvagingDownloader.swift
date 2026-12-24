import Foundation

/// A download found unfinished at launch.
public struct PendingDownload: Sendable, Equatable {
    public let file: RemoteFile
    public let destination: URL
}

/// Downloads files to disk on a `URLSession` and verifies them. When a server refuses to resume a transfer, the bytes
/// already received are kept and only the end of the file is asked for again, through a fresh link.
public actor SalvagingDownloader {
    struct Job {
        var record: DownloadRecord
        var observers: [AsyncStream<DownloadStatus>.Continuation] = []
        var failures = 0
        var hasRestartedAfterCorruption = false
    }

    static let maxAttempts = 3

    let workspace: Workspace
    let session: TransferSession
    let links: any FreshURLProvider
    let retryDelay: Duration
    let partialFileDirectories: [URL]
    var jobs: [String: Job] = [:]
    private var startup: Task<Void, Never>?
    private var eventLoop: Task<Void, Never>?
    private var backgroundEventsWereDelivered = false
    private var backgroundEventsWaiters: [CheckedContinuation<Void, Never>] = []

    /// - Parameters:
    ///   - directory: a folder of the app's own, on the same volume as the destinations, that survives relaunches.
    ///   - configuration: a background configuration for transfers that go on while the app is suspended.
    ///   - links: asked for a link before each request the system does not resume by itself.
    ///   - retryDelay: pause before another attempt at a transfer that failed.
    public init(
        directory: URL,
        configuration: URLSessionConfiguration,
        links: any FreshURLProvider = DirectLinks(),
        retryDelay: Duration = .seconds(2)
    ) {
        self.init(directory: directory, configuration: configuration, links: links, retryDelay: retryDelay,
                  partialFileDirectories: PartialHead.systemDirectories)
    }

    init(
        directory: URL,
        configuration: URLSessionConfiguration,
        links: any FreshURLProvider,
        retryDelay: Duration,
        partialFileDirectories: [URL]
    ) {
        workspace = Workspace(directory: directory)
        session = TransferSession(configuration: configuration, workspace: workspace)
        self.links = links
        self.retryDelay = retryDelay
        self.partialFileDirectories = partialFileDirectories
    }

    /// A background configuration that relaunches the app for its events and does not wait for a convenient moment.
    public static func backgroundConfiguration(identifier: String) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        return configuration
    }

    /// Takes up the downloads earlier launches left unfinished and returns them. Call it at launch; `download` calls
    /// it otherwise.
    @discardableResult
    public func start() async -> [PendingDownload] {
        if startup == nil { startup = Task { await self.adoptEarlierDownloads() } }
        await startup?.value
        return jobs.values.map { PendingDownload(file: $0.record.file, destination: $0.record.destination) }
    }

    /// Starts the download, or joins it when it is already under way, and reports until it ends.
    public func download(_ file: RemoteFile, to destination: URL) async -> AsyncStream<DownloadStatus> {
        await start()
        let key = Workspace.key(for: destination)
        let (statuses, observer) = AsyncStream.makeStream(of: DownloadStatus.self)
        if jobs[key] != nil {
            jobs[key]?.observers.append(observer)
            return statuses
        }
        var record = DownloadRecord(file: file, destination: destination)
        if let kept = workspace.record(key), kept.file == file {
            record = kept
        } else {
            workspace.forget(key)
        }
        jobs[key] = Job(record: record, observers: [observer])
        await beginAgain(key, resumeData: workspace.takeResumeData(for: key))
        return statuses
    }

    /// Stops the download to `destination` and keeps what was fetched. `download` continues it, in this launch or a
    /// later one.
    public func pause(downloadTo destination: URL) async {
        let key = Workspace.key(for: destination)
        guard jobs[key] != nil else { return }
        if let resumeData = await session.pause(key) { workspace.saveResumeData(resumeData, for: key) }
        guard var record = jobs[key]?.record else { return }
        record.isPaused = true
        try? workspace.save(record, as: key)
        end(key, with: .paused, forgetting: false)
    }

    /// Stops the download to `destination` and drops what was fetched for it.
    public func cancel(downloadTo destination: URL) async {
        let key = Workspace.key(for: destination)
        await session.cancel([key])
        end(key, with: .failed(CancellationError()), forgetting: true)
    }

    /// Returns once the events the system queued for a background session have been handled. Await it before calling
    /// the completion handler of `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    public func finishBackgroundEvents() async {
        await start()
        if backgroundEventsWereDelivered {
            backgroundEventsWereDelivered = false
            return
        }
        await withCheckedContinuation { backgroundEventsWaiters.append($0) }
    }

    func noteBackgroundEventsDelivered() {
        backgroundEventsWereDelivered = backgroundEventsWaiters.isEmpty
        backgroundEventsWaiters.forEach { $0.resume() }
        backgroundEventsWaiters = []
    }

    func shutDown() {
        eventLoop?.cancel()
        session.invalidate()
    }

    private func adoptEarlierDownloads() async {
        let running = await session.runningKeys()
        let records = workspace.records()
        await session.cancel(running.subtracting(records.keys))
        for (key, record) in records where !record.isPaused {
            jobs[key] = Job(record: record)
            if FileManager.default.fileExists(atPath: workspace.stagedFile(key).path) {
                await install(key)
            } else if !running.contains(key) {
                await beginAgain(key, resumeData: workspace.takeResumeData(for: key))
            }
        }
        let events = session.events
        eventLoop = Task {
            for await event in events { await self.handle(event) }
        }
    }

    /// Starts a transfer for the job: from resume data when there is some, else through a fresh link, asking only for
    /// what follows `head` when one was kept.
    func begin(_ key: String, resumeData: Data? = nil, continuing head: PartialHead? = nil) async {
        guard let job = jobs[key] else { return }
        let source: Transfer.Source
        if let resumeData {
            jobs[key]?.record.attempt = .resumed(head: keepHead(for: resumeData, key: key))
            source = .resumeData(resumeData)
        } else {
            if head == nil { try? FileManager.default.removeItem(at: workspace.headFile(key)) }
            do {
                source = try await .link(links.freshURL(for: job.record.file), continuing: head)
            } catch {
                return end(key, with: .failed(error), forgetting: false)
            }
            jobs[key]?.record.attempt = head.map { .continued($0) } ?? .fresh
        }
        jobs[key]?.record.isPaused = false
        guard let record = jobs[key]?.record else { return }
        do {
            try workspace.save(record, as: key)
        } catch {
            return end(key, with: .failed(error), forgetting: true)
        }
        session.start(Transfer(key: key, declaredSize: record.file.size, source: source))
    }

    /// Starts a transfer for a job whose earlier one stopped. A transfer that was fetching the end of a file asks for
    /// that end again: its own resume data would describe the end only, and salvaging it would overwrite the head.
    func beginAgain(_ key: String, resumeData: Data?) async {
        guard case let .continued(head)? = jobs[key]?.record.attempt else {
            return await begin(key, resumeData: resumeData)
        }
        let headIsWhole = fileSize(of: workspace.headFile(key)) == head.offset
        await begin(key, continuing: headIsWhole ? head : nil)
    }

    /// The system empties its temporary file as soon as a resume is refused, so the head is set aside before the
    /// resume starts.
    private func keepHead(for resumeData: Data, key: String) -> PartialHead? {
        guard let info = ResumeInfo(resumeData: resumeData) else { return nil }
        return PartialHead.keep(info, from: partialFileDirectories, at: workspace.headFile(key))
    }

    func end(_ key: String, with status: DownloadStatus, forgetting: Bool) {
        guard let job = jobs.removeValue(forKey: key) else { return }
        if forgetting { workspace.forget(key) }
        for observer in job.observers {
            observer.yield(status)
            observer.finish()
        }
    }
}
