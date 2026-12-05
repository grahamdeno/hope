import XCTest
@testable import HopeCore

final class LibraryImportTests: XCTestCase {
    /// A stored (uncompressed) zip, enough for a tiny EPUB.
    private func zip(_ files: [(String, String)]) -> Data {
        var out = Data()
        var central = Data()
        func le16(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
        func le32(_ v: UInt32) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]) }
        for (name, text) in files {
            let body = Data(text.utf8)
            let nameData = Data(name.utf8)
            let crc = CRC32.checksum(body)
            let offset = UInt32(out.count)
            out += le32(0x0403_4B50) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0)
            out += le32(crc) + le32(UInt32(body.count)) + le32(UInt32(body.count)) + le16(nameData.count) + le16(0)
            out += nameData + body
            central += le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0)
            central += le32(crc) + le32(UInt32(body.count)) + le32(UInt32(body.count))
            central += le16(nameData.count) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset) + nameData
        }
        let cdOffset = UInt32(out.count)
        out += central
        out += le32(0x0605_4B50) + le16(0) + le16(0) + le16(files.count) + le16(files.count)
        out += le32(UInt32(central.count)) + le32(cdOffset) + le16(0)
        return out
    }

    private let filler = Array(repeating: "WORD_A WORD_B WORD_C WORD_D WORD_E.", count: 15).joined(separator: " ")

    func testEPUBChaptersInSpineOrder() throws {
        let data = zip([
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", #"<container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>"#),
            ("OEBPS/content.opf", """
            <package><metadata><dc:title>TITLE_A</dc:title><dc:creator>AUTHOR_A</dc:creator></metadata>
            <manifest><item id="c2" href="Text/two.xhtml" media-type="application/xhtml+xml"/>
            <item id="c1" href="Text/one.xhtml" media-type="application/xhtml+xml"/></manifest>
            <spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>
            """),
            ("OEBPS/Text/one.xhtml", "<html><head><title>x</title><style>p{}</style></head><body><h1>ONE</h1><p>FIRST &amp; &#8220;quoted&#8221;</p></body></html>"),
            ("OEBPS/Text/two.xhtml", "<html><body><p>SECOND<br/>line</p></body></html>"),
        ])
        let book = try LibraryImport.epub(data)
        XCTAssertEqual(book.title, "TITLE_A")
        XCTAssertEqual(book.author, "AUTHOR_A")
        XCTAssertEqual(book.text, "ONE\n\nFIRST & “quoted”\n\nSECOND\nline")
    }

    func testNotABook() {
        XCTAssertThrowsError(try LibraryImport.epub(Data("not a zip".utf8)))
        XCTAssertThrowsError(try LibraryImport.finish(title: "", author: "", text: "too short", fallbackTitle: "FILE_A")) {
            XCTAssertEqual($0 as? LibraryImport.Problem, .noText)
        }
    }

    func testAdultOnlyLeavesOutFlaggedParagraphAndRefusesMany() throws {
        let paragraphs = (0..<100).map { "PARA_\($0) " + filler }
        var text = paragraphs.joined(separator: "\n\n")
        text += "\n\nA teen and naked."
        let book = try LibraryImport.finish(title: "", author: "", text: text, fallbackTitle: "FILE_A")
        XCTAssertEqual(book.leftOut, 1)
        XCTAssertFalse(book.text.contains("teen"))
        XCTAssertEqual(book.title, "FILE_A")
        let bad = (paragraphs.prefix(10) + Array(repeating: "A teen and naked.", count: 5)).joined(separator: "\n\n")
        XCTAssertThrowsError(try LibraryImport.finish(title: "", author: "", text: bad, fallbackTitle: "FILE_A")) {
            XCTAssertEqual($0 as? LibraryImport.Problem, .refused)
        }
    }

    func testAdultTextIsKept() throws {
        let text = (0..<20).map { _ in "She kissed him and they undressed. " + filler }.joined(separator: "\n\n")
        let book = try LibraryImport.finish(title: "TITLE_A", author: "AUTHOR_A", text: text, fallbackTitle: "FILE_A")
        XCTAssertEqual(book.leftOut, 0)
    }

    func testGutenbergStrip() {
        let raw = "Licence text\n*** START OF THE PROJECT GUTENBERG EBOOK TITLE_A ***\nLine one\nwrapped here.\n\nNext para.\n*** END OF THE PROJECT GUTENBERG EBOOK TITLE_A ***\nmore licence"
        XCTAssertEqual(LibraryImport.stripGutenberg(raw).trimmingCharacters(in: .whitespacesAndNewlines), "Line one wrapped here.\n\nNext para.")
    }

    func testGutendexTextURLOnlyFromGutenberg() throws {
        let json = """
        {"results": [
          {"id": 1, "title": "TITLE_A", "authors": [{"name": "AUTHOR_A"}],
           "formats": {"text/plain; charset=us-ascii": "http://www.gutenberg.org/files/1/1.txt", "text/plain; charset=utf-8": "https://www.gutenberg.org/ebooks/1.txt.utf-8"}},
          {"id": 2, "title": "TITLE_B", "formats": {"text/plain": "https://example.com/2.txt"}}
        ]}
        """
        let page = try JSONDecoder().decode(LibraryImport.GutendexPage.self, from: Data(json.utf8))
        XCTAssertEqual(page.results?[0].textURL?.absoluteString, "https://www.gutenberg.org/ebooks/1.txt.utf-8")
        XCTAssertEqual(page.results?[0].author, "AUTHOR_A")
        XCTAssertNil(page.results?[1].textURL)
    }

    func testPassageAndAlongLine() {
        let paragraphs = ["P_ONE " + filler, "P_TWO short.", "P_THREE short."]
        let passage = LibraryImport.passage(paragraphs: paragraphs, upTo: 2, words: 10)
        XCTAssertTrue(passage.hasSuffix("P_THREE short."))
        XCTAssertLessThanOrEqual(passage.split(separator: " ").count, 10)
        XCTAssertEqual(LibraryImport.alongLine(title: "TITLE_A", author: "", passage: ""), "He's reading TITLE_A in Hope and wants to talk about it.")
    }

    func testSteeringGoesFirst() {
        XCTAssertEqual(EroticLiterature.steered(" REQUEST_A ", tone: .tender, heat: .any, voice: .first),
                       "Tone: tender. Told in the first person. REQUEST_A")
        XCTAssertEqual(EroticLiterature.steered("REQUEST_A", tone: .any, heat: .any, voice: .any), "REQUEST_A")
    }
}
