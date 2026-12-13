import CoreGraphics
import XCTest
@testable import PrintNoteNotes

/// 覚える・解くの残り（duet/memorize）: 暗記モードの始め方、四角の付箋、単語帳の場所探し、
/// 採点で×だった問題の束、キーボードで答える、勉強の小さな記録（cardTime・lookupWord）、文字の読み取りの言語。
@MainActor
final class MemorizeExtrasTests: XCTestCase {
    // MARK: 暗記モードの始め方

    private func restored(total: Int, answered: Int, finished: Bool = false) -> QuizProgress.Restored {
        let round = (0..<total).map { "s\($0)" }
        var answers: [String: Bool] = [:]
        for id in round.prefix(answered) { answers[id] = true }
        return QuizProgress.Restored(round: round, answers: answers, wrong: [], index: answered, roundNo: 1, finished: finished)
    }

    func testScopeKeysMatchFlutterAndSeparateNg() {
        XCTAssertEqual(QuizProgress.keyForNote("n1", scope: .all), "quizProgress:n1:all")
        XCTAssertEqual(QuizProgress.keyForNote("n1", scope: .lastWrong), "quizProgress:n1:weak")
        XCTAssertEqual(QuizProgress.keyForNote("n1", scope: .weak), "quizProgress:n1:ng")
        XCTAssertEqual(QuizProgress.keyForNote("n1", scope: .all), QuizProgress.keyForNote("n1", weak: false))
    }

    func testScopeIncludesUsesLastWrongAndNg() {
        var once = StickerRecord()
        once.wrong = 1
        once.lastWrong = false
        var last = StickerRecord()
        last.wrong = 2
        last.lastWrong = true
        let fresh = StickerRecord()
        XCTAssertTrue(StickerQuizScope.all.includes(fresh))
        XCTAssertFalse(StickerQuizScope.lastWrong.includes(once))
        XCTAssertTrue(StickerQuizScope.lastWrong.includes(last))
        XCTAssertTrue(StickerQuizScope.weak.includes(once))
        XCTAssertFalse(StickerQuizScope.weak.includes(fresh))
    }

    func testStartOptionsWithoutResumeOffersAllAndLastWrong() {
        let rows = StickerQuizStart.options(allCount: 8, lastWrongCount: 0, resumeAll: nil, resumeLastWrong: nil, fromRecords: nil)
        XCTAssertEqual(rows.map(\.kind), [.fresh(.all), .fresh(.lastWrong)])
        XCTAssertEqual(rows[0].subtitle, "8枚")
        XCTAssertFalse(rows[1].enabled, "×だった付箋が0枚なら選べない")
    }

    func testStartOptionsResumePrefixesOnlyWhenBoth() {
        let one = StickerQuizStart.options(allCount: 10, lastWrongCount: 3, resumeAll: restored(total: 10, answered: 4),
                                           resumeLastWrong: nil, fromRecords: restored(total: 10, answered: 2))
        XCTAssertEqual(one.map(\.kind), [.resume(.all), .fresh(.all), .fresh(.lastWrong)])
        XCTAssertEqual(one[0].subtitle, "残り6枚・10枚中")

        let both = StickerQuizStart.options(allCount: 10, lastWrongCount: 3, resumeAll: restored(total: 10, answered: 4),
                                            resumeLastWrong: restored(total: 3, answered: 1), fromRecords: nil)
        XCTAssertEqual(both.map(\.kind), [.resume(.all), .resume(.lastWrong), .fresh(.all), .fresh(.lastWrong)])
        XCTAssertTrue(both[0].subtitle.hasPrefix("すべての付箋・"))
        XCTAssertTrue(both[1].subtitle.hasPrefix("×だった付箋・"))
        XCTAssertTrue(both[3].enabled)
    }

    func testStartOptionsFromRecordsOnlyWithoutSavedResume() {
        let rows = StickerQuizStart.options(allCount: 5, lastWrongCount: 1, resumeAll: restored(total: 5, answered: 5, finished: true),
                                            resumeLastWrong: nil, fromRecords: restored(total: 5, answered: 2))
        XCTAssertEqual(rows.first?.kind, .resumeFromRecords, "終わった周は続きにならず、記録からの続きを出す")
        XCTAssertNil(StickerQuizStart.resumable(restored(total: 4, answered: 4)))
    }

    // MARK: 四角の付箋

    func testRectangleStickerIsClippedAndHasRecordFields() throws {
        let page = CGSize(width: 200, height: 100)
        let sticker = try XCTUnwrap(MarkerSticker.rectangle(from: CGPoint(x: 150, y: 80), to: CGPoint(x: 250, y: 20),
                                                            pageSize: page, scale: 1, color: 0xFF112233, id: "r1"))
        XCTAssertEqual(sticker.rect, CGRect(x: 150, y: 20, width: 50, height: 60))
        XCTAssertFalse(sticker.isBand)
        XCTAssertNil(sticker.mask)
        XCTAssertEqual(sticker.extra["cs"], .string("newCard"))
        XCTAssertEqual(sticker.id, "r1")
    }

    func testRectangleStickerTooSmallOnScreenIsNil() {
        let page = CGSize(width: 1000, height: 1000)
        // 画像座標で 30 でも、画面で 0.25 倍なら 7.5pt しかない。
        XCTAssertNil(MarkerSticker.rectangle(from: .zero, to: CGPoint(x: 30, y: 30), pageSize: page, scale: 0.25, color: 0))
        XCTAssertNotNil(MarkerSticker.rectangle(from: .zero, to: CGPoint(x: 40, y: 40), pageSize: page, scale: 0.25, color: 0))
    }

    func testBandCoveringRectSpansTheWord() {
        let word = CGRect(x: 100, y: 50, width: 80, height: 20)
        let band = MarkerSticker.band(covering: word, color: 0, id: "b")
        XCTAssertTrue(band.isBand)
        XCTAssertEqual(band.maskWidth, 20)
        XCTAssertTrue(band.rect.insetBy(dx: -0.01, dy: -0.01).contains(word))
        XCTAssertEqual(band.rect.midY, word.midY, accuracy: 0.001)
    }

    func testMarkerShapeModeDefaultsToBand() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "MemorizeExtrasTests.shape"))
        defaults.removePersistentDomain(forName: "MemorizeExtrasTests.shape")
        XCTAssertEqual(MarkerShapeMode.load(defaults), .band)
        MarkerShapeMode.save(.rectangle, defaults)
        XCTAssertEqual(MarkerShapeMode.load(defaults), .rectangle)
    }

    // MARK: 単語帳の場所探し

    private func line(_ text: String, x: CGFloat = 0, y: CGFloat = 100, charWidth: CGFloat = 10, height: CGFloat = 20) -> TextLine {
        let chars = (0..<text.count).map { CGRect(x: x + CGFloat($0) * charWidth, y: y, width: charWidth, height: height) }
        return TextLine(text: text, bounds: CGRect(x: x, y: y, width: CGFloat(text.count) * charWidth, height: height), chars: chars)
    }

    func testPaddedFollowsFlutterPaddingAndClipsToPage() {
        let page = CGSize(width: 1000, height: 1400)
        // 高さ 20 × 0.16 = 3.2（幅の 0.002〜0.012 = 2〜12 の間）。
        let r = VocabularyLocator.padded(CGRect(x: 100, y: 100, width: 50, height: 20), pageSize: page)
        XCTAssertEqual(r.minX, 96.8, accuracy: 0.001)
        XCTAssertEqual(r.height, 26.4, accuracy: 0.001)
        // 小さい文字は幅の 0.002 まで広げる。
        let small = VocabularyLocator.padded(CGRect(x: 100, y: 100, width: 10, height: 5), pageSize: page)
        XCTAssertEqual(small.minX, 98, accuracy: 0.001)
        // ページの端で切る。
        let edge = VocabularyLocator.padded(CGRect(x: 0, y: 0, width: 10, height: 20), pageSize: page)
        XCTAssertEqual(edge.minX, 0)
        XCTAssertEqual(edge.minY, 0)
    }

    func testHitsFindWordAcrossPagesWithLine() {
        let p1 = StudyPage(id: "p1", imageKey: "", imageWidth: 1000, imageHeight: 1400)
        let p2 = StudyPage(id: "p2", imageKey: "", imageWidth: 1000, imageHeight: 1400)
        let layouts = [
            "p1": PageTextLayout([line("an apple a day")]),
            "p2": PageTextLayout([line("green apple pie", y: 300)]),
        ]
        let hits = VocabularyLocator.hits("apple", pages: [p1, p2], layouts: layouts)
        XCTAssertEqual(hits.map(\.pageID), ["p1", "p2"])
        XCTAssertEqual(hits[0].pageIndex, 0)
        XCTAssertEqual(hits[1].line, "green apple pie")
        // "apple" は 4〜8 文字目（10 ずつ）。余白 3.2 を足す。
        XCTAssertEqual(hits[0].rect.minX, 30 - 3.2, accuracy: 0.001)
        XCTAssertEqual(hits[0].rect.maxX, 80 + 3.2, accuracy: 0.001)
        XCTAssertEqual(VocabularyLocator.hits("apple", pages: [p1, p2], layouts: layouts, limit: 1).count, 1)
        XCTAssertNil(VocabularyLocator.locate("banana", page: p1, layout: layouts["p1"]))
    }

    // MARK: 採点で×だった問題の束

    private func gradedAssignment() -> Assignment {
        var a = Assignment(assignmentId: "a1", kind: "practice", subject: "数学", title: "二次関数の小テスト", status: "graded")
        a.result = [
            "score": .number(1), "total": .number(3),
            "items": .array([
                .object(["no": .string("1"), "tag": .string("平方完成"), "correct": .bool(true), "comment": .string("")]),
                .object(["no": .string("2"), "tag": .string("頂点"), "correct": .bool(false),
                         "comment": .string("符号の間違い"), "model": .string("(1, -2)")]),
                .object(["no": .number(3), "tag": .string("最大最小"), "correct": .bool(false), "comment": .string("")]),
                .object(["no": .string("4"), "tag": .string("未採点")]),
            ]),
        ]
        a.content = [
            "problems_markdown": .string("# 小テスト\n1. y=x^2 を平方完成せよ\n\n(2) y=x^2-2x-1 の頂点を求めよ\n(3) 最大値を求めよ"),
            "answers_markdown": .string("1. y=x^2\n2. (1,-2)\n3. 最大値は 4"),
        ]
        return a
    }

    func testWrongItemsAreOnlyExplicitFalse() {
        XCTAssertEqual(GradingMistakes.wrongItems(of: gradedAssignment()).count, 2)
    }

    func testDeckIDAndTitle() {
        XCTAssertEqual(GradingMistakes.deckID(subject: "数学"), "grading-数学")
        XCTAssertEqual(GradingMistakes.deckID(subject: ""), "grading-general")
        XCTAssertEqual(GradingMistakes.deckID(subject: "数学 I:A"), "grading-数学-I-A")
        XCTAssertEqual(GradingMistakes.deckTitle(subject: "数学"), "数学の間違えた問題")
        XCTAssertEqual(GradingMistakes.deckTitle(subject: ""), "間違えた問題")
    }

    func testSectionExtractsNumberedProblem() {
        let md = "# 小テスト\n1. y=x^2 を平方完成せよ\n\n(2) y=x^2-2x-1 の頂点を求めよ\n(3) 最大値を求めよ\n10. 別の問題"
        XCTAssertEqual(GradingMistakes.section(no: "2", in: md), "(2) y=x^2-2x-1 の頂点を求めよ")
        XCTAssertEqual(GradingMistakes.section(no: "1", in: md), "1. y=x^2 を平方完成せよ")
        XCTAssertEqual(GradingMistakes.section(no: "10", in: md), "10. 別の問題")
        XCTAssertEqual(GradingMistakes.section(no: "7", in: md), "")
    }

    func testCardsFromWrongItems() {
        let cards = GradingMistakes.cards(for: gradedAssignment(), deckID: "grading-数学", dueFrom: "2026-12-14")
        XCTAssertEqual(cards.map(\.id), ["grading-数学:a1:2", "grading-数学:a1:3"])
        XCTAssertEqual(cards[0].no, "2")
        XCTAssertTrue(cards[0].front.hasPrefix("二次関数の小テスト  2\n(2) y=x^2-2x-1"))
        XCTAssertEqual(cards[0].answer, "(1, -2)", "模範解答があればそれを裏に")
        XCTAssertTrue(cards[0].point.contains("符号の間違い"))
        XCTAssertTrue(cards[0].point.contains("弱点: 頂点"))
        XCTAssertEqual(cards[1].answer, "3. 最大値は 4", "模範解答が無ければ解答の文から")
        XCTAssertEqual(cards[1].dueFrom, "2026-12-14")
        XCTAssertEqual(cards[1].part, "main")
        XCTAssertEqual(cards[1].kind, "qa")
    }

    func testMergeSkipsExistingAndAddPutsDeckInStore() throws {
        let made = GradingMistakes.cards(for: gradedAssignment(), deckID: "d", dueFrom: "")
        let merged = GradingMistakes.merge(existing: [made[0]], new: made)
        XCTAssertEqual(merged.added, [made[1].id])
        XCTAssertEqual(merged.cards.count, 2)

        let info = GradingMistakes.deckInfo(subject: "数学", count: 2, now: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(info.mistakes)
        XCTAssertEqual(info.style, "qa")
        XCTAssertEqual(info.parts.first?.part, "main")
        XCTAssertEqual(info.parts.first?.count, 2)
        XCTAssertEqual(info.extra["source"], .string("grading"))
    }

    func testNextDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let now = Date(timeIntervalSince1970: 1_797_000_000) // 2026-12-10 頃
        let today = CardDates.dateKey(now, calendar: calendar)
        let next = GradingMistakes.nextDay(after: now, calendar: calendar)
        XCTAssertNotEqual(today, next)
        XCTAssertEqual(next.count, 10)
    }

    // MARK: キーボードで答える

    func testTypedAnswerForQuestionAndChoices() {
        let qa = Flashcard(id: "c1", front: "りんご", answer: "apple")
        XCTAssertEqual(TypedAnswer.judge("apple", card: qa), true)
        XCTAssertEqual(TypedAnswer.judge("  Apple ", card: qa), true)
        XCTAssertEqual(TypedAnswer.judge("banana", card: qa), false)
        XCTAssertNil(TypedAnswer.judge("   ", card: qa))

        let choice = Flashcard(id: "c2", front: "首都は？", answer: "2", kind: "choice", choices: ["大阪", "東京", "京都"])
        XCTAssertEqual(TypedAnswer.judge("2", card: choice), true)
        XCTAssertEqual(TypedAnswer.judge("２", card: choice), true, "全角の数字も番号")
        XCTAssertEqual(TypedAnswer.judge("1", card: choice), false)
        XCTAssertEqual(TypedAnswer.judge("9", card: choice), false)
        XCTAssertEqual(TypedAnswer.judge("東京", card: choice), true)
    }

    // MARK: 勉強の小さな記録

    func testLookupWordOfFollowsFlutterRule() {
        XCTAssertEqual(StudyLookupWord.word(of: "  Apple, "), "apple")
        XCTAssertEqual(StudyLookupWord.word(of: "look\nforward to"), "look forward to")
        XCTAssertEqual(StudyLookupWord.word(of: "don't"), "don't")
        XCTAssertNil(StudyLookupWord.word(of: "りんご"))
        XCTAssertNil(StudyLookupWord.word(of: "one two three four five six seven"), "7語以上は文なので入れない")
        XCTAssertEqual(StudyLookupWord.context(String(repeating: "a ", count: 400)).count, 300)
    }

    private func freshDefaults(_ name: String) throws -> UserDefaults {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testCardTimeAccumulatesPerDayAndDeckWithCap() throws {
        let store = StudyLogStore(defaults: try freshDefaults("MemorizeExtrasTests.time"))
        let day = Date(timeIntervalSince1970: 1_797_000_000)
        store.addStudyTime(deck: "eng", millis: 5_000, at: day)
        store.addStudyTime(deck: "eng", millis: 120_000, at: day)
        store.addStudyTime(deck: "math", millis: 0, at: day)
        XCTAssertEqual(store.studyTime(on: day), ["eng": 65_000], "1枚は60秒で頭打ち・0は足さない")
        XCTAssertTrue(store.hasPending)

        let kv = store.pendingKv(device: "iPad", titles: { $0 == "eng" ? "英単語" : nil }, now: day)
        XCTAssertEqual(kv.count, 1)
        let key = "cardTime:\(StudyLogStore.dayKey(day)):iPad"
        XCTAssertEqual(kv[0].key, key)
        guard case .object(let o) = kv[0].value else { return XCTFail("object のはず") }
        XCTAssertEqual(o["totalMs"], .number(65_000))
        XCTAssertEqual(o["decks"], .object(["eng": .number(65_000)]))
        XCTAssertEqual(o["titles"], .object(["eng": .string("英単語")]))
        XCTAssertEqual(o["date"], .string(StudyLogStore.dayKey(day)))
        store.markSent()
        XCTAssertFalse(store.hasPending)
        XCTAssertEqual(store.studyTime(on: day), ["eng": 65_000], "送っても端末の記録は残る（その日の合計で上書きする）")
    }

    func testLookupRecordsCountAndPendingKv() throws {
        let store = StudyLogStore(defaults: try freshDefaults("MemorizeExtrasTests.lookup"))
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        XCTAssertNil(store.recordLookup("りんご"))
        XCTAssertEqual(store.recordLookup("Apple", context: "an apple a day", now: now), "apple")
        XCTAssertEqual(store.recordLookup("apple", now: now), "apple")
        XCTAssertEqual(store.lookupCounts(), ["apple": 2])
        let kv = store.pendingKv(device: "iPad", titles: { _ in nil }, now: now)
        XCTAssertEqual(kv.map(\.key), ["lookupWord:apple"])
        guard case .object(let o) = kv[0].value else { return XCTFail("object のはず") }
        XCTAssertEqual(o["word"], .string("apple"))
        XCTAssertEqual(o["count"], .number(2))
        XCTAssertEqual(o["at"], .number(Double(now.millis)))
        XCTAssertEqual(o["date"], .string(CardDates.dateKey(now)))
    }

    func testDayKeyFormat() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(StudyLogStore.dayKey(Date(timeIntervalSince1970: 0), calendar: calendar), "19700101")
    }

    // MARK: 文字の読み取りの言語

    func testRecognitionLanguagesFollowFlutterSetting() throws {
        XCTAssertEqual(RecognitionLanguage.en.languages(), ["en-US"])
        XCTAssertEqual(RecognitionLanguage.ja.languages(), ["ja-JP", "en-US"])
        XCTAssertEqual(RecognitionLanguage.zh.languages(), ["zh-Hans", "en-US"])
        XCTAssertEqual(RecognitionLanguage.ko.languages(), ["ko-KR", "en-US"])
        XCTAssertEqual(RecognitionLanguage.auto.languages(preferred: "en-GB"), ["en-US", "ja-JP"])
        XCTAssertEqual(RecognitionLanguage.auto.languages(preferred: "ja-JP"), ["ja-JP", "en-US"])

        let defaults = try freshDefaults("MemorizeExtrasTests.lang")
        XCTAssertEqual(RecognitionLanguage.load(defaults), .auto)
        RecognitionLanguage.save(.ko, defaults)
        XCTAssertEqual(RecognitionLanguage.load(defaults), .ko)
        RecognitionLanguage.save(.auto, defaults)
        XCTAssertNil(defaults.string(forKey: RecognitionLanguage.defaultsKey))
    }

    // MARK: 長い処理の知らせ

    func testActivityItemClampsAndFinishes() {
        let center = ActivityCenter()
        let item = center.begin("読んでいます", progress: 2)
        XCTAssertEqual(item.progress, 1)
        item.update("読んでいます 1/2", progress: 0.5)
        XCTAssertEqual(item.label, "読んでいます 1/2")
        XCTAssertEqual(item.progress, 0.5)
        item.update(progress: nil)
        XCTAssertNil(item.progress)
        XCTAssertEqual(center.items.count, 1)
        item.finish()
        item.finish()
        XCTAssertTrue(center.items.isEmpty)
        XCTAssertTrue(item.isFinished)
    }
}
