import XCTest
@testable import PrintNoteNotes

final class TimetableCalendarBuilderTests: XCTestCase {
    private func ev(_ title: String, _ h: Int, _ m: Int, minutes: Int = 50) -> ClassCalendarEvent {
        ClassCalendarEvent(title: title, start: h * 60 + m, end: h * 60 + m + minutes)
    }

    func testBuildsBellsAndSubjectsFromClassEvents() {
        let monday = [ev("総数", 8, 50), ev("古探", 9, 50), ev("GE GR📝Vintage助動詞(第3章)", 11, 50),
                      ev("【秘書】吹奏楽部 練習", 13, 30, minutes: 180)]
        let tuesday = [ev("総数", 8, 50), ev("古探", 9, 50), ev("論国", 10, 50)]
        let table = TimetableCalendarBuilder.build(days: [0: monday, 1: tuesday])
        XCTAssertNotNil(table)
        XCTAssertEqual(table?.bells.map(\.start), [8 * 60 + 50, 9 * 60 + 50, 10 * 60 + 50, 11 * 60 + 50])
        XCTAssertEqual(table?.subject(day: 0, period: 3), "GE GR")
        XCTAssertEqual(table?.subject(day: 0, period: 2), "")
        XCTAssertEqual(table?.subject(day: 1, period: 2), "論国")
    }

    func testIgnoresDaysWithoutClasses() {
        XCTAssertNil(TimetableCalendarBuilder.build(days: [0: [ev("三者懇談", 14, 30, minutes: 15)]]))
    }

    func testSubjectNameStripsNotes() {
        XCTAssertEqual(TimetableCalendarBuilder.subjectName("3限 数学Ⅱ（教室A）"), "数学Ⅱ")
        XCTAssertEqual(TimetableCalendarBuilder.subjectName("英CⅡ GR"), "英CⅡ GR")
    }
}
