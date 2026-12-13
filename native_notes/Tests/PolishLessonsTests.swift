import XCTest
@testable import PrintNoteNotes

/// 前の開発の失敗から直した細かい所（docs/LESSONS.md）: エラーの文・指のタップの知らせ・前に見ていたページ。
final class PolishLessonsTests: XCTestCase {
    // MARK: ファイルの失敗の文（生の英語・技術的な文を出さない）

    func testFileErrorKinds() {
        XCTAssertEqual(FileErrorText.kind(of: CocoaError(.fileWriteOutOfSpace)), .noSpace)
        XCTAssertEqual(FileErrorText.kind(of: CocoaError(.fileReadNoPermission)), .noPermission)
        XCTAssertEqual(FileErrorText.kind(of: CocoaError(.fileWriteNoPermission)), .noPermission)
        XCTAssertEqual(FileErrorText.kind(of: CocoaError(.fileReadNoSuchFile)), .notFound)
        XCTAssertEqual(FileErrorText.kind(of: CocoaError(.fileReadCorruptFile)), .unreadable)
        XCTAssertEqual(FileErrorText.kind(of: CocoaError(.fileWriteVolumeReadOnly)), .readOnly)
        XCTAssertEqual(FileErrorText.kind(of: CocoaError(.userCancelled)), .cancelled)
        XCTAssertEqual(FileErrorText.kind(of: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))), .noSpace)
        XCTAssertEqual(FileErrorText.kind(of: NSError(domain: "x", code: 1)), .other)
    }

    func testDecodingErrorIsUnreadable() {
        struct Box: Decodable { var a: Int }
        do {
            _ = try JSONDecoder().decode(Box.self, from: Data("{\"a\":\"x\"}".utf8))
            XCTFail("読めないはず")
        } catch {
            XCTAssertEqual(FileErrorText.kind(of: error), .unreadable)
        }
    }

    func testFileErrorMessageIsJapaneseSentenceWithoutRawText() {
        let error = NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.fileWriteOutOfSpace.rawValue,
                            userInfo: [NSLocalizedDescriptionKey: "The file couldn’t be saved."])
        let message = FileErrorText.message("ノートを作れませんでした", error)
        XCTAssertTrue(message.hasPrefix("ノートを作れませんでした。"))
        XCTAssertTrue(message.contains("空き容量"))
        XCTAssertFalse(message.contains("couldn’t"), "生の英語の文は出さない")
    }

    // MARK: 指のタップで元に戻した時の知らせ

    func testUndoFeedbackText() {
        XCTAssertEqual(UndoFeedbackText.message(.undo, actionName: ""), "元に戻しました")
        XCTAssertEqual(UndoFeedbackText.message(.undo, actionName: "テキストの変更"), "元に戻しました：テキストの変更")
        XCTAssertEqual(UndoFeedbackText.message(.redo, actionName: "  "), "やり直しました")
        XCTAssertEqual(UndoFeedbackText.message(.redo, actionName: "暗記マーカーの変更"), "やり直しました：暗記マーカーの変更")
    }

    // MARK: 前に見ていたページ

    func testStartIndexUsesPageIDAndSkipsFirstPage() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(LastPageMemory.startIndex(pageIDs: ids, remembered: "c"), 2)
        XCTAssertNil(LastPageMemory.startIndex(pageIDs: ids, remembered: "a"), "1ページ目なら動かさない")
        XCTAssertNil(LastPageMemory.startIndex(pageIDs: ids, remembered: "gone"), "消えたページなら動かさない")
        XCTAssertNil(LastPageMemory.startIndex(pageIDs: ids, remembered: nil))
        // 前にページを足しても、同じページへ行く。
        XCTAssertEqual(LastPageMemory.startIndex(pageIDs: ["new", "a", "b", "c"], remembered: "c"), 3)
    }

    func testSaveAndClear() {
        let suite = "PolishLessonsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        LastPageMemory.save(noteID: "n1", pageID: "p3", isFirstPage: false, defaults: defaults)
        XCTAssertEqual(LastPageMemory.pageID(for: "n1", defaults: defaults), "p3")
        LastPageMemory.save(noteID: "n1", pageID: "p1", isFirstPage: true, defaults: defaults)
        XCTAssertNil(LastPageMemory.pageID(for: "n1", defaults: defaults), "1ページ目に戻ったら消す")
    }
}
