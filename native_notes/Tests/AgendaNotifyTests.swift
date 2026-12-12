import XCTest
@testable import PrintNoteNotes

/// 予定の通知（学習マネージャーとのつなぎ・64件の上限・押したときの行き先）と、
/// 授業の振り返り（授業でわからなかったこと。今のアプリの class_questions.dart と同じ形）。
@MainActor
final class AgendaNotifyTests: XCTestCase {
    private let calendar = ReminderSchedule.localCalendar(timeZone: TimeZone(identifier: "Asia/Tokyo")!)

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "AgendaNotifyTests.\(UUID().uuidString)"
        return (try XCTUnwrap(UserDefaults(suiteName: suite)), suite)
    }

    // MARK: 64件の上限

    func testBudgetLeavesRoomForTheDailyReminder() {
        XCTAssertEqual(ReminderSchedule.pendingLimit, 64)
        XCTAssertEqual(ReminderSchedule.agendaBudget(dailyReminder: false), 64)
        XCTAssertEqual(ReminderSchedule.agendaBudget(dailyReminder: true), 63)
    }

    func testPlansOverTheLimitKeepTheEarliest() {
        let items = [AgendaAlertItem(id: "a", task: "x")]
        // 遅い時刻から並べる（作る順と時刻の順が逆）。
        let blocks = (0..<80).reversed().map { i in
            AgendaAlertBlock(id: "b\(i)", slot: "s", start: String(format: "%02d:%02d", 10 + i / 60, i % 60), items: items)
        }
        let result = ReminderSchedule.agendaPlans(
            now: date(2026, 12, 12, 9), lead: 0, calendar: calendar,
            maxCount: ReminderSchedule.agendaBudget(dailyReminder: true),
            agendaFor: { $0 == "2026-12-12" ? blocks : nil },
            isChecked: { _, _ in false }
        )
        XCTAssertEqual(result.count, 63)
        XCTAssertEqual(result.first?.fireDate, date(2026, 12, 12, 10, 0))
        XCTAssertEqual(result.last?.fireDate, date(2026, 12, 12, 11, 2))
        XCTAssertEqual(result.map(\.fireDate), result.map(\.fireDate).sorted())
        XCTAssertEqual(Set(result.map(\.identifier)).count, 63)
        XCTAssertTrue(result.allSatisfy { ReminderSchedule.allAgendaIdentifiers.contains($0.identifier) })
        XCTAssertTrue(ReminderSchedule.agendaPlans(
            now: date(2026, 12, 12, 9), lead: 0, calendar: calendar, maxCount: 0,
            agendaFor: { _ in blocks }, isChecked: { _, _ in false }
        ).isEmpty)
    }

    // MARK: 次の通知の行・押したときの行き先

    func testNextAlertText() {
        let now = date(2026, 12, 12, 9)
        XCTAssertEqual(ReminderSchedule.nextAlertText(date: date(2026, 12, 12, 16, 5), title: "16:05 放課後", now: now, calendar: calendar),
                       "次の通知 16:05 ・ 16:05 放課後")
        XCTAssertEqual(ReminderSchedule.nextAlertText(date: date(2026, 12, 13, 7, 0), title: "07:00 朝", now: now, calendar: calendar),
                       "次の通知 12/13 07:00 ・ 07:00 朝")
    }

    func testNotificationTargetFromPayload() {
        XCTAssertEqual(AgendaNotificationTarget(payload: "agenda:2026-12-12:b1"), AgendaNotificationTarget(date: "2026-12-12", block: "b1"))
        // 時間帯の id に「:」があってもそのまま。
        XCTAssertEqual(AgendaNotificationTarget(payload: "agenda:2026-12-12:a:b"), AgendaNotificationTarget(date: "2026-12-12", block: "a:b"))
        XCTAssertEqual(AgendaNotificationTarget(payload: "agenda"), AgendaNotificationTarget(date: nil, block: ""))
        XCTAssertEqual(AgendaNotificationTarget(payload: "agenda::"), AgendaNotificationTarget(date: nil, block: ""))
        XCTAssertNil(AgendaNotificationTarget(payload: "review"))
    }

    // MARK: 学習マネージャーを出どころにする

    private let timedAgenda = """
    {"date":"2026-12-12","blocks":[
      {"id":"am","slot":"朝","start":"07:00","items":[{"id":"a1","subject":"英語","task":"単語","minutes":15}]},
      {"id":"pm","slot":"放課後","start":"16:00","end":"17:00","items":[
        {"id":"p1","task":"数学","minutes":30},{"id":"p2","task":"古文"}]},
      {"id":"ev","slot":"夜","start":"21:00","items":[{"id":"e1","task":"復習"}]},
      {"id":"m","slot":"最優先","kind":"must","items":[{"id":"m1","task":"課題"}]}
    ]}
    """

    func testHubFeedsTheScheduleAndSkipsHiddenAndCheckedItems() throws {
        let now = date(2026, 12, 12, 6)
        let hub = AgendaHub(store: InMemoryAgendaKVStore(["agenda:2026-12-12": try json(timedAgenda)]),
                            now: { now }, calendar: calendar)
        XCTAssertNil(hub.agendaBlocks(forDate: "2026-12-13"))
        XCTAssertEqual(hub.agendaBlocks(forDate: "2026-12-12")?.map(\.id), ["am", "pm", "ev", "m"])

        hub.agenda.hide("2026-12-12", "p2")
        hub.agenda.toggle("2026-12-12", "e1")
        XCTAssertTrue(hub.isChecked(date: "2026-12-12", itemID: "e1"))
        let blocks = try XCTUnwrap(hub.agendaBlocks(forDate: "2026-12-12"))
        XCTAssertEqual(blocks[1].items.map(\.id), ["p1"])

        let plans = ReminderSchedule.agendaPlans(
            now: now, lead: 10, calendar: calendar,
            agendaFor: { hub.agendaBlocks(forDate: $0) },
            isChecked: { hub.isChecked(date: $0, itemID: $1) }
        )
        // 夜は済ませたので出さない。最優先は 20:00。削除した「古文」は本文に入らない。
        XCTAssertEqual(plans.map(\.payload), ["agenda:2026-12-12:am", "agenda:2026-12-12:pm", "agenda:2026-12-12:m"])
        XCTAssertEqual(plans.map(\.fireDate), [date(2026, 12, 12, 6, 50), date(2026, 12, 12, 15, 50), date(2026, 12, 12, 20, 0)])
        XCTAssertEqual(plans[0].body, "英語 単語 (15分)")
        XCTAssertEqual(plans[1].body, "数学 (30分)")
        XCTAssertEqual(plans[1].title, "10分後 16:00 放課後")
        XCTAssertEqual(plans[2].title, "今日の最優先のタスクがあと1個")

        // 全部済ませると何も予約しない。
        hub.agenda.toggle("2026-12-12", "a1")
        hub.agenda.toggle("2026-12-12", "p1")
        hub.agenda.toggle("2026-12-12", "m1")
        XCTAssertTrue(ReminderSchedule.agendaPlans(
            now: now, lead: 10, calendar: calendar,
            agendaFor: { hub.agendaBlocks(forDate: $0) },
            isChecked: { hub.isChecked(date: $0, itemID: $1) }
        ).isEmpty)
    }

    func testAlertBlocksCopyTheFields() throws {
        let agenda = try XCTUnwrap(Agenda(json: json(timedAgenda)))
        let blocks = agenda.alertBlocks
        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(blocks[0], AgendaAlertBlock(id: "am", slot: "朝", start: "07:00", kind: "", items: [
            AgendaAlertItem(id: "a1", subject: "英語", task: "単語", minutes: 15),
        ]))
        XCTAssertEqual(blocks[3].kind, "must")
        XCTAssertEqual(blocks[3].start, "")
    }

    // MARK: 授業の振り返り

    func testCheckingAReviewItemResolvesTheClassQuestion() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let questions = ClassQuestionStore(defaults: defaults)
        let now = date(2026, 12, 12, 8)
        let q = questions.add("加法定理の tan", subject: "数学Ⅱ", noteID: "n1", page: 1, now: date(2026, 12, 11, 15))
        let agendaText = """
        {"date":"2026-12-12","blocks":[{"id":"m","slot":"最優先","kind":"must","items":[
          {"id":"r","task":"加法定理の tan を振り返る","class_question":"\(q.id)"},{"id":"x","task":"英単語"}]}]}
        """
        let hub = AgendaHub(store: InMemoryAgendaKVStore(["agenda:2026-12-12": try json(agendaText)]),
                            classQuestions: questions, now: { now }, calendar: calendar)
        let agenda = try XCTUnwrap(hub.agenda.agenda(for: "2026-12-12"))
        let review = try XCTUnwrap(agenda.items.first { $0.id == "r" })
        let other = try XCTUnwrap(agenda.items.first { $0.id == "x" })
        XCTAssertEqual(review.classQuestion, q.id)
        XCTAssertEqual(other.classQuestion, "")

        questions.markSent()
        hub.toggleItem("2026-12-12", review)
        XCTAssertTrue(hub.agenda.isChecked("2026-12-12", "r"))
        XCTAssertEqual(questions.byID(q.id)?.resolved, true)
        XCTAssertEqual(questions.byID(q.id)?.at, Int(now.timeIntervalSince1970 * 1000))
        XCTAssertTrue(questions.open.isEmpty)
        // 解決したことは kv classQuestion:{id} で送る。
        XCTAssertEqual(questions.pendingKv().map { $0.key }, ["classQuestion:\(q.id)"])

        // 外すと未解決に戻る。
        hub.toggleItem("2026-12-12", review)
        XCTAssertFalse(hub.agenda.isChecked("2026-12-12", "r"))
        XCTAssertEqual(questions.byID(q.id)?.resolved, false)
        XCTAssertEqual(questions.open.map(\.id), [q.id])

        // 振り返りでない項目は触らない。
        hub.toggleItem("2026-12-12", other)
        XCTAssertTrue(hub.agenda.isChecked("2026-12-12", "x"))
        XCTAssertEqual(questions.byID(q.id)?.resolved, false)
    }

    func testClassQuestionRoundTripUsesTheFlutterShape() throws {
        // 今のアプリが kv classQuestion:{id} に書く形。
        let raw = try json(#"{"id":"lq3x9a","text":"敬語の向き","subject":"古典","date":"2026-12-11","note_id":"n9","page":3,"resolved":false,"at":1765440000000}"#)
        let q = try XCTUnwrap(ClassQuestion(json: raw))
        XCTAssertEqual(q, ClassQuestion(id: "lq3x9a", text: "敬語の向き", subject: "古典", date: "2026-12-11",
                                        noteID: "n9", page: 3, resolved: false, at: 1_765_440_000_000))
        XCTAssertEqual(q.json, raw)
        XCTAssertEqual(ClassQuestion(json: q.json), q)

        // ノートの無い記録は note_id・page を書かない。
        let bare = ClassQuestion(id: "z", text: "x", date: "2026-12-12", at: 5)
        guard case .object(let o) = bare.json else { return XCTFail() }
        XCTAssertEqual(Set(o.keys), ["id", "text", "subject", "date", "resolved", "at"])
        XCTAssertNil(ClassQuestion(json: try json(#"{"id":"","text":"x"}"#)))
        XCTAssertNil(ClassQuestion(json: try json(#"{"id":"a"}"#)))
    }

    func testClassQuestionsSurviveReopenAndTakeNewerRemoteValues() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ClassQuestionStore(defaults: defaults)
        // 記録すると、予定の画面が出し直せるよう知らせる。
        let added = expectation(forNotification: ClassQuestionStore.didChange, object: store)
        let q = store.add("比の値", subject: "数学", now: date(2026, 12, 12, 10))
        wait(for: [added], timeout: 1)

        // 古い値は取り込まない。新しい値は取り込む。
        var stale = q
        stale.text = "古い"
        stale.at = q.at - 1
        XCTAssertTrue(store.applyKv(key: "classQuestion:\(q.id)", value: stale.json))
        XCTAssertEqual(store.byID(q.id)?.text, "比の値")
        var remote = q
        remote.resolved = true
        remote.at = q.at + 1
        XCTAssertTrue(store.applyKv(key: "classQuestion:\(q.id)", value: remote.json))
        XCTAssertFalse(store.applyKv(key: "agenda:2026-12-12", value: remote.json))
        let reopened = ClassQuestionStore(defaults: defaults)
        XCTAssertEqual(reopened.byID(q.id), remote)
        XCTAssertTrue(reopened.open.isEmpty)
    }
}
