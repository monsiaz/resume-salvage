import Foundation
@testable import ResumeSalvage
import Testing

struct PartialHeadTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "partial-head-\(UUID().uuidString)")
    private var partial: URL { folder.appending(path: "CFNetworkDownload_abc.tmp") }
    private var head: URL { folder.appending(path: "kept.head") }

    private func info(bytes: Int64) throws -> ResumeInfo {
        var fields = ResumeInfoTests.fields
        fields["NSURLSessionResumeBytesReceived"] = NSNumber(value: bytes)
        return try #require(ResumeInfo(resumeData: ResumeInfoTests.resumeData(fields)))
    }

    private func writePartial(_ bytes: Int) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: partial)
    }

    @Test("the head holds the bytes the resume data claims, and survives the partial file being emptied in place")
    func keepsClaimedBytes() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try writePartial(100)

        let kept = try PartialHead.keep(info(bytes: 60), from: [folder], at: head)
        try FileHandle(forWritingTo: partial).truncate(atOffset: 0)

        #expect(kept == PartialHead(offset: 60, entityTag: "\"v1\""))
        #expect(try Data(contentsOf: head) == Data(repeating: 7, count: 60))
    }

    @Test("the partial file is left as the system wrote it")
    func leavesPartialAlone() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try writePartial(100)

        _ = try PartialHead.keep(info(bytes: 60), from: [folder], at: head)

        #expect(try Data(contentsOf: partial).count == 100)
    }

    @Test("no head is kept when the partial file is shorter than claimed or missing")
    func nothingToKeep() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try writePartial(100)

        #expect(try PartialHead.keep(info(bytes: 160), from: [folder], at: head) == nil)
        #expect(try PartialHead.keep(info(bytes: 60), from: [], at: head) == nil)
        #expect(!FileManager.default.fileExists(atPath: head.path))
    }

    @Test("a continuation request carries the offset and the entity tag, and they can be read back from it")
    func requestRoundTrip() throws {
        let asked = PartialHead(offset: 5_000_000, entityTag: "\"v1\"")
        let url = try #require(URL(string: "https://example.com/maps/region.bin"))
        let request = asked.request(for: url)

        #expect(request.value(forHTTPHeaderField: "Range") == "bytes=5000000-")
        #expect(request.value(forHTTPHeaderField: "If-Range") == "\"v1\"")
        #expect(PartialHead(continuedBy: request) == asked)
        #expect(PartialHead(continuedBy: URLRequest(url: url)) == nil)
    }
}
