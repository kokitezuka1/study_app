import XCTest
@testable import PrintNoteNotes

/// 前のアプリとの差の残り: 複製して読む（右半分・ウインドウ・全画面の選び方）・書き出しと取り込みの帯の文字。
@MainActor
final class ParityFinishTests: XCTestCase {
    // MARK: 複製して読む

    func testReadAlongOnWideScreenOffersPaneThenWindows() {
        XCTAssertEqual(
            ReadAlongPlan.options(isRegularWidth: true, canOpenWindows: true, paneOpen: false, isPresenting: false),
            [.paneThisNote, .panePickNote, .windowThisNote, .windowPickNote]
        )
        XCTAssertEqual(
            ReadAlongPlan.options(isRegularWidth: true, canOpenWindows: false, paneOpen: false, isPresenting: false),
            [.paneThisNote, .panePickNote]
        )
    }

    func testReadAlongWithPaneOpenOffersClose() {
        XCTAssertEqual(
            ReadAlongPlan.options(isRegularWidth: true, canOpenWindows: true, paneOpen: true, isPresenting: false),
            [.closePane, .windowThisNote, .windowPickNote]
        )
        XCTAssertEqual(
            ReadAlongPlan.options(isRegularWidth: false, canOpenWindows: false, paneOpen: true, isPresenting: false),
            [.closePane]
        )
    }

    func testReadAlongOnNarrowScreenUsesWindowsOrFullScreen() {
        // 狭い iPad（Slide Over など）は新しいウインドウ。
        XCTAssertEqual(
            ReadAlongPlan.options(isRegularWidth: false, canOpenWindows: true, paneOpen: false, isPresenting: false),
            [.windowThisNote, .windowPickNote]
        )
        // iPhone は全画面でもう1つ。
        XCTAssertEqual(
            ReadAlongPlan.options(isRegularWidth: false, canOpenWindows: false, paneOpen: false, isPresenting: false),
            [.sheetThisNote, .sheetPickNote]
        )
        // プレゼンテーション中は右半分に並べない。
        XCTAssertEqual(
            ReadAlongPlan.options(isRegularWidth: true, canOpenWindows: false, paneOpen: false, isPresenting: true),
            [.sheetThisNote, .sheetPickNote]
        )
    }

    func testReadAlongStartPageOnlyForSameNote() {
        XCTAssertEqual(ReadAlongPlan.startPage(hostNoteID: "a", openedNoteID: "a", hostPageIndex: 3, pageCount: 10), 3)
        XCTAssertEqual(ReadAlongPlan.startPage(hostNoteID: "a", openedNoteID: "a", hostPageIndex: 12, pageCount: 10), 9)
        XCTAssertEqual(ReadAlongPlan.startPage(hostNoteID: "a", openedNoteID: "a", hostPageIndex: -1, pageCount: 10), 0)
        XCTAssertNil(ReadAlongPlan.startPage(hostNoteID: "a", openedNoteID: "a", hostPageIndex: 0, pageCount: 0))
        XCTAssertNil(ReadAlongPlan.startPage(hostNoteID: "a", openedNoteID: "b", hostPageIndex: 3, pageCount: 10))
    }

    // MARK: 書き出しの帯

    func testExportActivityLabel() {
        XCTAssertEqual(ExportActivityText.label(what: "PDF", number: 1, total: 1, fraction: 0.4), "PDFを書き出しています 40%")
        XCTAssertEqual(ExportActivityText.label(what: "画像", number: 2, total: 3, fraction: 0.5),
                       "画像を書き出しています 2 / 3冊 ・ 50%")
        XCTAssertEqual(ExportActivityText.label(what: "PDF", number: 1, total: 1, fraction: 7), "PDFを書き出しています 100%")
    }

    func testExportActivityOverallProgress() {
        XCTAssertEqual(ExportActivityText.overall(number: 1, total: 1, fraction: 0.5), 0.5, accuracy: 0.0001)
        XCTAssertEqual(ExportActivityText.overall(number: 2, total: 4, fraction: 0.5), 0.375, accuracy: 0.0001)
        XCTAssertEqual(ExportActivityText.overall(number: 5, total: 4, fraction: 1), 1, accuracy: 0.0001)
        XCTAssertEqual(ExportActivityText.overall(number: 1, total: 0, fraction: 0.5), 0)
        XCTAssertEqual(ExportActivityText.overall(number: 1, total: 2, fraction: .nan), 0)
    }

    // MARK: 取り込みの帯

    func testImportActivityLabels() {
        XCTAssertEqual(ImportActivityText.fileLabel(isPDF: true), "PDFを読み込んでいます")
        XCTAssertEqual(ImportActivityText.fileLabel(isPDF: false), "ノートを読み込んでいます")
        XCTAssertEqual(ImportActivityText.scanLabel(done: 2, total: 5), "スキャンを取り込んでいます 2/5")
        XCTAssertEqual(ImportActivityText.scanLabel(done: 9, total: 5), "スキャンを取り込んでいます 5/5")
        XCTAssertEqual(ImportActivityText.scanLabel(done: 0, total: 0), "スキャンを取り込んでいます")
        XCTAssertEqual(ImportActivityText.sharedLabel(done: 1, total: 3), "ファイルを取り込んでいます 1/3")
        XCTAssertEqual(ImportActivityText.sharedLabel(done: 1, total: 1), "ファイルを取り込んでいます")
        XCTAssertEqual(ImportActivityText.fraction(done: 1, total: 4), 0.25)
        XCTAssertEqual(ImportActivityText.fraction(done: 3, total: 0), 0)
    }
}
