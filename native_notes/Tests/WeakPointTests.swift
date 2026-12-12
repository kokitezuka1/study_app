import CoreGraphics
import XCTest
@testable import PrintNoteNotes

/// 苦手の記録（付箋の記録・苦手の度合い・集計・書き出しのプロンプト・ノートの単語帳・キーボードで答える）。
@MainActor
final class WeakPointTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_780_000_000)

    private func sticker(_ id: String, ok: Int = 0, ng: Int = 0, lw: Bool = false, label: String = "",
                         rect: CGRect = CGRect(x: 100, y: 200, width: 80, height: 20)) -> MarkerSticker {
        var extra = MarkerSticker.newRecordFields
        extra["ok"] = .number(Double(ok))
        extra["ng"] = .number(Double(ng))
        extra["lw"] = .bool(lw)
        extra["label"] = .string(label)
        return MarkerSticker(id: id, rect: rect, color: MarkerPalette.defaultColor, extra: extra)
    }

    private func document(_ id: String, subject: String = "", group: String = "", stickers: [[MarkerSticker]],
                          extra: [String: FlutterJSON] = [:]) -> StudyDocument {
        var doc = StudyDocument.blank(title: "ノート\(id)", now: base, id: id)
        doc.subject = subject
        doc.group = group
        doc.pages = stickers.enumerated().map { i, list in
            var page = StudyPage.blank(id: "\(id)-p\(i)")
            page.stickers = list
            return page
        }
        doc.extra = extra
        return doc
    }

    // MARK: 付箋の記録

    func testStickerRecordReadsAndWritesDartKeys() {
        let extra: [String: JSONValue] = [
            "label": .string("鎌倉幕府"), "ok": .number(2), "ng": .number(3), "lw": .bool(true),
            "at": .string("2026-12-01T10:00:00.000"), "ss": .number(1), "due": .null,
            "fs": .number(2.5), "fd": .number(6.25), "cs": .string("review"), "reps": .number(5), "lapses": .number(1),
            "hints": .array([]),
        ]
        let r = StickerRecord(extra: extra)
        XCTAssertEqual(r.label, "鎌倉幕府")
        XCTAssertEqual(r.correct, 2)
        XCTAssertEqual(r.wrong, 3)
        XCTAssertTrue(r.lastWrong)
        XCTAssertNotNil(r.lastReviewed)
        XCTAssertNil(r.nextReview)
        XCTAssertEqual(r.memory, FsrsMemory(stability: 2.5, difficulty: 6.25))
        XCTAssertEqual(r.state, .review)
        XCTAssertEqual(r.reps, 5)
        XCTAssertEqual(r.lapses, 1)

        var out = extra
        r.write(into: &out)
        XCTAssertEqual(out["hints"], .array([]), "ほかの項目は残す")
        XCTAssertEqual(out["cs"], .string("review"))
        XCTAssertEqual(StickerRecord(extra: out), r)
    }

    func testStickerSRSCountsAndLapses() {
        var r = StickerRecord()
        StickerSRS.apply(&r, grade: .good, now: base)
        XCTAssertEqual(r.correct, 1)
        XCTAssertEqual(r.reps, 1)
        XCTAssertEqual(r.state, .review)
        XCTAssertFalse(r.lastWrong)
        XCTAssertEqual(r.lapses, 0)
        XCTAssertNotNil(r.memory)
        XCTAssertFalse(StickerSRS.isDue(r, now: base))

        StickerSRS.apply(&r, grade: .again, now: base.addingTimeInterval(86_400 * 3))
        XCTAssertEqual(r.wrong, 1)
        XCTAssertEqual(r.lapses, 1, "復習段階で「もう一度」なら忘れた回数を数える")
        XCTAssertEqual(r.state, .relearning)
        XCTAssertTrue(r.lastWrong)

        StickerSRS.apply(&r, grade: .again, now: base.addingTimeInterval(86_400 * 3 + 60))
        XCTAssertEqual(r.lapses, 1, "学び直し中の「もう一度」は数えない")
        XCTAssertEqual(r.wrong, 2)
        XCTAssertTrue(StickerSRS.isDue(StickerRecord(), now: base), "まだ出していない付箋は期限が来ている")
        XCTAssertNil(StickerSRS.retention(StickerRecord(), now: base))
    }

    func testRecordingAnAnswerUpdatesTheStickerAndAddsAReview() {
        var doc = document("n", stickers: [[sticker("s1", label: "承久の乱")]])
        let r = NoteStickerReview.record(&doc, pageID: "n-p0", stickerID: "s1", grade: .again, now: base)
        XCTAssertEqual(r?.wrong, 1)
        XCTAssertEqual(StickerRecord(sticker: doc.pages[0].stickers[0]).wrong, 1)
        let reviews = NoteReviewRecord.all(in: doc.extra)
        XCTAssertEqual(reviews.count, 1)
        XCTAssertEqual(reviews[0].stickerID, "s1")
        XCTAssertEqual(reviews[0].pageID, "n-p0")
        XCTAssertEqual(reviews[0].label, "承久の乱")
        XCTAssertFalse(reviews[0].correct)
        XCTAssertEqual(reviews[0].grade, .again)
        XCTAssertNil(NoteStickerReview.record(&doc, pageID: "n-p0", stickerID: "nope", grade: .good, now: base))
        XCTAssertEqual(NoteReviewRecord.all(in: doc.extra).count, 1)
    }

    // MARK: 苦手の度合い

    func testScoreOrdersByWrongRateAndLastWrong() {
        let mostlyWrong = WeakPointScore.score(wrong: 4, correct: 1, lastWrong: false)
        let mostlyRight = WeakPointScore.score(wrong: 1, correct: 4, lastWrong: false)
        XCTAssertGreaterThan(mostlyWrong, mostlyRight)
        XCTAssertEqual(WeakPointScore.score(wrong: 1, correct: 1, lastWrong: true),
                       WeakPointScore.score(wrong: 1, correct: 1, lastWrong: false) + 0.25, accuracy: 1e-9)
        // 1回まちがえただけより、何度もまちがえたほうが上。
        XCTAssertGreaterThan(WeakPointScore.score(wrong: 5, correct: 0, lastWrong: false),
                             WeakPointScore.score(wrong: 1, correct: 0, lastWrong: false))
        XCTAssertTrue(WeakPointScore.isWeak(wrong: 1))
        XCTAssertFalse(WeakPointScore.isWeak(wrong: 0))

        let relearning = CardProgress(stability: 2, phase: .relearning, reps: 4, lapses: 2)
        let review = CardProgress(stability: 2, phase: .review, reps: 4, lapses: 2)
        XCTAssertEqual(WeakPointScore.score(card: relearning), WeakPointScore.score(card: review) + 0.25, accuracy: 1e-9)
    }

    // MARK: 集計

    func testReportAggregatesNotesAndDecks() {
        let history = document("a", subject: "日本史", group: "定期テスト", stickers: [
            [sticker("s1", ok: 1, ng: 3, label: "承久の乱"), sticker("s2", ok: 2)],
            [sticker("s3", ng: 1, lw: true)],
        ], extra: [
            "aiQuizzes": .array([.object(["id": .string("b1"), "items": .array([
                .object(["id": .string("q1"), "q": .string("問1"), "ok": .number(0), "ng": .number(2), "lw": .bool(true)]),
                .object(["id": .string("q2"), "q": .string("問2"), "ok": .number(1), "ng": .number(0)]),
            ])])]),
        ])
        let blank = document("b", stickers: [[sticker("s4")]])
        let notes = [history, blank].map { NoteWeakData(document: $0) }

        let info = DeckInfo(id: "words", title: "英単語", subject: "英語", style: "words", count: 3)
        let deck = DeckWeakData(info: info, entries: [
            .init(card: Flashcard(id: "words:0:1", front: "abandon", answer: "捨てる"),
                  progress: CardProgress(stability: 3, phase: .relearning, reps: 5, lapses: 3)),
            .init(card: Flashcard(id: "words:0:2", front: "absorb", answer: "吸収する"),
                  progress: CardProgress(stability: 30, phase: .review, reps: 6, lapses: 2)),
            .init(card: Flashcard(id: "words:0:3", front: "accept", answer: "受け入れる"), progress: CardProgress()),
        ])

        let report = WeakPointReport.build(notes: notes, decks: [deck], now: base)
        XCTAssertEqual(report.weakStickers, 2)
        XCTAssertEqual(report.weakAi, 1)
        XCTAssertEqual(report.weakCards, 1, "定着した（安定度21日以上）カードは苦手に数えない")
        XCTAssertEqual(report.weakTotal, 4)

        XCTAssertEqual(report.bySubject.map(\.name), ["日本史", "英語", WeakPointReport.noSubject])
        let jp = report.bySubject[0]
        XCTAssertEqual(jp.weakStickers, 2)
        XCTAssertEqual(jp.totalStickers, 3)
        XCTAssertEqual(jp.weakAi, 1)
        XCTAssertEqual(jp.totalAi, 2)
        XCTAssertEqual(jp.detail, "付箋 2/3 · AI問題 1/2")
        XCTAssertEqual(report.bySubject[1].detail, "カード 1/3")
        XCTAssertEqual(report.byGroup.map(\.name), ["定期テスト", WeakPointReport.noGroup])
        XCTAssertEqual(report.byDeck.first?.weakCards, 1)
        XCTAssertEqual(report.byDeck.first?.totalCards, 3)

        XCTAssertEqual(report.items.count, 4)
        let scores = report.items.map(\.score)
        XCTAssertEqual(scores, scores.sorted(by: >), "苦手の度合いの高い順")
        let card = report.items.first { $0.kind == .card }
        XCTAssertEqual(card?.title, "abandon")
        XCTAssertEqual(card?.answer, "捨てる")
        XCTAssertEqual(card?.wrong, 3)
        XCTAssertEqual(card?.correct, 2)
        let s1 = report.items.first { $0.stickerID == "s1" }
        XCTAssertEqual(s1?.title, "承久の乱")
        XCTAssertEqual(s1?.place, "ノートa · 1ページ")
        XCTAssertEqual(s1?.pageID, "a-p0")
        XCTAssertEqual(report.items.first { $0.stickerID == "s3" }?.title, "2ページの付箋", "ラベルが無ければページで呼ぶ")
    }

    func testHistoryCountsReviewsPerDay() {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: base)
        let reviews: [NoteReviewRecord] = [
            NoteReviewRecord(stickerID: "s1", pageID: "p", at: today.addingTimeInterval(60), correct: true),
            NoteReviewRecord(stickerID: "s2", pageID: "p", at: today.addingTimeInterval(120), correct: false),
            NoteReviewRecord(stickerID: "s1", pageID: "p", at: today.addingTimeInterval(-86_400 + 60), correct: false),
            NoteReviewRecord(stickerID: "s1", pageID: "p", at: today.addingTimeInterval(-86_400 * 30), correct: false),
        ]
        let note = NoteWeakData(id: "n", title: "n", reviews: reviews)
        let days = WeakPointReport.history(notes: [note], now: today.addingTimeInterval(3_600), calendar: calendar, days: 14)
        XCTAssertEqual(days.count, 14)
        XCTAssertEqual(days.last?.day, today)
        XCTAssertEqual(days.last?.correct, 1)
        XCTAssertEqual(days.last?.wrong, 1)
        XCTAssertEqual(days[12].wrong, 1)
        XCTAssertEqual(days.reduce(0) { $0 + $1.correct + $1.wrong }, 3, "2週間より前は入れない")
    }

    func testEmptyReportAndTrashedNotes() {
        XCTAssertTrue(WeakPointReport.build(notes: [], decks: [], now: base).isEmpty)
        var doc = document("t", stickers: [[sticker("s", ng: 2)]])
        XCTAssertFalse(NoteWeakData.isTrashed(doc))
        doc.extra["trashed"] = .string("2026-12-01T00:00:00.000")
        XCTAssertTrue(NoteWeakData.isTrashed(doc))
    }

    func testJSONBridgeRoundTrip() {
        let value: JSONValue = .object(["a": .array([.number(1), .string("x"), .null, .bool(true)])])
        XCTAssertEqual(NoteJSONBridge.value(NoteJSONBridge.flutter(value)), value)
    }

    // MARK: 書き出し

    func testWeakPagesAreSortedByWrongCount() {
        let doc = document("e", stickers: [
            [sticker("a", ng: 1), sticker("b", ng: 4), sticker("c"), sticker("d", ng: 4)],
            [sticker("e")],
        ])
        let pages = WeakPage.collect(doc)
        XCTAssertEqual(pages.count, 1, "まちがえた付箋の無いページは入れない")
        XCTAssertEqual(pages[0].stickers.map(\.sticker.id), ["b", "d", "a"])
    }

    func testPromptListsPagesAndCards() {
        let doc = document("e", subject: "日本史", stickers: [[sticker("a", ok: 1, ng: 2, label: "御成敗式目"), sticker("b", ng: 1)]])
        let page = WeakPage.collect(doc)[0]
        let card = WeakItem(id: "card:x", kind: .card, title: "abandon", place: "英単語", subject: "英語", wrong: 3,
                            correct: 1, score: 1, answer: "捨てる")
        let text = WeakPointExporter.prompt(title: doc.title, subject: doc.subject, pages: [("page_1.jpg", page)], cards: [card])
        XCTAssertTrue(text.hasPrefix("以下は「ノートe」(日本史) の苦手分析用データです。"))
        XCTAssertTrue(text.contains("[page_1.jpg] ノートe 1ページ"))
        XCTAssertTrue(text.contains("  - ① 御成敗式目: 不正解 2回 / 正解 1回"))
        XCTAssertTrue(text.contains("  - ② (ラベル未設定): 不正解 1回 / 正解 0回"))
        XCTAssertTrue(text.contains("--- 単語帳の苦手なカード ---"))
        XCTAssertTrue(text.contains("abandon → 捨てる: 不正解 3回 / 正解 1回（英単語）"))
        XCTAssertTrue(WeakPointExporter.prompt(title: "t", subject: "", pages: [], cards: [card]).contains("(教科未設定)"))
        XCTAssertEqual(WeakPointExporter.marker(1), "①")
        XCTAssertEqual(WeakPointExporter.marker(20), "⑳")
        XCTAssertEqual(WeakPointExporter.marker(21), "(21)")
        XCTAssertEqual(WeakPointExporter.safeName("a/b:c?"), "a_b_c_")
    }

    func testExportWithOnlyCardsWritesThePrompt() throws {
        let card = WeakItem(id: "card:x", kind: .card, title: "abandon", place: "英単語", subject: "英語", wrong: 3,
                            correct: 1, score: 1, answer: "捨てる")
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let export = try XCTUnwrap(WeakPointExporter.export(title: "英単語", subject: "英語", pages: [], cards: [card],
                                                            imageDirectory: temp, pdfDirectory: temp, base: temp, now: base))
        XCTAssertEqual(export.imageCount, 0)
        XCTAssertEqual(export.files.map(\.lastPathComponent), ["prompt.txt"])
        XCTAssertEqual(try String(contentsOf: export.files[0], encoding: .utf8), export.prompt)
        XCTAssertNil(try WeakPointExporter.export(title: "x", subject: "", pages: [], cards: [],
                                                  imageDirectory: temp, pdfDirectory: temp, base: temp))
    }

    // MARK: ノートの単語帳

    func testVocabularyRoundTripAndEdit() {
        let json: JSONValue = .object([
            "id": .string("v1"), "word": .string("abandon"), "meaning": .string("捨てる"), "reading": .string(""),
            "example": .string("abandon a plan"), "pageId": .string("n-p0"),
            "sourceRect": .array([.number(1), .number(2), .number(3), .number(4)]),
            "created": .string("2026-12-01T10:00:00.000"), "future": .string("keep"),
        ])
        let entry = try? XCTUnwrap(NoteVocabularyEntry(json: json))
        XCTAssertEqual(entry?.sourceRect, CGRect(x: 1, y: 2, width: 3, height: 4))
        XCTAssertEqual(entry?.json.objectValue?["future"], .string("keep"))
        XCTAssertEqual(entry?.json.objectValue?["pageId"], .string("n-p0"))

        var doc = document("n", stickers: [[]])
        NoteVocabulary.write([entry].compactMap { $0 }, into: &doc)
        XCTAssertEqual(NoteVocabulary.entries(in: doc), [entry].compactMap { $0 })

        let same = NoteVocabulary.edited(entry, word: " abandon ", reading: "", meaning: " 見捨てる ", example: "", pageID: nil)
        XCTAssertEqual(same?.meaning, "見捨てる")
        XCTAssertNotNil(same?.sourceRect, "単語が同じなら場所は残す")
        let changed = NoteVocabulary.edited(entry, word: "abandoned", reading: "", meaning: "", example: "", pageID: nil)
        XCTAssertNil(changed?.sourceRect, "単語を変えたら場所を消す")
        XCTAssertNil(NoteVocabulary.edited(nil, word: "  ", reading: "", meaning: "", example: "", pageID: nil))
        let added = NoteVocabulary.edited(nil, word: "absorb", reading: "", meaning: "吸収する", example: "", pageID: "n-p0")
        XCTAssertEqual(added?.pageID, "n-p0")
    }

    func testVocabularyBecomesADeck() {
        let doc = document("n", subject: "英語", stickers: [[], []])
        let entries = [
            NoteVocabularyEntry(id: "v1", word: "abandon", meaning: "捨てる", reading: "", example: "ex", pageID: "n-p1"),
            NoteVocabularyEntry(id: "v2", word: "東風", meaning: "", reading: "こち"),
        ]
        let deck = NoteVocabulary.deck(for: doc, entries: entries)
        XCTAssertEqual(deck.info.id, "vocab-n")
        XCTAssertEqual(deck.info.subject, "英語")
        XCTAssertEqual(deck.info.count, 2)
        XCTAssertEqual(deck.cards.map(\.id), ["vocab-n:0:v1", "vocab-n:0:v2"])
        XCTAssertEqual(deck.cards[0].page, 2)
        XCTAssertEqual(deck.cards[0].point, "ex")
        XCTAssertEqual(deck.cards[1].answer, "こち", "意味が無ければ読みを答えにする")
    }

    // MARK: キーボードで答える

    func testTypedAnswerTexts() {
        XCTAssertEqual(TypedAnswerText.wordCount("I don't know a well-known café."), 6)
        XCTAssertEqual(TypedAnswerText.wordCount("日本語だけ"), 0)
        XCTAssertEqual(TypedAnswerText.englishKind("free", words: 80).how, "英語で約80語で書いてください")
        XCTAssertEqual(TypedAnswerText.englishKind("free", words: nil).how, "英語で書いてください")
        XCTAssertEqual(TypedAnswerText.englishKind("en2ja", words: nil).name, "英文和訳")
        XCTAssertEqual(TypedAnswerText.englishKind("other", words: nil).name, "")
        XCTAssertEqual(TypedAnswerText.label(TypedAnswerItem(no: "", prompt: "p"), index: 2), "(3)")
        XCTAssertEqual(TypedAnswerText.label(TypedAnswerItem(no: "1", prompt: "p", englishType: "ja2en"), index: 0), "1 和文英訳")
        XCTAssertEqual(TypedAnswerText.label(TypedAnswerItem(no: "1 英作文", prompt: "p", englishType: "free"), index: 0), "1 英作文")
        let free = TypedAnswerItem(no: "1", prompt: "p", englishType: "free", words: 50)
        XCTAssertEqual(TypedAnswerText.countLabel(free, text: "one two three"), "3 / 50語")
        XCTAssertTrue(TypedAnswerText.writesEnglish(free))
        XCTAssertFalse(TypedAnswerText.writesEnglish(TypedAnswerItem(no: "1", prompt: "p", englishType: "en2ja")))
        XCTAssertEqual(TypedAnswerText.placeholder(TypedAnswerItem(no: "1", prompt: "p"), translation: true), "訳を入力")
    }

    func testTypedAnswerDrafts() throws {
        let suite = "typed-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let drafts = TypedAnswerDrafts(defaults: defaults)
        XCTAssertNil(drafts.read("a1"))
        drafts.write("a1", ["1": "answer"])
        XCTAssertEqual(drafts.read("a1"), ["1": "answer"])
        XCTAssertEqual(drafts.key("a1"), "typedDraft:a1")
        drafts.clear("a1")
        XCTAssertNil(drafts.read("a1"))
    }
}
