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

  /// 描き直しが必要なページ。
  var pageIndex: Int {
    switch self {
    case .addStroke(let p, _), .erase(let p, _): return p
    case .addPage(let i, _): return i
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
    }
  }
}
