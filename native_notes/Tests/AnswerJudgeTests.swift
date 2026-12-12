import XCTest
@testable import PrintNoteNotes

/// 書いて答えたときの照らし合わせ（今のアプリの answer_pad_test.dart と同じ例）と、選択問題の正解の番号。
final class AnswerJudgeTests: XCTestCase {
    func testJudgeAllowsSmallDifferencesInWriting() {
        XCTAssertEqual(AnswerJudge.judge(written: "go", answer: "③ go"), true)
        XCTAssertEqual(AnswerJudge.judge(written: "3", answer: "③ go"), true)
        XCTAssertEqual(AnswerJudge.judge(written: "③", answer: "③ go"), true)
        XCTAssertEqual(AnswerJudge.judge(written: "2", answer: "③ go"), false)
        XCTAssertEqual(AnswerJudge.judge(written: "Allowed", answer: "② allowed"), true)
        XCTAssertEqual(AnswerJudge.judge(written: "enter", answer: "③ enter（to を削る）"), true)
        XCTAssertEqual(AnswerJudge.judge(written: "ムハンマド", answer: "ムハンマド（マホメット）"), true)
        XCTAssertEqual(AnswerJudge.judge(written: "マホメット", answer: "ムハンマド（マホメット）"), false,
                       "括弧の中は補足として扱う")
        XCTAssertEqual(AnswerJudge.judge(written: "過去・詠嘆", answer: "過去／詠嘆"), true)
        XCTAssertEqual(AnswerJudge.judge(written: "過去", answer: "過去／詠嘆"), true)
        XCTAssertEqual(AnswerJudge.judge(written: "advise", answer: "④ advised"), true, "少しの読み違いは許す")
        XCTAssertNil(AnswerJudge.judge(written: "", answer: "go"))
        XCTAssertEqual(AnswerJudge.judge(written: "assimilation", answer: "異化"), false)
    }

    func testNormalizeFoldsWidthCircledNumbersAndMarks() {
        XCTAssertEqual(AnswerJudge.normalize("ＡＢＣ ①「go」"), "abc1go")
        XCTAssertEqual(AnswerJudge.normalize("  "), "")
    }

    func testSimilarity() {
        XCTAssertEqual(AnswerJudge.similarity("abc", "abc"), 1)
        XCTAssertEqual(AnswerJudge.similarity("advise", "advised"), 1 - 1.0 / 7, accuracy: 1e-9)
        XCTAssertEqual(AnswerJudge.similarity("", "abc"), 0)
    }

    func testCorrectChoice() {
        func card(_ answer: String, _ choices: [String]) -> Flashcard {
            Flashcard(id: "x", front: "q", answer: answer, choices: choices)
        }
        XCTAssertEqual(AnswerJudge.correctChoice(card("③ go", ["come", "went", "go", "gone"])), 2)
        XCTAssertEqual(AnswerJudge.correctChoice(card("2. went", ["come", "went"])), 1)
        XCTAssertEqual(AnswerJudge.correctChoice(card("went", ["come", " went "])), 1)
        XCTAssertNil(AnswerJudge.correctChoice(card("gone", ["come", "went"])))
        XCTAssertNil(AnswerJudge.correctChoice(card("③ go", [])))
    }
}
