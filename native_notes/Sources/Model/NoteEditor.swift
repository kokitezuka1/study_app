import CoreGraphics
import Foundation

/// 消した線と、消したときの並び位置。元に戻すときはこの位置へ戻す。
struct RemovedStroke: Equatable, Sendable {
  var index: Int
  var stroke: Stroke
}

/// 元に戻す／やり直すの1回分。
enum NoteEdit: Equatable, Sendable {
  case addStroke(page: Int, stroke: Stroke)
  /// 消した順に並べる(戻すときは逆順に差し戻す)。
  case erase(page: Int, removed: [RemovedStroke])
  case addPage(index: Int, page: StudyPage)
  /// 選んだ線の複製(ページの最後に足す)。
  case addStrokes(page: Int, strokes: [Stroke])
  /// 選んだ線を動かす・大きさや向きを変える・色を変える(同じ ID の線を入れ替える)。
  case replaceStrokes(page: Int, before: [Stroke], after: [Stroke])

  /// 描き直しが必要なページ。
  var pageIndex: Int {
    switch self {
    case .addStroke(let p, _), .erase(let p, _), .addStrokes(let p, _), .replaceStrokes(let p, _, _): return p
    case .addPage(let i, _): return i
    }
  }

  /// 描き直しが必要な範囲(ページ座標)。nil ならページ全部。
  var dirtyRect: CGRect? {
    func union(_ strokes: [Stroke]) -> CGRect {
      strokes.reduce(CGRect.null) { $0.union(StrokeGeometry.drawBounds(of: $1)) }
    }
    switch self {
    case .addStroke(_, let s): return StrokeGeometry.drawBounds(of: s)
    case .erase(_, let removed): return union(removed.map(\.stroke))
    case .addStrokes(_, let strokes): return union(strokes)
    case .replaceStrokes(_, let before, let after): return union(before).union(union(after))
    case .addPage: return nil
    }
  }
}

/// ノート1冊の編集と、元に戻す／やり直すの記録。画面とは切り離してあるので単体テストできる。
struct NoteEditor: Sendable {
  private(set) var document: StudyDocument
  private(set) var undoStack: [NoteEdit] = []
  private(set) var redoStack: [NoteEdit] = []
  /// 消しゴムを当てている最中の記録(ペンを離すまでを1回分にまとめる)。
  private var openErase: (page: Int, removed: [RemovedStroke])?

  /// 元に戻せる回数の上限(古いものから捨てる)。
  static let historyLimit = 200

  init(document: StudyDocument) {
    self.document = document
  }

  var canUndo: Bool { !undoStack.isEmpty }
  var canRedo: Bool { !redoStack.isEmpty }

  // MARK: - 編集

  mutating func addStroke(_ stroke: Stroke, toPage page: Int) {
    guard document.pages.indices.contains(page) else { return }
    document.pages[page].strokes.append(stroke)
    record(.addStroke(page: page, stroke: stroke))
  }

  /// 最後のページの後ろに白紙ページを足し、その位置を返す。
  @discardableResult
  mutating func addPage() -> Int {
    let index = document.pages.count
    let page = StudyPage.blankA4()
    document.pages.append(page)
    record(.addPage(index: index, page: page))
    return index
  }

  /// 消しゴムを当て始める。
  mutating func beginErase(onPage page: Int) {
    finishErase()
    openErase = (page, [])
  }

  /// 消しゴムの1点ぶん。消した線を返す(呼んだ側はその範囲だけ描き直す)。
  @discardableResult
  mutating func erase(at point: CGPoint, radius: Double) -> [Stroke] {
    guard var open = openErase, document.pages.indices.contains(open.page) else { return [] }
    var removed: [Stroke] = []
    var i = 0
    while i < document.pages[open.page].strokes.count {
      let s = document.pages[open.page].strokes[i]
      if StrokeGeometry.hit(s, point: point, radius: radius) {
        document.pages[open.page].strokes.remove(at: i)
        open.removed.append(RemovedStroke(index: i, stroke: s))
        removed.append(s)
      } else {
        i += 1
      }
    }
    openErase = open
    if !removed.isEmpty { document.touch() }
    return removed
  }

  /// ペンを離した。何か消していれば1回分として記録する。
  mutating func finishErase() {
    guard let open = openErase else { return }
    openErase = nil
    if !open.removed.isEmpty {
      record(.erase(page: open.page, removed: open.removed), alreadyApplied: true)
    }
  }

  // MARK: - 選んだ線(投げ縄)

  /// 投げ縄の多角形(ページ座標)の中に点が1つでもある線の ID。今のアプリの `_selectIn` と同じ。
  func strokeIDs(inLasso polygon: [CGPoint], page: Int) -> [String] {
    guard polygon.count >= 3, document.pages.indices.contains(page) else { return [] }
    return document.pages[page].strokes
      .filter { s in s.points.contains { LassoGeometry.contains(polygon, $0) } }
      .map(\.id)
  }

  /// 選んだ線(ページの並び順)。
  func strokes(withIDs ids: Set<String>, page: Int) -> [Stroke] {
    guard document.pages.indices.contains(page) else { return [] }
    return document.pages[page].strokes.filter { ids.contains($0.id) }
  }

  /// 選んだ線をまとめて消す(元に戻すは1回で、並び順も戻る)。
  @discardableResult
  mutating func deleteStrokes(withIDs ids: Set<String>, page: Int) -> [Stroke] {
    finishErase()
    guard document.pages.indices.contains(page) else { return [] }
    var removed: [RemovedStroke] = []
    var i = 0
    while i < document.pages[page].strokes.count {
      let s = document.pages[page].strokes[i]
      if ids.contains(s.id) {
        document.pages[page].strokes.remove(at: i)
        removed.append(RemovedStroke(index: i, stroke: s))
      } else {
        i += 1
      }
    }
    guard !removed.isEmpty else { return [] }
    record(.erase(page: page, removed: removed))
    return removed.map(\.stroke)
  }

  /// 選んだ線を少しずらして複製し、複製した線を返す(今のアプリと同じく、ページ幅の 2% ずらす)。
  @discardableResult
  mutating func duplicateStrokes(withIDs ids: Set<String>, page: Int) -> [Stroke] {
    finishErase()
    guard document.pages.indices.contains(page) else { return [] }
    let d = document.pages[page].width * 0.02
    let copies = strokes(withIDs: ids, page: page).map { s -> Stroke in
      var c = s
      c.id = newId()
      c.points = s.points.map { CGPoint(x: $0.x + d, y: $0.y + d) }
      return c
    }
    guard !copies.isEmpty else { return [] }
    document.pages[page].strokes.append(contentsOf: copies)
    record(.addStrokes(page: page, strokes: copies))
    return copies
  }

  /// 選んだ線を動かす・拡大縮小・回転する(ドラッグを離したときに1回だけ呼ぶ)。
  /// 点を写し、太さは拡大率をかける(今のアプリの `transformSelection` と同じ)。
  @discardableResult
  mutating func transformStrokes(withIDs ids: Set<String>, page: Int, by t: CGAffineTransform) -> [Stroke] {
    guard !t.isIdentity else { return [] }
    let scale = LassoGeometry.scale(of: t)
    return replaceStrokes(withIDs: ids, page: page) { s in
      s.points = s.points.map { $0.applying(t) }
      s.width *= scale
    }
  }

  /// 選んだ線の色を変える。
  @discardableResult
  mutating func recolorStrokes(withIDs ids: Set<String>, page: Int, color: Int) -> [Stroke] {
    let changing = Set(strokes(withIDs: ids, page: page).filter { $0.color != color }.map(\.id))
    return replaceStrokes(withIDs: changing, page: page) { $0.color = color }
  }

  private mutating func replaceStrokes(
    withIDs ids: Set<String>, page: Int, _ change: (inout Stroke) -> Void
  ) -> [Stroke] {
    finishErase()
    guard !ids.isEmpty, document.pages.indices.contains(page) else { return [] }
    var before: [Stroke] = []
    var after: [Stroke] = []
    for i in document.pages[page].strokes.indices where ids.contains(document.pages[page].strokes[i].id) {
      before.append(document.pages[page].strokes[i])
      change(&document.pages[page].strokes[i])
      after.append(document.pages[page].strokes[i])
    }
    guard !after.isEmpty else { return [] }
    record(.replaceStrokes(page: page, before: before, after: after))
    return after
  }

  private mutating func setStrokes(_ replacements: [Stroke], page: Int) {
    guard document.pages.indices.contains(page) else { return }
    let byID = Dictionary(replacements.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    for i in document.pages[page].strokes.indices {
      if let r = byID[document.pages[page].strokes[i].id] { document.pages[page].strokes[i] = r }
    }
  }

  // MARK: - 元に戻す／やり直す

  /// 元に戻した編集を返す(どのページを描き直すか知るため)。
  @discardableResult
  mutating func undo() -> NoteEdit? {
    finishErase()
    guard let edit = undoStack.popLast() else { return nil }
    revert(edit)
    redoStack.append(edit)
    document.touch()
    return edit
  }

  @discardableResult
  mutating func redo() -> NoteEdit? {
    finishErase()
    guard let edit = redoStack.popLast() else { return nil }
    apply(edit)
    undoStack.append(edit)
    document.touch()
    return edit
  }

  mutating func rename(_ title: String) {
    document.title = title
    document.touch()
  }

  // MARK: - 中身

  private mutating func record(_ edit: NoteEdit, alreadyApplied: Bool = true) {
    undoStack.append(edit)
    if undoStack.count > Self.historyLimit {
      undoStack.removeFirst(undoStack.count - Self.historyLimit)
    }
    redoStack.removeAll()
    document.touch()
  }

  private mutating func apply(_ edit: NoteEdit) {
    switch edit {
    case .addStroke(let page, let stroke):
      guard document.pages.indices.contains(page) else { return }
      document.pages[page].strokes.append(stroke)
    case .erase(let page, let removed):
      guard document.pages.indices.contains(page) else { return }
      // 消した順に、同じ位置からもう一度消す。
      for r in removed {
        let strokes = document.pages[page].strokes
        if strokes.indices.contains(r.index), strokes[r.index].id == r.stroke.id {
          document.pages[page].strokes.remove(at: r.index)
        } else if let i = strokes.firstIndex(where: { $0.id == r.stroke.id }) {
          document.pages[page].strokes.remove(at: i)
        }
      }
    case .addPage(let index, let page):
      document.pages.insert(page, at: min(index, document.pages.count))
    case .addStrokes(let page, let strokes):
      guard document.pages.indices.contains(page) else { return }
      document.pages[page].strokes.append(contentsOf: strokes)
    case .replaceStrokes(let page, _, let after):
      setStrokes(after, page: page)
    }
  }

  private mutating func revert(_ edit: NoteEdit) {
    switch edit {
    case .addStroke(let page, let stroke):
      guard document.pages.indices.contains(page) else { return }
      if let i = document.pages[page].strokes.lastIndex(where: { $0.id == stroke.id }) {
        document.pages[page].strokes.remove(at: i)
      }
    case .erase(let page, let removed):
      guard document.pages.indices.contains(page) else { return }
      // 消したのと逆の順に、元の位置へ差し戻す。
      for r in removed.reversed() {
        let at = min(r.index, document.pages[page].strokes.count)
        document.pages[page].strokes.insert(r.stroke, at: at)
      }
    case .addPage(let index, let page):
      if document.pages.indices.contains(index), document.pages[index].id == page.id {
        document.pages.remove(at: index)
      } else if let i = document.pages.firstIndex(where: { $0.id == page.id }) {
        document.pages.remove(at: i)
      }
    case .addStrokes(let page, let strokes):
      guard document.pages.indices.contains(page) else { return }
      let ids = Set(strokes.map(\.id))
      document.pages[page].strokes.removeAll { ids.contains($0.id) }
    case .replaceStrokes(let page, let before, _):
      setStrokes(before, page: page)
    }
  }
}
