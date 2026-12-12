import PencilKit
import UIKit

/// PencilKit の線（PKStroke）と、保存の形の線（Stroke）を行き来させる。
///
/// 座標は canvas の座標（＝ページの画像座標）。canvas は bounds を画像の大きさにして、
/// 画面の大きさへの拡大縮小は transform で掛けるので、点の位置も太さもそのまま使える。
/// PKStroke には id が無いので、書き出す時は「色・太さ・点の並び」が同じ線に前の id を引き継がせる。
@MainActor
final class InkBridge {
    /// 線の形（色・太さ・点）。同じ形の線は同じ id を引き継ぐ。
    private struct Shape: Hashable {
        var color: Int
        var width: Double
        var coordinates: [Double]

        init(_ stroke: Stroke) {
            color = stroke.color
            width = stroke.width
            // 今のアプリの図形は、描いた形（輪郭の点の並び）で比べる。
            let points = stroke.shape != nil && stroke.points.count >= 2
                ? StrokeShapeGeometry.densePolyline(stroke) : stroke.points
            coordinates = points.flatMap { [Double($0.x), Double($0.y)] }
        }
    }

    /// Stroke → PKStroke。点が無い線は作らない。
    func makePKStrokes(_ strokes: [Stroke]) -> [PKStroke] {
        strokes.compactMap(Self.makePKStroke)
    }

    /// PKDrawing → Stroke。前の線（previous）と形が同じ線は、前の id をそのまま使う。
    /// 新しく描いた線（や、消しゴムで分かれた線）には新しい id を付ける。
    func strokes(from drawing: PKDrawing, previous: [Stroke]) -> [Stroke] {
        var pool: [Shape: [Stroke]] = [:]
        for stroke in previous {
            pool[Shape(stroke), default: []].append(stroke)
        }
        return drawing.strokes.map { pk in
            var converted = Self.stroke(from: pk, id: "")
            let key = Shape(converted)
            // 同じ形が複数あるときは、前にあった順に id を配る。
            // 形が同じ線は前の線をそのまま使う（ペンの種類 k や、今のアプリの ink などの項目を落とさない）。
            if var same = pool[key], !same.isEmpty {
                let kept = same.removeFirst()
                pool[key] = same
                return kept
            } else {
                converted.id = NoteID.make()
            }
            return converted
        }
    }

    // MARK: 変換（ひとつずつ）

    /// Stroke の並び → PKDrawing（PDF の書き出しで、画面と同じ線を描くために使う。裏のキューから呼べる）。
    nonisolated static func drawing(from strokes: [Stroke]) -> PKDrawing {
        PKDrawing(strokes: strokes.compactMap(makePKStroke))
    }

    nonisolated static func makePKStroke(_ stroke: Stroke) -> PKStroke? {
        guard !stroke.points.isEmpty else { return nil }
        let ink = PKInk(InkKind.inkType(kind: stroke.kind, isMarker: stroke.isMarker), color: uiColor(stroke.color))
        let width = CGFloat(stroke.width)
        let size = CGSize(width: width, height: width)
        // 今のアプリの図形（shape。四角は2点など）は、輪郭の点の並びに直して描く。
        let isShape = stroke.shape != nil && stroke.points.count >= 2
        let points = isShape ? StrokeShapeGeometry.densePolyline(stroke) : stroke.points
        let pressures = isShape ? [] : (stroke.pressures ?? [])
        let controlPoints = points.enumerated().map { index, point in
            PKStrokePoint(
                location: point,
                timeOffset: TimeInterval(index) * 0.01,
                size: size,
                opacity: 1,
                force: CGFloat(pressures.indices.contains(index) ? pressures[index] : 0.5),
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        let path = PKStrokePath(controlPoints: controlPoints, creationDate: Date())
        return PKStroke(ink: ink, path: path, transform: .identity, mask: nil)
    }

    nonisolated static func stroke(from pk: PKStroke, id: String) -> Stroke {
        let transform = pk.transform
        let points = pk.path.map { $0.location.applying(transform) }
        let pressures = pk.path.map { Double($0.force) }
        // 太さは点ごとの幅の真ん中の値（描いた線は同じ太さのはず）。
        let widths = pk.path.map { Double($0.size.width) }.sorted()
        // 線の transform が大きさを変えていれば（キャンバスの座標から画像の座標へ戻した線など）、太さにも掛ける。
        let scale = Double(sqrt(abs(transform.a * transform.d - transform.b * transform.c)))
        let width = (widths.isEmpty ? 1 : widths[widths.count / 2]) * (abs(scale - 1) < 1e-9 || scale == 0 ? 1 : scale)
        return Stroke(
            id: id,
            color: argb(from: pk.ink.color),
            width: width,
            isMarker: pk.ink.inkType == .marker,
            points: points,
            pressures: pressures,
            kind: InkKind.strokeKind(for: pk.ink.inkType)
        )
    }

    // MARK: 色

    nonisolated static func uiColor(_ argb: Int) -> UIColor {
        let c = ARGB.components(argb)
        return UIColor(red: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
    }

    nonisolated static func argb(from color: UIColor) -> Int {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ value: CGFloat) -> Int {
            Int((min(max(value, 0), 1) * 255).rounded())
        }
        return (byte(a) << 24) | (byte(r) << 16) | (byte(g) << 8) | byte(b)
    }
}
