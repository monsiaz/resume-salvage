import FaultServer
import Foundation
@testable import ResumeSalvage
import Testing

@Suite(.timeLimit(.minutes(1)))
struct RelaunchTests {
    @Test("a downloader created over the same folder finishes what an earlier one left")
    func unfinishedDownloadIsTakenUp() async throws {
        let fixture = try await Fixture()
        fixture.server.inject(.stall(afterBytes: 1_000_000), on: Fixture.path)
        _ = await fixture.downloader.download(fixture.file, to: fixture.destination)
        #expect(await waitUntil { fixture.server.requests.count == 1 })
        await fixture.downloader.shutDown()

        let relaunched = Fixture.downloader(in: fixture.folder)
        let pending = await relaunched.start()
        let outcome = await fixture.outcome(with: relaunched)

        #expect(pending == [PendingDownload(file: fixture.file, destination: fixture.destination)])
        #expect(outcome?.installed == fixture.destination)
        #expect(try Data(contentsOf: fixture.destination) == Fixture.body)
        #expect(fixture.server.requests.count == 2)
        await relaunched.shutDown()
        await fixture.cleanUp()
    }

    @Test("a download that ran out of attempts keeps its resume data, and asking again continues it")
    func attemptsExhausted() async throws {
        let fixture = try await Fixture()
        fixture.server.inject(
            .drop(afterBytes: 2_000_000), .drop(afterBytes: 2_000_000), .drop(afterBytes: 2_000_000),
            on: Fixture.path
        )

        let first = await fixture.outcome()
        let second = await fixture.outcome()

        #expect((first?.failure as? URLError)?.code == .networkConnectionLost)
        #expect(second?.installed == fixture.destination)
        #expect(try Data(contentsOf: fixture.destination) == Fixture.body)
        #expect(fixture.server.requests.map(\.range) == [nil, "bytes=2000000-", "bytes=4000000-", "bytes=6000000-"])
        await fixture.cleanUp()
    }

    @Test("a file staged while nobody was listening is verified and installed at the next start")
    func stagedFileIsInstalled() async throws {
        let fixture = try await Fixture()
        let key = Workspace.key(for: fixture.destination)
        try fixture.workspace.save(DownloadRecord(file: fixture.file, destination: fixture.destination), as: key)
        try Fixture.body.write(to: fixture.workspace.stagedFile(key))

        let pending = await fixture.downloader.start()

        #expect(pending.isEmpty)
        #expect(try Data(contentsOf: fixture.destination) == Fixture.body)
        #expect(fixture.server.requests.isEmpty)
        await fixture.cleanUp()
    }

    @Test("finishBackgroundEvents returns once the session has delivered its queued events, in either order")
    func backgroundEvents() async throws {
        let fixture = try await Fixture()

        await fixture.downloader.start()
        await fixture.downloader.handle(.backgroundEventsDelivered)
        await fixture.downloader.finishBackgroundEvents()

        let waiting = Task { await fixture.downloader.finishBackgroundEvents() }
        try await Task.sleep(for: .milliseconds(50))
        await fixture.downloader.handle(.backgroundEventsDelivered)
        await waiting.value
        await fixture.cleanUp()
    }
}
