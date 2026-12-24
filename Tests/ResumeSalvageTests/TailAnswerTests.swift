import Foundation
@testable import ResumeSalvage
import Testing

struct TailAnswerTests {
    private let asked = PartialHead(offset: 5000, entityTag: "\"v1\"")

    private func response(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse? {
        URL(string: "https://example.com/maps/region.bin").flatMap {
            HTTPURLResponse(url: $0, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        }
    }

    private var partialContent: [String: String] { ["Content-Range": "bytes 5000-7999/8000", "ETag": "\"v1\""] }

    @Test("a 206 that starts at the offset, for the same entity tag, onto a head of exactly that size, is appended")
    func tail() {
        #expect(TailAnswer(response(206, partialContent), asked: asked, headSize: 5000) == .tail)
    }

    @Test("a 200 replaces everything, whatever the head is")
    func wholeFile() {
        #expect(TailAnswer(response(200, ["ETag": "\"v2\""]), asked: asked, headSize: 5000) == .wholeFile)
        #expect(TailAnswer(response(200), asked: asked, headSize: nil) == .wholeFile)
    }

    @Test("a 206 for another range, another version or another head size is a mismatch")
    func mismatched206() {
        var otherRange = partialContent
        otherRange["Content-Range"] = "bytes 4000-7999/8000"
        var otherVersion = partialContent
        otherVersion["ETag"] = "\"v2\""
        var longerOffset = partialContent
        longerOffset["Content-Range"] = "bytes 50000-79999/80000"

        #expect(TailAnswer(response(206, otherRange), asked: asked, headSize: 5000) == .mismatch)
        #expect(TailAnswer(response(206, otherVersion), asked: asked, headSize: 5000) == .mismatch)
        #expect(TailAnswer(response(206, longerOffset), asked: asked, headSize: 5000) == .mismatch)
        #expect(TailAnswer(response(206, ["ETag": "\"v1\""]), asked: asked, headSize: 5000) == .mismatch)
        #expect(TailAnswer(response(206, partialContent), asked: asked, headSize: 4999) == .mismatch)
        #expect(TailAnswer(response(206, partialContent), asked: asked, headSize: nil) == .mismatch)
    }

    @Test("any other answer is a mismatch")
    func otherStatus() {
        #expect(TailAnswer(response(204, partialContent), asked: asked, headSize: 5000) == .mismatch)
        #expect(TailAnswer(nil, asked: asked, headSize: 5000) == .mismatch)
    }
}
