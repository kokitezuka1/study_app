import Foundation

/// 1回の操作で変わった、あるページの線の全体（前と後）。
/// 元に戻すは before に戻し、やり直すは after に進める。
struct StrokeChange: Equatable, Sendable {
    let pageID: String
    let before: [Stroke]
    let after: [Stroke]
}

/// 元に戻す／やり直しの履歴。段1では線の追加と消しゴムだけを記録する。
struct UndoHistory: Sendable {
    private(set) var undoStack: [StrokeChange] = []
    private(set) var redoStack: [StrokeChange] = []
    let limit: Int

    init(limit: Int = 200) {
        self.limit = limit
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// 変化があった時だけ記録する。新しい操作をしたら、やり直しの履歴は消える。
    mutating func record(_ change: StrokeChange) {
        guard change.before != change.after else { return }
        undoStack.append(change)
        if undoStack.count > limit {
            undoStack.removeFirst(undoStack.count - limit)
        }
        redoStack.removeAll()
    }

    mutating func popUndo() -> StrokeChange? {
        guard let change = undoStack.popLast() else { return nil }
        redoStack.append(change)
        return change
    }

    mutating func popRedo() -> StrokeChange? {
        guard let change = redoStack.popLast() else { return nil }
        undoStack.append(change)
        return change
    }
}
