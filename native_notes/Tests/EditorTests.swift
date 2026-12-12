import XCTest
@testable import NativeNotes

/// 消しゴムの当たり判定と、元に戻す／やり直す。
final class EditorTests: XCTestCase {
  private func line(_ id: String, _ a: CGPoint, _ b: CGPoint, width: Double = 4) -> Stroke {
    Stroke(id: id, color: 0xFF00_0000, width: width, points: [a, b])
  }

  // MARK: - 当たり判定

  func testHitNearSegment() {
    let s = line("a", CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), width: 4)
    // 半径10 + 太さの半分2 = 12 以内なら当たり。
    XCTAssertTrue(StrokeGeometry.hit(s, point: CGPoint(x: 50, y: 11.9), radius: 10))
    XCTAssertFalse(StrokeGeometry.hit(s, point: CGPoint(x: 50, y: 12.1), radius: 10))
    // 端の先。
    XCTAssertTrue(StrokeGeometry.hit(s, point: CGPoint(x: 108, y: 0), radius: 10))
    XCTAssertFalse(StrokeGeometry.hit(s, point: CGPoint(x: 113, y: 0), radius: 10))
  }

  func testHitSinglePoint() {
    let s = Stroke(id: "dot", color: 0, width: 6, points: [CGPoint(x: 5, y: 5)])
    XCTAssertTrue(StrokeGeometry.hit(s, point: CGPoint(x: 5, y: 9), radius: 2))
    XCTAssertFalse(StrokeGeometry.hit(s, point: CGPoint(x: 5, y: 11), radius: 2))
  }

  func testSegmentDistance() {
    let d = StrokeGeometry.segmentDistanceSquared(CGPoint(x: 5, y: 3), CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0))
    XCTAssertEqual(d, 9, accuracy: 1e-9)
    let zero = StrokeGeometry.segmentDistanceSquared(CGPoint(x: 3, y: 4), CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 0))
    XCTAssertEqual(zero, 25, accuracy: 1e-9)
  }

  // MARK: - 編集

  private func editorWithThreeStrokes() -> NoteEditor {
    var e = NoteEditor(document: .new(title: "t"))
    e.addStroke(line("a", CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)), toPage: 0)
    e.addStroke(line("b", CGPoint(x: 0, y: 50), CGPoint(x: 100, y: 50)), toPage: 0)
    e.addStroke(line("c", CGPoint(x: 0, y: 100), CGPoint(x: 100, y: 100)), toPage: 0)
    return e
  }

  private func ids(_ e: NoteEditor, page: Int = 0) -> [String] {
    e.document.pages[page].strokes.map(\.id)
  }

  func testUndoRedoStroke() {
    var e = editorWithThreeStrokes()
    XCTAssertEqual(ids(e), ["a", "b", "c"])
    let undone = e.undo()
    XCTAssertEqual(undone?.strokeForTest?.id, "c")
    XCTAssertEqual(undone?.pageIndex, 0)
    XCTAssertEqual(ids(e), ["a", "b"])
    e.undo()
    XCTAssertEqual(ids(e), ["a"])
    e.redo()
    XCTAssertEqual(ids(e), ["a", "b"])
    XCTAssertTrue(e.canRedo)
    // 新しく書くと、やり直しは消える。
    e.addStroke(line("d", .zero, CGPoint(x: 1, y: 1)), toPage: 0)
    XCTAssertFalse(e.canRedo)
    XCTAssertEqual(ids(e), ["a", "b", "d"])
  }

  /// 消しゴムを1回なぞって2本消したら、元に戻すで2本とも元の位置に戻る。
  func testEraseIsOneUndoStepAndRestoresOrder() {
    var e = editorWithThreeStrokes()
    e.beginErase(onPage: 0)
    XCTAssertEqual(e.erase(at: CGPoint(x: 50, y: 0), radius: 5).map(\.id), ["a"])
    XCTAssertEqual(e.erase(at: CGPoint(x: 50, y: 50), radius: 5).map(\.id), ["b"])
    XCTAssertEqual(e.erase(at: CGPoint(x: 50, y: 75), radius: 5), [])
    e.finishErase()
    XCTAssertEqual(ids(e), ["c"])
    XCTAssertEqual(e.undoStack.count, 4)

    e.undo()
    XCTAssertEqual(ids(e), ["a", "b", "c"])
    e.redo()
    XCTAssertEqual(ids(e), ["c"])
    e.undo()
    XCTAssertEqual(ids(e), ["a", "b", "c"])
  }

  func testEraseMiddleStrokeRestoresIntoMiddle() {
    var e = editorWithThreeStrokes()
    e.beginErase(onPage: 0)
    e.erase(at: CGPoint(x: 10, y: 50), radius: 3)
    e.finishErase()
    XCTAssertEqual(ids(e), ["a", "c"])
    e.undo()
    XCTAssertEqual(ids(e), ["a", "b", "c"])
  }

  func testEraseNothingRecordsNothing() {
    var e = editorWithThreeStrokes()
    e.beginErase(onPage: 0)
    e.erase(at: CGPoint(x: 500, y: 500), radius: 3)
    e.finishErase()
    XCTAssertEqual(e.undoStack.count, 3)
  }

  func testAddPageUndo() {
    var e = NoteEditor(document: .new(title: "t"))
    XCTAssertEqual(e.addPage(), 1)
    XCTAssertEqual(e.document.pages.count, 2)
    e.undo()
    XCTAssertEqual(e.document.pages.count, 1)
    e.redo()
    XCTAssertEqual(e.document.pages.count, 2)
  }

  func testUndoClosesOpenErase() {
    var e = editorWithThreeStrokes()
    e.beginErase(onPage: 0)
    e.erase(at: CGPoint(x: 50, y: 100), radius: 3)
    // ペンを離す前に元に戻すを押しても、消した分がちゃんと戻る。
    e.undo()
    XCTAssertEqual(ids(e), ["a", "b", "c"])
  }

  // MARK: - 道具

  func testToggleEraserReturnsToLastPen() {
    var t = ToolSelection()
    t.select(.pen2)
    t.toggleEraser()
    XCTAssertEqual(t.current, .eraser)
    t.toggleEraser()
    XCTAssertEqual(t.current, .pen2)
    t.select(.pen1)
    t.switchToPrevious()
    XCTAssertEqual(t.current, .pen2)
  }
}

private extension NoteEdit {
  var strokeForTest: Stroke? {
    if case .addStroke(_, let s) = self { return s }
    return nil
  }
}
