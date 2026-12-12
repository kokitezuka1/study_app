import UIKit

/// ページの画面から、ノートの画面へ知らせること。座標はすべてページ座標。
@MainActor
protocol PageViewDelegate: AnyObject {
  func pageViewCurrentTool(_ pageView: PageView) -> ToolKind
  /// 今のペンの色(ARGB)と太さ(ページ座標)。
  func pageViewPenStyle(_ pageView: PageView) -> (color: Int, width: Double)
  func pageView(_ pageView: PageView, didFinishStrokeWith points: [CGPoint], pressures: [Double])
  func pageViewDidBeginErasing(_ pageView: PageView)
  func pageView(_ pageView: PageView, eraseAt points: [CGPoint])
  func pageViewDidEndErasing(_ pageView: PageView)
  /// 消しゴムの半径(ページ座標)。
  func pageViewEraserRadius(_ pageView: PageView) -> Double
}

/// 1ページの画面。
/// - 書き終わった線は `StrokeTileLayer`(タイル単位・見えている所だけ・変わった所だけ描き直す)
/// - 書いている途中の線は `CAShapeLayer`。coalesced touches で取りこぼさず、predicted touches で遅れを隠す。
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
  private var frozenLayers: [CAShapeLayer] = []
  private var livePath = CGMutablePath()
  private var liveSegmentCount = 0
  private var livePoints: [CGPoint] = []
  private var livePressures: [Double] = []
  private var lastViewPoint: CGPoint = .zero
  private var lastMid: CGPoint = .zero
  private var activeTouch: UITouch?
  private var isErasing = false

  /// 書き終えた直後、タイルが描き直されるまで線を残しておくレイヤー(ちらつき防止)。
  private var handoffLayers: [Int: CAShapeLayer] = [:]
  private var handoffCounter = 0

  private let eraserCursor = CAShapeLayer()
  private var renderZoom: CGFloat = 1

  /// 1本の線を何区間ごとに固定レイヤーへ移すか(長い線でも毎回の描き直しを軽くする)。
  private static let freezeEvery = 300
  /// 予測点は書き始めの直後は使わない(線が先へ伸びて縮んで見えるのを防ぐ)。
  private static let predictionMinPoints = 4
  /// これより近い点は捨てる(ページ座標)。
  private static let minPointDistance: CGFloat = 0.35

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
      l.fillColor = nil
      l.lineCap = .round
      l.lineJoin = .round
      l.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
      layer.addSublayer(l)
    }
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
    for l in frozenLayers { l.contentsScale = shapeScale }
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
      beginLiveStroke()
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

  private func beginLiveStroke() {
    let style = delegate?.pageViewPenStyle(self) ?? (color: 0xFF00_0000, width: 4)
    livePoints.removeAll(keepingCapacity: true)
    livePressures.removeAll(keepingCapacity: true)
    livePath = CGMutablePath()
    liveSegmentCount = 0
    let color = StrokeRenderer.cgColor(argb: style.color)
    let width = CGFloat(style.width) * pageScale
    for l in [liveLayer] + frozenLayers {
      l.strokeColor = color
      l.lineWidth = width
    }
    liveLayer.path = nil
  }

  /// coalesced touches を全部取り込み、predicted touches で先を少しだけ描く。
  private func consume(_ touch: UITouch, event: UIEvent?, final: Bool = false) {
    let samples = event?.coalescedTouches(for: touch) ?? [touch]
    for t in samples {
      append(viewPoint: t.preciseLocation(in: self), pressure: pressure(of: t))
    }
    var predicted: [CGPoint] = []
    if !final, livePoints.count >= Self.predictionMinPoints,
       let p = event?.predictedTouches(for: touch)?.first {
      // 予測は1点だけ、控えめに使う。
      predicted = [p.preciseLocation(in: self)]
    }
    refreshLiveLayer(predictedViewPoints: predicted)
  }

  private func pressure(of t: UITouch) -> Double {
    let maxForce = t.maximumPossibleForce
    guard maxForce > 0 else { return 0.5 }
    return Double(min(1, max(0, t.force / maxForce)))
  }

  private func append(viewPoint v: CGPoint, pressure: Double) {
    let p = toPage(v)
    if let last = livePoints.last {
      let dx = p.x - last.x, dy = p.y - last.y
      if dx * dx + dy * dy < Self.minPointDistance * Self.minPointDistance { return }
    }
    livePoints.append(p)
    livePressures.append(pressure)
    // 表示用の道筋は、点が増えるたびに後ろへ足していく(全部を作り直さない)。
    if livePoints.count == 1 {
      livePath.move(to: v)
      lastViewPoint = v
      lastMid = v
      return
    }
    let mid = CGPoint(x: (lastViewPoint.x + v.x) / 2, y: (lastViewPoint.y + v.y) / 2)
    livePath.addQuadCurve(to: mid, control: lastViewPoint)
    lastViewPoint = v
    lastMid = mid
    liveSegmentCount += 1
    if liveSegmentCount >= Self.freezeEvery { freezeLiveSegment() }
  }

  /// ここまでの道筋を固定のレイヤーに移し、続きは新しい道筋で描く。
  private func freezeLiveSegment() {
    let frozen = CAShapeLayer()
    frozen.frame = bounds
    frozen.path = livePath.copy()
    frozen.fillColor = nil
    frozen.strokeColor = liveLayer.strokeColor
    frozen.lineWidth = liveLayer.lineWidth
    frozen.lineCap = .round
    frozen.lineJoin = .round
    frozen.contentsScale = liveLayer.contentsScale
    frozen.actions = ["path": NSNull()]
    layer.insertSublayer(frozen, below: liveLayer)
    frozenLayers.append(frozen)
    livePath = CGMutablePath()
    livePath.move(to: lastMid)
    liveSegmentCount = 0
  }

  private func refreshLiveLayer(predictedViewPoints: [CGPoint]) {
    guard !livePoints.isEmpty, let path = livePath.mutableCopy() else { return }
    path.addLine(to: lastViewPoint)
    for p in predictedViewPoints { path.addLine(to: p) }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    liveLayer.path = path
    CATransaction.commit()
  }

  private func finishLiveStroke() {
    let points = livePoints
    let pressures = livePressures
    if !points.isEmpty {
      showHandoff(points: points)
      delegate?.pageView(self, didFinishStrokeWith: points, pressures: pressures)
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
    for l in frozenLayers { l.removeFromSuperlayer() }
    CATransaction.commit()
    frozenLayers.removeAll()
    livePoints.removeAll(keepingCapacity: true)
    livePressures.removeAll(keepingCapacity: true)
    livePath = CGMutablePath()
    liveSegmentCount = 0
  }

  /// タイルが描き終わるまでの短い間、書いた線をそのまま見せておく。
  private func showHandoff(points: [CGPoint]) {
    let s = pageScale
    let l = CAShapeLayer()
    l.frame = bounds
    l.path = StrokeRenderer.smoothPath(points, transform: CGAffineTransform(scaleX: s, y: s))
    l.fillColor = nil
    l.strokeColor = liveLayer.strokeColor
    l.lineWidth = liveLayer.lineWidth
    l.lineCap = .round
    l.lineJoin = .round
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
