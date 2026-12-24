import Foundation
@testable import ResumeSalvage
import Testing

struct ResumeInfoTests {
    static func resumeData(_ fields: [String: Any]) -> Data {
        let archive = NSKeyedArchiver(requiringSecureCoding: false)
        archive.encode(fields as NSDictionary, forKey: "NSKeyedArchiveRootObjectKey")
        archive.finishEncoding()
        return archive.encodedData
    }

    static var fields: [String: Any] { [
        "NSURLSessionResumeBytesReceived": NSNumber(value: 60),
        "NSURLSessionResumeEntityTag": "\"v1\"",
        "NSURLSessionResumeInfoTempFileName": "CFNetworkDownload_abc.tmp",
    ] }

    @Test("resume data gives the bytes received, the entity tag and the temporary file name")
    func reads() {
        let info = ResumeInfo(resumeData: Self.resumeData(Self.fields))

        #expect(info?.bytesReceived == 60)
        #expect(info?.entityTag == "\"v1\"")
        #expect(info?.tempFileName == "CFNetworkDownload_abc.tmp")
    }

    @Test("resume data without one of the three keys is not read", arguments: fields.keys.sorted())
    func missingKey(key: String) {
        var fields = Self.fields
        fields[key] = nil

        #expect(ResumeInfo(resumeData: Self.resumeData(fields)) == nil)
    }

    @Test("a key that changed type, a temporary file name with a path, zero bytes and garbage are not read")
    func unusable() {
        var retyped = Self.fields
        retyped["NSURLSessionResumeBytesReceived"] = "60"
        var escaping = Self.fields
        escaping["NSURLSessionResumeInfoTempFileName"] = "../CFNetworkDownload_abc.tmp"
        var empty = Self.fields
        empty["NSURLSessionResumeBytesReceived"] = NSNumber(value: 0)

        #expect(ResumeInfo(resumeData: Self.resumeData(retyped)) == nil)
        #expect(ResumeInfo(resumeData: Self.resumeData(escaping)) == nil)
        #expect(ResumeInfo(resumeData: Self.resumeData(empty)) == nil)
        #expect(ResumeInfo(resumeData: Data([1, 2, 3])) == nil)
    }
}
