import PencilKit
import UIKit

// 描き終えた線のあとの処理（今のアプリの editor_canvas.dart と同じ決まり）。
// - こすって消す: 往復を繰り返して塗りつぶすように書いた線なら、その下の線を消し、こすった線も残さない。
// - 丸で囲んで選ぶ: 閉じた丸を書いて1.5秒以内に、その線の上を0.4秒長押しすると、丸の線を消して中を「囲んで選ぶ」で選ぶ。
// - 線の種類（破線・点線）: 描き終えた線を短い線に分ける（InkPatterns.swift）。図形に直した線も分ける。
// 線を書き終えた知らせは「描いて止める」（Pens/StrokeSnapper.swift）から受ける。図形にした線はそちらが置き換える。

/// 書き込みの設定（この端末だけ）。
enum InkGestureSettings {
    static let circleKey = "notes.ink.circleToLasso"
    static let scrubKey = "notes.ink.scribbleToErase"
    static let hoverKey = "notes.ink.hoverIndicator"

    /// 丸で囲んで選ぶ（今のアプリの既定はオン）。
    static func circleToLasso(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: circleKey) as? Bool ?? true
    }

    /// こすって消す（今のアプリの既定はオフ）。
    static func scrubToErase(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: scrubKey) as? Bool ?? false
    }

    /// ペン先を浮かせた時に、書く位置を示す（既定はオン）。
    static func hoverIndicator(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: hoverKey) as? Bool ?? true
    }

    static func setCircleToLasso(_ on: Bool, _ defaults: UserDefaults = .standard) { defaults.set(on, forKey: circleKey) }
    static func setScrubToErase(_ on: Bool, _ defaults: UserDefaults = .standard) { defaults.set(on, forKey: scrubKey) }
    static func setHoverIndicator(_ on: Bool, _ defaults: UserDefaults = .standard) { defaults.set(on, forKey: hoverKey) }

    /// 手ぶれ補正の強さ（0: なし・1: 弱・2: 中・3: 強。既定はなし）。PencilKit には補正の設定が無いので、
    /// ペンを離したあとに、線の点をならして描き直す（書いている間は変わらない）。
    static let smoothingKey = "notes.ink.smoothing"
    static let smoothingNames = ["なし", "弱", "中", "強"]

    static func smoothing(_ defaults: UserDefaults = .standard) -> Int {
        min(max(defaults.integer(forKey: smoothingKey), 0), 3)
    }

    static func setSmoothing(_ level: Int, _ defaults: UserDefaults = .standard) {
        defaults.set(min(max(level, 0), 3), forKey: smoothingKey)
    }
}

/// 描き終えた線の点をならす（手ぶれ補正）。始めと終わりの点は動かさず、太さ・筆圧などはそのまま。
enum StrokeSmoothing {
    /// 強さごとの、前後に見る点の数。
    static func window(for level: Int) -> Int { [0, 2, 4, 7][min(max(level, 0), 3)] }

    static func smoothed(_ stroke: PKStroke, level: Int) -> PKStroke? {
        let w = window(for: level)
        let points = Array(stroke.path)
        guard w > 0, points.count > 4 else { return nil }
        var out: [PKStrokePoint] = []
        out.reserveCapacity(points.count)
        for (i, p) in points.enumerated() {
            // 端に近いほど、見る幅を狭くする（始めと終わりがずれないように）。
            let k = min(w, i, points.count - 1 - i)
            guard k > 0 else {
                out.append(p)
                continue
            }
            var x: CGFloat = 0, y: CGFloat = 0
            for j in (i - k)...(i + k) {
                x += points[j].location.x
                y += points[j].location.y
            }
            let n = CGFloat(2 * k + 1)
            out.append(PKStrokePoint(location: CGPoint(x: x / n, y: y / n), timeOffset: p.timeOffset, size: p.size,
                                     opacity: p.opacity, force: p.force, azimuth: p.azimuth, altitude: p.altitude))
        }
        let path = PKStrokePath(controlPoints: out, creationDate: stroke.path.creationDate)
        return PKStroke(ink: stroke.ink, path: path, transform: stroke.transform, mask: stroke.mask)
    }
}

/// こすって消すの判定（今のアプリの _strokesUnderScribble と同じ。決まりだけ。テストで確かめる）。
enum ScrubGesture {
    /// 往復を繰り返した線か: 点が12以上、線の長さが外接矩形の長い辺の3倍以上、長い向きに沿って4回以上折り返している。
    static func isScrub(_ points: [CGPoint]) -> Bool {
        guard points.count >= 12, let first = points.first else { return false }
        var left = first.x, right = first.x, top = first.y, bottom = first.y
        var length: CGFloat = 0
        for (index, p) in points.enumerated() {
            left = min(left, p.x)
            right = max(right, p.x)
            top = min(top, p.y)
            bottom = max(bottom, p.y)
            if index > 0 { length += hypot(p.x - points[index - 1].x, p.y - points[index - 1].y) }
        }
        let width = right - left, height = bottom - top
        let size = max(width, height)
        guard size > 0, length >= size * 3 else { return false }
        let horizontal = width >= height
        func coord(_ p: CGPoint) -> CGFloat { horizontal ? p.x : p.y }
        let threshold = size * 0.08
        var anchor = coord(first)
        var direction: CGFloat = 0
        var flips = 0
        for p in points.dropFirst() {
            let c = coord(p)
            if direction == 0 {
                if abs(c - anchor) >= threshold {
                    direction = c > anchor ? 1 : -1
                    anchor = c
                }
            } else if (c - anchor) * direction > 0 {
                anchor = c
            } else if (anchor - c) * direction >= threshold {
                flips += 1
                direction = -direction
                anchor = c
            }
        }
        return flips >= 4
    }

    /// こすった範囲（外接矩形を線の太さだけ広げる）に、点の半分以上が入っている線の番号。
    static func targets(scrub: [CGPoint], scrubWidth: CGFloat, strokes: [[CGPoint]]) -> [Int] {
        guard let first = scrub.first else { return [] }
        var area = CGRect(origin: first, size: .zero)
        for p in scrub.dropFirst() { area = area.union(CGRect(origin: p, size: .zero)) }
        area = area.insetBy(dx: -scrubWidth, dy: -scrubWidth)
        return strokes.indices.filter { index in
            let points = strokes[index]
            guard !points.isEmpty else { return false }
            return points.filter { area.contains($0) }.count * 2 >= points.count
        }
    }
}

/// 閉じた丸の判定（今のアプリの closed_stroke.dart と同じ。決まりだけ。テストで確かめる）。
enum ClosedStroke {
    /// 始点と終点の距離が外接矩形の短い辺の20%以下、短い辺が minSize 以上、線の長さが（幅＋高さ）の1.4倍以上、
    /// 囲んだ面積が外接矩形の3割以上なら閉じているとみなす（行って戻るだけの線・細長くつぶれた線は除く）。
    static func isClosed(_ points: [CGPoint], minSize: CGFloat = 0) -> Bool {
        guard points.count >= 8, let first = points.first, let last = points.last else { return false }
        var left = first.x, right = first.x, top = first.y, bottom = first.y
        var length: CGFloat = 0
        for (index, p) in points.enumerated() {
            left = min(left, p.x)
            right = max(right, p.x)
            top = min(top, p.y)
            bottom = max(bottom, p.y)
            if index > 0 { length += hypot(p.x - points[index - 1].x, p.y - points[index - 1].y) }
        }
        let w = right - left, h = bottom - top
        let shortSide = min(w, h)
        guard shortSide > 0, shortSide >= minSize else { return false }
        guard hypot(last.x - first.x, last.y - first.y) <= shortSide * 0.2 else { return false }
        guard length >= (w + h) * 1.4 else { return false }
        var twice: CGFloat = 0
        for i in points.indices {
            let a = points[i]
            let b = points[(i + 1) % points.count]
            twice += a.x * b.y - b.x * a.y
        }
        return abs(twice) / 2 >= w * h * 0.3
    }

    /// 点から折れ線までの最短距離。
    static func distance(from p: CGPoint, toPolyline points: [CGPoint]) -> CGFloat {
        guard let first = points.first else { return .infinity }
        guard points.count > 1 else { return hypot(p.x - first.x, p.y - first.y) }
        var best = CGFloat.infinity
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            let abx = b.x - a.x, aby = b.y - a.y
            let len2 = abx * abx + aby * aby
            let t = len2 == 0 ? 0 : min(max(((p.x - a.x) * abx + (p.y - a.y) * aby) / len2, 0), 1)
            best = min(best, hypot(p.x - (a.x + abx * t), p.y - (a.y + aby * t)))
        }
        return best
    }
}

/// 描き終えた線を受け取る側（「描いて止める」の StrokeSnapper から呼ばれる）。
@MainActor
protocol InkStrokeEffectsHandling: AnyObject {
    /// 図形にしなかった線を PencilKit が書き終えた時（キャンバスの `index` 番目＝最後の線）。線を置き換えるなら true。
    func strokeFinished(_ stroke: PKStroke, at index: Int, pen: PenSettings, on page: PageCanvasView) -> Bool
    /// 図形に直した線を、線の種類に合わせて分けたもの（実線ならそのまま1本）。
    func patterned(_ stroke: PKStroke, pen: PenSettings?) -> [PKStroke]
    /// 図形に直した線（画像座標・今のアプリの形）を、キャンバスの `index` 番目に置いた時。`created` はその線の作った時刻。
    func shapeSnapped(_ shape: Stroke, at index: Int, created: Date, on page: PageCanvasView)
}

/// こすって消す・丸で囲んで選ぶ・線の種類を受け持つ。EditorToolsController が持つ。
@MainActor
final class InkGestureController: NSObject, InkStrokeEffectsHandling {
    /// 丸を覚えておく時間（今のアプリと同じ1.5秒）。
    static let circleMemory: TimeInterval = 1.5
    /// 丸の上の長押しの時間（ページの長押しメニューより先に決まる0.4秒）。
    static let circlePressDuration: TimeInterval = 0.4
    /// 丸の線から、どれだけ近ければ丸の上とみなすか（画面の pt）。
    static let circleTouchSlop: CGFloat = 16

    private weak var editor: NoteEditorViewController?
    private weak var tools: EditorToolsController?
    private var pressGesture: UILongPressGestureRecognizer?
    private let feedback = UISelectionFeedbackGenerator()

    /// 書いたばかりの閉じた丸（画像座標）。`created` はその線（と分けたかけら）の作った時刻。
    private struct RememberedCircle {
        var pageID: String
        var created: Date
        var polygon: [CGPoint]
        var at: Date
    }
    private var circle: RememberedCircle?

    init(editor: NoteEditorViewController, tools: EditorToolsController) {
        self.editor = editor
        self.tools = tools
        super.init()
    }

    /// 丸の上の長押しを見るジェスチャーを載せる（viewDidLoad の後に1回）。
    func install() {
        guard let editor else { return }
        let press = UILongPressGestureRecognizer(target: self, action: #selector(handlePress(_:)))
        press.minimumPressDuration = Self.circlePressDuration
        press.allowableMovement = 10
        press.cancelsTouchesInView = false
        press.delaysTouchesBegan = false
        press.delaysTouchesEnded = false
        press.allowedTouchTypes = [UITouch.TouchType.pencil, .direct].map { NSNumber(value: $0.rawValue) }
        press.delegate = self
        editor.pageContainer.addGestureRecognizer(press)
        pressGesture = press
    }

    /// ページの「描いて止める」に、描き終えた線を知らせてもらう（見えているページが変わるたびに呼ぶ。何度呼んでもよい）。
    func attach(to page: PageCanvasView) {
        guard let snapper = page.shapeSnapper, snapper.effects !== self else { return }
        snapper.effects = self
    }

    // MARK: InkStrokeEffectsHandling

    func strokeFinished(_ stroke: PKStroke, at index: Int, pen: PenSettings, on page: PageCanvasView) -> Bool {
        circle = nil
        guard let canvas = page.canvas else { return false }
        // 定規（目盛りの定規・三角定規・分度器）の辺に沿って描いた線は、辺にぴったり沿わせる（RulerOverlay.swift）。
        if tools?.ruler?.snapStrokeIfNeeded(stroke, at: index, pen: pen, on: page) == true { return true }
        let points = stroke.path.map { $0.location.applying(stroke.transform) }
        let created = stroke.path.creationDate

        // こすって消す。下に線が無ければ、普通の線として残す。
        if InkGestureSettings.scrubToErase(), ScrubGesture.isScrub(points) {
            let others = canvas.drawing.strokes.prefix(index).map { other in
                other.path.map { $0.location.applying(other.transform) }
            }
            let widths = stroke.path.map(\.size.width).sorted()
            let width = widths.isEmpty ? 2 : widths[widths.count / 2]
            let hits = ScrubGesture.targets(scrub: points, scrubWidth: width, strokes: Array(others))
            if !hits.isEmpty {
                replaceLast(on: page, index: index, created: created, actionName: "こすって消す",
                            removing: Set(hits), appending: [])
                return true
            }
        }

        // 丸で囲んで選ぶ（覚えておくだけ。線はそのまま残す）。
        if InkGestureSettings.circleToLasso(), !pen.type.isMarker, page.inkScale > 0,
           ClosedStroke.isClosed(points, minSize: page.imageSize.width * 0.02 * page.inkScale) {
            // キャンバスの座標 → 画像の座標（ページの外に広げたページでは、受け持つ範囲の左上の分もずらす）。
            circle = RememberedCircle(
                pageID: page.pageID, created: created,
                polygon: points.map { page.imagePoint(fromCanvas: $0) }, at: Date()
            )
        }

        // 手ぶれ補正（設定したときだけ。蛍光ペンには使わない）。
        let smooth = pen.type.isMarker ? nil : StrokeSmoothing.smoothed(stroke, level: InkGestureSettings.smoothing())
        let base = smooth ?? stroke

        // 線の種類（破線・点線）。
        let pieces = InkPatternSplitter.split(base, pattern: InkPatternStore.pattern(forPen: pen.id))
        guard pieces.count > 1 || smooth != nil else { return false }
        replaceLast(on: page, index: index, created: created,
                    actionName: pieces.count > 1 ? "線の種類" : "手ぶれ補正", removing: [], appending: pieces)
        return true
    }

    func patterned(_ stroke: PKStroke, pen: PenSettings?) -> [PKStroke] {
        guard let pen else { return [stroke] }
        return InkPatternSplitter.split(stroke, pattern: InkPatternStore.pattern(forPen: pen.id))
    }

    func shapeSnapped(_ shape: Stroke, at index: Int, created: Date, on page: PageCanvasView) {
        tools?.snappedShapeDidPlace(shape, at: index, created: created, on: page)
    }

    /// 書いたばかりの線（最後の線）を外し、前の線のうち `removing` の番号のものも外して、`appending` を足す。
    /// PencilKit の知らせが終わってから（次の回り）、その間に線が変わっていなければ（元に戻した・次の線を描いた）、
    /// 1回の操作として元に戻せる形で入れ替える。
    private func replaceLast(on page: PageCanvasView, index: Int, created: Date, actionName: String,
                             removing: Set<Int>, appending pieces: [PKStroke]) {
        let box = PKStrokesBox(strokes: pieces)
        Task { @MainActor [weak page] in
            guard let page, let canvas = page.canvas else { return }
            var drawing = canvas.drawing
            guard drawing.strokes.count == index + 1, let last = drawing.strokes.last,
                  last.path.creationDate == created else { return }
            let kept = drawing.strokes.prefix(index).enumerated().filter { !removing.contains($0.offset) }.map(\.element)
            drawing.strokes = kept + box.strokes
            page.replaceDrawing(drawing, actionName: actionName)
        }
    }

    // MARK: 丸の上の長押し

    @objc private func handlePress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let remembered = circle, let editor,
              let page = editor.pageViews.first(where: { $0.pageID == remembered.pageID }) else { return }
        circle = nil
        feedback.selectionChanged()
        // 長押しのペン先が描き始めた点を取り消す（描くジェスチャーを一度止めると、その線は書かれない）。
        for view in editor.pageViews {
            guard let drawingGesture = view.canvas?.drawingGestureRecognizer else { continue }
            drawingGesture.isEnabled = false
            drawingGesture.isEnabled = true
        }
        // ページの長押しメニュー（画像・テキストの貼り付けなど）は出さない。
        for recognizer in page.gestureRecognizers ?? [] where recognizer is UILongPressGestureRecognizer {
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
        let pageID = remembered.pageID
        let created = remembered.created
        let polygon = remembered.polygon
        Task { @MainActor [weak self, weak page] in
            guard let self, let page else { return }
            // 丸の線（破線・点線で分けたかけらも）は選ぶためだけの線なので消す（元に戻すと戻る）。
            if let canvas = page.canvas {
                var drawing = canvas.drawing
                let before = drawing.strokes.count
                drawing.strokes.removeAll { $0.path.creationDate == created }
                if drawing.strokes.count != before {
                    page.replaceDrawing(drawing, actionName: "丸で囲んで選ぶ")
                }
            }
            self.tools?.selectEnclosed(by: polygon, pageID: pageID)
        }
    }
}

extension InkGestureController: UIGestureRecognizerDelegate {
    /// 丸を覚えている間に、その線の近くに触れた時だけ受ける。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === pressGesture else { return true }
        guard let remembered = circle, Date().timeIntervalSince(remembered.at) < Self.circleMemory,
              InkGestureSettings.circleToLasso(),
              let page = editor?.pageViews.first(where: { $0.pageID == remembered.pageID }),
              page.bounds.width > 0, page.imageSize.width > 0 else { return false }
        let k = page.bounds.width / page.imageSize.width
        let local = touch.location(in: page)
        let point = CGPoint(x: local.x / k, y: local.y / k)
        return ClosedStroke.distance(from: point, toPolyline: remembered.polygon) * k <= Self.circleTouchSlop
    }

    /// 描く・スクロール・ページの操作と同時に動かす（邪魔をしない）。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer === pressGesture
    }
}

/// PKStroke の並びを Task に渡すための箱。
struct PKStrokesBox: @unchecked Sendable {
    let strokes: [PKStroke]
}
