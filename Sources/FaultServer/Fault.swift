/// One misbehaviour, applied to one request for a file.
public enum Fault: Sendable, Equatable {
    /// Sends the headers and this many bytes of the body, then closes the connection.
    case drop(afterBytes: Int)
    /// Sends the headers and this many bytes of the body, then keeps the connection open and silent.
    case stall(afterBytes: Int)
    /// Flips the first byte of the body.
    case corrupt
    /// Sends a body shorter than the file, with a `Content-Length` that agrees with it.
    case shorten(by: Int)
    /// Sends a body longer than the file, with a `Content-Length` that agrees with it.
    case lengthen(by: Int)
    /// Answers with this status and an empty body.
    case status(Int)
    /// Honours `Range` even when `If-Range` names another version of the file.
    case ignoreIfRange
}
