import UIKit

/// ペン1・ペン2それぞれの色と太さ。
struct PenSettings: Codable, Equatable, Sendable {
    var color: Int
    var width: Double
}

/// いまの道具。
enum InkTool: Equatable, Sendable {
    case pen(PenSettings)
    case eraser
}

@MainActor
protocol PageCanvasDelegate: AnyObject {
    /// 線を1本描き終わった時、または消しゴムの1回の操作が終わった時に呼ぶ。
    /// before / after は、そのページの線の全体。
    func pageCanvas(_ page: PageCanvasView, didChangeStrokesFrom before: [Stroke], to after: [Stroke])
}

/// 1ページ分の描く面。
///
/// - Apple Pencil だけで描く（指は UIScrollView のスクロールと拡大に使う）。
/// - 書いている最中の線: coalesced touches を全部使って描き、predicted touches は
///   薄い別の線として先に少しだけ見せる（確定はしない）。
/// - 書き終わった線: StrokeTileLayer（CATiledLayer）が描く。
/// - 消しゴム: 触れた線を線ごと消す。1回の操作（指を置いてから離すまで）を1つの履歴にする。
@MainActor
final class PageCanvasView: UIView {
    /// 消しゴムの半径（画面上の pt）。
    static let eraserRadiusPoints: CGFloat = 14

    let pageID: String
    let imageSize: CGSize
    private(set) var strokes: [Stroke]
    var tool: InkTool = .pen(PenSettings(color: 0xFF000000, width: 3))
    /// テスト用。指の動きもペンとして扱う（DEBUG ビルドで起動引数 -UITestFingerInk のときだけ true にする）。
    var acceptsFingerInk = false
    weak var delegate: PageCanvasDelegate?

    override class var layerClass: AnyClass { StrokeTileLayer.self }

    private var tileLayer: StrokeTileLayer {
        layer as! StrokeTileLayer
    }

    // 書いている最中の線（画面上の pt の座標で持つ）。
    private let liveLayer = CAShapeLayer()
    private let predictedLayer = CAShapeLayer()
    private var livePath = CGMutablePath()
    private var liveHasPoint = false

    private var activeTouch: UITouch?
    private var currentPen: PenSettings?
    private var currentPoints: [CGPoint] = []   // 画像座標
    private var currentPressures: [Double] = []
    private var eraseBefore: [Stroke]?
    private var lastLayoutSize: CGSize = .zero

    init(pageID: String, imageSize: CGSize, strokes: [Stroke]) {
        self.pageID = pageID
        self.imageSize = imageSize
        self.strokes = strokes
        super.init(frame: .zero)

        backgroundColor = .white
        isMultipleTouchEnabled = false
        layer.borderColor = UIColor.systemGray4.cgColor
        layer.borderWidth = 0.5

        for shape in [liveLayer, predictedLayer] {
            shape.fillColor = nil
            shape.lineCap = .round
            shape.lineJoin = .round
            layer.addSublayer(shape)
        }
        predictedLayer.opacity = 0.5

        isAccessibilityElement = true
        accessibilityLabel = "ページ"
        accessibilityIdentifier = "page"
        syncTileLayer()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    // MARK: 線の出し入れ

    /// 線のリストを外から差し替える（元に戻す・やり直す）。
    func setStrokes(_ newStrokes: [Stroke]) {
        strokes = newStrokes
        syncTileLayer()
    }

    private func syncTileLayer() {
        tileLayer.update(strokes: strokes, imageSize: imageSize)
        tileLayer.setNeedsDisplay()
        accessibilityValue = "\(strokes.count)"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        liveLayer.frame = bounds
        predictedLayer.frame = bounds
        if bounds.size != lastLayoutSize {
            lastLayoutSize = bounds.size
            tileLayer.setNeedsDisplay()
        }
    }

    // MARK: 座標

    /// 画面の pt → 画像座標。
    private var pointsPerUnit: CGFloat {
        max(bounds.width, 1) / imageSize.width
    }

    private func imagePoint(_ viewPoint: CGPoint) -> CGPoint {
        let k = pointsPerUnit
        return CGPoint(x: viewPoint.x / k, y: viewPoint.y / k)
    }

    private func viewPoint(_ imagePoint: CGPoint) -> CGPoint {
        let k = pointsPerUnit
        return CGPoint(x: imagePoint.x * k, y: imagePoint.y * k)
    }

    // MARK: タッチ

    private func isInkTouch(_ touch: UITouch) -> Bool {
        touch.type == .pencil || (acceptsFingerInk && touch.type == .direct)
    }

    private func pressure(of touch: UITouch) -> Double {
        guard touch.type == .pencil, touch.maximumPossibleForce > 0 else { return 0.5 }
        return min(1, max(0, Double(touch.force / touch.maximumPossibleForce)))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first(where: isInkTouch) else { return }
        activeTouch = touch
        let point = imagePoint(touch.location(in: self))

        switch tool {
        case .pen(let pen):
            currentPen = pen
            currentPoints = [point]
            currentPressures = [pressure(of: touch)]
            liveHasPoint = false
            livePath = CGMutablePath()
            appendLive(viewPoint(point))
            updateLiveAppearance()
        case .eraser:
            eraseBefore = strokes
            eraseAt(point)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]

        switch tool {
        case .pen:
            for sample in coalesced {
                currentPoints.append(imagePoint(sample.location(in: self)))
                currentPressures.append(pressure(of: sample))
                appendLive(sample.location(in: self))
            }
            let predicted = (event?.predictedTouches(for: touch) ?? []).map { $0.location(in: self) }
            updatePredicted(predicted)
        case .eraser:
            for sample in coalesced {
                eraseAt(imagePoint(sample.location(in: self)))
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        switch tool {
        case .pen:
            currentPoints.append(imagePoint(touch.location(in: self)))
            currentPressures.append(pressure(of: touch))
            finishPen()
        case .eraser:
            finishErase()
        }
        activeTouch = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        switch tool {
        case .pen: finishPen()
        case .eraser: finishErase()
        }
        activeTouch = nil
    }

    // MARK: 書いている最中の線

    private func appendLive(_ point: CGPoint) {
        if liveHasPoint {
            livePath.addLine(to: point)
        } else {
            livePath.move(to: point)
            liveHasPoint = true
        }
        liveLayer.path = livePath.copy()
    }

    private func updateLiveAppearance() {
        guard let pen = currentPen else { return }
        let color = ARGB.components(pen.color)
        let uiColor = UIColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
        liveLayer.strokeColor = uiColor.cgColor
        liveLayer.lineWidth = CGFloat(pen.width) * pointsPerUnit
        predictedLayer.strokeColor = uiColor.cgColor
        predictedLayer.lineWidth = CGFloat(pen.width) * pointsPerUnit
    }

    /// 予測された先の点を、最後に確定した点から薄く伸ばして見せる。
    private func updatePredicted(_ predicted: [CGPoint]) {
        guard let last = currentPoints.last, !predicted.isEmpty else {
            predictedLayer.path = nil
            return
        }
        let path = CGMutablePath()
        path.move(to: viewPoint(last))
        for point in predicted {
            path.addLine(to: point)
        }
        predictedLayer.path = path
    }

    private func resetLive() {
        liveLayer.path = nil
        predictedLayer.path = nil
        livePath = CGMutablePath()
        liveHasPoint = false
        currentPen = nil
        currentPoints = []
        currentPressures = []
    }

    // MARK: 確定

    private func finishPen() {
        defer { resetLive() }
        guard let pen = currentPen, !currentPoints.isEmpty else { return }

        let stroke = Stroke(
            id: NoteID.make(),
            color: pen.color,
            width: pen.width,
            isMarker: false,
            points: currentPoints,
            pressures: currentPressures
        )
        let before = strokes
        strokes.append(stroke)
        tileLayer.update(strokes: strokes, imageSize: imageSize)
        tileLayer.setNeedsDisplay(dirtyRect(of: stroke))
        accessibilityValue = "\(strokes.count)"
        delegate?.pageCanvas(self, didChangeStrokesFrom: before, to: strokes)
    }

    private func eraseAt(_ point: CGPoint) {
        let radius = Self.eraserRadiusPoints / pointsPerUnit
        let remaining = StrokeGeometry.erasing(at: point, radius: radius, from: strokes)
        guard remaining.count != strokes.count else { return }
        strokes = remaining
        tileLayer.update(strokes: strokes, imageSize: imageSize)
        tileLayer.setNeedsDisplay()
        accessibilityValue = "\(strokes.count)"
    }

    private func finishErase() {
        defer { eraseBefore = nil }
        guard let before = eraseBefore, before != strokes else { return }
        delegate?.pageCanvas(self, didChangeStrokesFrom: before, to: strokes)
    }

    /// 線が描かれる範囲（タイルレイヤーの座標）。
    private func dirtyRect(of stroke: Stroke) -> CGRect {
        let k = pointsPerUnit
        let box = StrokeGeometry.bounds(of: stroke)
        return CGRect(x: box.minX * k, y: box.minY * k, width: box.width * k, height: box.height * k)
            .insetBy(dx: -2, dy: -2)
    }
}
