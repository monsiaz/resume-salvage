import Foundation

/// The three fields of the system's resume data that salvaging needs. The format is private to the system: when a
/// field is missing or has another type, there is nothing to salvage and the transfer restarts from zero.
struct ResumeInfo: Equatable {
    let bytesReceived: Int64
    let entityTag: String
    let tempFileName: String

    init?(resumeData: Data) {
        guard let archive = try? NSKeyedUnarchiver(forReadingFrom: resumeData) else { return nil }
        archive.requiresSecureCoding = false
        guard let fields = archive.decodeObject(forKey: "NSKeyedArchiveRootObjectKey") as? [String: Any],
              let bytesReceived = (fields["NSURLSessionResumeBytesReceived"] as? NSNumber)?.int64Value,
              bytesReceived > 0,
              let entityTag = fields["NSURLSessionResumeEntityTag"] as? String,
              let tempFileName = fields["NSURLSessionResumeInfoTempFileName"] as? String,
              !tempFileName.contains("/")
        else { return nil }
        self.bytesReceived = bytesReceived
        self.entityTag = entityTag
        self.tempFileName = tempFileName
    }
}
