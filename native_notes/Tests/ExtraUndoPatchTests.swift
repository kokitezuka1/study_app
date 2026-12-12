import XCTest
@testable import PrintNoteNotes

/// ページの操作を元に戻す時の extra の差分（操作が変えたキーだけを戻し、ほかのキーは今のまま残す）。
final class ExtraUndoPatchTests: XCTestCase {
    private let outlineBefore: FlutterJSON = .array([.object(["id": .string("o1"), "page": .string("p0"), "title": .string("ページ 1")])])
    private let outlineAfter: FlutterJSON = .array([
        .object(["id": .string("o1"), "page": .string("p0"), "title": .string("ページ 1")]),
        .object(["id": .string("o2"), "page": .string("p1"), "title": .string("見出し")]),
    ])

    func testDiffCollectsAddedRemovedAndChangedKeysOnly() {
        let before: [String: FlutterJSON] = ["outline": outlineBefore, "rtl": .bool(true), "same": .string("x")]
        let after: [String: FlutterJSON] = ["outline": outlineAfter, "fav": .bool(true), "same": .string("x")]
        let patch = ExtraUndoPatch(from: before, to: after)
        XCTAssertEqual(Set(patch.changes.keys), ["outline", "fav", "rtl"], "変わらないキーは入れない")
        XCTAssertEqual(patch.changes["outline"], .some(outlineAfter))
        XCTAssertEqual(patch.changes["fav"], .some(.bool(true)))
        XCTAssertEqual(patch.changes["rtl"], .some(nil), "消えたキーは「消す」として覚える")
        XCTAssertEqual(patch.applied(to: before), after)
        XCTAssertTrue(ExtraUndoPatch(from: before, to: before).isEmpty)
    }

    func testUndoOfAddedKeyRemovesItAndKeepsLaterKeys() {
        let before: [String: FlutterJSON] = [:]
        let after: [String: FlutterJSON] = ["outline": outlineAfter]
        let undo = ExtraUndoPatch(from: after, to: before)
        // 操作の後に、ほかの所が会話を書いた。
        let now: [String: FlutterJSON] = ["outline": outlineAfter, "chat": .array([.string("こんにちは")])]
        XCTAssertEqual(undo.applied(to: now), ["chat": .array([.string("こんにちは")])])
    }

    func testUndoOfRemovedKeyBringsItBack() {
        let before: [String: FlutterJSON] = ["tocMeta": .object(["at": .string("t")])]
        let after: [String: FlutterJSON] = [:]
        let undo = ExtraUndoPatch(from: after, to: before)
        let now: [String: FlutterJSON] = ["vocabulary": .array([])]
        XCTAssertEqual(undo.applied(to: now), ["tocMeta": .object(["at": .string("t")]), "vocabulary": .array([])])
    }

    func testUndoOfChangedKeyRestoresOldValue() {
        let before: [String: FlutterJSON] = ["outline": outlineBefore]
        let after: [String: FlutterJSON] = ["outline": outlineAfter]
        let undo = ExtraUndoPatch(from: after, to: before)
        XCTAssertEqual(undo.applied(to: after), before)
    }

    /// 操作の後で変わった、関係のないキーは、元に戻しても・やり直しても残る。
    func testUnrelatedKeyChangedLaterSurvivesUndoAndRedo() {
        let before: [String: FlutterJSON] = ["outline": outlineBefore, "chat": .array([])]
        let after: [String: FlutterJSON] = ["outline": outlineAfter, "chat": .array([])]
        let undo = ExtraUndoPatch(from: after, to: before)
        let redo = ExtraUndoPatch(from: before, to: after)

        // 操作の後で、会話としおりと関係のない項目が変わった。
        var now = after
        now["chat"] = .array([.string("質問")])
        now["favorite"] = .bool(true)

        let undone = undo.applied(to: now)
        XCTAssertEqual(undone["outline"], outlineBefore, "操作が変えたキーは戻る")
        XCTAssertEqual(undone["chat"], .array([.string("質問")]), "後で書いた会話は消えない")
        XCTAssertEqual(undone["favorite"], .bool(true))

        // 元に戻した後で、さらに別の項目が変わってから、やり直す。
        var later = undone
        later["rtl"] = .bool(true)
        let redone = redo.applied(to: later)
        XCTAssertEqual(redone["outline"], outlineAfter, "やり直すと操作の後の値になる")
        XCTAssertEqual(redone["chat"], .array([.string("質問")]))
        XCTAssertEqual(redone["favorite"], .bool(true))
        XCTAssertEqual(redone["rtl"], .bool(true))
    }

    func testEmptyPatchLeavesExtraAsItIs() {
        let now: [String: FlutterJSON] = ["chat": .array([.string("a")])]
        XCTAssertEqual(ExtraUndoPatch(from: [:], to: [:]).applied(to: now), now)
    }
}
