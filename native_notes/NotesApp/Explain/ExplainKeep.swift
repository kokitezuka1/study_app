import CoreGraphics
import Foundation

// 「ノートに残す」: 解説の書き込みを、今ある形（手書きの線・テキストボックス）にしてノートに足す。
// 本人がボタンを押した時だけ。前からある線・文字には触れない。保存の形も新しくしない
// （線は「Duetの解説」という手書きのレイヤーに入れるので、あとでまとめて隠す・消すができる）。

enum ExplainKeep {
    static let layerID = "duet-explain"
    static let layerName = "Duetの解説"

    /// 書き終えた書き込みを、そのページに足す。足した数を返す。
    @discardableResult
    static func apply(_ marks: [ExplainMark], to document: inout StudyDocument, now: Date = Date(),
                      newID: () -> String = { NoteID.make() }) -> Int {
        var count = 0
        for index in document.pages.indices {
            let mine = marks.filter { $0.pageID == document.pages[index].id && $0.progress >= 1 }
            guard !mine.isEmpty else { continue }
            var page = document.pages[index]
            var strokes: [Stroke] = []
            for mark in mine {
                switch mark.shape {
                case .path(let points, let width):
                    strokes.append(Stroke(id: newID(), color: mark.argb, width: width, isMarker: false, points: dense(points, step: max(width * 3, 4))))
                case .band(let points, let width):
                    strokes.append(Stroke(id: newID(), color: mark.argb, width: width, isMarker: true, points: dense(points, step: max(width, 8))))
                case .text(let text, let rect, let fontSize, _):
                    page.textNotes.append(TextNote(id: newID(), rect: rect, text: text, color: mark.argb, fontSize: fontSize,
                                                   editedAt: Int(now.timeIntervalSince1970 * 1000)))
                }
            }
            if !strokes.isEmpty {
                var settings = page.layerSettings
                if settings.inkLayer(id: layerID) == nil {
                    // 本人が書くレイヤーは変えない。
                    let active = settings.activeInkLayerID
                    settings.addInkLayer(id: layerID, name: layerName)
                    settings.setActive(active)
                }
                page.strokes = settings.ordered(page.strokes + strokes.map { settings.tagged($0, layerID: layerID) })
                page.layerSettings = settings
            }
            document.pages[index] = page
            count += mine.count
        }
        return count
    }

    /// 点の間が離れすぎないように足す（PencilKit の線は点をなめらかにつなぐので、角が丸くならないように）。
    static func dense(_ points: [CGPoint], step: Double) -> [CGPoint] {
        guard let first = points.first else { return [] }
        var out = [first]
        for (a, b) in zip(points, points.dropFirst()) {
            let n = max(1, Int((hypot(b.x - a.x, b.y - a.y) / max(step, 0.5)).rounded(.up)))
            for i in 1...n {
                let t = Double(i) / Double(n)
                out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        return out
    }
}
