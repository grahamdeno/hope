import Foundation
import HopeInflate

/// Photos packed in a zip, for Studio > Captioned photos. The zip is read on the phone.
/// Nothing here writes a file or uses a name from the archive as a path: the app saves each
/// photo under its own name in Application Support. Directories, `__MACOSX`, AppleDouble files,
/// and any path that climbs out with `..` are left out.
public enum ZipPhotoImport {
    /// The zip itself, not the photos after they are unpacked. One photo still stops at `ImageImport.maxBytes`.
    public static let maxArchiveBytes = 400 * 1024 * 1024
    /// How many photos one zip can add. The rest are counted and left in the zip.
    public static let maxPhotos = 2_000

    public enum Problem: Error, Equatable {
        case notAZip
        case damaged
        case tooBig
    }

    public struct Listing {
        public var photos: [Item]
        /// Image files whose unpacked size is over the per-photo cap. They are not imported.
        public var oversized: Int
        /// Image files after `maxPhotos`. They are not imported.
        public var truncated: Int
    }

    /// One image entry. `bytes` checks the kind and the checksum before returning it.
    public struct Item {
        public let name: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let dataOffset: Int
        let crc: UInt32
    }

    /// Image entries in archive order. A zip with no photos returns an empty list.
    /// `maxImageBytes` is the per-photo cap (the captions library's own cap). Tests pass a smaller one.
    public static func list(
        _ data: Data,
        maxBytes: Int = maxArchiveBytes,
        maxImageBytes: Int = ImageImport.maxBytes,
        maxPhotos: Int = ZipPhotoImport.maxPhotos
    ) throws -> Listing {
        if data.count > maxBytes { throw Problem.tooBig }
        let entries = try ZipDirectory.read(data, maxImageBytes: maxImageBytes)
        var photos: [Item] = []
        var oversized = 0
        var truncated = 0
        for entry in entries {
            switch entry.kind {
            case .photo:
                if photos.count < max(0, maxPhotos) {
                    photos.append(Item(
                        name: entry.name,
                        method: entry.method,
                        compressedSize: entry.compressedSize,
                        uncompressedSize: entry.uncompressedSize,
                        dataOffset: entry.dataOffset,
                        crc: entry.crc
                    ))
                } else {
                    truncated += 1
                }
            case .oversized:
                oversized += 1
            case .skip:
                break
            }
        }
        return Listing(photos: photos, oversized: oversized, truncated: truncated)
    }

    /// The image bytes, or nil when the entry is damaged, the wrong kind, or not a photo.
    public static func bytes(_ item: Item, in data: Data) -> Data? {
        guard item.uncompressedSize > 0, item.uncompressedSize <= ImageImport.maxBytes else { return nil }
        guard item.compressedSize >= 0, item.dataOffset >= 0 else { return nil }
        let end = item.dataOffset + item.compressedSize
        guard end >= item.dataOffset, end <= data.count else { return nil }
        let payload = data.subdata(in: item.dataOffset..<end)
        let raw: Data
        switch item.method {
        case 0:
            guard payload.count == item.uncompressedSize else { return nil }
            raw = payload
        case 8:
            guard let inflated = InflateRaw.bytes(payload, size: item.uncompressedSize) else { return nil }
            raw = inflated
        default:
            return nil
        }
        guard CRC32.checksum(raw) == item.crc else { return nil }
        guard ImageImport.kind(raw) != nil else { return nil }
        return raw
    }
}

enum InflateRaw {
    static func bytes(_ data: Data, size: Int) -> Data? {
        guard size > 0, size <= Int32.max, data.count <= Int32.max else { return nil }
        var output = Data(count: size)
        let written: Int32 = data.withUnsafeBytes { src in
            guard let srcPtr = src.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return output.withUnsafeMutableBytes { dst in
                guard let dstPtr = dst.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                return hope_inflate_raw(srcPtr, Int32(data.count), dstPtr, Int32(size))
            }
        }
        guard written == Int32(size) else { return nil }
        return output
    }
}

enum CRC32 {
    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) == 1 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
        }
        return value
    }
}

enum ZipDirectory {
    enum Kind { case photo, oversized, skip }

    struct Entry {
        var name: String
        var method: UInt16
        var compressedSize: Int
        var uncompressedSize: Int
        var dataOffset: Int
        var crc: UInt32
        var kind: Kind
    }

    /// Every safe file entry (any extension), each up to `maxEntryBytes`, for books (EPUB) rather than photos.
    /// Same rules as for photos: no `..`, absolute paths, directories, `__MACOSX` or AppleDouble files.
    static func files(_ data: Data, maxEntryBytes: Int) throws -> [Entry] {
        try read(data, maxImageBytes: maxEntryBytes).compactMap { entry in
            guard isSafeFile(entry.name, external: 0) else { return nil }
            guard entry.uncompressedSize > 0, entry.uncompressedSize <= maxEntryBytes else { return nil }
            return entry
        }
    }

    /// One entry's bytes, checked against its checksum.
    static func bytes(_ entry: Entry, in data: Data) -> Data? {
        let end = entry.dataOffset + entry.compressedSize
        guard entry.compressedSize >= 0, entry.dataOffset >= 0, end >= entry.dataOffset, end <= data.count else { return nil }
        let payload = data.subdata(in: entry.dataOffset..<end)
        let raw: Data
        switch entry.method {
        case 0:
            guard payload.count == entry.uncompressedSize else { return nil }
            raw = payload
        case 8:
            guard let inflated = InflateRaw.bytes(payload, size: entry.uncompressedSize) else { return nil }
            raw = inflated
        default:
            return nil
        }
        return CRC32.checksum(raw) == entry.crc ? raw : nil
    }

    static func read(_ data: Data, maxImageBytes: Int) throws -> [Entry] {
        guard let eocd = findEOCD(data) else { throw ZipPhotoImport.Problem.notAZip }
        let count = Int(u16(data, eocd + 10))
        let cdSize = UInt64(u32(data, eocd + 12))
        let cdOffset = UInt64(u32(data, eocd + 16))
        // ZIP64 (a size or count of all 0xFF) is not read. A photo zip fits the ordinary directory.
        if count == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            throw ZipPhotoImport.Problem.damaged
        }
        guard cdOffset + cdSize <= UInt64(data.count), cdOffset <= UInt64(Int.max) else {
            throw ZipPhotoImport.Problem.damaged
        }
        var offset = Int(cdOffset)
        let end = offset + Int(cdSize)
        var entries: [Entry] = []
        for _ in 0..<count {
            guard offset + 46 <= end, offset + 46 <= data.count else { throw ZipPhotoImport.Problem.damaged }
            guard u32(data, offset) == 0x0201_4B50 else { throw ZipPhotoImport.Problem.damaged }
            let flags = u16(data, offset + 8)
            let method = u16(data, offset + 10)
            let crc = u32(data, offset + 16)
            let compressed = u32(data, offset + 20)
            let uncompressed = u32(data, offset + 24)
            let nameLen = Int(u16(data, offset + 28))
            let extraLen = Int(u16(data, offset + 30))
            let commentLen = Int(u16(data, offset + 32))
            let external = u32(data, offset + 38)
            let local = u32(data, offset + 42)
            let nameStart = offset + 46
            let next = nameStart + nameLen + extraLen + commentLen
            guard next <= end, next <= data.count else { throw ZipPhotoImport.Problem.damaged }
            let name = decodeName(data.subdata(in: nameStart..<(nameStart + nameLen)))
            offset = next
            let zip64 = compressed == 0xFFFF_FFFF || uncompressed == 0xFFFF_FFFF || local == 0xFFFF_FFFF
            let encrypted = flags & 1 != 0
            guard !zip64, !encrypted, method == 0 || method == 8,
                  let compressedSize = Int(exactly: compressed),
                  let uncompressedSize = Int(exactly: uncompressed),
                  let dataOffset = localDataOffset(data, local: local) else { continue }
            entries.append(Entry(
                name: name,
                method: method,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                dataOffset: dataOffset,
                crc: crc,
                kind: kind(name: name, external: external, uncompressed: uncompressedSize, maxImageBytes: maxImageBytes)
            ))
        }
        return entries
    }

    /// The end-of-directory record whose comment length lands on the end of the file.
    /// A copy of the signature inside a photo does not match, because the comment length would not.
    private static func findEOCD(_ data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let start = max(0, data.count - (22 + 65_535))
        var index = data.count - 22
        while index >= start {
            if u32(data, index) == 0x0605_4B50 {
                let comment = Int(u16(data, index + 20))
                if index + 22 + comment == data.count { return index }
            }
            if index == 0 { break }
            index -= 1
        }
        return nil
    }

    private static func localDataOffset(_ data: Data, local: UInt32) -> Int? {
        guard let offset = Int(exactly: local), offset >= 0, offset + 30 <= data.count else { return nil }
        guard u32(data, offset) == 0x0403_4B50 else { return nil }
        let nameLen = Int(u16(data, offset + 26))
        let extraLen = Int(u16(data, offset + 28))
        let start = offset + 30 + nameLen + extraLen
        guard start <= data.count else { return nil }
        return start
    }

    private static func kind(name: String, external: UInt32, uncompressed: Int, maxImageBytes: Int) -> Kind {
        guard isSafeFile(name, external: external) else { return .skip }
        guard imageExtension(name) else { return .skip }
        if uncompressed > maxImageBytes { return .oversized }
        guard uncompressed > 0 else { return .skip }
        return .photo
    }

    /// A relative file path. `..`, an absolute path, a directory, `__MACOSX` and `._` files are not photos.
    private static func isSafeFile(_ name: String, external: UInt32) -> Bool {
        if external & 0x10 != 0 { return false }
        let normalized = name.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasPrefix("/") || normalized.hasSuffix("/") { return false }
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty else { return false }
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return false }
        if parts.contains("__MACOSX") { return false }
        let file = parts[parts.count - 1]
        if file.hasPrefix("._") || file == ".DS_Store" { return false }
        return true
    }

    private static func imageExtension(_ name: String) -> Bool {
        let file = name.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? name
        guard let dot = file.lastIndex(of: "."), dot != file.startIndex else { return false }
        let ext = file[file.index(after: dot)...].lowercased()
        return ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp"].contains(ext)
    }

    private static func decodeName(_ data: Data) -> String {
        if let text = String(data: data, encoding: .utf8), !text.isEmpty { return text }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
