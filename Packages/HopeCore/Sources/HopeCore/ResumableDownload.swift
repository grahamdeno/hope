import Foundation

/// How a big model file comes down (build 18): into a `.partial` file that is kept, picked up with
/// a Range request after a stall, a background stop or a relaunch, with real byte progress.
public enum ResumableDownload {
    /// No bytes for this long counts as stalled: the request is dropped and asked again from where it stopped.
    public static let stallAfter: TimeInterval = 45
    /// Tries per file before the error is shown (each one keeps what already came down).
    public static let attempts = 8

    /// The Range header for a partial file of `have` bytes (nil = from the start).
    public static func rangeHeader(have: Int64, size: Int64) -> String? {
        have > 0 && have < size ? "bytes=\(have)-" : nil
    }

    public enum Reply: Equatable, Sendable {
        /// Append from `have` (206).
        case append
        /// The server sent the whole file (200): start the partial over.
        case restart
        /// Nothing left to send (416 with a full partial).
        case complete
        case failed(Int)
    }

    public static func reply(status: Int, have: Int64, size: Int64) -> Reply {
        switch status {
        case 206: have > 0 ? .append : .restart
        case 200: .restart
        case 416: have == size ? .complete : .failed(status)
        default: .failed(status)
        }
    }

    /// A partial larger than the file is junk.
    public static func usable(have: Int64, size: Int64) -> Int64 { have > size ? 0 : max(0, have) }

    public static func isStalled(lastByteAt: Date, now: Date = Date()) -> Bool {
        now.timeIntervalSince(lastByteAt) > stallAfter
    }

    /// "Part 1 of 3 · 420 MB of 1.6 GB"
    public static func detail(part: Int, of parts: Int, written: Int64, size: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        let bytes = "\(f.string(fromByteCount: written)) of \(f.string(fromByteCount: size))"
        return parts > 1 ? "Part \(part) of \(parts) · \(bytes)" : bytes
    }
}
