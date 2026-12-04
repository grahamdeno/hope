import Foundation

/// One key per piece of media, so the same link pasted twice (or shared from another app with
/// different tracking bits) is saved only once. Posts on Reddit, X and RedGIFs key on their id,
/// whatever host, path form or size was used; anything else keys on a cleaned-up link: lowercased
/// host without www./m., no fragment, no tracking parameters, no trailing slash.
public enum FoundLinkKey {
    /// Query parameters that only track where a link was shared from.
    static let tracking: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "igshid", "igsh", "si", "s", "t", "ref", "ref_src", "ref_url",
        "share_id", "context", "rdt", "utm_name", "feature", "mibextid", "_branch_match_id", "_branch_referrer",
    ]

    public static func key(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), var host = parts.host?.lowercased() else {
            return url.absoluteString
        }
        for prefix in ["www.", "m.", "mobile.", "old.", "new.", "i.", "np."] where host.hasPrefix(prefix) {
            host.removeFirst(prefix.count)
            break
        }
        let path = parts.path
        let segments = path.split(separator: "/").map(String.init)

        // Reddit: /r/<sub>/comments/<id>/..., /comments/<id>, redd.it/<id>.
        if host == "reddit.com" || host.hasSuffix(".reddit.com") {
            if let at = segments.firstIndex(of: "comments"), at + 1 < segments.count {
                return "reddit:" + segments[at + 1].lowercased()
            }
        }
        if host == "redd.it", let id = segments.first, !id.isEmpty {
            return "reddit:" + id.lowercased()
        }
        // X / Twitter: /<user>/status/<id>/...
        if ["x.com", "twitter.com", "fxtwitter.com", "vxtwitter.com", "fixupx.com"].contains(host),
           let at = segments.firstIndex(of: "status"), at + 1 < segments.count {
            return "x:" + segments[at + 1]
        }
        // RedGIFs: /watch/<id>, /ifr/<id>, or a media file named after the id (any size suffix).
        if host == "redgifs.com" || host.hasSuffix(".redgifs.com") {
            if let at = segments.firstIndex(where: { $0 == "watch" || $0 == "ifr" }), at + 1 < segments.count {
                return "redgifs:" + segments[at + 1].lowercased()
            }
            if let file = segments.last {
                var id = (file as NSString).deletingPathExtension.lowercased()
                for suffix in ["-mobile", "-large", "-small", "-silent", "-poster", "-sd", "-hd"] where id.hasSuffix(suffix) {
                    id.removeLast(suffix.count)
                }
                if !id.isEmpty { return "redgifs:" + id }
            }
        }

        parts.scheme = "https"
        parts.host = host
        parts.fragment = nil
        parts.port = nil
        let kept = (parts.queryItems ?? []).filter { item in
            let name = item.name.lowercased()
            return !name.hasPrefix("utm_") && !tracking.contains(name)
        }.sorted { $0.name < $1.name }
        parts.queryItems = kept.isEmpty ? nil : kept
        var clean = path
        while clean.count > 1 && clean.hasSuffix("/") { clean.removeLast() }
        if clean == "/" { clean = "" }
        parts.path = clean
        return parts.string ?? url.absoluteString
    }

    public static func key(_ text: String) -> String? {
        URL(string: text).map { key($0) }
    }
}

extension FoundLinkKey {
    /// One saved item, for the duplicate cleanup.
    public struct Record: Equatable, Sendable {
        public var id: UUID
        public var source: String?
        public var savedAt: Date
        public init(id: UUID, source: String?, savedAt: Date) {
            self.id = id
            self.source = source
            self.savedAt = savedAt
        }
    }

    /// Items saved together from one link (a Reddit gallery gives several) land within this many
    /// seconds of each other; they are one save, not duplicates.
    public static let batchSeconds: TimeInterval = 2

    /// The items to remove because an older save of the same link exists, each with the item it
    /// duplicates (the one at the same place in the oldest save, or its last one). The oldest save of
    /// every link is always kept; items without a link are never touched.
    public static func duplicates(_ records: [Record]) -> [(remove: UUID, keep: UUID)] {
        var groups: [String: [Record]] = [:]
        for record in records {
            guard let source = record.source, let key = key(source) else { continue }
            groups[key, default: []].append(record)
        }
        var result: [(remove: UUID, keep: UUID)] = []
        for (_, group) in groups {
            let sorted = group.sorted { $0.savedAt < $1.savedAt }
            var batches: [[Record]] = []
            for record in sorted {
                if let start = batches.last?.first, record.savedAt.timeIntervalSince(start.savedAt) <= batchSeconds {
                    batches[batches.count - 1].append(record)
                } else {
                    batches.append([record])
                }
            }
            guard let kept = batches.first, batches.count > 1 else { continue }
            for batch in batches.dropFirst() {
                for (index, record) in batch.enumerated() {
                    result.append((record.id, kept[min(index, kept.count - 1)].id))
                }
            }
        }
        return result
    }
}
