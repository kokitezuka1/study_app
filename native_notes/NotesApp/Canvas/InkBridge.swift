import PencilKit
import UIKit

/// PencilKit の線（PKStroke）と、保存の形の線（Stroke）を行き来させる。
///
/// 座標は canvas の座標（＝ページの画像座標）。canvas は bounds を画像の大きさにして、
/// 画面の大きさへの拡大縮小は transform で掛けるので、点の位置も太さもそのまま使える。
/// PKStroke には id が無いので、書き出す時は「色・太さ・点の並び」が同じ線に前の id を引き継がせる。
///
/// 点ごとの太さ・濃さ・ペンの向きと傾き・時刻も保存の線（Stroke.pointDetail）に移すので、
/// 開き直しても・同期しても、描いた時と同じ見た目に戻る（docs/INK-FORMAT.md）。
///
/// キャンバスの書き出しは、キャンバスの線の並びを覚えておき（レイヤーごと）、変わった線だけを直す
/// （`strokes(layerID:canvasStrokes:previous:toImage:)`）。覚えが合わない時は全部を直す。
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

    /// 形が同じ前の線を、前にあった順に1本ずつ配る。
    private struct ShapePool {
        private var pool: [Shape: [Stroke]] = [:]

        init(_ previous: [Stroke]) {
            for stroke in previous {
                pool[Shape(stroke), default: []].append(stroke)
            }
        }

        /// 形が同じ前の線があればそれを（ペンの種類 k や、今のアプリの ink などの項目を落とさない）、
        /// 無ければ新しい id を付けた線を返す。
        mutating func take(_ converted: Stroke) -> Stroke {
            let key = Shape(converted)
            if var same = pool[key], !same.isEmpty {
                let kept = same.removeFirst()
                pool[key] = same
                return kept
            }
            var fresh = converted
            fresh.id = NoteID.make()
            return fresh
        }
    }

    /// キャンバス1枚ぶんの覚え。`fingerprints[i]` はキャンバスの i 本目の線、`pieces[i]` はそれを直した保存の線
    /// （部分消しで分かれた線は複数。全部消えていれば空）。
    private struct LayerCache {
        var fingerprints: [InkStrokeFingerprint]
        var pieces: [[Stroke]]
        /// pieces をつないだもの（ページの線と合っているかを確かめる。同じ線は中の配列を共有するので、比べるのは安い）。
        var flat: [Stroke]
    }

    /// レイヤーの id → 覚え。
    private var caches: [String: LayerCache] = [:]

    /// Stroke → PKStroke。点が無い線は作らない。
    func makePKStrokes(_ strokes: [Stroke]) -> [PKStroke] {
        strokes.compactMap(Self.makePKStroke)
    }

    /// PKDrawing → Stroke（全部を直す）。前の線（previous）と形が同じ線は、前の id をそのまま使う。
    /// 新しく描いた線（や、消しゴムで分かれた線）には新しい id を付ける。
    func strokes(from drawing: PKDrawing, previous: [Stroke]) -> [Stroke] {
        var pool = ShapePool(previous)
        return drawing.strokes.flatMap { pk in InkBridge.strokes(from: pk).map { pool.take($0) } }
    }

    // MARK: 変わった線だけ直す（キャンバスの書き出し）

    /// キャンバスに読み込んだ線を覚える（attachCanvas の後）。`loaded` はそのキャンバスに読み込んだ保存の線。
    /// 点の無い線は PKStroke にならないので外す。数が合わなければ覚えない（次の書き出しで全部を直す）。
    func remember(layerID: String, canvasStrokes: [PKStroke], loaded: [Stroke]) {
        let drawn = loaded.filter { !$0.points.isEmpty }
        guard drawn.count == canvasStrokes.count else {
            caches[layerID] = nil
            return
        }
        store(layerID: layerID, fingerprints: canvasStrokes.map { InkStrokeFingerprint($0) }, pieces: drawn.map { [$0] })
    }

    /// 全部の覚えを捨てる（キャンバスを外した時）。
    func forgetAll() {
        caches = [:]
    }

    /// そのレイヤーのキャンバスの線ごとの、保存の線の本数（部分消しで分かれた線は2以上、全部消えた線は0）。
    /// 覚えが無ければ nil。
    func pieceCounts(layerID: String) -> [Int]? {
        caches[layerID]?.pieces.map(\.count)
    }

    /// レイヤーのキャンバスの線（canvasStrokes。キャンバスの座標）を保存の線にする。前と同じ線は前の線をそのまま使い、
    /// 変わった線・増えた線だけを直す。`previous` はそのレイヤーの今の保存の線（ページの線の並びの順）。
    /// `toImage` はキャンバスの線を画像の座標の線にする（PageCanvasView.imageStroke）。
    /// `finish` は直した線の仕上げ（レイヤーの印を付ける）。前の線と同じ形で覚えるため、ここで掛ける。
    func strokes(layerID: String, canvasStrokes: [PKStroke], previous: [Stroke],
                 toImage: (PKStroke) -> PKStroke, finish: (Stroke) -> Stroke) -> [Stroke] {
        let fingerprints = canvasStrokes.map { InkStrokeFingerprint($0) }
        let pieces: [[Stroke]]
        // 覚えが今のページの線と同じ時だけ使う（ほかの所がページの線を入れ替えていたら、全部を直す）。
        if let cache = caches[layerID], cache.flat == previous {
            pieces = InkBridge.incremental(cache: cache, canvasStrokes: canvasStrokes, fingerprints: fingerprints,
                                           toImage: toImage, finish: finish)
        } else {
            // 覚えが無い・合わない時は、今までどおり全部を直す。
            var pool = ShapePool(previous)
            pieces = canvasStrokes.map { pk in InkBridge.strokes(from: toImage(pk)).map { finish(pool.take($0)) } }
        }
        store(layerID: layerID, fingerprints: fingerprints, pieces: pieces)
        return pieces.flatMap { $0 }
    }

    private func store(layerID: String, fingerprints: [InkStrokeFingerprint], pieces: [[Stroke]]) {
        caches[layerID] = LayerCache(fingerprints: fingerprints, pieces: pieces, flat: pieces.flatMap { $0 })
    }

    /// 覚えと今の線を比べ、変わった線だけを直す。
    private static func incremental(cache: LayerCache, canvasStrokes: [PKStroke], fingerprints: [InkStrokeFingerprint],
                                    toImage: (PKStroke) -> PKStroke, finish: (Stroke) -> Stroke) -> [[Stroke]] {
        let matches = InkStrokeDiff.match(old: cache.fingerprints, new: fingerprints)
        var result: [[Stroke]] = matches.map { match in
            guard let match else { return [] }
            return cache.pieces[match]
        }
        let fresh = matches.indices.filter { matches[$0] == nil }
        guard !fresh.isEmpty else { return result }

        // 今は無い前の線（消した・動かした・色を変えた・部分消しした線）。
        var used = Set(matches.compactMap { $0 })
        var byPath: [InkPathKey: [Int]] = [:]
        for index in cache.fingerprints.indices where !used.contains(index) {
            byPath[cache.fingerprints[index].path, default: []].append(index)
        }
        // 投げ縄で動かした・色を変えた線、部分消しした線は、点の並び（作った時刻・点）が前と同じ。前の線の id を引き継ぐ。
        var leftovers: [(index: Int, converted: [Stroke])] = []
        for index in fresh {
            let converted = InkBridge.strokes(from: toImage(canvasStrokes[index]))
            let key = fingerprints[index].path
            if var candidates = byPath[key], !candidates.isEmpty {
                let old = candidates.removeFirst()
                byPath[key] = candidates
                used.insert(old)
                result[index] = InkBridge.inherit(converted, from: cache.pieces[old]).map(finish)
            } else {
                leftovers.append((index: index, converted: converted))
            }
        }
        guard !leftovers.isEmpty else { return result }
        // 残りは、まだ使っていない前の線と形で比べる（全部を直す時と同じ）。
        let unused = cache.fingerprints.indices.filter { !used.contains($0) }.flatMap { cache.pieces[$0] }
        var pool = ShapePool(unused)
        for item in leftovers {
            result[item.index] = item.converted.map { finish(pool.take($0)) }
        }
        return result
    }

    /// 直した線に、前の線の id と、モデルに無い項目（extra。レイヤーの印・今のアプリの ink）を引き継ぐ。
    /// 前の線より分かれて増えた分には新しい id を付ける。今のアプリのペンの種類（k）は、インクが同じなら保つ。
    private static func inherit(_ converted: [Stroke], from old: [Stroke]) -> [Stroke] {
        converted.enumerated().map { index, stroke in
            var out = stroke
            guard old.indices.contains(index) else {
                out.id = NoteID.make()
                return out
            }
            let before = old[index]
            out.id = before.id
            out.extra = before.extra
            if before.kind != out.kind,
               InkKind.inkType(kind: before.kind, isMarker: before.isMarker) == InkKind.inkType(kind: out.kind, isMarker: out.isMarker) {
                out.kind = before.kind
            }
            return out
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
        // 今のアプリの図形（shape。四角は2点など）は、輪郭の点の並びに直して描く。
        let isShape = stroke.shape != nil && stroke.points.count >= 2
        let points = isShape ? StrokeShapeGeometry.densePolyline(stroke) : stroke.points
        let pressures = isShape ? [] : (stroke.pressures ?? [])
        // 点ごとの値（描いた時の太さ・濃さ・向き・傾き・時刻）。無い線は今までどおり一定の太さ・垂直のペン。
        let detail = isShape ? nil : stroke.usablePointDetail
        let controlPoints: [PKStrokePoint] = points.enumerated().map { index, point in
            func value(_ values: [Double]?, _ fallback: Double) -> CGFloat {
                guard let values, values.indices.contains(index) else { return CGFloat(fallback) }
                return CGFloat(values[index])
            }
            let w = value(detail?.widthRatios, 1) * width
            let h = detail?.heightRatios == nil ? w : value(detail?.heightRatios, 1) * width
            return PKStrokePoint(
                location: point,
                timeOffset: TimeInterval(value(detail?.timeOffsets, Double(index) * 0.01)),
                size: CGSize(width: w, height: h),
                opacity: value(detail?.opacities, 1),
                force: CGFloat(pressures.indices.contains(index) ? pressures[index] : 0.5),
                azimuth: value(detail?.azimuths, 0),
                altitude: value(detail?.altitudes, Double.pi / 2),
                secondaryScale: value(detail?.secondaryScales, 1)
            )
        }
        let path = PKStrokePath(controlPoints: controlPoints, creationDate: Date())
        return PKStroke(ink: ink, path: path, transform: .identity, mask: nil)
    }

    /// PKStroke → Stroke（部分消しの mask は見ない。点の並びをそのまま移す）。
    nonisolated static func stroke(from pk: PKStroke, id: String) -> Stroke {
        stroke(samples: Array(pk.path), ink: pk.ink, transform: pk.transform, id: id)
    }

    /// PKStroke → Stroke の並び。部分消し（ピクセル消しゴム）で mask の付いた線は、残った範囲
    /// （maskedPathRanges）ごとに別の線にする（保存の形には mask が無いので、開き直しても消した所が戻らないように）。
    /// id は空（呼ぶ側が付ける）。
    nonisolated static func strokes(from pk: PKStroke) -> [Stroke] {
        guard pk.mask != nil else { return [stroke(from: pk, id: "")] }
        return pk.maskedPathRanges.compactMap { range -> Stroke? in
            let samples = maskedSamples(pk.path, range: range)
            guard !samples.isEmpty else { return nil }
            return stroke(samples: samples, ink: pk.ink, transform: pk.transform, id: "")
        }
    }

    /// 点の並びの、媒介変数の範囲（整数 i が i 番目の点）の中の点。両端は範囲の端の点（点と点の間なら補間した点）。
    nonisolated static func maskedSamples(_ path: PKStrokePath, range: ClosedRange<CGFloat>) -> [PKStrokePoint] {
        let count = path.count
        guard count > 0 else { return [] }
        let lo = max(0, range.lowerBound)
        let hi = min(CGFloat(count - 1), range.upperBound)
        guard lo <= hi else { return [] }
        func control(_ i: Int) -> PKStrokePoint {
            path[path.index(path.startIndex, offsetBy: min(max(i, 0), count - 1))]
        }
        func point(at t: CGFloat) -> PKStrokePoint {
            let r = t.rounded()
            if abs(t - r) < 1e-6 { return control(Int(r)) }
            return path.interpolatedPoint(at: t)
        }
        var out = [point(at: lo)]
        // lo より大きく hi より小さい整数の点（もとの点そのもの）。
        var i = Int((lo + 1e-6).rounded(.down)) + 1
        while CGFloat(i) < hi - 1e-6 {
            out.append(control(i))
            i += 1
        }
        if hi - lo > 1e-6 { out.append(point(at: hi)) }
        return out
    }

    /// 点（PKStrokePoint）の並び → Stroke。線の transform（キャンバスの座標から画像の座標へ戻すなど）は点に掛け、
    /// 太さには transform の大きさ、ペンの向きには transform の回りを掛ける。
    nonisolated static func stroke(samples: [PKStrokePoint], ink: PKInk, transform: CGAffineTransform, id: String) -> Stroke {
        let points = samples.map { $0.location.applying(transform) }
        let pressures = samples.map { Double($0.force) }
        // 線の transform が大きさを変えていれば（キャンバスの座標から画像の座標へ戻した線など）、太さにも掛ける。
        let scale = Double(sqrt(abs(transform.a * transform.d - transform.b * transform.c)))
        let k = abs(scale - 1) < 1e-9 || scale == 0 ? 1 : scale
        let widths = samples.map { Double($0.size.width) * k }
        let heights = samples.map { Double($0.size.height) * k }
        // 太さ（Stroke.width）は点ごとの幅の真ん中の値。点ごとの太さは、これに対する割合で持つ。
        let sorted = widths.sorted()
        let width = sorted.isEmpty ? 1 : sorted[sorted.count / 2]
        let rotation = Double(atan2(transform.b, transform.a))
        return Stroke(
            id: id,
            color: argb(from: ink.color),
            width: width,
            isMarker: ink.inkType == .marker,
            points: points,
            pressures: pressures,
            kind: InkKind.strokeKind(for: ink.inkType),
            pointDetail: pointDetail(samples: samples, widths: widths, heights: heights, width: width, rotation: rotation)
        )
    }

    /// 点ごとの値。どの点も決まった値（一定の太さ・濃さ 1・向き 0・垂直・0.01 秒ずつ）の値は省く（ファイルを小さく保つ）。
    nonisolated static func pointDetail(samples: [PKStrokePoint], widths: [Double], heights: [Double],
                                        width: Double, rotation: Double) -> StrokePointDetail? {
        var detail = StrokePointDetail()
        if width > 0 {
            let ratios = widths.map { $0 / width }
            if ratios.contains(where: { abs($0 - 1) > 0.0005 }) { detail.widthRatios = ratios }
            if zip(widths, heights).contains(where: { abs($0.0 - $0.1) > width * 0.0005 }) {
                detail.heightRatios = heights.map { $0 / width }
            }
        }
        let opacities = samples.map { Double($0.opacity) }
        if opacities.contains(where: { $0 < 0.995 }) { detail.opacities = opacities }
        let azimuths = samples.map { StrokePointDetail.normalizedAngle(Double($0.azimuth) + rotation) }
        if azimuths.contains(where: { $0 > 0.005 && $0 < 2 * Double.pi - 0.005 }) { detail.azimuths = azimuths }
        let altitudes = samples.map { Double($0.altitude) }
        if altitudes.contains(where: { abs($0 - Double.pi / 2) > 0.005 }) { detail.altitudes = altitudes }
        let times = samples.map { Double($0.timeOffset) }
        if times.enumerated().contains(where: { abs($0.element - Double($0.offset) * 0.01) > 1e-6 }) {
            detail.timeOffsets = times
        }
        let secondary = samples.map { Double($0.secondaryScale) }
        if secondary.contains(where: { abs($0 - 1) > 0.005 }) { detail.secondaryScales = secondary }
        return detail.isEmpty ? nil : detail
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

// MARK: - 線の見分け（変わった線だけ直すため）

/// PKStroke の点の並びの見分け（作った時刻・点の数・始め・真ん中・終わりの点の値）。
/// 投げ縄で動かす・色を変える・部分消しをしても変わらない（transform・インク・mask だけが変わる）。
struct InkPathKey: Hashable, Sendable {
    var created: Double
    var count: Int
    var samples: [Double]

    init(_ path: PKStrokePath) {
        created = path.creationDate.timeIntervalSinceReferenceDate
        count = path.count
        var values: [Double] = []
        if count > 0 {
            for offset in Set([0, count / 2, count - 1]).sorted() {
                let p = path[path.index(path.startIndex, offsetBy: offset)]
                values += [
                    Double(p.location.x), Double(p.location.y), Double(p.size.width), Double(p.size.height),
                    Double(p.opacity), Double(p.force), Double(p.azimuth), Double(p.altitude), p.timeOffset,
                ]
            }
        }
        samples = values
    }
}

/// PKStroke の見分け。値が同じ線は同じ線とみなす（線の点を全部比べずに、決まった少しの値で比べる）。
/// 点の並びのほか、transform（投げ縄で動かした）・インクと色・部分消しの残った範囲を含む。
struct InkStrokeFingerprint: Hashable, Sendable {
    var path: InkPathKey
    var transform: [Double]
    var inkType: String
    var color: Int
    /// 部分消し（mask）のある線だけ、残った範囲（maskedPathRanges）を平らに並べたもの。
    var mask: [Double]?

    init(_ stroke: PKStroke) {
        path = InkPathKey(stroke.path)
        let t = stroke.transform
        transform = [Double(t.a), Double(t.b), Double(t.c), Double(t.d), Double(t.tx), Double(t.ty)]
        inkType = stroke.ink.inkType.rawValue
        color = InkBridge.argb(from: stroke.ink.color)
        if stroke.mask != nil {
            mask = stroke.maskedPathRanges.flatMap { [Double($0.lowerBound), Double($0.upperBound)] }
        } else {
            mask = nil
        }
    }
}

/// 前の線の並びと今の線の並びの対応（純粋な関数。テストできる）。
enum InkStrokeDiff {
    /// 今の並び（new）のそれぞれが、前の並び（old）の何番目と同じか。同じものが無ければ nil。
    /// 同じ値が複数あれば、前から順に1つずつ対応させる（1つの前の線は1回しか使わない）。
    /// 多いのは「後ろに1本足した」「消した」なので、先頭からそろっている所は比べるだけで済ませる。
    static func match<Key: Hashable>(old: [Key], new: [Key]) -> [Int?] {
        var result: [Int?] = []
        result.reserveCapacity(new.count)
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] {
            result.append(prefix)
            prefix += 1
        }
        guard prefix < new.count else { return result }
        var queues: [Key: [Int]] = [:]
        for index in prefix..<old.count {
            queues[old[index], default: []].append(index)
        }
        var cursors: [Key: Int] = [:]
        for index in prefix..<new.count {
            let key = new[index]
            guard let queue = queues[key] else {
                result.append(nil)
                continue
            }
            let cursor = cursors[key, default: 0]
            guard cursor < queue.count else {
                result.append(nil)
                continue
            }
            cursors[key] = cursor + 1
            result.append(queue[cursor])
        }
        return result
    }
}
