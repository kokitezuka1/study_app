import XCTest
@testable import PrintNoteNotes

/// 長文の印の画面の側（場所と語の対応・一覧）。長文の画面（PassagePaperView）が要る。
@MainActor
final class ReadingMarkingTests: XCTestCase {
    private let body = String(repeating: "The generals took care to prevent a repeat of it. ", count: 12) + "\n\nIt didn’t last."

    private func makePaper() -> PassagePaperView {
        let paper = PassagePaperView(title: "The Night", body: body, inkKey: "mark-test", store: nil, phone: false)
        paper.frame = CGRect(x: 0, y: 0, width: 560, height: 1400)
        paper.layoutIfNeeded()
        return paper
    }

    /// どの語も、画面の四角の真ん中・すぐ上・すぐ下をさわれば、その語になる。
    func testTouchingAWordFindsThatWord() throws {
        let paper = makePaper()
        let ns = body as NSString
        XCTAssertGreaterThan(paper.lineStep, 0)
        for word in ["prevent", "didn’t", "last"] {
            let range = ns.range(of: word, options: .backwards)
            let rect = try XCTUnwrap(paper.lineRects(of: range).first)
            XCTAssertGreaterThan(rect.width, 5)
            XCTAssertLessThan(rect.height, paper.lineStep, "行の間の空きは塗らない")
            for y in [rect.midY, rect.minY - 3, rect.maxY + 3] {
                let index = try XCTUnwrap(paper.bodyIndex(at: CGPoint(x: rect.midX, y: y)), word)
                XCTAssertEqual(ReadingMarkText.word(at: index, in: body).map(ns.substring(with:)), word)
            }
        }
        XCTAssertNil(paper.bodyIndex(at: CGPoint(x: 5, y: 1390), near: true), "余白のタップでは付けない")
    }

    /// 行をまたぐ印は、行ごとに塗る。
    func testMarkAcrossLinesHasOneRectPerLine() {
        let paper = makePaper()
        let rects = paper.lineRects(of: NSRange(location: 0, length: 150))
        XCTAssertGreaterThan(rects.count, 1)
        XCTAssertEqual(rects.map(\.minY), rects.map(\.minY).sorted())
    }

    func testListAppearsWithTheFirstMark() {
        let service = AssignmentService(store: InMemoryAgendaKVStore())
        let book = ReadingMarkBook(sync: ReadingMarkSync(service: service), assignmentID: "a1")
        let host = UIViewController(), scroll = UIScrollView()
        let marking = ReadingMarking(book: book, host: host, scroll: scroll)
        let paper = makePaper()
        let list = marking.attach(to: paper, no: "(1) 長文", body: body)
        XCTAssertTrue(list.isHidden)
        marking.setActive(true, finger: false)
        XCTAssertFalse(paper.canvas.isUserInteractionEnabled, "印を付けている間は、線を書かない")
        book.add(no: "(1) 長文", range: (body as NSString).range(of: "took care to"), body: body)
        NotificationCenter.default.post(name: .agendaDataChanged, object: nil)
        XCTAssertFalse(list.isHidden)
        marking.setActive(false, finger: false)
        XCTAssertTrue(paper.canvas.isUserInteractionEnabled)
    }
}
