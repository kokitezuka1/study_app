import XCTest
@testable import PrintNoteNotes

/// 予定・問題・受講予定表・目標の日・朝のまとめ（今のアプリの agenda_service / assignment_service /
/// sapuri_service / study_goals / brief_service / review_done_service と同じ形・同じ決め方）。
@MainActor
final class AgendaTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    private let agendaJSON = """
    {"date":"2026-12-12","summary":"英語を先に","notes":"部活あり","source":"app","request":"数学優先",
     "generatedAt":"2026-12-12T06:50:00.000Z","diaryUpdatedAt":1000,
     "diary":{"mood":" 元気 ","wishes":["読書"," "],"read":["2026-12-11"]},
     "deadlines":[{"date":"2026-12-15","title":"数学の課題","subject":"数学"}],
     "untilTest":{"title":"期末考査","date":"2026-12-20","days":[{"date":"2026-12-13","focus":"英語"}]},
     "blocks":[
      {"slot":"余裕があれば","kind":"extra","items":[{"task":"読書","minutes":10}]},
      {"id":"m","slot":"最優先","kind":"must","items":[
        {"id":"a","task":"英単語","minutes":20,"subject":"英語","cards":{"deck":"target","by":"no","from":1,"to":50}},
        {"task":"数学の課題","minutes":30,"assignment_id":"as1","problems":{"material":"青チャート","range":12}}]},
      {"slot":"できれば今日","kind":"should","items":[{"id":"s1","task":"古文","minutes":15,"when":"すき間時間"}]},
      "broken"
     ]}
    """

    private func makeHub(_ values: [String: JSONValue] = [:], now: Date? = nil) -> AgendaHub {
        let fixed = now ?? date(2026, 12, 12, 8)
        return AgendaHub(store: InMemoryAgendaKVStore(values), now: { fixed }, calendar: calendar)
    }

    // MARK: 予定の形

    func testParsesTheServerAgenda() throws {
        let a = try XCTUnwrap(Agenda(json: json(agendaJSON)))
        XCTAssertEqual(a.blocks.map(\.id), ["b1", "m", "b3"])
        XCTAssertEqual(a.blocks[0].items.first?.id, "b1-1")
        XCTAssertEqual(a.blocks[1].items[1].id, "m-2")
        XCTAssertEqual(a.blocks[1].items[1].assignmentId, "as1")
        XCTAssertEqual(a.blocks[1].items[1].material, "青チャート")
        XCTAssertEqual(a.blocks[1].items[1].range, "12")
        XCTAssertEqual(a.blocks[1].items[0].cards, CardRange(deck: "target", by: .no, from: 1, to: 50))
        XCTAssertEqual(a.blocks[2].items[0].when, "すき間時間")
        XCTAssertEqual(a.deadlines, [AgendaDeadline(date: "2026-12-15", title: "数学の課題", subject: "数学")])
        XCTAssertEqual(a.untilTitle, "期末考査")
        XCTAssertEqual(a.untilDays, [AgendaUntilDay(date: "2026-12-13", focus: "英語")])
        XCTAssertEqual(a.diary.mood, "元気")
        XCTAssertEqual(a.diary.wishes, ["読書"])
        XCTAssertEqual(a.diary.read, ["2026-12-11"])
        XCTAssertEqual(a.diaryUpdatedAt, 1000)
        XCTAssertNotNil(a.generatedAt)
        XCTAssertEqual(a.blocks[1].minutes, 50)
        XCTAssertTrue(a.blocks[1].isPriority)
        XCTAssertNil(Agenda(json: try json(#"{"date":"2026-12-12"}"#)), "blocks が無ければ予定ではない")
    }

    func testWithoutItemsDropsEmptyBlocks() throws {
        let a = try XCTUnwrap(Agenda(json: json(agendaJSON)))
        let hidden = a.withoutItems(["b1-1", "a"])
        XCTAssertEqual(hidden.blocks.map(\.id), ["m", "b3"])
        XCTAssertEqual(hidden.blocks[0].items.map(\.id), ["m-2"])
        XCTAssertEqual(a.withoutItems([]), a)
    }

    func testOrdersByPriorityAndFindsTheNextItem() throws {
        let a = try XCTUnwrap(Agenda(json: json(agendaJSON)))
        XCTAssertEqual(a.orderedBlocks.map(\.kind), ["must", "should", "extra"])
        var done: Set<String> = []
        XCTAssertEqual(a.nextItem { done.contains($0) }?.item.id, "a")
        done = ["a", "m-2"]
        let next = try XCTUnwrap(a.nextItem { done.contains($0) })
        XCTAssertEqual(next.item.id, "s1")
        XCTAssertTrue(a.movedOnFromMust(next: next.block) { done.contains($0) })
        done = ["a", "m-2", "s1", "b1-1"]
        XCTAssertNil(a.nextItem { done.contains($0) })

        // 時間帯の古い予定は並べ替えない。
        let old = Agenda(date: "x", blocks: [
            AgendaBlock(id: "n", slot: "夜", kind: "night"), AgendaBlock(id: "m", slot: "朝", kind: "morning"),
        ])
        XCTAssertEqual(old.orderedBlocks.map(\.id), ["n", "m"])
    }

    func testFocusBlockIsTheFirstOpenBlockNotYetOver() {
        let item = { (id: String) in AgendaItem(id: id, task: id) }
        let a = Agenda(date: "x", blocks: [
            AgendaBlock(id: "morning", slot: "朝", start: "6:30", end: "7:30", items: [item("1")]),
            AgendaBlock(id: "class", slot: "3限", start: "10:40", end: "11:30", items: [item("2")]),
            AgendaBlock(id: "home", slot: "帰宅後", start: "19:00", end: "", items: [item("3")]),
        ])
        XCTAssertEqual(a.focusBlockID(nowMinutes: 8 * 60) { _ in false }, "class")
        XCTAssertEqual(a.focusBlockID(nowMinutes: 12 * 60) { _ in false }, "home")
        XCTAssertEqual(a.focusBlockID(nowMinutes: 8 * 60) { $0 == "2" }, "home")
        XCTAssertEqual(a.focusBlockID(nowMinutes: 8 * 60) { _ in true }, "morning", "全部済んでいれば最初")
    }

    func testProgressCountsItemsAndMinutes() throws {
        let a = try XCTUnwrap(Agenda(json: json(agendaJSON)))
        let p = a.progress { $0 == "a" || $0 == "s1" }
        XCTAssertEqual(p.done, 2)
        XCTAssertEqual(p.total, 4)
        XCTAssertEqual(p.doneMinutes, 35)
        XCTAssertEqual(p.totalMinutes, 75)
        XCTAssertEqual(p.percent, 50)
        XCTAssertFalse(p.allDone)
    }

    // MARK: 時刻

    func testTimeHelpersMatchDart() {
        let d = date(2026, 12, 12, 8, 5)
        XCTAssertEqual(AgendaTime.dateKey(d, calendar: calendar), "2026-12-12")
        XCTAssertTrue(AgendaTime.localISO(d, calendar: calendar).hasPrefix("2026-12-12T08:05:00."))
        XCTAssertEqual(AgendaTime.localISO(d, calendar: calendar).count, 26)
        XCTAssertTrue(AgendaTime.utcISO(d).hasSuffix("Z"))
        XCTAssertTrue(AgendaTime.utcISO(d).hasPrefix("2026-12-11T23:05:00."))
        XCTAssertEqual(AgendaTime.ms(nil), -1)
        XCTAssertEqual(AgendaTime.ms("だめ"), 0)
        XCTAssertEqual(AgendaTime.ms("2026-12-12T00:00:00.123456Z"), AgendaTime.ms("2026-12-12T00:00:00.123Z"))
        XCTAssertLessThan(AgendaTime.ms("2026-12-12T00:00:00Z"), AgendaTime.ms("2026-12-12T00:00:01Z"))
        XCTAssertEqual(AgendaTime.monthDay("2026-01-05"), "1/5")
        XCTAssertEqual(AgendaTime.addDays("2026-12-31", 1, calendar: calendar), "2027-01-01")
        XCTAssertEqual(AgendaTime.minutes("8:30"), 510)
        XCTAssertNil(AgendaTime.minutes(""))
    }

    // MARK: チェック

    func testMergeKeepsTheNewerMark() {
        let r = CheckMerge.merge(
            localChecked: ["a": "2026-12-12T08:00:00Z", "b": "2026-12-12T08:00:00Z"],
            localUnchecked: [:],
            remoteChecked: ["c": "2026-12-12T07:00:00Z"],
            remoteUnchecked: ["a": "2026-12-12T09:00:00Z", "b": "2026-12-12T07:00:00Z"]
        )
        XCTAssertEqual(Set(r.checked.keys), ["b", "c"], "a は後で外された、b は外した後に付け直した")
        XCTAssertEqual(Set(r.unchecked.keys), ["a", "b"])
    }

    func testToggleHideAndReceiveChecks() throws {
        let hub = makeHub(["agenda:2026-12-12": .string(agendaJSON)])
        let s = hub.agenda
        XCTAssertEqual(s.today, "2026-12-12")
        XCTAssertEqual(s.tomorrow, "2026-12-13")
        XCTAssertEqual(s.agenda(for: s.today)?.items.count, 4, "箱の JSON の文字列も読む")

        s.toggle(s.today, "a")
        XCTAssertTrue(s.isChecked(s.today, "a"))
        s.toggle(s.today, "a")
        XCTAssertFalse(s.isChecked(s.today, "a"))
        XCTAssertNotNil(s.unchecks(s.today)["a"], "外した記録を残す")
        s.setChecked(s.today, "s1", true)
        s.setChecked(s.today, "s1", true)
        XCTAssertTrue(s.isChecked(s.today, "s1"))

        s.hide(s.today, "b1-1")
        XCTAssertEqual(s.agenda(for: s.today)?.blocks.count, 2)
        XCTAssertEqual(s.fullAgenda(for: s.today)?.blocks.count, 3)
        s.unhide(s.today, "b1-1")
        XCTAssertEqual(s.agenda(for: s.today)?.blocks.count, 3)

        let payload = s.checksPayload(s.today)
        XCTAssertNotNil(payload["checked"]?["s1"])
        XCTAssertNotNil(payload["unchecked"]?["a"])
        XCTAssertNotNil(payload["unhidden"]?["b1-1"])

        // 同じ内容が届けば送り返さない。もっと新しい「外した」が届けば外れる。
        XCTAssertFalse(s.receiveChecks(date: s.today, value: payload))
        let newer = try json(#"{"checked":{},"unchecked":{"s1":"2030-01-01T00:00:00.000"}}"#)
        XCTAssertTrue(s.receiveChecks(date: s.today, value: newer), "手元の a・b1-1 の記録はまだ向こうに無い")
        XCTAssertFalse(s.isChecked(s.today, "s1"))
    }

    func testDiaryChangedAfterTheAgenda() {
        let hub = makeHub(["agenda:2026-12-12": .string(agendaJSON)])
        XCTAssertFalse(hub.agenda.diaryChanged(since: "2026-12-12"))
        hub.receiveKV(key: "diaryStatus", value: .object(["date": .string("2026-12-12"), "updatedAt": .number(1500)]))
        XCTAssertFalse(hub.agenda.diaryChanged(since: "2026-12-12"), "1秒以内は同じとみなす")
        hub.receiveKV(key: "diaryStatus", value: .object(["date": .string("2026-12-12"), "updatedAt": .number(2001)]))
        XCTAssertTrue(hub.agenda.diaryChanged(since: "2026-12-12"))
    }

    func testRegenerateFollowsTheJob() async throws {
        let remote = FakeRemote(statuses: [
            .object(["state": .string("running"), "stage": .string("日記を読んでいます")]),
            .object(["state": .string("done")]),
        ], agenda: try json(agendaJSON))
        let hub = makeHub()
        hub.connect(remote: remote)
        try await hub.agenda.regenerate("2026-12-12", request: "数学", pollNanoseconds: 1_000)
        XCTAssertEqual(remote.requests, ["2026-12-12|数学"])
        XCTAssertEqual(hub.agenda.agenda(for: "2026-12-12")?.items.count, 4)
        XCTAssertNil(hub.agenda.generating)

        let failing = FakeRemote(statuses: [.object(["state": .string("error"), "error": .string("混雑")])], agenda: nil)
        hub.connect(remote: failing)
        do {
            try await hub.agenda.regenerate("2026-12-13", pollNanoseconds: 1_000)
            XCTFail("失敗を知らせる")
        } catch {
            XCTAssertEqual(error.localizedDescription, "予定を作れませんでした: 混雑")
        }
    }

    // MARK: 問題

    func testAssignmentRecordAndLabels() throws {
        let r = try json("""
        {"id":"r1","assignment_id":"as1","kind":"daily","subject":"数学","for_date":"2026-12-12","due":"2026-12-15",
         "status":"graded","source":{"ranges":["p.12-15"],"books":["青チャート"]},
         "result":{"score":7,"total":10,"weak_tags":["微分"],"items":[{"no":1,"correct":true}]},
         "content":{"self_grade":true,"goal_id":"g1","problems_markdown":"## 問1\\n**計算**せよ"}}
        """)
        let a = try XCTUnwrap(Assignment(record: r))
        XCTAssertEqual(a.displayTitle, "数学 今日の問題")
        XCTAssertEqual(a.statusLabel, "解答確認済み")
        XCTAssertEqual(a.score, 7)
        XCTAssertEqual(a.total, 10)
        XCTAssertEqual(a.weakTags, ["微分"])
        XCTAssertEqual(a.rangeText, "p.12-15、青チャート")
        XCTAssertEqual(a.goalId, "g1")
        XCTAssertEqual(a.detailLine, "今日の問題 ・ 数学 ・ 12/12に取り組む ・ 本番 12/15")
        XCTAssertEqual(a.resultItems.count, 1)
        XCTAssertEqual(PlainMarkdown.plain(a.problemsText), "問1\n計算せよ")
        XCTAssertEqual(Assignment(record: a.toRecord()), a, "キャッシュの形で往復する")
        XCTAssertNil(Assignment(record: try json(#"{"assignment_id":"x","deleted":true}"#)))
        XCTAssertNil(Assignment(record: try json(#"{"id":"r"}"#)))
        XCTAssertEqual(Assignment(record: try json(#"{"assignment_id":"y"}"#))?.status, "new")
    }

    func testTodoCountAndSections() {
        let hub = makeHub()
        let rec: (String, String, String) -> JSONValue = { id, status, forDate in
            .object(["assignment_id": .string(id), "status": .string(status), "for_date": .string(forDate)])
        }
        hub.assignments.replaceAll(records: [
            rec("late", "new", "2026-12-14"),
            rec("today", "in_progress", "2026-12-12"),
            rec("nodate", "new", ""),
            rec("sub", "submitted", "2026-12-10"),
            rec("done", "graded", "2026-12-09"),
            rec("early", "new", "2026-12-11"),
        ])
        XCTAssertEqual(hub.assignments.todoCount, 3, "今日まで（日付なしも）のやること")
        let s = hub.assignments.sections
        XCTAssertEqual(s.todo.map(\.assignmentId), ["nodate", "early", "today", "late"])
        XCTAssertEqual(s.waiting.map(\.assignmentId), ["sub"])
        XCTAssertEqual(s.graded.map(\.assignmentId), ["done"])

        // キャッシュから読み直せる。
        let again = AssignmentService(store: hub.store, now: { self.date(2026, 12, 12) }, calendar: calendar)
        XCTAssertEqual(again.items.count, 6)
    }

    // MARK: 受講予定表

    private let sapuriText = """
    {"updated":"2026-12-12T06:30:00","legend":{"done":"完了!"},
     "courses":{"zeta":{"label":"英文法","url":"https://example.invalid/c","lectures":[{"n":3,"name":"時制","status":"done"},{"n":4,"name":"助動詞"}]},
                "alpha":{"title":"システム英単語","self_only":true,"lectures":[{"n":1,"name":"12/8週: p9〜24"},{"n":2,"range":"p25〜40"}]}},
     "weeks":[
      {"start":"2026-11-30","cells":{"zeta":{"lectures":[1,2],"status":["done","done"]}}},
      {"start":"2026-12-07","label":"第2週","note":"考査前","cells":{
        "zeta":{"lectures":[3,4,5,8],"status":["done","part","todo"]},
        "alpha":{"lectures":[1,2],"status":["unknown","unknown"],"ratio":3}}},
      {"start":"bad"}
     ]}
    """

    func testParsesTheSapuriSchedule() throws {
        let s = try XCTUnwrap(SapuriSchedule.parse(text: sapuriText))
        XCTAssertEqual(s.courses.map(\.key), ["zeta", "alpha"], "サーバーが書いた順")
        XCTAssertEqual(s.weeks.count, 2)
        XCTAssertEqual(s.legendOf(.done), "完了!")
        XCTAssertEqual(s.legendOf(.todo), "未")
        let alpha = try XCTUnwrap(s.course("alpha"))
        XCTAssertEqual(alpha.displayLabel, "システム英単語")
        XCTAssertEqual(alpha.lectureTitle(1), "p9〜24", "名前の「12/8週: 」を除いた残りが範囲")
        XCTAssertEqual(alpha.lectureTitle(2), "p25〜40")
        XCTAssertEqual(alpha.lectureTitle(9), "第9回")
        XCTAssertEqual(alpha.lectureDetail(1), "")
        let zeta = try XCTUnwrap(s.course("zeta"))
        XCTAssertEqual(zeta.lectureTitle(3), "第3講")
        XCTAssertEqual(zeta.lectureDetail(3), "時制")

        let week = s.weeks[1]
        XCTAssertEqual(week.end, "2026-12-13")
        let cell = week.cell("zeta")
        XCTAssertEqual(cell.total, 4)
        XCTAssertEqual(cell.done, 1)
        XCTAssertEqual(cell.part, 1)
        XCTAssertEqual(cell.ratio, 0.25)
        XCTAssertEqual(cell.statusOf(8), .unknown, "状態が足りない講は不明")
        XCTAssertEqual(cell.overall, .part)
        XCTAssertEqual(week.cell("alpha").ratio, 1, "比は 0〜1 に収める")
        XCTAssertEqual(week.cell("alpha").overall, .unknown)
        XCTAssertEqual(s.weeks[0].cell("zeta").overall, .done)
        XCTAssertEqual(SapuriText.lectures([8, 3, 4, 5]), "第3〜5・8講")
        XCTAssertEqual(SapuriText.lectures([1, 2]), "第1・2講")
        XCTAssertEqual(SapuriText.cell(alpha, week.cell("alpha")), "p9〜24・p25〜40")

        XCTAssertEqual(s.weekOf(date: "2026-12-13")?.start, "2026-12-07")
        XCTAssertNil(s.weekOf(date: "2026-12-14"))
        XCTAssertEqual(SapuriSchedule.mondayKey(date(2026, 12, 13, 23)), "2026-12-07", "日曜は前の月曜の週")
        XCTAssertEqual(SapuriSchedule.mondayKey(date(2026, 12, 14, 0, 30)), "2026-12-14")
        XCTAssertEqual(s.currentWeekIndex(date(2026, 12, 10)), 1)
    }

    func testSapuriTextFinderPicksTheMatchingText() {
        let d = Date(timeIntervalSince1970: 0)
        let texts = [
            SapuriTextFinder.Candidate(id: "kanbun", title: "[新版] ベーシックレベル漢文-テキスト", updatedAt: d),
            SapuriTextFinder.Candidate(id: "bunpo", title: "[新版] 高1・高2 古文<文法編>-テキスト", updatedAt: d),
            SapuriTextFinder.Candidate(id: "dokkai", title: "高1・高2 古文<読解編>-テキスト", updatedAt: d),
            SapuriTextFinder.Candidate(id: "note", title: "漢文のノート", updatedAt: d),
        ]
        XCTAssertEqual(SapuriTextFinder.bestText(names: ["【新版】ベーシックレベル漢文", "漢文"], candidates: texts)?.id, "kanbun")
        XCTAssertEqual(SapuriTextFinder.bestText(names: ["高1・高2 古文＜文法編＞"], candidates: texts)?.id, "bunpo")
        XCTAssertEqual(SapuriTextFinder.bestText(names: ["古文 読解編"], candidates: texts)?.id, "dokkai")
        XCTAssertNil(SapuriTextFinder.bestText(names: ["化学基礎"], candidates: texts))
        XCTAssertEqual(SapuriTextFinder.lectureNumber(in: "漢文スタサプ第１講(基礎知識)"), 1)
        XCTAssertEqual(SapuriTextFinder.lectureNumber(in: "第 12 講"), 12)
        XCTAssertEqual(SapuriTextFinder.notePageIndex(pdfIndex: 3, pageMap: ["a": 2, "b": 3], pageIDs: ["a", "b"]), 1)
    }

    func testSapuriCarriesUnfinishedLecturesToThisWeek() throws {
        let text = sapuriText.replacingOccurrences(of: #""lectures":[1,2],"status":["done","done"]"#,
                                                   with: #""lectures":[1,2],"status":["done","todo"]"#)
        let hub = makeHub([SapuriService.scheduleKey: .string(text)], now: date(2026, 12, 10))
        let svc = hub.sapuri
        let pending = svc.pending(for: "2026-12-10")
        XCTAssertEqual(pending.map { "\($0.course.key)#\($0.n)" },
                       ["zeta#2", "zeta#3", "zeta#4", "zeta#5", "zeta#8", "alpha#1", "alpha#2"], "持ち越しは今週の分の前")
        XCTAssertEqual(pending.first?.carriedFrom, "2026-11-30")
        XCTAssertEqual(SapuriService.carriedLabel("2026-11-30"), "11/30の週から持ち越し")
        svc.setSelfReported("zeta", 2, true)
        XCTAssertFalse(svc.pending(for: "2026-12-10").contains { $0.isCarried }, "自分で済ませた講は持ち越さない")
    }

    func testSapuriSelfReportAndAgendaSection() throws {
        let hub = makeHub([SapuriService.scheduleKey: .string(sapuriText)], now: date(2026, 12, 10))
        let svc = hub.sapuri
        let pending = svc.pending(for: "2026-12-10")
        XCTAssertEqual(pending.map { "\($0.course.key)#\($0.n)" }, ["zeta#3", "zeta#4", "zeta#5", "zeta#8", "alpha#1", "alpha#2"])
        svc.setSelfReported("zeta", 4, true)
        XCTAssertTrue(svc.isSelfReported("zeta", 4))
        XCTAssertEqual(svc.checked.keys.sorted(), ["zeta#4"])
        XCTAssertEqual(svc.selfDone(try XCTUnwrap(svc.schedule).weeks[1].cell("zeta"), course: "zeta"), 1)
        let section = try XCTUnwrap(svc.agendaSection(for: "2026-12-10"))
        XCTAssertEqual(section.verified.map(\.n), [3])
        XCTAssertEqual(section.remaining.count, 5)
        XCTAssertNil(svc.agendaSection(for: "2026-12-03"), "過ぎた週は出さない")

        // 古い表は受け取らない。
        svc.receiveSchedule(try json(#"{"updated":"2026-01-01","courses":{},"weeks":[]}"#))
        XCTAssertEqual(svc.schedule?.courses.count, 2)
        svc.receiveSchedule(try json(#"{"updated":"2027-01-01","courses":{},"weeks":[]}"#))
        XCTAssertEqual(svc.schedule?.courses.count, 0)

        // 自己申告は端末どうしで新しいほう。
        let differs = svc.receiveSelfReport(try json(#"{"checked":{"alpha#1":"2026-12-10T10:00:00"},"unchecked":{"zeta#4":"2030-01-01T00:00:00"}}"#))
        XCTAssertFalse(differs, "手元にしか無い記録は残っていない")
        XCTAssertFalse(svc.isSelfReported("zeta", 4))
        XCTAssertTrue(svc.isSelfReported("alpha", 1))
    }

    // MARK: 目標の日

    func testGoalsOrderDaysLeftAndPin() throws {
        let hub = makeHub([StudyGoals.key: try json("""
        {"goals":[{"id":"b","title":"共通テスト","date":"2027-01-16"},
                  {"id":"a","title":"期末","date":"2026-12-20T00:00:00.000"},
                  {"id":"p","title":"模試","date":"2026-11-01"}],"updated":"2026-12-01T00:00:00.000Z"}
        """)])
        let goals = hub.goals
        XCTAssertEqual(goals.goals.map(\.id), ["p", "a", "b"])
        XCTAssertEqual(goals.goals[1].date, "2026-12-20")
        XCTAssertEqual(goals.goals[1].daysLeft(from: "2026-12-12"), 8)
        XCTAssertEqual(goals.goals[0].daysLeft(from: "2026-12-12"), -41)
        XCTAssertEqual(StudyGoal(id: "x", title: "x", date: "2026-12-12").daysLeft(from: "2026-12-12"), 0)
        XCTAssertEqual(goals.upcoming.map(\.id), ["a", "b"])
        XCTAssertEqual(goals.past.map(\.id), ["p"])
        XCTAssertEqual(goals.main?.id, "a", "印が無ければいちばん近い目標")

        goals.pin("b")
        XCTAssertEqual(goals.main?.id, "b")
        goals.pin("a")
        XCTAssertEqual(goals.goals.filter(\.pinned).map(\.id), ["a"], "印は1つだけ")
        goals.pin("a")
        XCTAssertTrue(goals.goals.allSatisfy { !$0.pinned }, "もう一度押すと外す")

        let added = goals.add(title: "英検", date: date(2027, 1, 25))
        XCTAssertEqual(added.date, "2027-01-25")
        XCTAssertEqual(goals.goals.last?.id, added.id)
        goals.remove(added.id)
        XCTAssertFalse(goals.goals.contains(added))
        goals.restore(added)
        XCTAssertTrue(goals.goals.contains(added))
        XCTAssertEqual(hub.store.value(StudyGoals.key)?["goals"]?.arrayValue?.last?["date"]?.stringValue, "2027-01-25")
        XCTAssertNil(hub.store.value(StudyGoals.key)?["goals"]?.arrayValue?.first?["pinned"], "印の無い目標は pinned を書かない")
    }

    func testGoalsSyncOnlyTakesNewer() throws {
        let hub = makeHub([StudyGoals.key: try json(#"{"goals":[{"id":"a","title":"A","date":"2026-12-20"}],"updated":"2026-12-05T00:00:00Z"}"#)])
        hub.receiveKV(key: StudyGoals.key, value: try json(#"{"goals":[],"updated":"2026-12-01T00:00:00Z"}"#))
        XCTAssertEqual(hub.goals.goals.count, 1, "古いものは捨てる")
        hub.receiveKV(key: StudyGoals.key, value: try json(#"{"goals":[],"updated":"2026-12-06T00:00:00Z"}"#))
        XCTAssertEqual(hub.goals.goals.count, 0)

        hub.receiveKV(key: StudyGoals.coachKey, value: try json("""
        {"goals":{"a":{"exam":"英検2級","level":"合格圏","weak":["長文"],"daily_minutes":40,"daily_menu":["単語"],"sections":{"読解":20}}}}
        """))
        let coach = try XCTUnwrap(hub.goals.coach(for: "a"))
        XCTAssertEqual(coach.exam, "英検2級")
        XCTAssertEqual(coach.weak, ["長文"])
        XCTAssertEqual(coach.dailyMinutes, "40")
        XCTAssertEqual(coach.sections, "読解 20")
        XCTAssertNil(hub.goals.coach(for: "none"))
    }

    // MARK: ブリーフと朝のまとめ

    func testBriefAndChangeBanner() throws {
        let hub = makeHub(["agenda:2026-12-12": .string(agendaJSON)])
        hub.receiveKV(key: "brief:2026-12-12", value: try json(#"{"date":"2026-12-12","headline":" 今日もいける ","praise":["a",""],"warnings":["b"]}"#))
        XCTAssertEqual(hub.briefs.todayBrief?.headline, "今日もいける")
        XCTAssertEqual(hub.briefs.todayBrief?.praise, ["a"])
        hub.receiveKV(key: "brief:2026-12-11", value: try json(#"{"headline":"日付なし"}"#))
        XCTAssertNil(hub.store.value("brief:2026-12-11"), "日付の無いブリーフは持たない")

        XCTAssertEqual(BriefChange.parseAt(.number(1_765_500_000))?.millis, 1_765_500_000_000, "秒")
        XCTAssertEqual(BriefChange.parseAt(.number(1_765_500_000_000))?.millis, 1_765_500_000_000, "ミリ秒")

        let generated = try XCTUnwrap(hub.agenda.agenda(for: "2026-12-12")?.generatedAt)
        // 予定を作る前の知らせは出さない。
        hub.receiveKV(key: "briefChange:2026-12-12", value: try json(#"{"reason":"休講","at":"2026-12-12T06:00:00.000Z"}"#))
        XCTAssertNil(hub.briefs.pendingChange(date: "2026-12-12", agendaGeneratedAt: generated))
        hub.receiveKV(key: "briefChange:2026-12-12", value: try json(#"{"reason":"休講","at":"2026-12-12T07:00:00.000Z"}"#))
        XCTAssertEqual(hub.briefs.pendingChange(date: "2026-12-12", agendaGeneratedAt: generated)?.reason, "休講")
        hub.briefs.dismiss(date: "2026-12-12")
        XCTAssertNil(hub.briefs.pendingChange(date: "2026-12-12", agendaGeneratedAt: generated))
        hub.receiveKV(key: "briefChange:2026-12-12", value: try json(#"{"reason":"時間割変更","at":"2026-12-12T08:00:00.000Z"}"#))
        XCTAssertEqual(hub.briefs.pendingChange(date: "2026-12-12", agendaGeneratedAt: generated)?.reason, "時間割変更",
                       "閉じた後の新しい知らせはまた出す")
    }

    func testPruneRemovesOldBriefs() throws {
        let hub = makeHub([
            "brief:2026-12-01": .string("{}"), "briefChange:2026-12-02": .string("{}"),
            "briefChangeDismissed:2026-12-03": .string("x"), "brief:2026-12-05": .string("{}"),
        ])
        hub.receiveKV(key: "brief:2026-12-12", value: try json(#"{"date":"2026-12-12","headline":"h"}"#))
        XCTAssertNil(hub.store.value("brief:2026-12-01"))
        XCTAssertNil(hub.store.value("briefChange:2026-12-02"))
        XCTAssertNil(hub.store.value("briefChangeDismissed:2026-12-03"))
        XCTAssertNotNil(hub.store.value("brief:2026-12-05"), "8日以内は残す")
    }

    func testMorningSummaryComposition() throws {
        let agenda = try XCTUnwrap(Agenda(json: json(agendaJSON)))
        let brief = DailyBrief(date: "2026-12-12", headline: "いい調子", praise: ["1", "2", "3", "4"], warnings: ["w1", "w2", "w3", "w4"])
        let goal = StudyGoal(id: "g", title: "期末", date: "2026-12-15")
        let s = MorningSummary.compose(brief: brief, change: nil, agenda: agenda, isChecked: { $0 == "a" },
                                       assignmentsTodo: 2, goal: goal, today: "2026-12-12",
                                       sapuriRemaining: 3, reviewDone: false)
        XCTAssertEqual(s.headline, "いい調子")
        XCTAssertEqual(s.lines.filter { $0.tone == .good }.map(\.text), ["1", "2", "3"], "ほめることは3つまで")
        XCTAssertEqual(s.lines.filter { $0.tone == .alert }.map(\.text), ["w1", "w2", "w3"])
        XCTAssertEqual(s.lines.map(\.text).dropFirst(6).first, "今日の予定 1/4 完了・次は「数学の課題」")
        XCTAssertTrue(s.lines.contains { $0.text == "やる問題が2件あります" })
        XCTAssertTrue(s.lines.contains { $0.text == "「期末」まであと3日" && $0.tone == .warning })
        XCTAssertTrue(s.lines.contains { $0.text == "今週の受講が残り3講" })
        XCTAssertEqual(s.lines.last?.text, "今日の復習（暗記マーカー）はまだです")

        let done = MorningSummary.compose(brief: nil, change: nil, agenda: agenda, isChecked: { _ in true },
                                          assignmentsTodo: 0, goal: StudyGoal(id: "g", title: "期末", date: "2026-12-12"),
                                          today: "2026-12-12", sapuriRemaining: 0, reviewDone: true)
        XCTAssertEqual(done.headline, "")
        XCTAssertEqual(done.lines.map(\.text), ["今日の予定はすべて終わりました", "今日は「期末」の日です"])

        let empty = MorningSummary.compose(brief: DailyBrief(date: "2026-12-12"), change: nil, agenda: nil, isChecked: { _ in false },
                                           assignmentsTodo: 0, goal: nil, today: "2026-12-12", sapuriRemaining: 0, reviewDone: nil)
        XCTAssertTrue(empty.isEmpty)
    }

    func testHubMorningSummaryUsesEveryService() throws {
        let hub = makeHub([
            "agenda:2026-12-12": .string(agendaJSON),
            StudyGoals.key: try json(#"{"goals":[{"id":"a","title":"期末","date":"2026-12-22"}],"updated":"x"}"#),
        ])
        hub.receiveKV(key: "brief:2026-12-12", value: try json(#"{"date":"2026-12-12","headline":"おはよう"}"#))
        let s = hub.morningSummary()
        XCTAssertEqual(s.headline, "おはよう")
        XCTAssertTrue(s.lines.contains { $0.text.hasPrefix("今日の予定 0/4 完了") })
        XCTAssertTrue(s.lines.contains { $0.text == "「期末」まであと10日" })
        XCTAssertTrue(s.lines.contains { $0.text == "今日の復習（暗記マーカー）はまだです" })
        hub.reviewDone.markReviewDone()
        XCTAssertFalse(hub.morningSummary().lines.contains { $0.text.hasPrefix("今日の復習") })
    }

    func testReviewDoneRollsOverAtMidnight() {
        let store = InMemoryAgendaKVStore([ReviewDoneService.legacyKey: .object([
            "todayReviewDone": .bool(true), "todayDate": .string("2026-12-12"),
        ])])
        var now = date(2026, 12, 12, 22)
        let svc = ReviewDoneService(store: store, now: { now }, calendar: calendar)
        XCTAssertTrue(svc.todayReviewDone, "古い保存（streak）の印を引き継ぐ")
        now = date(2026, 12, 13, 7)
        XCTAssertFalse(svc.todayReviewDone)
        svc.rolloverIfNeeded()
        XCTAssertEqual(store.value(ReviewDoneService.key)?["todayDate"]?.stringValue, "2026-12-13")
        svc.markReviewDone()
        XCTAssertTrue(svc.todayReviewDone)
    }

    func testFileStoreRoundTrips() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("agenda-test-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("kv.json")
        let store = FileAgendaKVStore(fileURL: url)
        store.set(.object(["checked": .object(["a": .string("t")])]), for: "agendaChecks:2026-12-12")
        store.saveNow()
        let deadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: url.path), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        let again = FileAgendaKVStore(fileURL: url)
        XCTAssertEqual(again.value("agendaChecks:2026-12-12")?["checked"]?["a"]?.stringValue, "t")
    }
}

/// 家のサーバーの代わり（ネットワークは使わない）。
final class FakeRemote: AgendaRemote, @unchecked Sendable {
    private let lock = NSLock()
    private var statuses: [JSONValue]
    private let agenda: JSONValue?
    private var _requests: [String] = []

    init(statuses: [JSONValue], agenda: JSONValue?) {
        self.statuses = statuses
        self.agenda = agenda
    }

    var requests: [String] { lock.withLock { _requests } }
    var isConnected: Bool { true }

    func getKV(_ key: String) async throws -> JSONValue? {
        key.hasPrefix("agenda:") ? agenda : nil
    }

    func putKV(_ key: String, _ value: JSONValue) async throws {}
    func listAssignments() async throws -> [JSONValue] { [] }

    func startAgendaJob(date: String, request: String) async throws -> String {
        lock.withLock { _requests.append("\(date)|\(request)") }
        return "job1"
    }

    func agendaJobStatus(_ job: String) async throws -> JSONValue {
        lock.withLock { statuses.isEmpty ? .object(["state": .string("done")]) : statuses.removeFirst() }
    }
}
