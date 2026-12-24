import FaultServer
import Foundation
@testable import ResumeSalvage
import Testing

/// Transfers that ask for the end of a file whose head is already in the workspace.
@Suite(.timeLimit(.minutes(1)))
struct TailTransferTests {
    private static let key = "region"

    private struct Staged {
        let event: TransferEvent?
        let body: Data?
        let headIsLeft: Bool
    }

    private func transferTail(
        after headBytes: Int,
        asking asked: PartialHead,
        from server: FaultServer
    ) async throws -> Staged {
        let base = try await server.start()
        let workspace = Workspace(directory: FileManager.default.temporaryDirectory
            .appending(path: "tail-\(UUID().uuidString)"))
        try FileManager.default.createDirectory(at: workspace.directory, withIntermediateDirectories: true)
        defer { server.stop(); try? FileManager.default.removeItem(at: workspace.directory) }
        try Fixture.body.prefix(headBytes).write(to: workspace.headFile(Self.key))
        let session = TransferSession(configuration: .ephemeral, workspace: workspace)
        defer { session.invalidate() }

        session.start(Transfer(
            key: Self.key, declaredSize: Int64(Fixture.body.count),
            source: .link(base.appending(path: Fixture.path), continuing: asked)
        ))
        var outcome: TransferEvent?
        for await event in session.events {
            if case .progress = event { continue }
            outcome = event
            break
        }
        return Staged(
            event: outcome,
            body: try? Data(contentsOf: workspace.stagedFile(Self.key)),
            headIsLeft: FileManager.default.fileExists(atPath: workspace.headFile(Self.key).path)
        )
    }

    private func mismatch(_ staged: Staged) -> Bool {
        guard case let .failed(_, error, _)? = staged.event else { return false }
        return error as? DownloadError == .resumeMismatch
    }

    @Test("the end of the file is appended to its head when the server still has the same version")
    func sameVersion() async throws {
        let server = try FaultServer(files: [Fixture.path: Fixture.body])
        let entityTag = try #require(server.entityTag(of: Fixture.path))

        let staged = try await transferTail(
            after: 5_000_000, asking: PartialHead(offset: 5_000_000, entityTag: entityTag), from: server
        )

        #expect(staged.body == Fixture.body)
        #expect(!staged.headIsLeft)
        #expect(server.requests.map(\.status) == [206])
    }

    @Test("a server that has another version sends the whole file, which replaces the head")
    func otherVersion() async throws {
        let server = try FaultServer(files: [Fixture.path: Fixture.body])

        let staged = try await transferTail(
            after: 5_000_000, asking: PartialHead(offset: 5_000_000, entityTag: "\"older\""), from: server
        )

        #expect(staged.body == Fixture.body)
        #expect(!staged.headIsLeft)
        #expect(server.requests.map(\.status) == [200])
    }

    @Test("a 206 for another version than the head's is refused and nothing is staged")
    func rangeOfAnotherVersion() async throws {
        let server = try FaultServer(files: [Fixture.path: Fixture.body])
        server.inject(.ignoreIfRange, on: Fixture.path)

        let staged = try await transferTail(
            after: 5_000_000, asking: PartialHead(offset: 5_000_000, entityTag: "\"older\""), from: server
        )

        #expect(mismatch(staged))
        #expect(staged.body == nil)
        #expect(!staged.headIsLeft)
    }

    @Test("a head that does not have the size the request named is not glued to the answer")
    func headOfAnotherSize() async throws {
        let server = try FaultServer(files: [Fixture.path: Fixture.body])
        let entityTag = try #require(server.entityTag(of: Fixture.path))

        let staged = try await transferTail(
            after: 4_999_999, asking: PartialHead(offset: 5_000_000, entityTag: entityTag), from: server
        )

        #expect(mismatch(staged))
        #expect(staged.body == nil)
    }
}
