import Foundation

/// The one queue for links and files he adds (Found links, shared files, and stories or comics for her library).
/// It is saved on the phone, so a job iOS stops when he leaves Hope (or Hope closing) runs again when he's back,
/// from the start, and nothing is saved half done. Only addresses and file names are kept here.
public enum LinkQueue {
    public struct Record: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case found, file, library }
        public var id: UUID
        public var kind: Kind
        /// The link (Found or library).
        public var link: String?
        /// A shared file, by name inside the app's own temporary folder.
        public var file: String?
        /// The page Safari handed over for a library link, by name inside the same folder.
        public var page: String?
        /// How many times it was stopped before finishing.
        public var tries: Int

        public init(id: UUID = UUID(), kind: Kind, link: String? = nil, file: String? = nil, page: String? = nil, tries: Int = 0) {
            self.id = id
            self.kind = kind
            self.link = link
            self.file = file
            self.page = page
            self.tries = tries
        }
    }

    /// A job stopped this many times is given up (with a note), so a link that never finishes can't come back forever.
    public static let maxTries = 6

    public static func decode(_ data: Data?) -> [Record] {
        guard let data, let records = try? JSONDecoder().decode([Record].self, from: data) else { return [] }
        // A file name is only ever a plain name inside the temporary folder.
        return records.filter { record in
            [record.file, record.page].compactMap { $0 }.allSatisfy { !$0.isEmpty && !$0.contains("/") && !$0.hasPrefix(".") }
        }
    }

    public static func encode(_ records: [Record]) -> Data? {
        try? JSONEncoder().encode(records)
    }

    // MARK: Whether a failed request is worth trying again

    public enum Fetch: Equatable, Sendable {
        case ok
        /// Lost connection, timeout, the site busy: try again (and when he's back, if he left).
        case transient
        /// Not there, refused, or not what was asked for: trying again won't help.
        case gone
    }

    public static func classify(status: Int) -> Fetch {
        switch status {
        case 200..<300: .ok
        case 408, 425, 429, 500..<600: .transient
        default: .gone
        }
    }

    static let transientCodes: Set<URLError.Code> = [
        .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed,
        .notConnectedToInternet, .cancelled, .internationalRoamingOff, .callIsActive, .dataNotAllowed,
        .backgroundSessionWasDisconnected, .secureConnectionFailed, .resourceUnavailable,
    ]

    public static func isTransient(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let url = error as? URLError { return transientCodes.contains(url.code) }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { return transientCodes.contains(URLError.Code(rawValue: ns.code)) }
        return false
    }

    /// Waits before try `attempt` (1, 2 …) of a request that failed for a passing reason.
    public static func retryDelay(attempt: Int) -> Double {
        [2.0, 5.0, 10.0][min(max(attempt - 1, 0), 2)]
    }

    /// Requests made for one page or picture before the job is counted as stopped.
    public static let attempts = 3
}
