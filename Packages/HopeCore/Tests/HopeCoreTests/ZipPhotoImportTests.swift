import XCTest
@testable import HopeCore

/// A zip of photos for the captions gallery. No picture files: the bytes are built here.
final class ZipPhotoImportTests: XCTestCase {
    func testChecksumMatchesTheKnownValue() {
        XCTAssertEqual(CRC32.checksum(Data("123456789".utf8)), 0xCBF4_3926)
    }

    func testAStoredPhotoComesOutWhole() throws {
        let photo = jpeg("PHOTO_A")
        let zip = ZipBuilder.build([.stored("album/photo.jpg", photo)])
        let listing = try ZipPhotoImport.list(zip)
        XCTAssertEqual(listing.photos.map(\.name), ["album/photo.jpg"])
        XCTAssertEqual(listing.oversized, 0)
        XCTAssertEqual(ZipPhotoImport.bytes(listing.photos[0], in: zip), photo)
    }

    func testElevenPhotosAreAllListed() throws {
        let photo = jpeg("PHOTO_B")
        let members = (1...11).map { ZipBuilder.Member.stored("p\($0).jpeg", photo) }
        let listing = try ZipPhotoImport.list(ZipBuilder.build(members))
        XCTAssertEqual(listing.photos.count, 11)
        XCTAssertEqual(listing.truncated, 0)
        XCTAssertEqual(listing.photos.map(\.name), (1...11).map { "p\($0).jpeg" })
    }

    func testPhotosPastTheCapAreCountedAndNotListed() throws {
        let photo = jpeg("PHOTO_CAP")
        let members = (1...5).map { ZipBuilder.Member.stored("p\($0).jpg", photo) }
        let listing = try ZipPhotoImport.list(ZipBuilder.build(members), maxPhotos: 3)
        XCTAssertEqual(listing.photos.map(\.name), ["p1.jpg", "p2.jpg", "p3.jpg"])
        XCTAssertEqual(listing.truncated, 2)
    }

    func testDeflateAndPngComeOutWhole() throws {
        let jpegPhoto = Data([0xFF, 0xD8, 0xFF, 0xD9]) + Data("PADJPEG!!".utf8)
        let jpegDeflate = Data([0xFB, 0x7F, 0xE3, 0xFF, 0xCD, 0x00, 0x47, 0x17, 0xAF, 0x00, 0x57, 0x77, 0x45, 0x45, 0x00])
        XCTAssertEqual(CRC32.checksum(jpegPhoto), 2_030_943_302)

        let pngPhoto = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("NOTAREALPNG!!".utf8)
        let pngDeflate = Data([
            0xEB, 0x0C, 0xF0, 0x73, 0xE7, 0xE5, 0x92, 0xE2, 0xF2, 0xF3, 0x0F, 0x71, 0x0C, 0x72, 0x75, 0xF4,
            0x01, 0x72, 0x15, 0x15, 0x01,
        ])
        XCTAssertEqual(CRC32.checksum(pngPhoto), 1_684_496_521)

        let zip = ZipBuilder.build([
            .deflated("one.jpg", stored: jpegPhoto, payload: jpegDeflate),
            .deflated("two.png", stored: pngPhoto, payload: pngDeflate),
            .stored("notes.txt", Data("hello".utf8)),
        ])
        let listing = try ZipPhotoImport.list(zip)
        XCTAssertEqual(listing.photos.map(\.name), ["one.jpg", "two.png"])
        XCTAssertEqual(ZipPhotoImport.bytes(listing.photos[0], in: zip), jpegPhoto)
        XCTAssertEqual(ZipPhotoImport.bytes(listing.photos[1], in: zip), pngPhoto)
    }

    func testJunkPathsAndASignatureInsideAFileAreLeftOut() throws {
        let photo = jpeg("PHOTO_C")
        let decoy = Data([0x50, 0x4B, 0x05, 0x06]) + Data(repeating: 0, count: 20)
        let zip = ZipBuilder.build([
            .stored("keep/me.gif", Data("GIF89aXXXXYYYY".utf8)),
            .stored("__MACOSX/._me.jpg", photo),
            .stored("._hidden.jpg", photo),
            .stored(".DS_Store", photo),
            .stored("../out.jpg", photo),
            .stored("/etc/photo.jpg", photo),
            .stored("dir/", photo),
            .stored("notes.txt", decoy),
            .stored("photo.jpg", photo, flags: 1),
        ], comment: Data("note".utf8))
        let listing = try ZipPhotoImport.list(zip)
        XCTAssertEqual(listing.photos.map(\.name), ["keep/me.gif"])
        XCTAssertEqual(ImageImport.kind(ZipPhotoImport.bytes(listing.photos[0], in: zip) ?? Data()), .gif)
    }

    func testABadChecksumOrTheWrongKindIsDropped() throws {
        let photo = jpeg("PHOTO_D")
        var broken = ZipBuilder.Member.stored("bad.jpg", photo)
        broken.crc = 1
        let html = Data("<html><body>!!".utf8)
        let zip = ZipBuilder.build([
            broken,
            .stored("page.jpg", html),
            .stored("ok.jpg", photo),
        ])
        let listing = try ZipPhotoImport.list(zip)
        XCTAssertEqual(listing.photos.map(\.name), ["bad.jpg", "page.jpg", "ok.jpg"])
        XCTAssertNil(ZipPhotoImport.bytes(listing.photos[0], in: zip))
        XCTAssertNil(ZipPhotoImport.bytes(listing.photos[1], in: zip))
        XCTAssertEqual(ZipPhotoImport.bytes(listing.photos[2], in: zip), photo)
    }

    func testAnOversizedImageIsCountedAndNotReturned() throws {
        let big = jpeg("PHOTO_E_BIG")
        let listing = try ZipPhotoImport.list(
            ZipBuilder.build([.stored("big.jpg", big), .stored("ok.jpg", jpeg("PHOTO_E"))]),
            maxImageBytes: big.count - 1
        )
        XCTAssertEqual(listing.oversized, 1)
        XCTAssertEqual(listing.photos.map(\.name), ["ok.jpg"])
    }

    func testAFilePastTheArchiveCapIsRefused() {
        let photo = jpeg("PHOTO_F")
        let zip = ZipBuilder.build([.stored("a.jpg", photo)])
        XCTAssertThrowsError(try ZipPhotoImport.list(zip, maxBytes: zip.count - 1)) { error in
            XCTAssertEqual(error as? ZipPhotoImport.Problem, .tooBig)
        }
    }

    func testEmptyAndNotAZip() throws {
        let empty = ZipBuilder.build([])
        let listing = try ZipPhotoImport.list(empty)
        XCTAssertTrue(listing.photos.isEmpty)
        XCTAssertThrowsError(try ZipPhotoImport.list(Data("not a zip".utf8))) { error in
            XCTAssertEqual(error as? ZipPhotoImport.Problem, .notAZip)
        }
        var cut = ZipBuilder.build([.stored("a.jpg", jpeg("PHOTO_G"))])
        cut.removeLast(10)
        XCTAssertThrowsError(try ZipPhotoImport.list(cut))
    }

    private func jpeg(_ token: String) -> Data {
        var data = Data([0xFF, 0xD8, 0xFF])
        data.append(Data(token.utf8))
        if data.count < 12 { data.append(Data(repeating: 0x21, count: 12 - data.count)) }
        return data
    }
}

/// A zip with stored or already-deflated members, built in the test so no zip tool is needed.
private enum ZipBuilder {
    struct Member {
        var name: String
        var stored: Data
        var payload: Data
        var method: UInt16
        var flags: UInt16 = 0
        var crc: UInt32?

        static func stored(_ name: String, _ data: Data, flags: UInt16 = 0) -> Member {
            Member(name: name, stored: data, payload: data, method: 0, flags: flags, crc: nil)
        }

        static func deflated(_ name: String, stored: Data, payload: Data) -> Member {
            Member(name: name, stored: stored, payload: payload, method: 8, flags: 0, crc: nil)
        }
    }

    static func build(_ members: [Member], comment: Data = Data()) -> Data {
        var local = Data()
        var central = Data()
        var offsets: [Int] = []
        for member in members {
            offsets.append(local.count)
            local.append(localHeader(member))
            local.append(Data(member.name.utf8))
            local.append(member.payload)
        }
        let directoryAt = local.count
        for (member, offset) in zip(members, offsets) {
            central.append(centralHeader(member, offset: offset))
            central.append(Data(member.name.utf8))
        }
        var end = Data()
        end.appendLE(UInt32(0x0605_4B50))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(members.count))
        end.appendLE(UInt16(members.count))
        end.appendLE(UInt32(central.count))
        end.appendLE(UInt32(directoryAt))
        end.appendLE(UInt16(comment.count))
        end.append(comment)
        return local + central + end
    }

    private static func localHeader(_ member: Member) -> Data {
        var header = Data()
        header.appendLE(UInt32(0x0403_4B50))
        header.appendLE(UInt16(20))
        header.appendLE(member.flags)
        header.appendLE(member.method)
        header.appendLE(UInt16(0))
        header.appendLE(UInt16(0))
        header.appendLE(member.crc ?? CRC32.checksum(member.stored))
        header.appendLE(UInt32(member.payload.count))
        header.appendLE(UInt32(member.stored.count))
        header.appendLE(UInt16(Data(member.name.utf8).count))
        header.appendLE(UInt16(0))
        return header
    }

    private static func centralHeader(_ member: Member, offset: Int) -> Data {
        let name = Data(member.name.utf8)
        var header = Data()
        header.appendLE(UInt32(0x0201_4B50))
        header.appendLE(UInt16(20))
        header.appendLE(UInt16(20))
        header.appendLE(member.flags)
        header.appendLE(member.method)
        header.appendLE(UInt16(0))
        header.appendLE(UInt16(0))
        header.appendLE(member.crc ?? CRC32.checksum(member.stored))
        header.appendLE(UInt32(member.payload.count))
        header.appendLE(UInt32(member.stored.count))
        header.appendLE(UInt16(name.count))
        header.appendLE(UInt16(0))
        header.appendLE(UInt16(0))
        header.appendLE(UInt16(0))
        header.appendLE(UInt16(0))
        header.appendLE(UInt32(0))
        header.appendLE(UInt32(offset))
        return header
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
