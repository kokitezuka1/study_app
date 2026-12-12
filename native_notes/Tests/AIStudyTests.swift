import CoreGraphics
import XCTest
@testable import PrintNoteNotes

/// AI を呼ぶ口の偽物（ネットにはつながない）。頼まれた中身を覚え、決めた答えを返す。
final class FakeAIStudyTransport: AIStudyTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [AIStudyRequest] = []
    private var _markerRequests: [AIMarkerSuggestionRequest] = []
    let configured: Bool
    let answer: String
    let markerAnswer: JSONValue

    init(configured: Bool = true, answer: String = "{}", markerAnswer: JSONValue = .object([:])) {
        self.configured = configured
        self.answer = answer
        self.markerAnswer = markerAnswer
    }

    var requests: [AIStudyRequest] { lock.lock(); defer { lock.unlock() }; return _requests }
    var markerRequests: [AIMarkerSuggestionRequest] { lock.lock(); defer { lock.unlock() }; return _markerRequests }

    var isConfigured: Bool { configured }

    func generate(_ request: AIStudyRequest) async throws -> String {
        lock.lock(); _requests.append(request); lock.unlock()
        return answer
    }

    func markerSuggestions(_ request: AIMarkerSuggestionRequest) async throws -> JSONValue {
        lock.lock(); _markerRequests.append(request); lock.unlock()
        return markerAnswer
    }
}

/// ページの絵の偽物（ページの id をそのまま JPEG の代わりに返す）。
struct FakeAIStudyImaging: AIStudyPageImaging {
    func jpegs(for pages: [StudyPage]) async -> [Data] {
        pages.map { Data($0.id.utf8) }
    }
}

@MainActor
final class AIStudyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_765_500_000)

    private func quizItem(_ q: String, ok: Int = 0, ng: Int = 0) -> AIQuizItem {
        var item = AIQuizItem(question: q, choices: ["A", "B", "C", "D"], correctIndex: 1, explanation: "", createdAt: now)
        item.correctCount = ok
        item.wrongCount = ng
        return item
    }

    private func document(weak: Bool) -> StudyDocument {
        var doc = StudyDocument.blank(title: "世界史プリント", now: now, id: "n1")
        doc.subject = "世界史"
        doc.pages = [StudyPage.blank(id: "p1"), StudyPage.blank(id: "p2")]
        if weak {
            doc.pages[1].stickers = [MarkerSticker(id: "s1", rect: CGRect(x: 10, y: 10, width: 100, height: 30),
                                                   color: MarkerPalette.defaultColor, extra: ["ng": .number(2)])]
        }
        return doc
    }

    // MARK: 依頼文

    func testQuizPromptMatchesFlutterText() {
        let prompt = AIStudyPrompts.quizPrompt(
            intro: AIStudyPrompts.documentQuizIntro(title: "世界史プリント", subject: ""),
            hasImages: true,
            weakItems: [quizItem("ローマ帝国の首都は？", ng: 1)],
            difficultyHint: "ヒント"
        )
        let lines = prompt.components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "暗記プリント「世界史プリント」(教科未設定)について、学習者向けの4択問題を5問作成してください。")
        XCTAssertTrue(lines[1].hasPrefix("各問題には選択肢を4つ用意し"))
        XCTAssertTrue(lines[2].hasPrefix("添付の画像は、暗記マーカー・付箋"))
        XCTAssertTrue(lines[3].hasPrefix("また、以前AIが作成した類似問題のうち"))
        XCTAssertEqual(lines[4], "- 問題: ローマ帝国の首都は？ / 正解: B")
        XCTAssertEqual(lines[5], "ヒント")
        XCTAssertTrue(prompt.hasSuffix("\n"))
    }

    func testQuizPromptWithoutImagesOrHistory() {
        let prompt = AIStudyPrompts.quizPrompt(intro: "X", hasImages: false, weakItems: [], difficultyHint: "")
        XCTAssertFalse(prompt.contains("添付の画像"))
        XCTAssertFalse(prompt.contains("苦手な分野"))
        XCTAssertEqual(prompt.components(separatedBy: "\n").filter { !$0.isEmpty }.count, 2)
    }

    func testQuizPromptListsAtMostTenWeakItems() {
        let items = (0..<15).map { quizItem("Q\($0)", ng: 1) }
        let prompt = AIStudyPrompts.quizPrompt(intro: "X", hasImages: false, weakItems: items, difficultyHint: "")
        XCTAssertEqual(prompt.components(separatedBy: "\n").filter { $0.hasPrefix("- 問題:") }.count, 10)
    }

    func testDifficultyHint() {
        XCTAssertEqual(AIStudyPrompts.difficultyHint([quizItem("a", ok: 2, ng: 2)]), "")
        XCTAssertEqual(
            AIStudyPrompts.difficultyHint([quizItem("a", ok: 8, ng: 2)]),
            "これまでの正答率が高い(直近10問中80%正解)ので、応用的でやや難しい問題を増やしてください。"
        )
        XCTAssertEqual(
            AIStudyPrompts.difficultyHint([quizItem("a", ok: 2, ng: 3)]),
            "これまでの正答率が低い(直近5問中40%正解)ので、基礎に立ち返った易しい問題を中心にしてください。"
        )
        XCTAssertEqual(AIStudyPrompts.difficultyHint([quizItem("a", ok: 3, ng: 2)]), "")
    }

    func testWrittenAndGradingPrompts() {
        let written = AIStudyPrompts.writtenPrompt(title: "化学", subject: "化学基礎", count: 5)
        XCTAssertTrue(written.hasPrefix("暗記プリント「化学」(化学基礎)の添付画像の内容を読み取り、学習者向けの記述式(自由記述)の問題を5問作成してください。\n"))
        XCTAssertTrue(written.contains("採点時に確認すべき要点(2〜4個)"))

        let grading = AIStudyPrompts.gradingPrompt(question: "Q", modelAnswer: "M", rubric: ["a", "b"], userAnswer: "U")
        XCTAssertTrue(grading.contains("問題: Q\n模範解答: M\n採点ポイント: a / b\n生徒の解答: U\n"))
        let noRubric = AIStudyPrompts.gradingPrompt(question: "Q", modelAnswer: "M", rubric: [], userAnswer: "U")
        XCTAssertFalse(noRubric.contains("採点ポイント"))
    }

    func testRequestServerBodyUsesFlutterKeys() {
        let fast = AIStudyRequest(prompt: "p", images: [Data([1, 2])], json: true, schema: "s", model: .fast, timeout: 360).serverBody()
        XCTAssertEqual(fast["prompt"] as? String, "p")
        XCTAssertEqual(fast["json"] as? Bool, true)
        XCTAssertEqual(fast["schema"] as? String, "s")
        XCTAssertEqual(fast["model"] as? String, "sonnet")
        XCTAssertEqual(fast["timeout"] as? Int, 360)
        let images = fast["images"] as? [[String: String]]
        XCTAssertEqual(images?.first?["mediaType"], "image/jpeg")
        XCTAssertEqual(images?.first?["data"], Data([1, 2]).base64EncodedString())

        let plain = AIStudyRequest(prompt: "p").serverBody()
        XCTAssertNil(plain["model"])
        XCTAssertNil(plain["json"])
        XCTAssertNil(plain["schema"])
        XCTAssertEqual(AIStudyRequest(prompt: "p", model: .light).serverBody()["model"] as? String, "haiku")
    }

    // MARK: 読み取り

    func testParseJSONObjectIgnoresSurroundingText() throws {
        let json = try AIStudyPrompts.parseJSONObject("はい。\n```json\n{\"score\": 80}\n```\n以上")
        XCTAssertEqual(json["score"]?.intValue, 80)
        XCTAssertThrowsError(try AIStudyPrompts.parseJSONObject("JSON はありません"))
        XCTAssertThrowsError(try AIStudyPrompts.parseJSONObject("{壊れた}"))
    }

    func testParseQuiz() throws {
        let text = """
        {"quizzes": [
          {"question": "Q1", "choices": ["a", "b", "c", "d"], "correctIndex": 2, "explanation": "E"},
          {"question": "Q2", "choices": ["a", "b"], "correctIndex": 9},
          {"question": "", "choices": ["a", "b"], "correctIndex": 0},
          {"question": "Q4", "choices": ["only"], "correctIndex": 0}
        ]}
        """
        let items = try AIStudyPrompts.parseQuiz(text, now: now)
        XCTAssertEqual(items.map(\.question), ["Q1", "Q2"])
        XCTAssertEqual(items[0].correctIndex, 2)
        XCTAssertEqual(items[0].correctAnswer, "c")
        XCTAssertEqual(items[0].explanation, "E")
        XCTAssertEqual(items[1].correctIndex, 0, "範囲外の番号は0にする")
        XCTAssertNotEqual(items[0].id, items[1].id)
    }

    func testParseWritten() throws {
        let text = """
        {"questions": [
          {"question": "なぜ？", "modelAnswer": "だから", "rubric": ["要点1", "要点2"]},
          {"question": "空", "modelAnswer": ""}
        ]}
        """
        let items = try AIStudyPrompts.parseWritten(text, now: now)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].modelAnswer, "だから")
        XCTAssertEqual(items[0].rubric, ["要点1", "要点2"])
    }

    func testParseGradingClampsScore() throws {
        XCTAssertEqual(try AIStudyPrompts.parseGrading("{\"score\": 150, \"feedback\": \"よい\"}"), AIGradingResult(score: 100, feedback: "よい"))
        XCTAssertEqual(try AIStudyPrompts.parseGrading("{\"score\": -5}").score, 0)
        XCTAssertEqual(try AIStudyPrompts.parseGrading("{\"score\": \"72\"}").score, 72)
        XCTAssertTrue(AIGradingResult(score: 70, feedback: "").isCorrect)
        XCTAssertFalse(AIGradingResult(score: 69, feedback: "").isCorrect)
    }

    func testParseCards() throws {
        let text = """
        {"cards": [
          {"front": " apple ", "back": "りんご", "kind": "word"},
          {"front": "首都は？", "answer": "東京"},
          {"front": "選ぶ", "back": "B", "choices": ["A", "B", "C"]},
          {"front": "apple", "back": "重複"},
          {"front": "裏なし", "back": ""},
          {"front": "qa に選択肢", "back": "x", "kind": "qa", "choices": ["x", "y"]}
        ]}
        """
        let cards = try AIStudyPrompts.parseCards(text)
        XCTAssertEqual(cards.map(\.front), ["apple", "首都は？", "選ぶ", "qa に選択肢"])
        XCTAssertEqual(cards[0].kind, "word")
        XCTAssertEqual(cards[1].back, "東京")
        XCTAssertEqual(cards[1].kind, "qa")
        XCTAssertEqual(cards[2].kind, "choice")
        XCTAssertEqual(cards[2].choices, ["A", "B", "C"])
        XCTAssertEqual(cards[3].choices, [], "qa のときは選択肢を持たない")
    }

    // MARK: ノートへの記録

    func testRecordsRoundTripInDocumentExtra() throws {
        var doc = document(weak: false)
        var item = quizItem("Q")
        item.extra["future"] = .string("keep")
        AIStudyRecords.addQuizBatch(AIQuizBatch(id: "b1", createdAt: now, items: [item]), to: &doc)
        AIStudyRecords.addQuizBatch(AIQuizBatch(id: "b2", createdAt: now, items: [quizItem("Q2")]), to: &doc)
        XCTAssertEqual(AIStudyRecords.quizBatches(doc).map(\.id), ["b2", "b1"], "新しいセットが先頭")

        let recorded = AIStudyRecords.recordQuizAnswer(itemID: item.id, correct: false, in: &doc, now: now)
        XCTAssertEqual(recorded?.wrongCount, 1)
        XCTAssertEqual(recorded?.lastWrong, true)

        // 保存の形（キー名）は今のアプリと同じ。
        guard case .array(let batches)? = doc.extra["aiQuizzes"], case .object(let b1) = batches[1],
              case .array(let items)? = b1["items"], case .object(let saved) = items[0] else {
            return XCTFail("aiQuizzes の形が違う")
        }
        XCTAssertEqual(saved["q"], .string("Q"))
        XCTAssertEqual(saved["ci"], .number(1))
        XCTAssertEqual(saved["ng"], .number(1))
        XCTAssertEqual(saved["lw"], .bool(true))
        XCTAssertEqual(saved["future"], .string("keep"))
        XCTAssertNotNil(saved["at"])

        // JSON を通しても読める。
        let data = try NoteJSON.encoder().encode(doc)
        let back = try NoteJSON.decoder().decode(StudyDocument.self, from: data)
        let reread = AIStudyRecords.quizBatches(back)
        XCTAssertEqual(reread[1].items[0].wrongCount, 1)
        XCTAssertEqual(reread[1].items[0].extra["future"], .string("keep"))

        AIStudyRecords.deleteQuizBatch(id: "b2", from: &doc)
        XCTAssertEqual(AIStudyRecords.quizBatches(doc).map(\.id), ["b1"])
    }

    func testWrittenRecordUsesThreshold() {
        var doc = document(weak: false)
        let item = AIWrittenItem(question: "Q", modelAnswer: "M", rubric: ["r"], createdAt: now)
        AIStudyRecords.addWrittenBatch(AIWrittenBatch(id: "w1", createdAt: now, items: [item]), to: &doc)
        var saved = AIStudyRecords.recordWrittenAnswer(itemID: item.id, answer: "A", score: 69, feedback: "F", in: &doc, now: now)
        XCTAssertEqual(saved?.wrongCount, 1)
        saved = AIStudyRecords.recordWrittenAnswer(itemID: item.id, answer: "A2", score: 70, feedback: "F2", in: &doc, now: now)
        XCTAssertEqual(saved?.correctCount, 1)
        XCTAssertEqual(saved?.lastWrong, false)
        let reread = AIStudyRecords.writtenBatches(doc)[0].items[0]
        XCTAssertEqual(reread.userAnswer, "A2")
        XCTAssertEqual(reread.score, 70)
        XCTAssertEqual(reread.feedback, "F2")
        guard case .array(let batches)? = doc.extra["aiWritten"], case .object(let b) = batches[0],
              case .array(let items)? = b["items"], case .object(let raw) = items[0] else {
            return XCTFail("aiWritten の形が違う")
        }
        XCTAssertEqual(raw["ma"], .string("M"))
        XCTAssertEqual(raw["rub"], .array([.string("r")]))
        XCTAssertEqual(raw["sc"], .number(70))
    }

    func testFreshWrittenItemWritesNullsLikeFlutter() {
        let item = AIWrittenItem(id: "x", question: "Q", modelAnswer: "M", createdAt: now)
        guard case .object(let o) = item.json else { return XCTFail() }
        XCTAssertEqual(o["ua"], .null)
        XCTAssertEqual(o["sc"], .null)
        XCTAssertEqual(o["fb"], .null)
        XCTAssertEqual(o["at"], .null)
    }

    // MARK: 作る（偽物の口で）

    func testGenerateQuizSendsWeakPagesAndParses() async throws {
        let transport = FakeAIStudyTransport(answer: """
        {"quizzes": [{"question": "Q", "choices": ["a", "b", "c", "d"], "correctIndex": 3, "explanation": "E"}]}
        """)
        let service = AIStudyService(transport: transport, imaging: FakeAIStudyImaging())
        let batch = try await service.generateQuiz(for: document(weak: true), now: now)
        XCTAssertEqual(batch.items.count, 1)
        XCTAssertEqual(batch.items[0].correctAnswer, "d")
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.images, [Data("p2".utf8)], "苦手な付箋のページだけ送る")
        XCTAssertEqual(request.model, .fast)
        XCTAssertTrue(request.json)
        XCTAssertEqual(request.schema, AIStudyPrompts.quizSchema)
        XCTAssertTrue(request.prompt.contains("暗記プリント「世界史プリント」(世界史)"))
        XCTAssertTrue(request.prompt.contains("添付の画像は"))
    }

    func testGenerateQuizUsesWrongAIItemsWithoutImages() async throws {
        var doc = document(weak: false)
        AIStudyRecords.addQuizBatch(AIQuizBatch(createdAt: now, items: [quizItem("前の問題", ok: 0, ng: 1)]), to: &doc)
        let transport = FakeAIStudyTransport(answer: "{\"quizzes\": [{\"question\": \"Q\", \"choices\": [\"a\", \"b\"], \"correctIndex\": 0}]}")
        let service = AIStudyService(transport: transport, imaging: FakeAIStudyImaging())
        _ = try await service.generateQuiz(for: doc, now: now)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertTrue(request.images.isEmpty)
        XCTAssertTrue(request.prompt.contains("- 問題: 前の問題 / 正解: B"))
        XCTAssertFalse(request.prompt.contains("添付の画像は"))
    }

    func testGenerateQuizErrors() async {
        let none = AIStudyService(transport: FakeAIStudyTransport(), imaging: FakeAIStudyImaging())
        do {
            _ = try await none.generateQuiz(for: document(weak: false))
            XCTFail("材料が無ければ失敗する")
        } catch {
            XCTAssertEqual(error as? AIStudyError, .nothingToGenerate)
        }
        let unconfigured = AIStudyService(transport: FakeAIStudyTransport(configured: false), imaging: FakeAIStudyImaging())
        do {
            _ = try await unconfigured.generateQuiz(for: document(weak: true))
            XCTFail("設定が無ければ失敗する")
        } catch {
            XCTAssertEqual(error as? AIStudyError, .notConfigured)
        }
    }

    func testGenerateWrittenAndGrade() async throws {
        let transport = FakeAIStudyTransport(answer: """
        {"questions": [{"question": "Q", "modelAnswer": "M", "rubric": ["a"]}], "score": 85, "feedback": "よくできた"}
        """)
        let service = AIStudyService(transport: transport, imaging: FakeAIStudyImaging())
        let doc = document(weak: false)
        let batch = try await service.generateWritten(for: doc, pages: [doc.pages[0]], now: now)
        XCTAssertEqual(batch.items.first?.modelAnswer, "M")
        XCTAssertEqual(transport.requests[0].images, [Data("p1".utf8)])
        XCTAssertEqual(transport.requests[0].schema, AIStudyPrompts.writtenSchema)

        let result = try await service.grade(batch.items[0], answer: "答え")
        XCTAssertEqual(result, AIGradingResult(score: 85, feedback: "よくできた"))
        let gradeRequest = transport.requests[1]
        XCTAssertTrue(gradeRequest.images.isEmpty, "採点は文字だけ")
        XCTAssertEqual(gradeRequest.model, .standard)
        XCTAssertTrue(gradeRequest.prompt.contains("生徒の解答: 答え"))
        XCTAssertTrue(gradeRequest.prompt.contains("採点ポイント: a"))
    }

    func testGenerateCards() async throws {
        let transport = FakeAIStudyTransport(answer: "{\"cards\": [{\"front\": \"apple\", \"back\": \"りんご\", \"kind\": \"word\"}]}")
        let service = AIStudyService(transport: transport, imaging: FakeAIStudyImaging())
        let doc = document(weak: false)
        let cards = try await service.generateCards(for: doc, pages: doc.pages, target: "全2ページ")
        XCTAssertEqual(cards, [AICardDraft(front: "apple", back: "りんご", kind: "word")])
        XCTAssertEqual(transport.requests[0].images.count, 2)
        XCTAssertTrue(transport.requests[0].prompt.contains("の全2ページの添付画像"))
        XCTAssertEqual(transport.requests[0].schema, AIStudyPrompts.cardSchema)
    }

    // MARK: 単語帳のカード（学びのたねと同じ形）

    func testCardMergeContinuesSerialAndSkipsDuplicates() {
        let existing = [Flashcard(id: "chat-n1:2", front: "old", answer: "x", no: "2", part: "main")]
        let merged = AICardDeck.merge(
            existing: existing,
            drafts: [AICardDraft(front: "old", back: "y"), AICardDraft(front: "new", back: "z", point: "p", kind: "word")],
            deckID: "chat-n1", today: "2026-12-12"
        )
        XCTAssertEqual(merged.skipped, 1)
        XCTAssertEqual(merged.added, ["chat-n1:3"])
        let card = merged.cards[1]
        XCTAssertEqual(card.no, "3")
        XCTAssertEqual(card.part, "main")
        XCTAssertEqual(card.kind, "word")
        XCTAssertEqual(card.answer, "z")
        XCTAssertEqual(card.point, "p")
        XCTAssertEqual(card.dueFrom, "2026-12-12")
    }

    func testAddCardsToStoreSharesManabiFormat() throws {
        let store = CardStore(device: "test")
        let first = AICardDeck.add([AICardDraft(front: "apple", back: "りんご", kind: "word")],
                                   noteID: "n1", noteTitle: "英単語", subject: "英語", to: store, now: now)
        XCTAssertEqual(first.deckID, "chat-n1")
        XCTAssertEqual(first.deckTitle, "英単語のカード")
        XCTAssertEqual(first.ids, ["chat-n1:1"])
        let info = try XCTUnwrap(store.decks["chat-n1"])
        XCTAssertEqual(info.title, "英単語のカード")
        XCTAssertEqual(info.style, "qa")
        XCTAssertEqual(info.parts.map(\.part), ["main"])
        XCTAssertEqual(info.parts.first?.title, "ノートのAIで追加")
        XCTAssertEqual(info.extra["source"], .string("chat"))

        let second = AICardDeck.add([AICardDraft(front: "apple", back: "重複"), AICardDraft(front: "pear", back: "なし")],
                                    noteID: "n1", noteTitle: "英単語", subject: "英語", to: store, now: now)
        XCTAssertEqual(second.ids, ["chat-n1:2"])
        XCTAssertEqual(second.skipped, 1)
        XCTAssertEqual(store.cardsOf("chat-n1").count, 2)
        XCTAssertEqual(store.decks["chat-n1"]?.parts.first?.to, 1)

        // 学びのたねの decks.js に書き出して、読み直しても同じカード id。
        let script = store.manabiScript(decks: ["chat-n1"])
        let parsed = ManabiDeckFormat.parse(script)
        XCTAssertEqual(parsed.decks.first?.cards.map(\.id), ["chat-n1:1", "chat-n1:2"])
        XCTAssertEqual(parsed.decks.first?.cards.first?.part, "main")

        AICardDeck.remove(second, from: store)
        XCTAssertEqual(store.cardsOf("chat-n1").map(\.id), ["chat-n1:1"])
        AICardDeck.remove(first, from: store)
        XCTAssertNil(store.decks["chat-n1"])
    }

    func testQuizItemBecomesChoiceCard() {
        var item = quizItem("Q")
        item.explanation = "E"
        XCTAssertEqual(AICardDeck.draft(from: item),
                       AICardDraft(front: "Q", back: "B", point: "E", kind: "choice", choices: ["A", "B", "C", "D"]))
    }

    // MARK: 暗記マーカーの候補

    private func layout() -> PageTextLayout {
        // 「明治維新は1868年」の各文字を幅10で並べた1行（y=100、高さ20）。
        let text = "明治維新は1868年"
        let chars = (0..<text.count).map { CGRect(x: 100 + Double($0) * 10, y: 100, width: 10, height: 20) }
        return PageTextLayout([TextLine(text: text, bounds: CGRect(x: 100, y: 100, width: Double(text.count) * 10, height: 20), chars: chars)])
    }

    func testLocateFindsTextIgnoringWidthAndSpaces() {
        let l = layout()
        XCTAssertEqual(l.locate(line: 0, text: "１８６８"), CGRect(x: 150, y: 100, width: 40, height: 20))
        XCTAssertEqual(l.locate(line: 0, text: "明治 維新"), CGRect(x: 100, y: 100, width: 40, height: 20))
        XCTAssertNil(l.locate(line: 0, text: "大正"))
        XCTAssertNil(l.locate(line: 3, text: "明治"))
    }

    func testParseMarkerSuggestions() {
        var page = StudyPage.blank(id: "p1")
        page.imageWidth = 1000
        page.imageHeight = 2000
        page.stickers = [MarkerSticker(id: "s", rect: CGRect(x: 500, y: 1000, width: 100, height: 40), color: 0)]
        let response: JSONValue = .object(["suggestions": .array([
            .object(["line": .number(0), "text": .string("1868"), "reason": .string("年号"), "priority": .number(1)]),
            .object(["box": .array([.number(0.1), .number(0.2), .number(0.05), .number(0.01)]), "priority": .number(9)]),
            .object(["box": .array([.number(0.5), .number(0.5), .number(0.1), .number(0.02)])]),
            .object(["line": .number(0), "text": .string("1868年")]),
            .object(["box": .array([.number(0), .number(0), .number(0.001), .number(0.0001)])]),
        ])])
        let list = MarkerSuggestions.parse(response, page: page, layout: layout(), makeID: { "id\($0)" })
        XCTAssertEqual(list.count, 2)
        // 行の文字から求めた枠を、文字の高さ×0.12 だけ広げる。
        XCTAssertEqual(list[0].rect.minX, 150 - 2.4, accuracy: 0.001)
        XCTAssertEqual(list[0].rect.width, 40 + 4.8, accuracy: 0.001)
        XCTAssertEqual(list[0].reason, "年号")
        XCTAssertEqual(list[0].priority, 1)
        // 行が無いものは AI の枠（0〜1）をページの大きさにする。
        XCTAssertEqual(list[1].rect, CGRect(x: 100, y: 400, width: 50, height: 20))
        XCTAssertEqual(list[1].priority, 3)
        XCTAssertEqual(list.map(\.id), ["id0", "id1"])
    }

    func testMarkerRequestNormalizesLinesAndStickers() {
        var page = StudyPage.blank(id: "p1")
        page.imageWidth = 1000
        page.imageHeight = 2000
        page.stickers = [MarkerSticker(id: "s", rect: CGRect(x: 500, y: 1000, width: 100, height: 40), color: 0)]
        let request = MarkerSuggestions.request(page: page, jpeg: Data([9]), title: "T", layout: layout())
        XCTAssertEqual(request.max, 12)
        XCTAssertEqual(request.lines.first?.id, 0)
        XCTAssertEqual(request.lines.first?.box, [0.1, 0.05, 0.1, 0.01])
        XCTAssertEqual(request.existing, [[0.5, 0.5, 0.1, 0.02]])
        let body = request.serverBody()
        XCTAssertEqual(body["mediaType"] as? String, "image/jpeg")
        XCTAssertEqual(body["title"] as? String, "T")
    }

    func testSuggestUsesTransport() async throws {
        let transport = FakeAIStudyTransport(markerAnswer: .object(["suggestions": .array([
            .object(["line": .number(0), "text": .string("明治維新")]),
        ])]))
        let list = try await MarkerSuggestions.suggest(page: StudyPage.blank(id: "p1"), title: "T", layout: layout(),
                                                       transport: transport, imaging: FakeAIStudyImaging())
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(transport.markerRequests.first?.image, Data("p1".utf8))
    }

    func testBandForRectMatchesFlutter() {
        let sticker = MarkerSuggestions.band(for: CGRect(x: 100, y: 200, width: 300, height: 40), color: 1, id: "b")
        XCTAssertEqual(sticker.maskWidth, 40)
        XCTAssertEqual(sticker.centerline(), [CGPoint(x: 112, y: 220), CGPoint(x: 388, y: 220)])
        XCTAssertEqual(sticker.rect, CGRect(x: 92, y: 200, width: 316, height: 40))
        // 細すぎる枠は、真ん中の1ピクセルの帯にする。
        let narrow = MarkerSuggestions.band(for: CGRect(x: 0, y: 0, width: 10, height: 40))
        XCTAssertEqual(narrow.centerline(), [CGPoint(x: 4.5, y: 20), CGPoint(x: 5.5, y: 20)])
    }

    func testSuggestionListAcceptAndReject() {
        var list = MarkerSuggestionList()
        let a = MarkerSuggestion(id: "a", rect: CGRect(x: 0, y: 0, width: 50, height: 10), text: "", reason: "", priority: 2)
        let b = MarkerSuggestion(id: "b", rect: CGRect(x: 0, y: 50, width: 50, height: 10), text: "", reason: "", priority: 2)
        let c = MarkerSuggestion(id: "c", rect: CGRect(x: 0, y: 90, width: 50, height: 10), text: "", reason: "", priority: 2)
        list.set([a, b, c], for: "p")
        list.reject("a", on: "p")
        XCTAssertEqual(list.suggestions(for: "p").map(\.id), ["b", "c"])
        XCTAssertNotNil(list.accept("b", on: "p"))
        XCTAssertNil(list.accept("b", on: "p"))
        XCTAssertEqual(list.acceptAll(on: "p").count, 1)
        XCTAssertTrue(list.isEmpty)
    }

    // MARK: 授業でわからなかったこと

    func testClassQuestionStore() throws {
        let suite = "AIStudyTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ClassQuestionStore(defaults: defaults)
        let q = store.add("  tan の加法定理  ", subject: "数学Ⅱ", noteID: "n1", page: 2, now: now)
        XCTAssertEqual(q.text, "tan の加法定理")
        XCTAssertEqual(store.open.map(\.id), [q.id])
        XCTAssertEqual(store.pendingKv().map { $0.key }, ["classQuestion:\(q.id)"])
        guard case .object(let o) = q.json else { return XCTFail() }
        XCTAssertEqual(o["note_id"], .string("n1"))
        XCTAssertEqual(o["page"], .number(2))

        // 開き直しても残っている。
        let reopened = ClassQuestionStore(defaults: defaults)
        XCTAssertEqual(reopened.byID(q.id)?.subject, "数学Ⅱ")

        store.markSent()
        store.setResolved(q.id, true, now: now.addingTimeInterval(1))
        XCTAssertTrue(store.open.isEmpty)

        // 古い kv は取り込まない。新しい kv は取り込む。
        var older = q
        older.resolved = false
        older.at = q.at - 1
        XCTAssertTrue(store.applyKv(key: "classQuestion:\(q.id)", value: older.json))
        XCTAssertTrue(store.open.isEmpty)
        var newer = q
        newer.resolved = false
        newer.at = q.at + 10_000
        store.applyKv(key: "classQuestion:\(q.id)", value: newer.json)
        XCTAssertEqual(store.open.count, 1)
        XCTAssertFalse(store.applyKv(key: "other", value: nil))
    }
}
