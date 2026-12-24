import FaultServer
import Foundation
@testable import ResumeSalvage
import Testing

@Suite(.timeLimit(.minutes(1)))
struct DownloadTests {
    @Test("a file arrives at its destination with the declared hash, and nothing is left in the work folder")
    func plainDownload() async throws {
        let fixture = try await Fixture()
        let statuses = await fixture.downloader.download(fixture.file, to: fixture.destination)
        var reported: [Int64] = []
        var installed: URL?
        for await status in statuses {
            if case let .progress(bytes, total) = status {
                #expect(total == 8_000_000)
                reported.append(bytes)
            }
            installed = status.installed
        }

        #expect(installed == fixture.destination)
        #expect(try Data(contentsOf: fixture.destination) == Fixture.body)
        #expect(reported.last == 8_000_000)
        #expect(reported == reported.sorted())
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.workspace.directory.path).isEmpty)
        await fixture.cleanUp()
    }

    @Test("a dropped connection resumes from the system's resume data")
    func droppedConnection() async throws {
        let fixture = try await Fixture()
        fixture.server.inject(.drop(afterBytes: 3_000_000), on: Fixture.path)

        let outcome = await fixture.outcome()

        #expect(outcome?.installed == fixture.destination)
        #expect(try Data(contentsOf: fixture.destination) == Fixture.body)
        #expect(fixture.server.requests.map(\.status) == [200, 206])
        #expect(fixture.server.requests[1].range == "bytes=3000000-")
        await fixture.cleanUp()
    }

    @Test("a corrupted or short body is fetched again once", arguments: [Fault.corrupt, .shorten(by: 10)])
    func oneBadBody(fault: Fault) async throws {
        let fixture = try await Fixture()
        fixture.server.inject(fault, on: Fixture.path)

        let outcome = await fixture.outcome()

        #expect(outcome?.installed == fixture.destination)
        #expect(try Data(contentsOf: fixture.destination) == Fixture.body)
        #expect(fixture.server.requests.count == 2)
        await fixture.cleanUp()
    }

    @Test("two corrupted bodies in a row fail the download and install nothing")
    func twoBadBodies() async throws {
        let fixture = try await Fixture()
        fixture.server.inject(.corrupt, .corrupt, on: Fixture.path)

        let outcome = await fixture.outcome()

        #expect(outcome?.failure as? DownloadError == .checksumMismatch)
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))
        #expect(fixture.workspace.records().isEmpty)
        await fixture.cleanUp()
    }

    @Test("a transfer that delivers more than the declared size is aborted")
    func longBody() async throws {
        let fixture = try await Fixture()
        fixture.server.inject(.lengthen(by: 2_000_000), on: Fixture.path)

        let outcome = await fixture.outcome()

        #expect(outcome?.failure as? DownloadError == .exceededDeclaredSize)
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))
        #expect(fixture.server.requests.count == 1)
        await fixture.cleanUp()
    }

    @Test("a 404 on the first request ends the download without another try")
    func missingFile() async throws {
        let fixture = try await Fixture()
        fixture.server.inject(.status(404), on: Fixture.path)

        let outcome = await fixture.outcome()

        #expect(outcome?.failure as? DownloadError == .http(status: 404))
        #expect(fixture.server.requests.count == 1)
        await fixture.cleanUp()
    }

    @Test("a 503 is tried again")
    func serverError() async throws {
        let fixture = try await Fixture()
        fixture.server.inject(.status(503), on: Fixture.path)

        let outcome = await fixture.outcome()

        #expect(outcome?.installed == fixture.destination)
        #expect(fixture.server.requests.map(\.status) == [503, 200])
        await fixture.cleanUp()
    }

    @Test("cancelling a stalled download ends its stream and forgets it")
    func cancelStalled() async throws {
        let fixture = try await Fixture()
        fixture.server.inject(.stall(afterBytes: 1_000_000), on: Fixture.path)
        let statuses = await fixture.downloader.download(fixture.file, to: fixture.destination)
        #expect(await waitUntil { fixture.server.requests.count == 1 })

        await fixture.downloader.cancel(downloadTo: fixture.destination)

        var last: DownloadStatus?
        for await status in statuses { last = status }
        #expect(last?.failure is CancellationError)
        #expect(fixture.workspace.records().isEmpty)
        #expect(await fixture.downloader.start().isEmpty)
        await fixture.cleanUp()
    }
}
