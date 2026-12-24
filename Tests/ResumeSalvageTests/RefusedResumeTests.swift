import FaultServer
import Foundation
@testable import ResumeSalvage
import Testing

@Suite(.timeLimit(.minutes(1)))
struct RefusedResumeTests {
    @Test("an expired link costs only the end of the file: the head is kept and the tail comes through a fresh link")
    func expiredLink() async throws {
        let fixture = try await Fixture(requiresSignature: true, retryDelay: .seconds(1))
        fixture.server.inject(.drop(afterBytes: 5_000_000), on: Fixture.path)
        let expiry = Task {
            _ = await waitUntil { !fixture.server.requests.isEmpty }
            fixture.server.expireSignedLinks()
        }

        let outcome = await fixture.outcome()
        await expiry.value

        #expect(outcome?.installed == fixture.destination)
        #expect(try Data(contentsOf: fixture.destination) == Fixture.body)
        let requests = fixture.server.requests
        let entityTag = fixture.server.entityTag(of: Fixture.path)
        #expect(requests.map(\.status) == [200, 403, 206])
        #expect(requests[1].signature == requests[0].signature)
        #expect(requests[2].signature != requests[0].signature)
        #expect(requests[2].range == "bytes=5000000-")
        #expect(requests[2].ifRange == entityTag)
        let head = fixture.workspace.headFile(Workspace.key(for: fixture.destination))
        #expect(!FileManager.default.fileExists(atPath: head.path))
        await fixture.cleanUp()
    }

    @Test("a download paused before its link expires continues from where it stopped")
    func pausedPastExpiry() async throws {
        let fixture = try await Fixture(requiresSignature: true)
        fixture.server.inject(.stall(afterBytes: 5_000_000), on: Fixture.path)
        let statuses = await fixture.downloader.download(fixture.file, to: fixture.destination)
        var received: Int64 = 0
        for await status in statuses {
            if case let .progress(bytes, _) = status { received = bytes }
            if received >= 4_000_000 { break }
        }

        await fixture.downloader.pause(downloadTo: fixture.destination)
        fixture.server.expireSignedLinks()
        let relaunched = Fixture.downloader(in: fixture.folder)
        let pendingAtLaunch = await relaunched.start()
        await relaunched.shutDown()
        let outcome = await fixture.outcome()

        #expect(pendingAtLaunch.isEmpty)
        #expect(outcome?.installed == fixture.destination)
        #expect(try Data(contentsOf: fixture.destination) == Fixture.body)
        let requests = fixture.server.requests
        #expect(requests.map(\.status) == [200, 403, 206])
        #expect(requests[2].signature != requests[0].signature)
        #expect(requests[2].range == requests[1].range)
        #expect(requests[2].range != nil)
        await fixture.cleanUp()
    }

    @Test("a 403 that arrives without a resume by hand gets a fresh link and the file again from zero")
    func refusedWithoutResumeData() async throws {
        let fixture = try await Fixture(requiresSignature: true)
        fixture.server.inject(.status(403), on: Fixture.path)

        let outcome = await fixture.outcome()

        #expect(outcome?.installed == fixture.destination)
        let requests = fixture.server.requests
        #expect(requests.map(\.status) == [403, 200])
        #expect(requests[1].signature != requests[0].signature)
        #expect(requests[1].range == nil)
        await fixture.cleanUp()
    }

    @Test("a tail transfer that drops asks for the same tail again and keeps the head")
    func tailDropped() async throws {
        let fixture = try await Fixture()
        fixture.server.inject(
            .drop(afterBytes: 5_000_000), .status(403), .drop(afterBytes: 1_000_000), on: Fixture.path
        )

        let outcome = await fixture.outcome()

        #expect(outcome?.installed == fixture.destination)
        #expect(try Data(contentsOf: fixture.destination) == Fixture.body)
        #expect(fixture.server.requests.map(\.status) == [200, 403, 206, 206])
        #expect(fixture.server.requests[3].range == "bytes=5000000-")
        await fixture.cleanUp()
    }

    @Test("when the partial file cannot be found, a refused resume restarts the file from zero")
    func nothingToSalvage() async throws {
        let fixture = try await Fixture(partialFileDirectories: [])
        fixture.server.inject(.drop(afterBytes: 5_000_000), .status(403), on: Fixture.path)

        let outcome = await fixture.outcome()

        #expect(outcome?.installed == fixture.destination)
        #expect(try Data(contentsOf: fixture.destination) == Fixture.body)
        let requests = fixture.server.requests
        #expect(requests.map(\.status) == [200, 403, 200])
        #expect(requests[2].range == nil)
        await fixture.cleanUp()
    }

    @Test("fresh links that keep being refused end the download")
    func freshLinksRefused() async throws {
        let fixture = try await Fixture()
        fixture.server.inject(
            .drop(afterBytes: 5_000_000), .status(403), .status(403), .status(403), on: Fixture.path
        )

        let outcome = await fixture.outcome()

        #expect(outcome?.failure as? DownloadError == .http(status: 403))
        #expect(fixture.server.requests.count == 4)
        #expect(fixture.workspace.records().isEmpty)
        await fixture.cleanUp()
    }

    @Test("a server that now has another version sends the whole file, which fails the declared hash")
    func versionChanged() async throws {
        let fixture = try await Fixture(retryDelay: .milliseconds(500))
        let newer = Data(Fixture.body.reversed())
        fixture.server.inject(.drop(afterBytes: 5_000_000), .status(403), on: Fixture.path)
        let swap = Task {
            _ = await waitUntil { !fixture.server.requests.isEmpty }
            fixture.server.replace(Fixture.path, with: newer)
        }

        let outcome = await fixture.outcome()
        await swap.value

        #expect(outcome?.failure as? DownloadError == .checksumMismatch)
        #expect(fixture.server.requests.map(\.status) == [200, 403, 200, 200])
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))
        await fixture.cleanUp()
    }
}
