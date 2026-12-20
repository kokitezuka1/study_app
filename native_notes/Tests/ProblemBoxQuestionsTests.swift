import XCTest
@testable import PrintNoteNotes

final class ProblemBoxQuestionsTests: XCTestCase {
    func testSplitsQuestionsAndFindsKatakanaChoices() {
        let md = """
        次の問いに答えよ。
        問1 正しいものを選べ。
        ア. 1192年  イ. 1185年  ウ. 1203年
        問2 鎌倉幕府を開いたのは誰か。
        """
        let qs = ProblemBoxQuestions.parse(md)
        XCTAssertEqual(qs.count, 2)
        XCTAssertEqual(qs[0].label, "問1")
        XCTAssertEqual(qs[0].choices.map(\.mark), ["ア", "イ", "ウ"])
        XCTAssertEqual(qs[0].choices[1].body, "1185年")
        XCTAssertFalse(qs[1].hasChoices)
    }

    func testCircledChoicesOnSeparateLines() {
        let qs = ProblemBoxQuestions.parse("(1) 酸はどれか。\n① NaOH\n② HCl\n③ NaCl")
        XCTAssertEqual(qs.count, 1)
        XCTAssertEqual(qs[0].choices.map(\.mark), ["①", "②", "③"])
        XCTAssertEqual(qs[0].choices[1].body, "HCl")
    }

    func testAnswerTextJoinsByLabel() {
        let qs = ProblemBoxQuestions.parse("問1 a\nア. x イ. y\n問2 b")
        XCTAssertEqual(ProblemBoxQuestions.answerText(qs, answers: [0: "イ", 1: "源頼朝"]), "問1: イ\n問2: 源頼朝")
    }

    func testNoChoicesInPlainSentence() {
        XCTAssertTrue(ProblemBoxQuestions.choices(in: "Aさんは駅へ行った。Bさんは家にいた。").isEmpty)
    }
}
