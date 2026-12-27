import PencilKit
import UIKit

/// 解説の線を、開いているページのキャンバスに足す。本人がペンで書いた線と同じ所（今書いているレイヤーのキャンバス）に、
/// 貼り付け・図形と同じ口（replaceDrawing）で入れるので、消しゴム・投げ縄・元に戻すが同じように効く。前からある線はそのまま。
@MainActor
final class ExplainInk {
    /// この解説の線を、元に戻す履歴に入れた所。同じページに続けて書く間は、履歴は最初の1回分だけにする。
    private var place: (pageID: String, layerID: String)?
    /// 元に戻す履歴に入れた数（ページが替わった・間に本人が書いた時に増える）。
    private var count = 0
    private var run = -1

    /// 名前は解説ごと・回ごとに変える（前の解説の分まで、続きとみないため）。
    private func action(_ number: Int) -> String { "Duetの解説 \(run)-\(number)" }

    private func isOnTop(_ undo: UndoManager) -> Bool {
        count > 0 && undo.canUndo && undo.undoActionName == action(count)
    }

    /// 線（画像座標）を足す。書くレイヤーがロック・非表示なら false。
    func add(_ strokes: [Stroke], to page: PageCanvasView, undo: UndoManager, run: Int) -> Bool {
        guard page.layerSettings.canDrawOnActiveLayer, !page.isDrawing else { return false }
        if page.canvas == nil { page.attachCanvas(undoManager: undo) }
        guard let canvas = page.canvas else { return false }
        let added = page.canvasDrawing(from: strokes).strokes
        guard !added.isEmpty else { return true }
        if self.run != run {
            self.run = run
            place = nil
            count = 0
        }
        var drawing = canvas.drawing
        drawing.strokes.append(contentsOf: added)
        let layerID = page.layerSettings.activeInkLayerID
        if let place, place == (page.pageID, layerID), isOnTop(undo), !undo.canRedo {
            // 続き: 履歴は足さない。最初の1回を戻すと、解説の前の線に戻る（間に本人の操作は無い）。
            undo.disableUndoRegistration()
            canvas.drawing = drawing
            undo.enableUndoRegistration()
            ActivityScope.by(.duet) { page.syncStrokesFromCanvas() }
        } else {
            count += 1
            ActivityScope.by(.duet) { page.replaceDrawing(drawing, layerID: layerID, actionName: action(count)) }
            place = (page.pageID, layerID)
        }
        return true
    }

    /// この解説の線をまとめて元に戻す（画面の「元に戻す」と同じ。やり直しもできる）。
    /// 解説の後に本人が書いた・消したなら、本人の分まで戻さないように、何もせず false。
    func undoAll(run: Int, undo: UndoManager, step: (String) -> Bool) -> Bool {
        guard self.run == run, isOnTop(undo) else { return false }
        while count > 0, ActivityScope.by(.duet, { step(action(count)) }) { count -= 1 }
        let all = count == 0
        place = nil
        count = 0
        return all
    }
}
