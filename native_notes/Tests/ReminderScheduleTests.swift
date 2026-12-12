import XCTest
@testable import PrintNoteNotes

/// 通知の予定の決め方（今のアプリの notification_service.dart と同じ決まり）。
final class ReminderScheduleTests: XCTestCase {
    private let calendar = ReminderSchedule.localCalendar(timeZone: TimeZone(identifier: "Asia/Tokyo")!)

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0, _ s: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s))!
    }

    // MARK: 毎日の復習

    func testNextInstanceIsTodayWhenTheTimeIsStillAhead() {
        let now = date(2026, 12, 12, 19, 59)
        XCTAssertEqual(ReminderSchedule.nextInstance(hour: 20, minute: 0, after: now, calendar: calendar), date(2026, 12, 12, 20, 0))
    }

    func testNextInstanceIsTomorrowWhenTheTimeHasPassed() {
        let now = date(2026, 12, 12, 20, 0, 1)
        XCTAssertEqual(ReminderSchedule.nextInstance(hour: 20, minute: 0, after: now, calendar: calendar), date(2026, 12, 13, 20, 0))
    }

    func testNextInstanceAtExactlyThatTimeIsNow() {
        // 今のアプリは isBefore(now) のときだけ明日にする（ちょうどなら今日）。
        let now = date(2026, 12, 12, 20, 0)
        XCTAssertEqual(ReminderSchedule.nextInstance(hour: 20, minute: 0, after: now, calendar: calendar), now)
    }

    func testNextInstanceCrossesMonthAndYear() {
        let now = date(2026, 12, 31, 23, 0)
        XCTAssertEqual(ReminderSchedule.nextInstance(hour: 6, minute: 30, after: now, calendar: calendar), date(2027, 1, 1, 6, 30))
    }

    // MARK: 時刻の読み方

    func testParseTime() {
        let day = date(2026, 12, 12)
        XCTAssertEqual(ReminderSchedule.parseTime("06:30", on: day, calendar: calendar), date(2026, 12, 12, 6, 30))
        XCTAssertEqual(ReminderSchedule.parseTime(" 6:05 ", on: day, calendar: calendar), date(2026, 12, 12, 6, 5))
        XCTAssertEqual(ReminderSchedule.parseTime("16:00〜17:00", on: day, calendar: calendar), date(2026, 12, 12, 16, 0))
        XCTAssertNil(ReminderSchedule.parseTime("", on: day, calendar: calendar))
        XCTAssertNil(ReminderSchedule.parseTime("24:00", on: day, calendar: calendar))
        XCTAssertNil(ReminderSchedule.parseTime("12:60", on: day, calendar: calendar))
        XCTAssertNil(ReminderSchedule.parseTime("123:00", on: day, calendar: calendar))
        XCTAssertNil(ReminderSchedule.parseTime("6:5", on: day, calendar: calendar))
        XCTAssertNil(ReminderSchedule.parseTime("朝", on: day, calendar: calendar))
    }

    func testDateKey() {
        XCTAssertEqual(ReminderSchedule.dateKey(date(2026, 1, 5, 23, 59), calendar: calendar), "2026-01-05")
    }

    // MARK: 予定の通知

    private func plans(
        now: Date,
        lead: Int = 0,
        agenda: [String: [AgendaAlertBlock]],
        checked: Set<String> = []
    ) -> [AgendaAlertPlan] {
        ReminderSchedule.agendaPlans(
            now: now,
            lead: lead,
            calendar: calendar,
            agendaFor: { agenda[$0] },
            isChecked: { checked.contains("\($0)|\($1)") }
        )
    }

    func testBlockStartsBecomeAlertsWithLead() {
        let blocks = [
            AgendaAlertBlock(id: "b1", slot: "朝", start: "06:30", items: [
                AgendaAlertItem(id: "i1", subject: "英語", task: "単語", minutes: 15),
                AgendaAlertItem(id: "i2", task: "音読"),
            ]),
        ]
        let result = plans(now: date(2026, 12, 12, 6, 0), lead: 10, agenda: ["2026-12-12": blocks])
        XCTAssertEqual(result.count, 1)
        let plan = result[0]
        XCTAssertEqual(plan.number, 100)
        XCTAssertEqual(plan.identifier, "agenda-100")
        XCTAssertEqual(plan.fireDate, date(2026, 12, 12, 6, 20))
        XCTAssertEqual(plan.title, "10分後 06:30 朝")
        XCTAssertEqual(plan.body, "英語 単語 (15分)\n音読")
        XCTAssertEqual(plan.payload, "agenda:2026-12-12:b1")
    }

    func testNoLeadTitleIsTimeAndSlot() {
        let blocks = [AgendaAlertBlock(id: "b", slot: "放課後", start: "16:00", items: [AgendaAlertItem(id: "i", task: "数学")])]
        let result = plans(now: date(2026, 12, 12, 9, 0), agenda: ["2026-12-12": blocks])
        XCTAssertEqual(result.first?.title, "16:00 放課後")
        XCTAssertEqual(result.first?.fireDate, date(2026, 12, 12, 16, 0))
    }

    func testPastAndFinishedBlocksAreSkipped() {
        let blocks = [
            AgendaAlertBlock(id: "past", slot: "朝", start: "06:30", items: [AgendaAlertItem(id: "a", task: "x")]),
            AgendaAlertBlock(id: "now", slot: "昼", start: "12:10", items: [AgendaAlertItem(id: "b", task: "x")]),
            AgendaAlertBlock(id: "done", slot: "夕", start: "17:00", items: [AgendaAlertItem(id: "c", task: "x")]),
            AgendaAlertBlock(id: "half", slot: "夜", start: "21:00", items: [
                AgendaAlertItem(id: "d", task: "済んだ"),
                AgendaAlertItem(id: "e", task: "残り"),
            ]),
            AgendaAlertBlock(id: "empty", slot: "深夜", start: "23:00", items: []),
            AgendaAlertBlock(id: "bad", slot: "?", start: "そのうち", items: [AgendaAlertItem(id: "f", task: "x")]),
        ]
        // 12:00 に 10分前 → 12:10 の時間帯はちょうど今（過ぎたものとして出さない）。
        let result = plans(
            now: date(2026, 12, 12, 12, 0),
            lead: 10,
            agenda: ["2026-12-12": blocks],
            checked: ["2026-12-12|c", "2026-12-12|d"]
        )
        XCTAssertEqual(result.map(\.payload), ["agenda:2026-12-12:half"])
        XCTAssertEqual(result.first?.body, "残り")
    }

    func testMustTasksWithoutTimeRemindAtEightOnce() {
        let blocks = [
            AgendaAlertBlock(id: "must", slot: "最優先", start: "", kind: "must", items: [
                AgendaAlertItem(id: "a", task: "課題"),
                AgendaAlertItem(id: "b", task: "提出"),
            ]),
            AgendaAlertBlock(id: "other", slot: "ほか", start: "", kind: "should", items: [AgendaAlertItem(id: "c", task: "x")]),
        ]
        let result = plans(now: date(2026, 12, 12, 10, 0), lead: 15, agenda: ["2026-12-12": blocks])
        XCTAssertEqual(result.count, 1)
        // 最優先の知らせは「何分前」を使わない。
        XCTAssertEqual(result[0].fireDate, date(2026, 12, 12, 20, 0))
        XCTAssertEqual(result[0].title, "今日の最優先のタスクがあと2個")
    }

    func testLooksThreeDaysAheadAndSortsByTime() {
        let agenda: [String: [AgendaAlertBlock]] = [
            "2026-12-12": [AgendaAlertBlock(id: "t", slot: "夜", start: "21:00", items: [AgendaAlertItem(id: "a", task: "x")])],
            "2026-12-13": [
                AgendaAlertBlock(id: "late", slot: "夜", start: "22:00", items: [AgendaAlertItem(id: "b", task: "x")]),
                AgendaAlertBlock(id: "early", slot: "朝", start: "07:00", items: [AgendaAlertItem(id: "c", task: "x")]),
            ],
            "2026-12-14": [AgendaAlertBlock(id: "d3", slot: "朝", start: "07:00", items: [AgendaAlertItem(id: "d", task: "x")])],
            "2026-12-15": [AgendaAlertBlock(id: "d4", slot: "朝", start: "07:00", items: [AgendaAlertItem(id: "e", task: "x")])],
        ]
        let result = plans(now: date(2026, 12, 12, 20, 0), agenda: agenda)
        XCTAssertEqual(result.map(\.payload), [
            "agenda:2026-12-12:t",
            "agenda:2026-12-13:early",
            "agenda:2026-12-13:late",
            "agenda:2026-12-14:d3",
        ])
        // 番号は作った順（並べ替えても変えない）。
        XCTAssertEqual(result.map(\.number), [100, 102, 101, 103])
        XCTAssertEqual(Set(result.map(\.identifier)).count, 4)
    }

    func testAtMostOneHundredAlerts() {
        let items = [AgendaAlertItem(id: "a", task: "x")]
        let blocks = (0..<150).map { i in
            AgendaAlertBlock(id: "b\(i)", slot: "s", start: String(format: "%02d:%02d", 10 + i / 60, i % 60), items: items)
        }
        let result = plans(now: date(2026, 12, 12, 9, 0), agenda: ["2026-12-12": blocks])
        XCTAssertEqual(result.count, 100)
        XCTAssertEqual(result.last?.number, 199)
    }

    func testSignatureChangesWithContent() {
        let blocks = [AgendaAlertBlock(id: "b", slot: "夜", start: "21:00", items: [AgendaAlertItem(id: "a", task: "x")])]
        let first = plans(now: date(2026, 12, 12, 9, 0), agenda: ["2026-12-12": blocks])
        let same = plans(now: date(2026, 12, 12, 10, 0), agenda: ["2026-12-12": blocks])
        let checked = plans(now: date(2026, 12, 12, 9, 0), agenda: ["2026-12-12": blocks], checked: ["2026-12-12|a"])
        XCTAssertEqual(ReminderSchedule.signature(first), ReminderSchedule.signature(same))
        XCTAssertNotEqual(ReminderSchedule.signature(first), ReminderSchedule.signature(checked))
        XCTAssertEqual(ReminderSchedule.signature([]), "")
    }

    func testAllAgendaIdentifiers() {
        let ids = ReminderSchedule.allAgendaIdentifiers
        XCTAssertEqual(ids.count, 100)
        XCTAssertEqual(ids.first, "agenda-100")
        XCTAssertEqual(ids.last, "agenda-199")
        XCTAssertFalse(ids.contains(ReminderSchedule.reminderIdentifier))
    }

    // MARK: 設定の保存

    func testSettingsUseTheFlutterKeysAndDefaults() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ReminderScheduleTests-\(UUID().uuidString)"))
        XCTAssertEqual(ReminderSettings.load(defaults), ReminderSettings())
        XCTAssertEqual(ReminderSettings().hour, 20)
        XCTAssertFalse(ReminderSettings().enabled)

        let settings = ReminderSettings(enabled: true, hour: 7, minute: 45, agenda: true, agendaLead: 10, agendaAsked: true)
        settings.save(defaults)
        XCTAssertEqual(ReminderSettings.load(defaults), settings)

        let data = try XCTUnwrap(defaults.data(forKey: ReminderSettings.defaultsKey))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["enabled", "hour", "minute", "agenda", "agendaLead", "agendaAsked"])
    }

    func testSettingsFillMissingKeys() throws {
        let partial = try JSONDecoder().decode(ReminderSettings.self, from: Data(#"{"enabled":true,"minute":15}"#.utf8))
        XCTAssertEqual(partial, ReminderSettings(enabled: true, hour: 20, minute: 15))
    }
}
