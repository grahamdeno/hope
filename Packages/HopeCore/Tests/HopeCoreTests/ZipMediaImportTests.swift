import XCTest
@testable import HopeCore

/// Found > Import a zip: the clips from the pod come back as zips of many videos.
final class ZipMediaImportTests: XCTestCase {
    /// A stored (uncompressed) zip, enough for a tiny EPUB. Built field by field (one long `+` chain is
    /// too slow for the type checker).
    private func zip(_ files: [(String, String)]) -> Data {
        var out = Data()
        var central = Data()
        func le16(_ v: Int, _ d: inout Data) {
            d.append(UInt8(v & 0xFF))
            d.append(UInt8((v >> 8) & 0xFF))
        }
        func le32(_ v: UInt32, _ d: inout Data) {
            for shift in [0, 8, 16, 24] { d.append(UInt8((v >> UInt32(shift)) & 0xFF)) }
        }
        for (name, text) in files {
            let body = Data(text.utf8)
            let nameData = Data(name.utf8)
            let crc = CRC32.checksum(body)
            let size = UInt32(body.count)
            let offset = UInt32(out.count)
            le32(0x0403_4B50, &out)
            for value in [20, 0, 0, 0, 0] { le16(value, &out) }
            le32(crc, &out); le32(size, &out); le32(size, &out)
            le16(nameData.count, &out); le16(0, &out)
            out.append(nameData)
            out.append(body)
            le32(0x0201_4B50, &central)
            for value in [20, 20, 0, 0, 0, 0] { le16(value, &central) }
            le32(crc, &central); le32(size, &central); le32(size, &central)
            for value in [nameData.count, 0, 0, 0, 0] { le16(value, &central) }
            le32(0, &central); le32(offset, &central)
            central.append(nameData)
        }
        let cdOffset = UInt32(out.count)
        let cdSize = UInt32(central.count)
        out.append(central)
        le32(0x0605_4B50, &out)
        for value in [0, 0, files.count, files.count] { le16(value, &out) }
        le32(cdSize, &out); le32(cdOffset, &out); le16(0, &out)
        return out
    }

    func testListsOnlyMediaInOrderAndReadsTheBytes() throws {
        let data = zip([("older/E01.mp4", "VIDEO_A"), ("notes.txt", "TEXT_A"), ("__MACOSX/._E01.mp4", "X"),
                        ("wren/12.GIF", "GIF_A"), ("../escape.mp4", "BAD"), (".hidden.mp4", "H"), ("C01.png", "PNG_A")])
        let entries = try ZipMediaImport.list(data)
        XCTAssertEqual(entries.map(\.name), ["older/E01.mp4", "wren/12.GIF", "C01.png"])
        XCTAssertEqual(ZipMediaImport.bytes(entries[0], in: data), Data("VIDEO_A".utf8))
        XCTAssertEqual(ZipMediaImport.fileExtension(entries[1]), "gif")
    }

    func testOverTheCapIsLeftOut() throws {
        let data = zip([("big.mp4", String(repeating: "A", count: 64)), ("small.mp4", "A")])
        XCTAssertEqual(try ZipMediaImport.list(data, maxEntryBytes: 10).map(\.name), ["small.mp4"])
    }

    func testNotAZipThrows() {
        XCTAssertThrowsError(try ZipMediaImport.list(Data("not a zip".utf8)))
    }
}
