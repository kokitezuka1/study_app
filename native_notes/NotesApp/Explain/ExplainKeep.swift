import CoreGraphics
import Foundation

// 解説の書き込みを、本人がペンで書いた線と同じ手書き（Stroke）にしてノートに入れる。
// 印も別のレイヤーも付けない（消しゴム・投げ縄は書くレイヤーの線にだけ効くので、本人が今書いているレイヤーに入れる）。
// 前からある線・文字には触れない。

enum ExplainKeep {
    /// 書き込み1つの線（画像座標）。文字も、字の画ごとの線になる。
    static func strokes(_ mark: ExplainMark) -> [Stroke] {
        switch mark.shape {
        case .ink(let lines, let width):
            lines.filter { !$0.isEmpty }.map {
                Stroke(id: "", color: mark.argb, width: width, isMarker: false, points: dense($0, step: max(width * 3, 4)))
            }
        case .band(let points, let width):
            [Stroke(id: "", color: mark.argb, width: width, isMarker: true, points: dense(points, step: max(width, 8)))]
        }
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

/// 書き終わった書き込みを、順にノートへ移す（いつ入れて、いつ重ねていた絵を外すか。画面には触れない）。
@MainActor
final class ExplainWriter {
    /// ノートの線が画面に出るまで、重ねていた絵を残しておく長さ（秒）。一瞬消えて見えないように。
    static let overlap = 0.3
    private var leaving: [Int: Double] = [:]

    /// `put` はページに線を足す（いまは足せなければ false。次に呼ばれた時にもう一度試す）。
    func settle(_ player: ExplainPlayer, now: Double, put: (String, [Stroke]) -> Bool) {
        let done = player.marks.filter { $0.progress >= 1 && leaving[$0.id] == nil }
        var pages: [String] = []
        for mark in done where !pages.contains(mark.pageID) { pages.append(mark.pageID) }
        for pageID in pages {
            let mine = done.filter { $0.pageID == pageID }
            let fresh = mine.filter { !player.written.contains($0.key) }
            if !fresh.isEmpty {
                guard put(pageID, fresh.flatMap(ExplainKeep.strokes)) else { continue }
                player.didWrite(fresh.map(\.key))
            }
            for mark in mine { leaving[mark.id] = now + Self.overlap }
        }
        let gone = Set(leaving.filter { $0.value <= now }.keys)
        if !gone.isEmpty { player.removeMarks(ids: gone) }
        // もう無い書き込み（「もう一度」・終わり）の分は忘れる。
        let shown = Set(player.marks.map(\.id))
        leaving = leaving.filter { shown.contains($0.key) }
    }
}
