import Foundation
import XCTest
@testable import PrintNoteNotes

/// 授業に合わせたノート（Library/HomeLayout.swift の SubjectName・HomeClassClock・HomeClassBoost など、
/// Library/ClassTimetableStore.swift の NoteOpenLog）。
final class HomeClassNotesTests: XCTestCase {
    private func tokyo() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        return calendar
    }

    private func date(_ calendar: Calendar, day: Int, hour: Int, minute: Int) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)))
    }

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func doc(_ id: String, title: String = "", subject: String = "", group: String = "", updated: TimeInterval = 0) -> StudyDocument {
        StudyDocument(id: id, title: title.isEmpty ? "ノート\(id)" : title, subject: subject, group: group,
                      createdAt: t0, updatedAt: t0.addingTimeInterval(updated))
    }

    /// 1限 数学Ⅱ・2限 英コミュ・3限 世界史探究・4限 化学（昼休みの後）・5限 体育。
    private let day: [ClassPeriod] = [
        ClassPeriod(period: 1, subject: "数学Ⅱ", start: 8 * 60 + 40, end: 9 * 60 + 30),
        ClassPeriod(period: 2, subject: "英コミュ", start: 9 * 60 + 40, end: 10 * 60 + 30),
        ClassPeriod(period: 3, subject: "世界史探究", start: 10 * 60 + 40, end: 11 * 60 + 30),
        ClassPeriod(period: 4, subject: "化学", start: 13 * 60 + 15, end: 14 * 60 + 5),
        ClassPeriod(period: 5, subject: "体育", start: 14 * 60 + 15, end: 15 * 60 + 5),
    ]

    // MARK: 教科名のゆれ

    func testSubjectAliasesNormalize() {
        for name in ["数学Ⅱ", "数II", "数学2", "数学２", "数Ⅱ", "数学 Ⅱ", "数学II"] {
            XCTAssertEqual(SubjectName.canonical(name), "数学2", name)
        }
        XCTAssertEqual(SubjectName.canonical("英コミュ"), "英語コミュニケーション")
        XCTAssertEqual(SubjectName.canonical("英語コミュニケーションⅢ"), SubjectName.canonical("英コミュ3"))
        XCTAssertEqual(SubjectName.canonical("世界史探究"), "世界史")
        XCTAssertEqual(SubjectName.canonical("世探"), "世界史")
        XCTAssertEqual(SubjectName.canonical("世界史B"), "世界史")
        XCTAssertEqual(SubjectName.canonical("論理・表現Ⅱ"), "論理表現2")
        XCTAssertEqual(SubjectName.canonical("古文"), "古典")
        XCTAssertEqual(SubjectName.canonical("化基"), "化学基礎")
        XCTAssertEqual(SubjectName.canonical("【授業】数学B（演習）"), "数学b")
        // 表に無い教科はそろえただけの形。
        XCTAssertEqual(SubjectName.canonical("Music"), "music")
        XCTAssertEqual(SubjectName.canonical(""), "")
        XCTAssertTrue(SubjectName.isKnownSubject("数Ⅱ"))
        XCTAssertFalse(SubjectName.isKnownSubject("部活"))
    }

    func testSubjectMatchLevels() {
        func m(_ a: String, _ b: String) -> SubjectName.Match {
            SubjectName.match(SubjectName.canonical(a), SubjectName.canonical(b))
        }
        XCTAssertEqual(m("数II", "数学Ⅱ"), .exact)
        XCTAssertEqual(m("英コミュ", "英語コミュニケーション"), .exact)
        XCTAssertEqual(m("世界史", "世界史探究"), .exact)
        // 段の無い教科は、同じ教科の段の付いた授業に（弱く）合う。
        XCTAssertEqual(m("数学", "数学Ⅱ"), .family)
        XCTAssertEqual(m("英コミュ", "英語コミュニケーションⅢ"), .family)
        XCTAssertEqual(m("化学", "化学基礎"), .family)
        XCTAssertEqual(m("数学演習", "数学Ⅱ"), .family)
        // 段の違う授業は別。
        XCTAssertEqual(m("数学B", "数学Ⅱ"), .unrelated)
        XCTAssertEqual(m("英語", "数学"), .unrelated)
        XCTAssertEqual(m("", "数学"), .unrelated)
        XCTAssertEqual(SubjectName.family("music"), "music")
        XCTAssertTrue(SubjectName.titleMentions(SubjectName.normalize("数Ⅱ 微分のプリント"), subject: "数学2"))
        XCTAssertTrue(SubjectName.titleMentions(SubjectName.normalize("世探 第3回"), subject: "世界史"))
        XCTAssertFalse(SubjectName.titleMentions(SubjectName.normalize("英単語"), subject: "数学2"))
    }

    // MARK: 時刻

    func testCurrentClassDuringItsTime() {
        let focus = HomeClassClock.focus(periods: day, nowMinutes: 9 * 60, leadMinutes: 0)
        XCTAssertEqual(focus?.period.period, 1)
        XCTAssertEqual(focus?.isCurrent, true)
        XCTAssertEqual(focus?.label, "1限 数学Ⅱ の授業中")
        XCTAssertEqual(focus?.badge, "授業中")
        // 始まりちょうどは授業中、終わりちょうどは休み時間。
        XCTAssertEqual(HomeClassClock.focus(periods: day, nowMinutes: 9 * 60 + 40, leadMinutes: 0)?.period.period, 2)
        XCTAssertEqual(HomeClassClock.focus(periods: day, nowMinutes: 9 * 60 + 40, leadMinutes: 0)?.isCurrent, true)
    }

    func testBreakShowsTheNextClass() {
        // 1限と2限の間の休み時間。
        let short = HomeClassClock.focus(periods: day, nowMinutes: 9 * 60 + 32, leadMinutes: 0)
        XCTAssertEqual(short?.period.period, 2)
        XCTAssertEqual(short?.isCurrent, false)
        XCTAssertEqual(short?.label, "2限 英コミュ の前")
        XCTAssertEqual(short?.badge, "次の授業")
        // 昼休み（3限の後 11:31、4限は 13:15）: 「休み時間はいつも」なら次の授業。
        XCTAssertEqual(HomeClassClock.focus(periods: day, nowMinutes: 11 * 60 + 31, leadMinutes: 0)?.period.period, 4)
        // 15分前からの設定では、昼休みの始めは出さず、13:00 からは出す。
        XCTAssertNil(HomeClassClock.focus(periods: day, nowMinutes: 11 * 60 + 31, leadMinutes: 15))
        XCTAssertEqual(HomeClassClock.focus(periods: day, nowMinutes: 13 * 60, leadMinutes: 15)?.period.period, 4)
    }

    func testBeforeFirstClassAndAfterSchool() {
        // 1時間目の前: 「休み時間はいつも」は 60分前から。
        XCTAssertNil(HomeClassClock.focus(periods: day, nowMinutes: 7 * 60 + 30, leadMinutes: 0))
        XCTAssertEqual(HomeClassClock.focus(periods: day, nowMinutes: 7 * 60 + 45, leadMinutes: 0)?.period.period, 1)
        XCTAssertNil(HomeClassClock.focus(periods: day, nowMinutes: 7 * 60 + 45, leadMinutes: 30))
        XCTAssertEqual(HomeClassClock.focus(periods: day, nowMinutes: 8 * 60 + 15, leadMinutes: 30)?.period.period, 1)
        // 最後の授業の後・授業の無い日は合わせない。
        XCTAssertNil(HomeClassClock.focus(periods: day, nowMinutes: 15 * 60 + 5, leadMinutes: 0))
        XCTAssertNil(HomeClassClock.focus(periods: day, nowMinutes: 18 * 60, leadMinutes: 60))
        XCTAssertNil(HomeClassClock.focus(periods: [], nowMinutes: 9 * 60, leadMinutes: 0))
        // 教科の無いコマは授業ではない。
        let blank = [ClassPeriod(period: 1, subject: " ", start: 8 * 60 + 40, end: 9 * 60 + 30)]
        XCTAssertNil(HomeClassClock.focus(periods: blank, nowMinutes: 9 * 60, leadMinutes: 0))
    }

    // MARK: 時間割

    func testWeeklyTimetableDaysAndWeekend() throws {
        var table = WeeklyTimetable()
        XCTAssertTrue(table.isEmpty)
        XCTAssertEqual(table.days.count, 6)
        XCTAssertEqual(table.days[0].count, WeeklyTimetable.defaultBells.count)
        table.setSubject(" 数学Ⅱ ", day: 0, period: 0)
        table.setSubject("英コミュ", day: 0, period: 2)
        table.setSubject("無視", day: 9, period: 0)
        XCTAssertFalse(table.isEmpty)
        // 月曜（weekday 2）: 空きコマ（2限）は除く。
        let monday = table.periods(weekday: 2)
        XCTAssertEqual(monday.map(\.period), [1, 3])
        XCTAssertEqual(monday.first?.subject, "数学Ⅱ")
        XCTAssertEqual(monday.first?.timeText, "8:40〜9:30")
        // 日曜・時間割の無い曜日は授業なし。
        XCTAssertTrue(table.periods(weekday: 1).isEmpty)
        XCTAssertTrue(table.periods(weekday: 3).isEmpty)
        XCTAssertEqual(table.subjects, ["数学Ⅱ", "英コミュ"])

        // 保存の往復と、コマの数の変更。
        let data = try JSONEncoder().encode(table)
        var back = try JSONDecoder().decode(WeeklyTimetable.self, from: data)
        XCTAssertEqual(back, table)
        back.setPeriodCount(3)
        XCTAssertEqual(back.bells.count, 3)
        XCTAssertEqual(back.days[0], ["数学Ⅱ", "", "英コミュ"])
        back.setPeriodCount(4)
        XCTAssertEqual(back.bells[3], WeeklyTimetable.Bell(start: 11 * 60 + 40, end: 12 * 60 + 30))
        // 壊れた値は決めていない時の形に。
        let junk = try JSONDecoder().decode(WeeklyTimetable.self, from: Data(#"{"days": 3}"#.utf8))
        XCTAssertEqual(junk, WeeklyTimetable())
    }

    func testCalendarEventsBecomeTheDaysClasses() {
        let events = [
            ClassCalendarEvent(title: "英コミュ", start: 9 * 60 + 40, end: 10 * 60 + 30),
            ClassCalendarEvent(title: "【授業】3限 数学Ⅱ", start: 10 * 60 + 40, end: 11 * 60 + 30),
            ClassCalendarEvent(title: "部活", start: 16 * 60, end: 18 * 60),
            ClassCalendarEvent(title: "中間考査", start: 0, end: 24 * 60, isAllDay: true),
            ClassCalendarEvent(title: "ゼミ", start: 13 * 60 + 15, end: 14 * 60 + 5),
        ]
        // 「ゼミ」は表に無いが、時間割かノートの教科にあれば授業とみなす。
        let periods = ClassTimetableResolver.periods(fromCalendar: events, knownSubjects: ["ゼミ"], bells: WeeklyTimetable.defaultBells)
        XCTAssertEqual(periods.map(\.subject), ["英コミュ", "数学Ⅱ", "ゼミ"])
        XCTAssertEqual(periods.map(\.period), [2, 3, 5])
        // カレンダーに授業が無ければ1週の時間割。
        var table = WeeklyTimetable()
        table.setSubject("化学", day: 0, period: 0)
        let fallback = ClassTimetableResolver.periods(weekly: table, weekday: 2, calendarEvents: [events[2]], knownSubjects: [])
        XCTAssertEqual(fallback.map(\.subject), ["化学"])
        let fromCalendar = ClassTimetableResolver.periods(weekly: table, weekday: 2, calendarEvents: events, knownSubjects: [])
        XCTAssertEqual(fromCalendar.map(\.subject), ["英コミュ", "数学Ⅱ"])
    }

    // MARK: ノートの合わせ方

    func testNotesAreMatchedInOrderOfReliability() throws {
        let calendar = try tokyo()
        var table = WeeklyTimetable()
        table.setSubject("数学Ⅱ", day: 0, period: 0)
        table.setSubject("英コミュ", day: 0, period: 1)
        let documents = [
            doc("f", subject: "英語"),
            doc("e", title: "いろいろ"),
            doc("d", title: "数Ⅱ 微分のプリント"),
            doc("c", group: "3年/数II"),
            doc("b", subject: "数学"),
            doc("a", subject: "数学Ⅱ"),
        ]
        // e は月曜の1限（始まる10分前から）に2回開いた。2限に開いた分は数えない。
        let monday1 = try date(calendar, day: 14, hour: 8, minute: 35)
        let monday2 = try date(calendar, day: 21, hour: 9, minute: 0)
        let mondaySecond = try date(calendar, day: 14, hour: 10, minute: 0)
        let sunday = try date(calendar, day: 13, hour: 9, minute: 0)
        let events = [
            NoteOpenEvent(noteID: "e", at: monday1),
            NoteOpenEvent(noteID: "e", at: monday2),
            NoteOpenEvent(noteID: "f", at: mondaySecond),
            NoteOpenEvent(noteID: "f", at: sunday),
        ]
        let history = HomeClassBoost.historyCounts(events: events, timetable: table, calendar: calendar)
        XCTAssertEqual(history["数学2"], ["e": 2])
        XCTAssertEqual(history["英語コミュニケーション"], ["f": 1])

        let all = HomeClassBoost.noteIDs(for: "数II", documents: documents, mapping: ClassNoteMapping(),
                                         history: history, openedAt: [:], limit: 10)
        XCTAssertEqual(all, ["a", "b", "c", "d", "e"])
        // 出すのは4冊まで。
        XCTAssertEqual(HomeClassBoost.noteIDs(for: "数学Ⅱ", documents: documents, mapping: ClassNoteMapping(),
                                              history: history, openedAt: [:]), ["a", "b", "c", "d"])
        // 開いた記録が1回だけでは合わせない。
        XCTAssertNil(HomeClassBoost.signal(note: doc("x"), subject: "数学2", opens: 1))
        XCTAssertEqual(HomeClassBoost.signal(note: doc("x"), subject: "数学2", opens: 2), .history)
    }

    func testSameSignalPrefersClassOpensThenRecentlyOpened() {
        let documents = [doc("a", subject: "化学", updated: 100), doc("b", subject: "化学", updated: 50), doc("c", subject: "化学")]
        let opened = ["c": t0.addingTimeInterval(500)]
        let ids = HomeClassBoost.noteIDs(for: "化学", documents: documents, mapping: ClassNoteMapping(),
                                         history: ["化学": ["b": 3]], openedAt: opened)
        XCTAssertEqual(ids, ["b", "c", "a"])
    }

    func testUserMappingOverridesAutomaticMatching() {
        let documents = [
            doc("a", subject: "数学Ⅱ"),
            doc("p", group: "数学/問題集"),
            doc("q", group: "数学/問題集/青チャート"),
            doc("r", group: "数学"),
            doc("z", title: "授業プリント"),
        ]
        var mapping = ClassNoteMapping()
        mapping.set(ClassNoteMapping.Entry(noteIDs: ["z"], folders: ["数学/問題集"]), for: "数学Ⅱ")
        // 書き方が違っても同じ教科として引ける。
        XCTAssertNotNil(mapping.entry(for: "数II"))
        let ids = HomeClassBoost.noteIDs(for: "数学2", documents: documents, mapping: mapping, history: [:], openedAt: [:], limit: 10)
        XCTAssertEqual(Set(ids), ["p", "q", "z"])
        // 空にすると自動に戻る。
        mapping.set(ClassNoteMapping.Entry(), for: "数学Ⅱ")
        XCTAssertTrue(mapping.entries.isEmpty)
        XCTAssertEqual(HomeClassBoost.noteIDs(for: "数学2", documents: documents, mapping: mapping, history: [:], openedAt: [:]).first, "a")
    }

    // MARK: ホームに出す

    func testPickAndRecentBoost() {
        let documents = [doc("a", subject: "英コミュ"), doc("b", updated: 10), doc("c", updated: 20)]
        // 休み時間（9:32）: 次の2限 英コミュのノート。
        let pick = HomeClassPick.make(periods: day, nowMinutes: 9 * 60 + 32, leadMinutes: 0, documents: documents,
                                      mapping: ClassNoteMapping(), history: [:], openedAt: [:])
        XCTAssertEqual(pick?.noteIDs, ["a"])
        XCTAssertEqual(pick?.focus.label, "2限 英コミュ の前")
        // 合うノートが無い授業（1限 数学Ⅱ）・授業の時間でない時は何もしない（いつもの並び）。
        XCTAssertNil(HomeClassPick.make(periods: day, nowMinutes: 9 * 60, leadMinutes: 0, documents: documents,
                                        mapping: ClassNoteMapping(), history: [:], openedAt: [:]))
        XCTAssertNil(HomeClassPick.make(periods: day, nowMinutes: 20 * 60, leadMinutes: 0, documents: documents,
                                        mapping: ClassNoteMapping(), history: [:], openedAt: [:]))

        let recent = HomeRecent.select(documents: documents, openedAt: ["b": t0], lockedIDs: [],
                                       boosted: ["a", "missing"], classBadge: "次の授業")
        XCTAssertEqual(recent.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(recent.map(\.classBadge), ["次の授業", "", ""])
        // 前に出すノートが無ければ今までと同じ。
        XCTAssertEqual(HomeRecent.select(documents: documents, openedAt: ["b": t0], lockedIDs: []).map(\.id), ["b", "c", "a"])
    }

    func testNowItemForTheClass() throws {
        let focus = HomeClassFocus(period: day[1], isCurrent: false)
        let item = HomeClassBoost.nowItem(focus: focus, noteID: "a", noteTitle: "英コミュ Lesson 5", otherCount: 1)
        XCTAssertEqual(item.kind, .classNote(noteID: "a"))
        XCTAssertEqual(item.badge, "次の授業")
        XCTAssertEqual(item.urgency, .now)
        XCTAssertEqual(item.subject, "英コミュ")
        XCTAssertEqual(item.detail, "2限 英コミュ の前 ・ 9:40〜10:30 ・ ほか1冊")
        XCTAssertFalse(item.canComplete)
        let other = HomeNowItem(kind: .review, urgency: .review, title: "今日の復習")
        XCTAssertEqual(HomeClassPick.prepend(item, to: [other]).map(\.kind), [.classNote(noteID: "a"), .review])
        XCTAssertEqual(HomeClassPick.prepend(nil, to: [other]).count, 1)
        // 何限か分からない（カレンダーの）授業は時刻で。
        let untimed = HomeClassFocus(period: ClassPeriod(period: 0, subject: "数学Ⅱ", start: 10 * 60 + 45, end: 11 * 60 + 35), isCurrent: true)
        XCTAssertEqual(untimed.label, "10:45 数学Ⅱ の授業中")
    }

    // MARK: 開いた記録

    func testOpenLogDeduplicatesAndForgets() throws {
        let suite = "openlog-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        NoteOpenLog.record(noteID: "a", at: t0, defaults: defaults)
        NoteOpenLog.record(noteID: "a", at: t0.addingTimeInterval(60), defaults: defaults)
        NoteOpenLog.record(noteID: "b", at: t0.addingTimeInterval(120), defaults: defaults)
        NoteOpenLog.record(noteID: "a", at: t0.addingTimeInterval(3600), defaults: defaults)
        NoteOpenLog.record(noteID: "", at: t0, defaults: defaults)
        XCTAssertEqual(NoteOpenLog.all(defaults: defaults).map(\.noteID), ["a", "b", "a"])
        // 最後に開いた時刻（NoteOpenedMemory）を開くと、記録にも残る。
        NoteOpenedMemory.record(noteID: "c", at: t0.addingTimeInterval(7200), defaults: defaults)
        XCTAssertEqual(NoteOpenLog.all(defaults: defaults).last, NoteOpenEvent(noteID: "c", at: t0.addingTimeInterval(7200)))
        NoteOpenLog.forget(noteID: "a", defaults: defaults)
        XCTAssertEqual(NoteOpenLog.all(defaults: defaults).map(\.noteID), ["b", "c"])
        // 最後に開いた時刻と重なる記録は1回に数える。
        let merged = HomeClassBoost.mergedEvents(log: NoteOpenLog.all(defaults: defaults), openedAt: NoteOpenedMemory.all(defaults: defaults))
        XCTAssertEqual(merged.count, 2)
    }
}
