import XCTest
@testable import PrintNoteNotes

/// 学習マネージャーの行: せまい幅ではボタンを文字の下に置き、広い幅では今までどおり右に置く。
@MainActor
final class AgendaCheckCellLayoutTests: XCTestCase {
    private func makeCell(width: CGFloat, buttons: Bool = true) -> AgendaCheckCell {
        let cell = AgendaCheckCell(style: .default, reuseIdentifier: nil)
        cell.configure(.init(
            title: "見本の講座 第1講のとても長い題（朝いちばん先に、必ず終わらせる）",
            detail: "科目 ・ 20分\n理由の見本: 何行かにわたる長い説明の文をここに入れて、折り返しを確かめる",
            checked: false, prominent: true,
            extras: buttons ? [
                .init(title: "テキスト", symbol: "book.fill") {},
                .init(title: "スタサプ", symbol: "play.rectangle.fill") {},
            ] : []
        ), onToggle: {})
        resize(cell, width: width)
        return cell
    }

    private func resize(_ cell: AgendaCheckCell, width: CGFloat) {
        let size = cell.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        cell.frame = CGRect(x: 0, y: 0, width: width, height: size.height)
        cell.layoutIfNeeded()
    }

    private func find<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { ($0 as? T).map { [$0] } ?? find(type, in: $0) }
    }

    private func textFrame(_ cell: AgendaCheckCell) throws -> CGRect {
        let text = try XCTUnwrap(find(UIListContentView.self, in: cell.contentView).first)
        return text.convert(text.bounds, to: cell.contentView)
    }

    private func buttonFrame(_ title: String, _ cell: AgendaCheckCell) throws -> CGRect {
        let button = try XCTUnwrap(find(UIButton.self, in: cell.contentView).first { $0.accessibilityLabel == title })
        return button.convert(button.bounds, to: cell.contentView)
    }

    func testNarrowRowPutsButtonsBelowTheText() throws {
        let cell = makeCell(width: 358)
        XCTAssertTrue(cell.showsButtonsBelow)
        let text = try textFrame(cell)
        XCTAssertGreaterThan(text.width, 250)
        XCTAssertGreaterThanOrEqual(try buttonFrame("テキスト", cell).minY, text.maxY - 0.5)
        XCTAssertLessThanOrEqual(try buttonFrame("スタサプ", cell).maxX, 358)
    }

    func testWideRowKeepsButtonsBesideTheText() throws {
        let cell = makeCell(width: 900)
        XCTAssertFalse(cell.showsButtonsBelow)
        XCTAssertGreaterThanOrEqual(try buttonFrame("テキスト", cell).minX, try textFrame(cell).maxX - 0.5)
    }

    func testSameCellMovesWhenTheWidthChanges() throws {
        let cell = makeCell(width: 358)
        resize(cell, width: 900)
        XCTAssertFalse(cell.showsButtonsBelow)
        XCTAssertGreaterThanOrEqual(try buttonFrame("テキスト", cell).minX, try textFrame(cell).maxX - 0.5)
        resize(cell, width: 358)
        XCTAssertTrue(cell.showsButtonsBelow)
        XCTAssertGreaterThan(try textFrame(cell).width, 250)
    }

    func testRowWithoutButtonsHasNoExtraSpace() {
        XCTAssertFalse(makeCell(width: 358, buttons: false).showsButtonsBelow)
    }
}
