import FaultServer
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1)))
struct FaultServerTests {
    private static let path = "docs/guide.pdf"
    private static let body = Data((0 ..< 10000).map { UInt8(truncatingIfNeeded: $0) })

    private func fetch(
        _ url: URL,
        headers: [String: String] = [:],
        timeout: TimeInterval = 10
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession.shared.data(for: request)
        return try (data, #require(response as? HTTPURLResponse))
    }

    private func started(requiresSignature: Bool = false) async throws -> (FaultServer, URL) {
        let server = try FaultServer(files: [Self.path: Self.body], requiresSignature: requiresSignature)
        return try await (server, server.start())
    }

    @Test("a file is served whole with its entity tag, an unknown path is a 404")
    func servesFiles() async throws {
        let (server, base) = try await started()
        defer { server.stop() }

        let (data, response) = try await fetch(base.appending(path: Self.path))
        let (_, missing) = try await fetch(base.appending(path: "docs/other.pdf"))

        #expect(response.statusCode == 200)
        #expect(data == Self.body)
        #expect(response.value(forHTTPHeaderField: "ETag") == server.entityTag(of: Self.path))
        #expect(response.value(forHTTPHeaderField: "Accept-Ranges") == "bytes")
        #expect(missing.statusCode == 404)
        #expect(server.requests.map(\.path) == ["/docs/guide.pdf", "/docs/other.pdf"])
    }

    @Test("Range is honoured when If-Range names the current version, and ignored when it names another")
    func ranges() async throws {
        let (server, base) = try await started()
        defer { server.stop() }
        let url = base.appending(path: Self.path)
        let entityTag = try #require(server.entityTag(of: Self.path))

        let (tail, partial) = try await fetch(url, headers: ["Range": "bytes=4000-", "If-Range": entityTag])
        let (whole, full) = try await fetch(url, headers: ["Range": "bytes=4000-", "If-Range": "\"older\""])
        let (_, beyond) = try await fetch(url, headers: ["Range": "bytes=10000-"])

        #expect(partial.statusCode == 206)
        #expect(partial.value(forHTTPHeaderField: "Content-Range") == "bytes 4000-9999/10000")
        #expect(tail == Self.body.dropFirst(4000))
        #expect(full.statusCode == 200)
        #expect(whole == Self.body)
        #expect(beyond.statusCode == 416)
        #expect(server.requests.first?.range == "bytes=4000-")
        #expect(server.requests.first?.ifRange == entityTag)
    }

    @Test("replacing a file changes its entity tag, and ignoreIfRange serves a range of it anyway")
    func replacedFile() async throws {
        let (server, base) = try await started()
        defer { server.stop() }
        let older = try #require(server.entityTag(of: Self.path))
        server.replace(Self.path, with: Data(Self.body.reversed()))
        server.inject(.ignoreIfRange, on: Self.path)

        let (tail, response) = try await fetch(
            base.appending(path: Self.path), headers: ["Range": "bytes=4000-", "If-Range": older]
        )

        #expect(server.entityTag(of: Self.path) != older)
        #expect(response.statusCode == 206)
        #expect(tail == Data(Self.body.reversed()).dropFirst(4000))
    }

    @Test("a signed link works until links are expired; an unsigned request is refused")
    func signedLinks() async throws {
        let (server, base) = try await started(requiresSignature: true)
        defer { server.stop() }
        let link = server.signedURL(for: Self.path, under: base)

        let (_, unsigned) = try await fetch(base.appending(path: Self.path))
        let (_, signed) = try await fetch(link)
        server.expireSignedLinks()
        let (_, expired) = try await fetch(link)
        let (_, renewed) = try await fetch(server.signedURL(for: Self.path, under: base))

        #expect(unsigned.statusCode == 403)
        #expect(signed.statusCode == 200)
        #expect(expired.statusCode == 403)
        #expect(renewed.statusCode == 200)
    }

    @Test("a signed link with a lifetime stops working when the lifetime is over")
    func linkLifetime() async throws {
        let (server, base) = try await started(requiresSignature: true)
        defer { server.stop() }
        let link = server.signedURL(for: Self.path, under: base, lifetime: .seconds(2))

        let (_, early) = try await fetch(link)
        try await Task.sleep(for: .milliseconds(2200))
        let (_, late) = try await fetch(link)

        #expect(early.statusCode == 200)
        #expect(late.statusCode == 403)
    }

    @Test("faults apply to one request each, in the order they were injected")
    func bodyFaults() async throws {
        let (server, base) = try await started()
        defer { server.stop() }
        let url = base.appending(path: Self.path)
        server.inject(.status(503), .corrupt, .shorten(by: 100), .lengthen(by: 100), on: Self.path)

        let (_, unavailable) = try await fetch(url)
        let (corrupted, _) = try await fetch(url)
        let (shorter, _) = try await fetch(url)
        let (longer, _) = try await fetch(url)
        let (intact, _) = try await fetch(url)

        #expect(unavailable.statusCode == 503)
        #expect(corrupted.count == Self.body.count)
        #expect(corrupted.first == ~Self.body[0])
        #expect(corrupted.dropFirst() == Self.body.dropFirst())
        #expect(shorter == Self.body.dropLast(100))
        #expect(longer == Self.body + Data(count: 100))
        #expect(intact == Self.body)
        #expect(server.requests.map(\.status) == [503, 200, 200, 200, 200])
    }

    @Test("a dropped connection fails the request before the body is complete")
    func drop() async throws {
        let (server, base) = try await started()
        defer { server.stop() }
        server.inject(.drop(afterBytes: 4000), on: Self.path)

        await #expect(throws: URLError.self) { try await fetch(base.appending(path: Self.path)) }
    }

    @Test("a stalled connection stays open and silent until the client gives up")
    func stall() async throws {
        let (server, base) = try await started()
        defer { server.stop() }
        server.inject(.stall(afterBytes: 4000), on: Self.path)

        let error = await #expect(throws: URLError.self) {
            try await fetch(base.appending(path: Self.path), timeout: 1)
        }
        #expect(error?.code == .timedOut)
    }
}
