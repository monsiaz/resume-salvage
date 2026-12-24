import Foundation

extension SalvagingDownloader {
    func handle(_ event: TransferEvent) async {
        switch event {
        case let .progress(key, bytes):
            guard let job = jobs[key] else { return }
            for observer in job.observers { observer.yield(.progress(bytesReceived: bytes, of: job.record.file.size)) }
        case let .staged(key):
            guard jobs[key] != nil else {
                try? FileManager.default.removeItem(at: workspace.stagedFile(key))
                return
            }
            await install(key)
        case let .failed(key, error, resumeData):
            await recover(key, from: error, resumeData: resumeData)
        case .backgroundEventsDelivered:
            noteBackgroundEventsDelivered()
        }
    }

    func install(_ key: String) async {
        guard let record = jobs[key]?.record else { return }
        let staged = workspace.stagedFile(key)
        do {
            try await Checksum.verify(staged, against: record.file)
            guard jobs[key] != nil else { return }
            try FileManager.default.createDirectory(
                at: record.destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? FileManager.default.removeItem(at: record.destination)
            try FileManager.default.moveItem(at: staged, to: record.destination)
            end(key, with: .finished(record.destination), forgetting: true)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            await recover(key, from: error, resumeData: nil)
        }
    }

    private func recover(_ key: String, from error: any Error, resumeData: Data?) async {
        guard let job = jobs[key] else { return }
        switch error as? DownloadError {
        case .exceededDeclaredSize:
            end(key, with: .failed(error), forgetting: true)
        case let .http(status) where (400 ..< 500).contains(status):
            await recoverFromRefusal(key, status: status, attempt: job.record.attempt)
        case .sizeMismatch, .checksumMismatch:
            guard !job.hasRestartedAfterCorruption else {
                return end(key, with: .failed(error), forgetting: true)
            }
            jobs[key]?.hasRestartedAfterCorruption = true
            await begin(key)
        default:
            await retry(key, after: error, resumeData: resumeData)
        }
    }

    /// A 4xx answer to a resumed transfer says the link stored in the resume data is no longer good, not that the
    /// file is gone. Elsewhere only 401 and 403 are read that way: on a background session the system resumes a
    /// broken transfer by itself, and its refused resume arrives here as the answer to a transfer that was never
    /// resumed by hand.
    private func recoverFromRefusal(_ key: String, status: Int, attempt: DownloadRecord.Attempt) async {
        if case let .resumed(head) = attempt {
            await begin(key, continuing: head)
        } else if status == 401 || status == 403 {
            await retry(key, after: DownloadError.http(status: status), resumeData: nil)
        } else {
            end(key, with: .failed(DownloadError.http(status: status)), forgetting: true)
        }
    }

    private func retry(_ key: String, after error: any Error, resumeData: Data?) async {
        let failures = (jobs[key]?.failures ?? 0) + 1
        jobs[key]?.failures = failures
        guard failures < Self.maxAttempts else {
            if let resumeData { workspace.saveResumeData(resumeData, for: key) }
            return end(key, with: .failed(error), forgetting: error is DownloadError)
        }
        if retryDelay > .zero { try? await Task.sleep(for: retryDelay) }
        await beginAgain(key, resumeData: resumeData)
    }
}
