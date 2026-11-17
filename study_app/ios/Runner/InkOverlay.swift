import UIKit

/// Dartから受け取るペン設定。
struct InkPenConfig {
  var color: UIColor = .black
  /// 基準の線幅(画像座標)。
  var width: Double = 2
  var sensitivity: Double = 0
  var pressureGain: Double = 1
  var sharpness: Double = 0
  /// 安定化 0...1。
  var stabilization: Double = 0.2
  var pattern: InkPattern = .solid
  var holdToShape: Bool = true
  /// 蛍光ペンの重ね方。"multiply" / "screen" / "normal"(Dartの確定後の描画と合わせる)。
  var blend: String = "normal"
}

/// 画像座標→Flutterビュー座標の対応と、描画できる範囲。
struct InkViewport {
  var originX: Double
  var originY: Double
  /// 画像1単位あたりの画面pt。
  var scale: Double
  /// 入力を受け付けるビュー座標の範囲(キャンバスの表示領域)。
  var clip: CGRect
  /// 書き込める範囲(画像座標)。
  var board: CGRect
  /// 入力を受け付けない範囲(ビュー座標)。ツールバーやポップオーバーの上。
  var exclusions: [CGRect] = []

  func toImage(_ p: CGPoint) -> CGPoint {
    CGPoint(x: (p.x - originX) / scale, y: (p.y - originY) / scale)
  }
}

/// Apple Pencilの入力をUIKitで直接受け取り、Flutterのフレームを待たずに描く。
///
/// - 取りこぼしのない coalesced touches と、遅延を隠す predicted touches を使う。
///   予測点は書き始めの直後は使わず、使うときも控えめに伸ばす(線が先へ伸びて
///   縮む「ふわっとした」見え方を防ぐ)。
/// - 筆圧は最初に届いた値で確定させる。後から届く確定値で太さを描き直すと、
///   描いたばかりの線の太さが変わって見えるため。
/// - 確定したストロークはDartへ渡し、Dartが同じ形で描き終えるまで表示を残す。
/// 書き味の計測(PERF_LOG付きのビルドでだけ有効)。Documents/ink-perf.log に1ストローク1行で追記する。
enum InkPerf {
  static var enabled = false
  private static var handle: FileHandle?

  static func log(_ line: String) {
    guard enabled else { return }
    if handle == nil {
      let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      let url = dir.appendingPathComponent("ink-perf.log")
      if !FileManager.default.fileExists(atPath: url.path) {
        FileManager.default.createFile(atPath: url.path, contents: nil)
      }
      handle = try? FileHandle(forWritingTo: url)
      _ = try? handle?.seekToEnd()
    }
    let t = ISO8601DateFormatter().string(from: Date())
    handle?.write(Data("\(t) \(line)\n".utf8))
  }
}

final class InkOverlayController: NSObject, UIGestureRecognizerDelegate {
  /// Apple Pencilの最大筆圧の半分を「強く押した」とみなす。
  /// 普段の筆記は最大筆圧のかなり手前に収まるため。
  static let forceForFullPressure = 0.5
  static let holdDelay: TimeInterval = 0.35
  /// 予測点を使い始めるまでの入力点数(240Hzで約30ms)。
  static let minSamplesBeforePrediction = 8
  /// 予測点までの距離をどれだけ使うか。小さいと線がペン先から遅れて見える
  /// (0.55・2点だけのときは、遅れが目立った)。
  static let predictionDamping = 0.9
  /// 使う予測点の数(先の点ほど外れやすいので、上限を設ける)。
  static let maxPredictedPoints = 4
  /// この距離(pt)以上動いたら、静止判定をやり直す。
  static let holdTolerance: CGFloat = 2.5

  private(set) weak var hostView: UIView?
  private let overlay = InkOverlayView()
  private lazy var recognizer = PencilInkRecognizer(owner: self)

  var enabled = false {
    didSet {
      if !enabled, active != nil {
        // 書いている途中で止めると描きかけの線が消える。ペンを離してから止める。
        enabled = true
        deferredDisable = true
        return
      }
      if !enabled { cancelActive() }
    }
  }
  private var deferredDisable = false
  private var deferredNilViewport = false
  var pen = InkPenConfig()
  private(set) var viewport: InkViewport?

  /// ストロークが確定した。Dartに渡す。
  var onStrokeEnded: ((InkStrokeResult) -> Void)?
  /// 描き終わりで静止した。Dartに図形判定を依頼する。
  var onHold: ((_ id: String, _ points: [InkSample]) -> Void)?
  /// Pencilのタッチを受け付けた(Dartは、これが届かなければFlutterの描画に切り替える)。
  var onBegan: ((_ id: String, _ time: TimeInterval) -> Void)?
  /// Pencilのタッチを受け付けなかった。
  var onDeclined: ((_ time: TimeInterval, _ reason: String) -> Void)?
  /// 描きかけの線を取り消した。
  var onCancelled: ((_ id: String) -> Void)?

  private var active: ActiveInkStroke?
  private var pending: [String: PendingInkStroke] = [:]

  func attach(to view: UIView) {
    guard hostView !== view else { return }
    hostView?.removeGestureRecognizer(recognizer)
    overlay.removeFromSuperview()
    hostView = view
    overlay.frame = view.bounds
    overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(overlay)
    view.addGestureRecognizer(recognizer)
    overlay.warmUp()
  }

  func updateViewport(_ viewport: InkViewport?) {
    if viewport == nil, active != nil {
      // 書いている途中は、表示位置の情報を残す(ペンを離してから止める)。
      deferredNilViewport = true
      return
    }
    self.viewport = viewport
    overlay.setClip(viewport?.clip)
    guard let viewport else {
      cancelActive()
      return
    }
    // ズームやスクロールに追従して、表示中の線を描き直す。
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if let active { render(active, viewport: viewport) }
    for stroke in pending.values {
      stroke.layer.path = stroke.makePath(viewport)
    }
    CATransaction.commit()
  }

  /// Dartが同じストロークを描画し終えたので、ネイティブ側の表示を消す。
  func commit(id: String) {
    removePending(id: id)
  }

  /// キャンバス外への入力などでDartが採用しなかった。
  func reject(id: String) {
    removePending(id: id)
    if active?.id == id { cancelActive() }
  }

  /// 静止中に、Dartが判定した整った図形へ置き換えて表示する。
  func showShape(id: String, points: [InkPoint], closed: Bool, alpha: Double? = nil) {
    guard let active, active.id == id, let viewport else { return }
    active.snappedShape = (points, closed)
    active.shapeAlpha = alpha
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    render(active, viewport: viewport)
    CATransaction.commit()
    playShapeHaptic(at: active.lastStill)
  }

  /// 図形に直ったことを、Apple Pencil Proの触覚で知らせる(iOS 17.5以降)。
  private func playShapeHaptic(at location: CGPoint?) {
    guard #available(iOS 17.5, *), let host = hostView, let location else { return }
    let generator = UICanvasFeedbackGenerator(view: host)
    generator.pathCompleted(at: location)
  }

  // MARK: - 入力

  fileprivate func touchBegan(_ touch: UITouch, event: UIEvent) -> Bool {
    guard touch.type == .pencil else { return false }
    // 前のストロークの終了通知が失われていたら、古い状態を捨てる。
    if let stale = active, stale.touch.phase == .ended || stale.touch.phase == .cancelled {
      cancelActive()
    }
    guard enabled else { return decline(touch, "disabled") }
    guard active == nil else { return decline(touch, "busy") }
    guard let viewport else { return decline(touch, "noViewport") }
    let location = touch.preciseLocation(in: overlay)
    guard viewport.clip.contains(location) else { return decline(touch, "outsideClip") }
    guard !viewport.exclusions.contains(where: { $0.contains(location) }) else {
      return decline(touch, "excluded")
    }
    let imagePoint = viewport.toImage(location)
    guard viewport.board.contains(imagePoint) else { return decline(touch, "outsideBoard") }

    let scale = max(viewport.scale, 1e-6)
    // 画面上0.75pt間隔で再サンプリングし、安定化の強さは画面上の長さで決める。
    let stabilizer = InkStabilizer(
      spacing: 0.75 / scale,
      sigma: pen.stabilization * 12 / scale)
    let layer = overlay.makeStrokeLayer(blend: pen.blend)
    let stroke = ActiveInkStroke(
      id: UUID().uuidString,
      touch: touch,
      began: touch.timestamp,
      pen: pen,
      stabilizer: stabilizer,
      spacing: 0.75 / scale,
      layer: layer,
      viewport: viewport)
    active = stroke
    onBegan?(stroke.id, touch.timestamp)
    append(touch, to: stroke, viewport: viewport)
    stroke.lastStill = location
    scheduleHold(stroke)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    render(stroke, viewport: viewport)
    CATransaction.commit()
    return true
  }

  private func decline(_ touch: UITouch, _ reason: String) -> Bool {
    onDeclined?(touch.timestamp, reason)
    return false
  }

  /// 認識器が別のタッチを追跡中で、このタッチを受けられなかった。
  fileprivate func declineBusy(_ touch: UITouch) {
    onDeclined?(touch.timestamp, "busy")
  }

  /// 認識器がリセットされた(システムに中断された)。描きかけの線を取り消す。
  fileprivate func recognizerReset() {
    cancelActive()
  }

  fileprivate func touchMoved(_ touch: UITouch, event: UIEvent) {
    guard let stroke = active, stroke.touch === touch, let viewport else { return }
    let samples = event.coalescedTouches(for: touch) ?? [touch]
    for sample in samples {
      append(sample, to: stroke, viewport: viewport)
    }
    stroke.predicted = dampedPrediction(
      event.predictedTouches(for: touch) ?? [], stroke: stroke, viewport: viewport)

    let location = touch.preciseLocation(in: overlay)
    if let still = stroke.lastStill,
      hypot(location.x - still.x, location.y - still.y) > Self.holdTolerance,
      stroke.snappedShape == nil
    {
      stroke.lastStill = location
      scheduleHold(stroke)
    }
    let renderStart = CACurrentMediaTime()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    render(stroke, viewport: viewport)
    CATransaction.commit()
    if InkPerf.enabled {
      let now = CACurrentMediaTime()
      let renderMs = (now - renderStart) * 1000
      // 指が動いた時刻から、描き終えるまで(同じ時計)。
      let latencyMs = (ProcessInfo.processInfo.systemUptime - touch.timestamp) * 1000
      stroke.perfMoves += 1
      stroke.perfRenderSum += renderMs
      stroke.perfRenderMax = max(stroke.perfRenderMax, renderMs)
      stroke.perfLatencySum += latencyMs
      stroke.perfLatencyMax = max(stroke.perfLatencyMax, latencyMs)
      stroke.perfPoints = stroke.stabilizer.raw.count
    }
  }

  fileprivate func touchEnded(_ touch: UITouch, event: UIEvent) {
    guard let stroke = active, stroke.touch === touch, let viewport else { return }
    for sample in event.coalescedTouches(for: touch) ?? [touch] {
      append(sample, to: stroke, viewport: viewport)
    }
    stroke.predicted = []
    stroke.finished = true
    stroke.endedAt = ProcessInfo.processInfo.systemUptime
    stroke.holdWork?.cancel()
    active = nil

    let centerline = stroke.stabilizer.centerline(finished: true)
    stroke.finalCenterline = centerline
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    render(stroke, viewport: viewport)
    CATransaction.commit()

    let pendingStroke = PendingInkStroke(stroke: stroke)
    pending[stroke.id] = pendingStroke
    // Dartから応答がない場合でも、表示が残り続けないようにする。
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
      self?.removePending(id: stroke.id, timedOut: true)
    }
    onStrokeEnded?(
      InkStrokeResult(
        id: stroke.id,
        began: stroke.began,
        centerline: centerline,
        width: stroke.pen.width,
        spacing: stroke.spacing,
        snapped: stroke.snappedShape != nil,
        viewport: stroke.viewport))
    applyDeferred()
  }

  /// 書いている間は見送っていた、無効化・表示位置の解除を反映する。
  private func applyDeferred() {
    guard active == nil else { return }
    if deferredNilViewport {
      deferredNilViewport = false
      updateViewport(nil)
    }
    if deferredDisable {
      deferredDisable = false
      enabled = false
    }
  }

  fileprivate func touchCancelled(_ touch: UITouch) {
    guard let stroke = active, stroke.touch === touch else { return }
    cancelActive()
    applyDeferred()
  }

  /// 書き始めの予測は当たりにくいので、ある程度描いてから使う。
  private func dampedPrediction(
    _ touches: [UITouch], stroke: ActiveInkStroke, viewport: InkViewport
  ) -> [InkSample] {
    guard let last = stroke.stabilizer.raw.last,
      stroke.stabilizer.raw.count >= Self.minSamplesBeforePrediction
    else { return [] }
    return touches.prefix(Self.maxPredictedPoints).map { touch in
      let p = sample(from: touch, viewport: viewport)
      return InkSample(
        x: last.x + (p.x - last.x) * Self.predictionDamping,
        y: last.y + (p.y - last.y) * Self.predictionDamping,
        p: last.p)
    }
  }

  private func append(_ touch: UITouch, to stroke: ActiveInkStroke, viewport: InkViewport) {
    stroke.stabilizer.add(sample(from: touch, viewport: viewport))
  }

  private func sample(from touch: UITouch, viewport: InkViewport) -> InkSample {
    let p = viewport.toImage(touch.preciseLocation(in: overlay))
    let board = viewport.board
    return InkSample(
      x: min(max(Double(p.x), Double(board.minX)), Double(board.maxX)),
      y: min(max(Double(p.y), Double(board.minY)), Double(board.maxY)),
      p: normalizedPressure(touch))
  }

  private func normalizedPressure(_ touch: UITouch) -> Double {
    let maxForce = Double(touch.maximumPossibleForce)
    guard maxForce > 0 else { return 0.5 }
    return min(1, Double(touch.force) / (maxForce * Self.forceForFullPressure))
  }

  private func scheduleHold(_ stroke: ActiveInkStroke) {
    stroke.holdWork?.cancel()
    guard stroke.pen.holdToShape else { return }
    let work = DispatchWorkItem { [weak self, weak stroke] in
      guard let self, let stroke, self.active === stroke, !stroke.finished else { return }
      self.onHold?(stroke.id, stroke.stabilizer.centerline(finished: true))
    }
    stroke.holdWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDelay, execute: work)
  }

  private func cancelActive() {
    guard let stroke = active else { return }
    stroke.holdWork?.cancel()
    stroke.layer.removeFromSuperlayer()
    active = nil
    onCancelled?(stroke.id)
  }

  private func removePending(id: String, timedOut: Bool = false) {
    guard let stroke = pending.removeValue(forKey: id) else { return }
    if InkPerf.enabled, stroke.stroke.perfMoves > 0 {
      let s = stroke.stroke
      let handoff = (ProcessInfo.processInfo.systemUptime - s.endedAt) * 1000
      InkPerf.log(
        String(
          format:
            "INK stroke pts=%d moves=%d render avg=%.2fms max=%.2fms | input->screen latency avg=%.1fms max=%.1fms | handoff(end->Dart drawn)=%@",
          s.perfPoints, s.perfMoves, s.perfRenderSum / Double(s.perfMoves), s.perfRenderMax,
          s.perfLatencySum / Double(s.perfMoves), s.perfLatencyMax,
          timedOut ? "TIMEOUT(2s)" : String(format: "%.0fms", handoff)))
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    stroke.layer.removeFromSuperlayer()
    CATransaction.commit()
  }

  private func render(_ stroke: ActiveInkStroke, viewport: InkViewport) {
    stroke.apply(viewport: viewport)
  }

  // MARK: - UIGestureRecognizerDelegate

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
  ) -> Bool {
    true
  }
}

struct InkStrokeResult {
  let id: String
  /// UITouch.timestamp(秒)。FlutterのPointerEvent.timeStampと同じ時計。
  let began: TimeInterval
  let centerline: [InkSample]
  /// 書き始め時点の線幅と点間隔。Dartで同じ形に描き直すために渡す。
  let width: Double
  let spacing: Double
  let snapped: Bool
  /// 書き始めた時点の表示位置(見開きでページへ分けるのに使う)。
  let viewport: InkViewport
}

// MARK: - ストロークの状態

final class ActiveInkStroke {
  let id: String
  let touch: UITouch
  let began: TimeInterval
  let pen: InkPenConfig
  let stabilizer: InkStabilizer
  let spacing: Double
  let layer: CAShapeLayer
  let viewport: InkViewport
  var shapeAlpha: Double?
  var predicted: [InkSample] = []
  var lastStill: CGPoint?
  var holdWork: DispatchWorkItem?
  var snappedShape: (points: [InkPoint], closed: Bool)?
  var finished = false
  var finalCenterline: [InkSample]?
  // 計測用。
  var perfMoves = 0
  var perfRenderSum = 0.0
  var perfRenderMax = 0.0
  var perfLatencySum = 0.0
  var perfLatencyMax = 0.0
  var perfPoints = 0
  var endedAt = 0.0

  init(
    id: String, touch: UITouch, began: TimeInterval, pen: InkPenConfig,
    stabilizer: InkStabilizer, spacing: Double, layer: CAShapeLayer, viewport: InkViewport
  ) {
    self.viewport = viewport
    self.id = id
    self.touch = touch
    self.began = began
    self.pen = pen
    self.stabilizer = stabilizer
    self.spacing = spacing
    self.layer = layer
  }

  var outlineStyle: InkOutlineStyle {
    InkOutlineStyle(
      width: pen.width,
      sensitivity: pen.sensitivity,
      pressureGain: pen.pressureGain,
      sharpness: pen.sharpness,
      pattern: pen.pattern,
      spacing: spacing)
  }

  func apply(viewport: InkViewport) {
    if let shape = snappedShape {
      // 図形補正後は、Dartの図形描画と同じく一定幅の線で表示する。
      layer.fillColor = nil
      layer.strokeColor = (shapeAlpha.map { pen.color.withAlphaComponent(CGFloat($0)) } ?? pen.color).cgColor
      layer.lineWidth = CGFloat(pen.width * viewport.scale)
      layer.lineCap = .round
      layer.lineJoin = .round
      layer.path = inkPolylinePath(shape.points, closed: shape.closed, viewport: viewport)
      return
    }
    layer.strokeColor = nil
    layer.fillColor = pen.color.cgColor
    let centerline =
      finalCenterline
      ?? stabilizer.centerline(predicted: predicted, finished: false)
    let polygons = inkOutline(centerline, style: outlineStyle, finished: finished)
    layer.path = inkFillPath(polygons, viewport: viewport)
  }
}

final class PendingInkStroke {
  let stroke: ActiveInkStroke
  var layer: CAShapeLayer { stroke.layer }

  init(stroke: ActiveInkStroke) {
    self.stroke = stroke
  }

  func makePath(_ viewport: InkViewport) -> CGPath? {
    stroke.apply(viewport: viewport)
    return stroke.layer.path
  }
}

func inkFillPath(_ polygons: [[InkPoint]], viewport: InkViewport) -> CGPath {
  let path = CGMutablePath()
  let s = viewport.scale
  for polygon in polygons where polygon.count > 2 {
    path.move(
      to: CGPoint(x: polygon[0].x * s + viewport.originX, y: polygon[0].y * s + viewport.originY))
    for point in polygon.dropFirst() {
      path.addLine(
        to: CGPoint(x: point.x * s + viewport.originX, y: point.y * s + viewport.originY))
    }
    path.closeSubpath()
  }
  return path
}

func inkPolylinePath(_ points: [InkPoint], closed: Bool, viewport: InkViewport) -> CGPath {
  let path = CGMutablePath()
  guard let first = points.first else { return path }
  let s = viewport.scale
  path.move(to: CGPoint(x: first.x * s + viewport.originX, y: first.y * s + viewport.originY))
  for point in points.dropFirst() {
    path.addLine(to: CGPoint(x: point.x * s + viewport.originX, y: point.y * s + viewport.originY))
  }
  if closed { path.closeSubpath() }
  return path
}

// MARK: - ビューと入力の受け口

/// 入力を受けない透明なビュー。キャンバスの表示範囲で切り抜いて線を描く。
final class InkOverlayView: UIView {
  private let clipLayer = CALayer()

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    backgroundColor = .clear
    clipLayer.masksToBounds = true
    layer.addSublayer(clipLayer)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  private static var warmedUp = false

  /// 最初の1画の遅れをなくすため、ほとんど見えない短い線を一度だけ描いておく
  /// (Tertiary NotePad がPencilKitに対して行っているのと同じ考え方)。
  /// 輪郭の計算と、線のレイヤーの最初の描画の準備を、書く前に済ませる。
  func warmUp() {
    guard !Self.warmedUp, window != nil || superview != nil else { return }
    Self.warmedUp = true
    let spacing = 0.75
    let stabilizer = InkStabilizer(spacing: spacing, sigma: 2.4)
    for i in 0..<17 {
      let x = Double(i) * 3
      stabilizer.add(InkSample(x: x, y: 20 + 8 * sin(x / 6), p: 0.5))
    }
    let style = InkOutlineStyle(
      width: 2.5, sensitivity: 0, pressureGain: 1, sharpness: 0, pattern: .solid,
      spacing: spacing)
    let polygons = inkOutline(stabilizer.centerline(finished: true), style: style, finished: true)
    let path = CGMutablePath()
    for polygon in polygons where polygon.count > 2 {
      path.move(to: CGPoint(x: polygon[0].x, y: polygon[0].y))
      for point in polygon.dropFirst() { path.addLine(to: CGPoint(x: point.x, y: point.y)) }
      path.closeSubpath()
    }
    let layer = CAShapeLayer()
    layer.frame = CGRect(x: 0, y: 0, width: 64, height: 40)
    layer.contentsScale = window?.screen.scale ?? UIScreen.main.scale
    layer.fillColor = UIColor.black.cgColor
    layer.path = path
    // 見えないほど薄くする(0にすると描画が省かれて準備にならない)。
    layer.opacity = 0.02
    layer.actions = ["path": NSNull(), "opacity": NSNull()]
    self.layer.addSublayer(layer)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { layer.removeFromSuperlayer() }
  }

  func setClip(_ rect: CGRect?) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let clip = rect ?? .zero
    clipLayer.frame = clip
    // 線のレイヤーはビュー全体の座標で描き、clipLayerで切り抜く。
    for sublayer in clipLayer.sublayers ?? [] {
      sublayer.frame = CGRect(origin: CGPoint(x: -clip.minX, y: -clip.minY), size: bounds.size)
    }
    CATransaction.commit()
  }

  func makeStrokeLayer(blend: String = "normal") -> CAShapeLayer {
    let layer = CAShapeLayer()
    switch blend {
    case "multiply": layer.compositingFilter = "multiplyBlendMode"
    case "screen": layer.compositingFilter = "screenBlendMode"
    default: break
    }
    layer.fillRule = .nonZero
    layer.contentsScale = window?.screen.scale ?? UIScreen.main.scale
    layer.frame = CGRect(
      origin: CGPoint(x: -clipLayer.frame.minX, y: -clipLayer.frame.minY), size: bounds.size)
    // 描画の速さを優先し、アニメーションは一切使わない。
    layer.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull()]
    clipLayer.addSublayer(layer)
    return layer
  }
}

/// Apple Pencilのタッチだけを観察する。Flutter側へのタッチ配送は妨げない。
final class PencilInkRecognizer: UIGestureRecognizer {
  private weak var owner: InkOverlayController?
  private var tracked: UITouch?

  init(owner: InkOverlayController) {
    self.owner = owner
    super.init(target: nil, action: nil)
    allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
    requiresExclusiveTouchType = false
    delegate = owner
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    if let old = tracked, old.phase == .ended || old.phase == .cancelled {
      // 終了の通知を取りこぼした古い追跡は捨てる。
      owner?.recognizerReset()
      tracked = nil
    }
    guard tracked == nil else {
      if let touch = touches.first(where: { $0.type == .pencil }) { owner?.declineBusy(touch) }
      return
    }
    if let touch = touches.first(where: { $0.type == .pencil }),
      owner?.touchBegan(touch, event: event) == true
    {
      tracked = touch
      state = .began
    } else {
      // 描画対象外のタッチは観察しない(Flutter側の処理はそのまま続く)。
      state = .failed
    }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch = tracked, touches.contains(touch) else { return }
    owner?.touchMoved(touch, event: event)
    state = .changed
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch = tracked, touches.contains(touch) else { return }
    owner?.touchEnded(touch, event: event)
    tracked = nil
    state = .ended
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch = tracked, touches.contains(touch) else { return }
    owner?.touchCancelled(touch)
    tracked = nil
    state = .cancelled
  }

  override func reset() {
    super.reset()
    if tracked != nil { owner?.recognizerReset() }
    tracked = nil
  }
}
