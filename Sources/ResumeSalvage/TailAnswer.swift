import Foundation

/// How the answer to a request for the end of a file may be used.
enum TailAnswer: Equatable {
    /// The body is the end of the same version and starts where the head stops.
    case tail
    /// The server sent the whole file, of whatever version it has now.
    case wholeFile
    case mismatch

    init(_ response: HTTPURLResponse?, asked: PartialHead, headSize: Int64?) {
        switch response?.statusCode {
        case 200:
            self = .wholeFile
        case 206:
            let startsAtHead = response?.value(forHTTPHeaderField: "Content-Range")?
                .hasPrefix("bytes \(asked.offset)-") == true
            let isSameVersion = response?.value(forHTTPHeaderField: "ETag") == asked.entityTag
            self = startsAtHead && isSameVersion && headSize == asked.offset ? .tail : .mismatch
        default:
            self = .mismatch
        }
    }
}
