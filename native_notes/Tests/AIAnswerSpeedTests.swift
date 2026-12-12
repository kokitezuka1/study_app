import XCTest
@testable import PrintNoteNotes

/// 返事の速さ（送るページの範囲）・囲んで質問の送り先の設定。
final class AIAnswerSpeedTests: XCTestCase {
    func testPreferencesDefaultAndRoundTrip() {
        let defaults = UserDefaults(suiteName: "AIAnswerSpeedTests-\(UUID().uuidString)")!
        XCTAssertEqual(AIAnswerPreferences.load(defaults: defaults), AIAnswerPreferences(circleAskRoute: .noteAI, speed: .fast))
        AIAnswerPreferences.save(AIAnswerPreferences(circleAskRoute: .siri, speed: .thorough), defaults: defaults)
        XCTAssertEqual(AIAnswerPreferences.load(defaults: defaults), AIAnswerPreferences(circleAskRoute: .siri, speed: .thorough))
        defaults.set("unknown", forKey: AIAnswerPreferences.routeKey)
        XCTAssertEqual(AIAnswerPreferences.load(defaults: defaults).circleAskRoute, .noteAI)
    }

    func testThoroughSendsWholeNote() {
        let plan = NoteAIChatService.plan(question: "これは？", pageCount: 40, current: 20, existing: nil, hasHistory: false, speed: .thorough)
        XCTAssertEqual(plan.pages, 0..<30)
        XCTAssertTrue(plan.fresh)
    }

    func testFastSendsPagesAroundCurrent() {
        let plan = NoteAIChatService.plan(question: "これは？", pageCount: 40, current: 20, existing: nil, hasHistory: false, speed: .fast)
        XCTAssertEqual(plan.pages, 18..<26)
        XCTAssertTrue(plan.fresh)
        // 端では8ページに収まるよう寄せる。
        XCTAssertEqual(NoteAIChatService.window(around: 0, count: 40), 0..<8)
        XCTAssertEqual(NoteAIChatService.window(around: 39, count: 40), 32..<40)
    }

    func testSmallNoteIsAlwaysWhole() {
        let plan = NoteAIChatService.plan(question: "これは？", pageCount: 5, current: 3, existing: nil, hasHistory: false, speed: .fast)
        XCTAssertEqual(plan.pages, 0..<5)
    }

    func testWholeNoteWordsSendEverything() {
        let plan = NoteAIChatService.plan(question: "ノート全体をまとめて", pageCount: 20, current: 10, existing: 8..<16, hasHistory: true, speed: .fast)
        XCTAssertEqual(plan.pages, 0..<20)
        XCTAssertTrue(plan.fresh)
    }

    func testFollowupKeepsRangeWithoutImages() {
        let plan = NoteAIChatService.plan(question: "もう少し詳しく", pageCount: 20, current: 2, existing: 8..<16, hasHistory: true, speed: .fast)
        XCTAssertEqual(plan.pages, 8..<16)
        XCTAssertFalse(plan.fresh)
    }

    func testMentionedPageOutsideRangeWidens() {
        XCTAssertEqual(NoteAIChatService.mentionedPages("18ページの問3は？"), [18])
        XCTAssertEqual(NoteAIChatService.mentionedPages("p.4 と P12"), [4, 12])
        XCTAssertEqual(NoteAIChatService.mentionedPages("１８ページ"), [18])
        let plan = NoteAIChatService.plan(question: "18ページの問3は？", pageCount: 20, current: 10, existing: 8..<16, hasHistory: true, speed: .fast)
        XCTAssertEqual(plan.pages, 8..<18)
        XCTAssertTrue(plan.fresh)
    }

    func testPartialPromptNamesRealPageNumbers() {
        let prompt = NoteAIChatService.firstPrompt(title: "世界史", question: "q", pages: 4..<12, pageCount: 20)
        XCTAssertTrue(prompt.contains("ページ5〜12"))
        XCTAssertTrue(prompt.contains("1枚目がページ5"))
        XCTAssertEqual(NoteAIChatService.firstPrompt(title: "世界史", question: "q", pages: 0..<20, pageCount: 20),
                       NoteAIChatService.firstPrompt(title: "世界史", question: "q"))
    }

    func testCircleAskLightModel() {
        let material = CircleAskMaterial(context: .empty, ocrText: "", itemsText: "", hasImage: false, fadedOutside: false)
        let fast = CircleAskPrompt.request(material: material, history: [], question: "q", images: [], session: "s", fresh: true, model: .haiku)
        XCTAssertEqual(fast.jsonObject()["model"] as? String, "haiku")
        let normal = CircleAskPrompt.request(material: material, history: [], question: "q", images: [], session: "s", fresh: true)
        XCTAssertNil(normal.jsonObject()["model"])
    }

    func testSiriCopyTextMergesWithoutRepeats() {
        XCTAssertEqual(CircleAskSiriViewController.combinedText(ocr: "x+1=2\n答え", items: "x+1=2"), "x+1=2\n答え")
    }
}
