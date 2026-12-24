import CryptoKit
import Foundation
@preconcurrency import Network
import Synchronization

/// An HTTP file server on the loopback interface that misbehaves on request: it serves the files it was given with
/// `ETag`, `Range` and `If-Range` support, can hand out signed links that expire, and applies injected faults.
public final class FaultServer: Sendable {
    private struct State {
        var files: [String: Data]
        var requests: [ReceivedRequest] = []
        var faults: [String: [Fault]] = [:]
        var signatures: [String: ContinuousClock.Instant?] = [:]
        var stalled: [NWConnection] = []
    }

    private let listener: NWListener
    private let requiresSignature: Bool
    private let state: Mutex<State>
    private let queue = DispatchQueue(label: "fault-server")

    /// - Parameters:
    ///   - files: body of each file, by path without the leading slash.
    ///   - requiresSignature: when true a file is served only through a link from `signedURL(for:lifetime:)`
    ///     that has not expired; any other request gets a 403.
    public init(files: [String: Data], requiresSignature: Bool = false) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        self.requiresSignature = requiresSignature
        state = Mutex(State(files: files))
    }

    /// Starts listening and returns the server's base URL.
    public func start() async throws -> URL {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: queue)
            receive(on: connection, buffer: Data())
        }
        let (states, continuation) = AsyncStream.makeStream(of: NWListener.State.self)
        listener.stateUpdateHandler = { continuation.yield($0) }
        listener.start(queue: queue)
        for await state in states {
            switch state {
            case .ready:
                guard let port = listener.port, let url = URL(string: "http://127.0.0.1:\(port.rawValue)") else {
                    throw NWError.posix(.EADDRNOTAVAIL)
                }
                return url
            case let .failed(error): throw error
            default: continue
            }
        }
        throw CancellationError()
    }

    public func stop() {
        listener.cancel()
        state.withLock { state in
            state.stalled.forEach { $0.cancel() }
            state.stalled = []
        }
    }

    /// Every request received so far, in order.
    public var requests: [ReceivedRequest] { state.withLock { $0.requests } }

    /// The entity tag the server sends for the file at `path`.
    public func entityTag(of path: String) -> String? {
        state.withLock { $0.files[path] }.map(Self.entityTag)
    }

    /// Queues faults for the next requests for `path`: one fault per request, in order.
    public func inject(_ faults: Fault..., on path: String) {
        state.withLock { $0.faults[path, default: []].append(contentsOf: faults) }
    }

    /// Replaces the file at `path`, which changes its entity tag.
    public func replace(_ path: String, with body: Data) {
        state.withLock { $0.files[path] = body }
    }

    /// A link to `path` under `base` that carries a fresh signature. Without a lifetime it stays good until
    /// `expireSignedLinks()`.
    public func signedURL(for path: String, under base: URL, lifetime: Duration? = nil) -> URL {
        let signature = UUID().uuidString
        state.withLock { $0.signatures[signature] = .some(lifetime.map { ContinuousClock.now + $0 }) }
        return base.appending(path: path).appending(queryItems: [URLQueryItem(name: "signature", value: signature)])
    }

    /// Makes every link handed out so far answer 403.
    public func expireSignedLinks() {
        state.withLock { $0.signatures = [:] }
    }

    private static func entityTag(_ body: Data) -> String {
        let digest = SHA256.hash(data: body).prefix(16).map { String(format: "%02x", $0) }.joined()
        return "\"\(digest)\""
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, error in
            guard let self, error == nil, let data else { return connection.cancel() }
            let buffer = buffer + data
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                return receive(on: connection, buffer: buffer)
            }
            answer(ReceivedRequest(head: String(decoding: buffer[..<end.lowerBound], as: UTF8.self)), on: connection)
        }
    }

    private func answer(_ request: ReceivedRequest, on connection: NWConnection) {
        let (response, fault) = state.withLock { state -> (HTTPResponse, Fault?) in
            let name = String(request.path.dropFirst())
            let file = state.files[name]
            var fault: Fault?
            if file != nil, state.faults[name]?.isEmpty == false { fault = state.faults[name]?.removeFirst() }
            let response = self.response(to: request, file: file, fault: fault, signatures: state.signatures)
            var answered = request
            answered.status = response.status
            state.requests.append(answered)
            return (response, fault)
        }
        switch fault {
        case let .drop(afterBytes):
            send(response.head + response.body.prefix(afterBytes), on: connection, thenClose: true)
        case let .stall(afterBytes):
            state.withLock { $0.stalled.append(connection) }
            send(response.head + response.body.prefix(afterBytes), on: connection, thenClose: false)
        default:
            send(response.head + response.body, on: connection, thenClose: true)
        }
    }

    private func response(
        to request: ReceivedRequest,
        file: Data?,
        fault: Fault?,
        signatures: [String: ContinuousClock.Instant?]
    ) -> HTTPResponse {
        guard var body = file else { return HTTPResponse(status: 404, headers: ["Content-Length": "0"]) }
        if case let .status(code) = fault { return HTTPResponse(status: code, headers: ["Content-Length": "0"]) }
        if requiresSignature, !isValid(request.signature, among: signatures) {
            return HTTPResponse(status: 403, headers: ["Content-Length": "0"])
        }
        let entityTag = Self.entityTag(body)
        var response = HTTPResponse(headers: ["ETag": entityTag, "Accept-Ranges": "bytes"])
        let isSameVersion = request.ifRange == nil || request.ifRange == entityTag || fault == .ignoreIfRange
        if isSameVersion, let start = request.rangeStart {
            guard start < body.count else {
                return HTTPResponse(status: 416, headers: [
                    "Content-Length": "0", "Content-Range": "bytes */\(body.count)",
                ])
            }
            response.status = 206
            response.headers["Content-Range"] = "bytes \(start)-\(body.count - 1)/\(body.count)"
            body = body.dropFirst(start)
        }
        switch fault {
        case .corrupt: body[body.startIndex] ^= 0xFF
        case let .shorten(by): body = body.dropLast(by)
        case let .lengthen(by): body += Data(count: by)
        default: break
        }
        response.headers["Content-Length"] = String(body.count)
        response.body = body
        return response
    }

    private func isValid(_ signature: String?, among signatures: [String: ContinuousClock.Instant?]) -> Bool {
        guard let signature, let expiry = signatures[signature] else { return false }
        return expiry.map { ContinuousClock.now < $0 } ?? true
    }

    private func send(_ bytes: Data, on connection: NWConnection, thenClose: Bool) {
        connection.send(content: bytes, completion: .contentProcessed { _ in
            if thenClose { connection.cancel() }
        })
    }
}
