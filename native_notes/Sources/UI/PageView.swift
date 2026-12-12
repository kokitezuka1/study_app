import UIKit

/// ページの画面から、ノートの画面へ知らせること。座標はすべてページ座標。
@MainActor
protocol PageViewDelegate: AnyObject {
  func pageViewCurrentTool(_ pageView: PageView) -> ToolKind
  /// 今のペン(色・太さ・書き味)。
  func pageViewLivePen(_ pageView: PageView) -> LivePen
  /// 書き終えた。`spacing` は中心線の点の間隔(ページ座標)で、線の ink 設定に保存する。
  func pageView(_ pageView: PageView, didFinishStrokeWith points: [CGPoint], pressures: [Double], spacing: Double)
  func pageViewDidBeginErasing(_ pageView: PageView)
  func pageView(_ pageView: PageView, eraseAt points: [CGPoint])
  func pageViewDidEndErasing(_ pageView: PageView)
  /// 消しゴムの半径(ページ座標)。
  func pageViewEraserRadius(_ pageView: PageView) -> Double
}

/// 1ページの画面。
/// - 書き終わった線は `StrokeTileLayer`(タイル単位・見えている所だけ・変わった所だけ描き直す)
/// - 書いている途中の線は `CAShapeLayer`。今のアプリの InkOverlay.swift と同じく、
///   coalesced touches を手ぶれ補正(InkStabilizer)に通し、筆圧インクの輪郭(inkOutline)を塗る。
///   predicted touches は書き始めの直後は使わず、使うときも控えめに伸ばす。
///   書いている間は、書き終わった線を描き直さない。
final class PageView: UIView {
  weak var delegate: PageViewDelegate?
  var pageIndex: Int = 0
  /// ページの大きさ(ページ座標)。
  private(set) var pageSize: CGSize
  /// 指でも書けるか(シミュレーター・UI テスト用)。ふだんは Pencil だけ。
  var allowsFingerDrawing = false

  private let tileLayer = StrokeTileLayer()
  /// 描く準備をした線(ページの線と同じ順)。
  private var rendered: [RenderedStroke] = []
  /// 線の ID ごとの準備済みの形(線は一度書いたら形が変わらないので使い回す)。
  private var renderCache: [String: RenderedStroke] = [:]

  // 書いている途中の線
  private let liveLayer = CAShapeLayer()
  private var stabilizer: InkStabilizer?
  private var livePen: LivePen?
  private var liveSpacing: Double = 1
  private var predicted: [InkSample] = []
  private var activeTouch: UITouch?
  private var isErasing = false

  /// 書き終えた直後、タイルが描き直されるまで線を残しておくレイヤー(ちらつき防止)。
  private var handoffLayers: [Int: CAShapeLayer] = [:]
  private var handoffCounter = 0

  private let eraserCursor = CAShapeLayer()
  private var renderZoom: CGFloat = 1

  /// Apple Pencil の最大筆圧の半分を「強く押した」とみなす(今のアプリと同じ)。
  private static let forceForFullPressure = 0.5
  /// 予測点を使い始めるまでの入力点数(240Hz で約 30ms)。
  private static let minSamplesBeforePrediction = 8
  /// 予測点までの距離をどれだけ使うか。
  private static let predictionDamping = 0.9
  /// 使う予測点の数。
  private static let maxPredictedPoints = 4

  init(pageSize: CGSize) {
    self.pageSize = pageSize
    super.init(frame: .zero)
    backgroundColor = .white
    isOpaque = true
    layer.shadowColor = UIColor.black.cgColor
    layer.shadowOpacity = 0.12
    layer.shadowRadius = 3
    layer.shadowOffset = CGSize(width: 0, height: 1)

    layer.addSublayer(tileLayer)
    for l in [liveLayer, eraserCursor] {
      l.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
      layer.addSublayer(l)
    }
    liveLayer.fillRule = .nonZero
    liveLayer.strokeColor = nil
    eraserCursor.strokeColor = UIColor.systemGray.cgColor
    eraserCursor.fillColor = UIColor.systemGray.withAlphaComponent(0.12).cgColor
    eraserCursor.lineWidth = 1
    eraserCursor.isHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  /// ページ座標 1 あたりの pt。
  var pageScale: CGFloat {
    pageSize.width > 0 ? bounds.width / pageSize.width : 1
  }

  private var displayScale: CGFloat {
    let s = traitCollection.displayScale
    return s > 0 ? s : 2
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    applyContentsScale()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard tileLayer.frame != bounds else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for l in [tileLayer, liveLayer, eraserCursor] as [CALayer] {
      l.frame = bounds
    }
    CATransaction.commit()
    layer.shadowPath = UIBezierPath(rect: bounds).cgPath
    pushSnapshot()
    tileLayer.setNeedsDisplay()
  }

  // MARK: - 書き終わった線

  /// 線を入れ替える。`dirty`(ページ座標)を渡すと、その範囲のタイルだけ描き直す。nil なら全部。
  func setStrokes(_ strokes: [Stroke], dirty: CGRect?) {
    var next: [RenderedStroke] = []
    next.reserveCapacity(strokes.count)
    var cache: [String: RenderedStroke] = [:]
    for s in strokes {
      let r = renderCache[s.id] ?? StrokeRenderer.render(s, pageWidth: Double(pageSize.width))
      next.append(r)
      cache[s.id] = r
    }
    // 消した線も、元に戻すで戻ってくることがあるので少しのあいだ残しておく。
    if renderCache.count < 4000 {
      cache.merge(renderCache) { current, _ in current }
    }
    renderCache = cache
    rendered = next
    pushSnapshot()
    if let dirty, !dirty.isNull {
      tileLayer.setNeedsDisplay(toView(dirty).insetBy(dx: -2, dy: -2))
    } else {
      tileLayer.setNeedsDisplay()
    }
  }

  private func pushSnapshot() {
    tileLayer.snapshot.update(strokes: rendered, pageScale: pageScale)
  }

  /// 拡大が止まったときに呼ぶ。書いている途中の線をその倍率でくっきり描く
  /// (書き終わった線のタイルは、CATiledLayer が倍率に合わせて自分で描き直す)。
  func setRenderZoom(_ zoom: CGFloat) {
    renderZoom = max(zoom, 0.5)
    applyContentsScale()
  }

  private func applyContentsScale() {
    tileLayer.contentsScale = displayScale
    let shapeScale = displayScale * renderZoom
    liveLayer.contentsScale = shapeScale
    eraserCursor.contentsScale = shapeScale
    for l in handoffLayers.values { l.contentsScale = shapeScale }
  }

  // MARK: - 座標

  private func toPage(_ p: CGPoint) -> CGPoint {
    let s = pageScale
    return CGPoint(x: p.x / s, y: p.y / s)
  }

  private func toView(_ p: CGPoint) -> CGPoint {
    let s = pageScale
    return CGPoint(x: p.x * s, y: p.y * s)
  }

  /// ページ座標 1 あたりの、今の画面上の pt(拡大も含む)。
  private var screenScale: Double {
    guard window != nil else { return Double(pageScale * renderZoom) }
    let a = convert(CGPoint.zero, to: nil)
    let b = convert(CGPoint(x: 1, y: 0), to: nil)
    let viewToScreen = hypot(b.x - a.x, b.y - a.y)
    return Double(max(viewToScreen, 1e-6) * pageScale)
  }

  private func toView(_ r: CGRect) -> CGRect {
    let s = pageScale
    return CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s)
  }

  // MARK: - タッチ

  private func accepts(_ touch: UITouch) -> Bool {
    touch.type == .pencil || (allowsFingerDrawing && touch.type == .direct)
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard activeTouch == nil, let touch = touches.first(where: { self.accepts($0) }), let delegate else {
      super.touchesBegan(touches, with: event)
      return
    }
    activeTouch = touch
    if delegate.pageViewCurrentTool(self).isPen {
      isErasing = false
      beginLiveStroke(touch)
      consume(touch, event: event)
    } else {
      isErasing = true
      delegate.pageViewDidBeginErasing(self)
      erase(touch, event: event)
    }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let touch = activeTouch, touches.contains(touch) else {
      super.touchesMoved(touches, with: event)
      return
    }
    if isErasing {
      erase(touch, event: event)
    } else {
      consume(touch, event: event)
    }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let touch = activeTouch, touches.contains(touch) else {
      super.touchesEnded(touches, with: event)
      return
    }
    if isErasing {
      erase(touch, event: event)
      endErasing()
    } else {
      consume(touch, event: event, final: true)
      finishLiveStroke()
    }
    activeTouch = nil
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let touch = activeTouch, touches.contains(touch) else {
      super.touchesCancelled(touches, with: event)
      return
    }
    if isErasing {
      endErasing()
    } else {
      cancelLiveStroke()
    }
    activeTouch = nil
  }

  // MARK: - 書いている途中の線

  private func beginLiveStroke(_ touch: UITouch) {
    let pen = delegate?.pageViewLivePen(self)
      ?? LivePen(color: 0xFF00_0000, width: 5.6, style: .defaults(.ball))
    let scale = screenScale
    // 画面上 0.75pt 間隔で点を並べ直し、手ぶれ補正の強さは画面上の長さで決める(今のアプリと同じ)。
    liveSpacing = PenStyle.spacing(screenScale: scale)
    stabilizer = InkStabilizer(spacing: liveSpacing, sigma: pen.style.stabilizerSigma(screenScale: scale))
    livePen = pen
    predicted = []
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    liveLayer.fillColor = StrokeRenderer.cgColor(argb: pen.color, alphaMultiplier: CGFloat(pen.style.opacity))
    liveLayer.compositingFilter = pen.isMarker ? "multiplyBlendMode" : nil
    liveLayer.path = nil
    CATransaction.commit()
  }

  /// coalesced touches を全部取り込み、predicted touches で先を少しだけ描く。
  private func consume(_ touch: UITouch, event: UIEvent?, final: Bool = false) {
    guard let stabilizer else { return }
    for t in event?.coalescedTouches(for: touch) ?? [touch] {
      stabilizer.add(sample(from: t))
    }
    predicted = final ? [] : dampedPrediction(event?.predictedTouches(for: touch) ?? [])
    if !final { refreshLiveLayer() }
  }

  private func sample(from t: UITouch) -> InkSample {
    let p = toPage(t.preciseLocation(in: self))
    let x = min(max(Double(p.x), 0), Double(pageSize.width))
    let y = min(max(Double(p.y), 0), Double(pageSize.height))
    return InkSample(x: x, y: y, p: pressure(of: t))
  }

  private func pressure(of t: UITouch) -> Double {
    // 指で書くときは筆圧が無いので、まん中の値にする(今のアプリと同じ)。
    guard t.type == .pencil else { return 0.5 }
    let maxForce = Double(t.maximumPossibleForce)
    guard maxForce > 0 else { return 0.5 }
    return min(1, max(0, Double(t.force) / (maxForce * Self.forceForFullPressure)))
  }

  /// 書き始めの予測は当たりにくいので、ある程度描いてから使う。
  private func dampedPrediction(_ touches: [UITouch]) -> [InkSample] {
    guard let stabilizer, let last = stabilizer.raw.last,
          stabilizer.raw.count >= Self.minSamplesBeforePrediction else { return [] }
    return touches.prefix(Self.maxPredictedPoints).map { t in
      let p = sample(from: t)
      return InkSample(
        x: last.x + (p.x - last.x) * Self.predictionDamping,
        y: last.y + (p.y - last.y) * Self.predictionDamping,
        p: last.p)
    }
  }

  private func outlineStyle(_ pen: LivePen) -> InkOutlineStyle {
    pen.style.strokeStyle(spacing: liveSpacing).outline(width: pen.width)
  }

  /// 輪郭の多角形を、ビュー座標の塗りの道筋にする。
  private func fillPath(_ polygons: [[InkPoint]]) -> CGPath {
    let s = Double(pageScale)
    let path = CGMutablePath()
    for polygon in polygons where polygon.count > 2 {
      path.move(to: CGPoint(x: polygon[0].x * s, y: polygon[0].y * s))
      for q in polygon.dropFirst() { path.addLine(to: CGPoint(x: q.x * s, y: q.y * s)) }
      path.closeSubpath()
    }
    return path
  }

  private func refreshLiveLayer() {
    guard let stabilizer, let pen = livePen else { return }
    let centerline = stabilizer.centerline(predicted: predicted, finished: false)
    let polygons = inkOutline(centerline, style: outlineStyle(pen), finished: false)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    liveLayer.path = fillPath(polygons)
    CATransaction.commit()
  }

  private func finishLiveStroke() {
    guard let stabilizer, let pen = livePen else { return clearLiveLayers() }
    let centerline = stabilizer.centerline(finished: true)
    if !centerline.isEmpty {
      let polygons = inkOutline(centerline, style: outlineStyle(pen), finished: true)
      showHandoff(path: fillPath(polygons), pen: pen)
      delegate?.pageView(
        self,
        didFinishStrokeWith: centerline.map { CGPoint(x: $0.x, y: $0.y) },
        pressures: centerline.map(\.p),
        spacing: liveSpacing)
    }
    clearLiveLayers()
  }

  private func cancelLiveStroke() {
    clearLiveLayers()
  }

  private func clearLiveLayers() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    liveLayer.path = nil
    CATransaction.commit()
    stabilizer = nil
    livePen = nil
    predicted = []
  }

  /// タイルが描き終わるまでの短い間、書いた線をそのまま見せておく。
  private func showHandoff(path: CGPath, pen: LivePen) {
    let l = CAShapeLayer()
    l.frame = bounds
    l.path = path
    l.fillRule = .nonZero
    l.strokeColor = nil
    l.fillColor = liveLayer.fillColor
    l.compositingFilter = pen.isMarker ? "multiplyBlendMode" : nil
    l.contentsScale = liveLayer.contentsScale
    l.actions = ["path": NSNull(), "opacity": NSNull()]
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.insertSublayer(l, below: liveLayer)
    CATransaction.commit()
    handoffCounter += 1
    let key = handoffCounter
    handoffLayers[key] = l
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      self?.removeHandoff(key)
    }
  }

  private func removeHandoff(_ key: Int) {
    guard let l = handoffLayers.removeValue(forKey: key) else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    l.removeFromSuperlayer()
    CATransaction.commit()
  }

  // MARK: - 消しゴム

  private func erase(_ touch: UITouch, event: UIEvent?) {
    let samples = event?.coalescedTouches(for: touch) ?? [touch]
    let points = samples.map { toPage($0.preciseLocation(in: self)) }
    if let last = samples.last { moveEraserCursor(to: last.preciseLocation(in: self)) }
    delegate?.pageView(self, eraseAt: points)
  }

  private func endErasing() {
    eraserCursor.isHidden = true
    delegate?.pageViewDidEndErasing(self)
  }

  private func moveEraserCursor(to v: CGPoint) {
    let r = CGFloat(delegate?.pageViewEraserRadius(self) ?? 20) * pageScale
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    eraserCursor.path = CGPath(ellipseIn: CGRect(x: v.x - r, y: v.y - r, width: r * 2, height: r * 2), transform: nil)
    eraserCursor.isHidden = false
    CATransaction.commit()
  }
}
