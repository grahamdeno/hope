import XCTest
@testable import HopeCore

final class LibraryImportTests: XCTestCase {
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

    func testImportKeepsTextAsIs() throws {
        let paragraphs = (0..<100).map { "PARA_\($0) " + filler }
        let text = (paragraphs + ["PARA_FLAGGED a teen and naked."]).joined(separator: "\n\n")
        let book = try LibraryImport.finish(title: "", author: "", text: text, fallbackTitle: "FILE_A")
        XCTAssertEqual(book.leftOut, 0)
        XCTAssertTrue(book.text.contains("PARA_FLAGGED"))
        XCTAssertEqual(book.title, "FILE_A")
    }

    func testAdultOnlyStillGuardsWhatHerAISees() throws {
        let paragraphs = ["P_ONE " + filler, "A teen and naked.", "P_THREE short."]
        XCTAssertFalse(LibraryImport.passage(paragraphs: paragraphs, upTo: 2).contains("teen"))
        XCTAssertFalse(LinkPage.excerpt(paragraphs).contains("teen"))
        let many = (0..<100).map { "PARA_\($0) " + filler } + ["A teen and naked."]
        let pasted = try LibraryImport.pasted(title: "T", text: many.joined(separator: "\n\n"))
        XCTAssertEqual(pasted.leftOut, 1)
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

    // MARK: Pasted stories

    func testPastedKeepsShortTextAndDefaultsTitle() throws {
        let book = try LibraryImport.pasted(title: "  ", text: "FACT_A goes here and stays put.")
        XCTAssertEqual(book.title, LibraryImport.pastedTitle)
        XCTAssertEqual(book.text, "FACT_A goes here and stays put.")
        XCTAssertEqual(book.leftOut, 0)
    }

    func testPastedLeavesOutNeverMentionNames() throws {
        ChildrenGuard.privateNames = ["NAME_A"]
        defer { ChildrenGuard.privateNames = [] }
        let book = try LibraryImport.pasted(title: "NAME_A title",
                                            text: "First FACT_A line stays here.\n\nThen NAME_A walks in today.\n\nLast FACT_A line stays too.")
        XCTAssertEqual(book.title, LibraryImport.pastedTitle)
        XCTAssertFalse(book.text.contains("NAME_A"))
        XCTAssertEqual(book.leftOut, 1)
        XCTAssertTrue(book.text.contains("Last FACT_A"))
    }

    func testPastedOnlyNamesIsRefusedAsEmpty() {
        ChildrenGuard.privateNames = ["NAME_A"]
        defer { ChildrenGuard.privateNames = [] }
        XCTAssertThrowsError(try LibraryImport.pasted(title: "", text: "NAME_A NAME_A NAME_A NAME_A NAME_A")) {
            XCTAssertEqual($0 as? LibraryImport.Problem, .noText)
        }
    }

    func testPastedTooShortIsNoText() {
        XCTAssertThrowsError(try LibraryImport.pasted(title: "T", text: "two words")) {
            XCTAssertEqual($0 as? LibraryImport.Problem, .noText)
        }
    }
}
