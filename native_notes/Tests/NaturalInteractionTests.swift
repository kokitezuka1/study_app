import UIKit
import XCTest
@testable import PrintNoteNotes

/// iPadOS の標準アプリと同じ動き（書きかけのシートを閉じる時の確かめ・下へ引いて同期・指で描くかのシステムの設定）。
@MainActor
final class NaturalInteractionTests: XCTestCase {
    // MARK: 書きかけ

    func testUnsavedChangesIgnoresWhitespaceAndNil() {
        XCTAssertFalse(UnsavedChanges.differs(["", nil], [nil, ""]))
        XCTAssertFalse(UnsavedChanges.differs(["英語"], ["英語  \n"]))
        XCTAssertTrue(UnsavedChanges.differs(["英語"], ["英語 長文"]))
        XCTAssertTrue(UnsavedChanges.differs([nil], ["a"]))
        XCTAssertTrue(UnsavedChanges.differs(["a"], ["a", "b"]))
    }

    func testGuardComparesWithTheValuesWhenFirstAttached() {
        let owner = UIViewController()
        let field = UITextField()
        field.text = "前の名前"
        let unsaved = UnsavedChangesGuard(owner: owner) { [field.text] }
        // 出す前（覚える前）は、変わっていないとみなす。
        XCTAssertFalse(unsaved.hasChanges)
        unsaved.attach()
        XCTAssertFalse(unsaved.hasChanges)
        field.text = "新しい名前"
        XCTAssertTrue(unsaved.hasChanges)
        // 2回目の attach（別の画面から戻った時）で、最初の値を上書きしない。
        unsaved.attach()
        XCTAssertTrue(unsaved.hasChanges)
        field.text = "前の名前 "
        XCTAssertFalse(unsaved.hasChanges)
    }

    // MARK: 下へ引いて同期

    func testPullToRefreshOnlyWhenSyncIsSetUpAndNotInTrash() {
        XCTAssertTrue(NotesListViewController.offersPullToRefresh(scope: .all, syncConfigured: true))
        XCTAssertTrue(NotesListViewController.offersPullToRefresh(scope: .folder("数学"), syncConfigured: true))
        XCTAssertFalse(NotesListViewController.offersPullToRefresh(scope: .all, syncConfigured: false))
        XCTAssertFalse(NotesListViewController.offersPullToRefresh(scope: .trash, syncConfigured: true))
    }

    // MARK: 指で描くか（システムの「Apple Pencil だけで描く」）

    func testAutomaticFingerDrawingFollowsTheSystemPencilOnlySettingOnPad() {
        XCTAssertFalse(FingerDrawingMode.automatic.allowsFinger(on: .pad, pencilOnly: true))
        XCTAssertTrue(FingerDrawingMode.automatic.allowsFinger(on: .pad, pencilOnly: false))
        // iPhone・Mac は今までどおり指（マウス）で描く。
        XCTAssertTrue(FingerDrawingMode.automatic.allowsFinger(on: .phone, pencilOnly: true))
        XCTAssertTrue(FingerDrawingMode.automatic.allowsFinger(on: .mac, pencilOnly: true))
        // 自分で選んだオン・オフは、システムの設定より先。
        XCTAssertFalse(FingerDrawingMode.off.allowsFinger(on: .pad, pencilOnly: false))
        XCTAssertTrue(FingerDrawingMode.on.allowsFinger(on: .pad, pencilOnly: true))
        XCTAssertEqual(FingerDrawingMode.automatic.label(on: .pad, pencilOnly: false), "自動（いまはオン）")
    }
}
