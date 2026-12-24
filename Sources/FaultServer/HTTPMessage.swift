import Foundation

/// What the server saw of one request and how it answered.
public struct ReceivedRequest: Sendable, Equatable {
    public let path: String
    public let signature: String?
    public let range: String?
    public let ifRange: String?
    public internal(set) var status: Int
}

extension ReceivedRequest {
    init(head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let target = lines[0].split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let components = URLComponents(string: target)
        func header(_ name: String) -> String? {
            let prefix = name.lowercased() + ":"
            return lines.first { $0.lowercased().hasPrefix(prefix) }?
                .dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        }
        self.init(
            path: components?.path ?? target,
            signature: components?.queryItems?.first { $0.name == "signature" }?.value,
            range: header("Range"),
            ifRange: header("If-Range"),
            status: 0
        )
    }

    /// The first byte asked for by `Range: bytes=<start>-`.
    var rangeStart: Int? {
        guard let range, range.hasPrefix("bytes=") else { return nil }
        return Int(range.dropFirst("bytes=".count).prefix { $0.isNumber })
    }
}

struct HTTPResponse {
    var status = 200
    var headers: [String: String] = [:]
    var body = Data()

    var head: Data {
        let reason = HTTPURLResponse.localizedString(forStatusCode: status)
        var text = "HTTP/1.1 \(status) \(reason)\r\nConnection: close\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) { text += "\(name): \(value)\r\n" }
        return Data((text + "\r\n").utf8)
    }
}
