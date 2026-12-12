// study_app/ios/Runner/InkEngine.swift からの写し(アルゴリズムは study_app/lib/ink/ink_geometry.dart と同じ)。
// 今のアプリで書いたインクの線を、同じ輪郭で描くために使う。元を直したらこちらも同じように直す。

import Foundation

// 手書きインクの幾何エンジン(UIKit非依存)。
//
// Dart側の lib/ink/ink_geometry.dart と同じアルゴリズムを実装している。
// iPadではこちらでライブ描画し、確定した中心線(点列+筆圧)をDartへ渡す。
// Dartは同じ輪郭生成で描き直すため、確定の瞬間に見た目が変わらない。
// どちらかを変更したら、もう一方も必ず同じように変更すること。

struct InkSample {
  var x: Double
  var y: Double
  var p: Double
}

struct InkPoint {
  var x: Double
  var y: Double
}

enum InkPattern: String {
  case solid, dashed, dotted
}

struct InkOutlineStyle {
  /// 基準の線幅(直径、画像座標)。
  var width: Double
  /// 筆圧感度 0...1。0なら線幅一定(ボールペン)。
  var sensitivity: Double
  /// 筆圧による太さ変化の倍率。ブラシペンは1より大きくする。
  var pressureGain: Double
  /// ペン先の鋭さ 0...1。書き始め・書き終わりの細くなり方。
  var sharpness: Double
  var pattern: InkPattern
  /// 画面上約1ptに相当する画像座標の長さ。円弧の分割数に使う。
  var spacing: Double
}

// MARK: - 安定化(手ぶれ補正)

/// 生の入力点列を、等間隔に再サンプリングしてから中心化ガウス平滑化する。
///
/// 平滑化の窓は点の両側で対称にとり、端では窓を縮める。そのため
/// 書き始めの点とペン先の点は常に入力どおりの位置になり、遅延が増えない。
/// ペン先の少し後ろの線は、書き進めるにつれて滑らかな位置へ落ち着く。
final class InkStabilizer {
  let spacing: Double
  let sigma: Double
  let pressureSigma: Double

  private(set) var raw: [InkSample] = []
  private var pendingPressure: Set<Int> = []

  /// 確定済みの再サンプリング点(以後変わらない)。
  private var resampled: [InkSample] = []
  private var walker: ArcWalker
  /// resampledへ取り込み済みの生入力の区間数(raw[i]→raw[i+1]がi番目)。
  private var finalizedSegments = 0

  private let positionRadius: Int
  private let pressureRadius: Int
  private let positionWeights: [Double]
  private let pressureWeights: [Double]
  private var smoothedCache: [InkSample] = []

  /// - Parameters:
  ///   - spacing: 再サンプリング間隔(画像座標)。画面上1pt未満にする。
  ///   - sigma: 位置の平滑化の強さ(画像座標の標準偏差)。
  init(spacing: Double, sigma: Double) {
    self.spacing = max(spacing, 1e-6)
    // 補正0%でも、再サンプリング間隔程度のセンサーノイズだけは除く
    // (見た目の遅れにはならない量)。
    self.sigma = max(sigma, self.spacing)
    // 筆圧は位置を補正しない設定でも、センサーのノイズだけは除く。
    self.pressureSigma = max(self.sigma, 3 * self.spacing)
    positionRadius = inkKernelRadius(sigma: self.sigma, spacing: self.spacing)
    pressureRadius = inkKernelRadius(sigma: pressureSigma, spacing: self.spacing)
    positionWeights = inkGaussianWeights(
      radius: positionRadius, sigma: self.sigma, spacing: self.spacing)
    pressureWeights = inkGaussianWeights(
      radius: pressureRadius, sigma: pressureSigma, spacing: self.spacing)
    walker = ArcWalker(spacing: self.spacing)
  }

  var isEmpty: Bool { raw.isEmpty }

  /// 入力点を追加し、そのインデックスを返す。
  /// [pressurePending]は、後から筆圧の確定値が届く点(Apple Pencilの推定値)。
  @discardableResult
  func add(_ sample: InkSample, pressurePending: Bool = false) -> Int {
    if let last = raw.last, last.x == sample.x, last.y == sample.y {
      // 同じ位置の重複点は曲線計算を不安定にするため、筆圧だけ更新する。
      raw[raw.count - 1].p = sample.p
      if pressurePending { pendingPressure.insert(raw.count - 1) }
      return raw.count - 1
    }
    raw.append(sample)
    let index = raw.count - 1
    if pressurePending { pendingPressure.insert(index) }
    finalizeSegments()
    return index
  }

  /// 推定値だった筆圧の確定値を反映する。
  func updatePressure(at index: Int, to pressure: Double) {
    guard raw.indices.contains(index) else { return }
    raw[index].p = pressure
    pendingPressure.remove(index)
    finalizeSegments()
  }

  /// 現在の中心線を返す。
  /// - Parameters:
  ///   - predicted: OSの予測点。表示にだけ使い、保存はしない。
  ///   - finished: ペンを離した後の最終形ならtrue。
  func centerline(predicted: [InkSample] = [], finished: Bool) -> [InkSample] {
    guard !raw.isEmpty else { return [] }
    if finished { pendingPressure.removeAll() }

    // 未確定の区間(と予測点)を、確定済みの歩行状態の続きから仮に描く。
    var tailWalker = walker
    var all = resampled
    var chain = raw
    if !finished { chain.append(contentsOf: predicted) }
    if all.isEmpty { tailWalker.start(chain[0], into: &all) }
    if chain.count > 1 {
      for segment in finalizedSegments..<(chain.count - 1) {
        walkCatmullRom(chain, segment, &tailWalker, &all)
      }
    }
    tailWalker.finish(chain[chain.count - 1], into: &all)
    return smooth(all, finalLimit: finished ? all.count : resampled.count)
  }

  private func finalizeSegments() {
    // 区間iは、次の点raw[i+2]が来て曲線形が決まり、両端の筆圧が確定したら確定できる。
    let firstPending = pendingPressure.min() ?? Int.max
    while finalizedSegments + 2 < raw.count,
      finalizedSegments + 1 < firstPending
    {
      // 書き始めの点も筆圧が確定してから取り込む。
      if resampled.isEmpty { walker.start(raw[0], into: &resampled) }
      walkCatmullRom(raw, finalizedSegments, &walker, &resampled)
      finalizedSegments += 1
    }
  }

  private func smooth(_ points: [InkSample], finalLimit: Int) -> [InkSample] {
    let n = points.count
    if n <= 2 { return points }
    let k = max(positionRadius, pressureRadius)

    // 窓全体が確定済みの点は結果も変わらないため、キャッシュする。
    let cacheable = finalLimit == n ? 0 : max(0, finalLimit - k)
    if smoothedCache.count < cacheable {
      for i in smoothedCache.count..<cacheable {
        smoothedCache.append(smoothPoint(points, i))
      }
    }
    var out = Array(smoothedCache.prefix(min(smoothedCache.count, n)))
    out.reserveCapacity(n)
    for i in out.count..<n {
      out.append(smoothPoint(points, i))
    }
    return out
  }

  private func smoothPoint(_ points: [InkSample], _ i: Int) -> InkSample {
    let n = points.count
    let edge = min(i, n - 1 - i)
    let rp = min(positionRadius, edge)
    let rq = min(pressureRadius, edge)
    var x = points[i].x * positionWeights[0]
    var y = points[i].y * positionWeights[0]
    var wSum = positionWeights[0]
    if rp > 0 {
      for j in 1...rp {
        let w = positionWeights[j]
        x += (points[i - j].x + points[i + j].x) * w
        y += (points[i - j].y + points[i + j].y) * w
        wSum += 2 * w
      }
    }
    var p = points[i].p * pressureWeights[0]
    var pSum = pressureWeights[0]
    if rq > 0 {
      for j in 1...rq {
        let w = pressureWeights[j]
        p += (points[i - j].p + points[i + j].p) * w
        pSum += 2 * w
      }
    }
    return InkSample(x: x / wSum, y: y / wSum, p: p / pSum)
  }
}

func inkKernelRadius(sigma: Double, spacing: Double) -> Int {
  sigma <= 0 ? 0 : Int((3 * sigma / spacing).rounded(.up))
}

func inkGaussianWeights(radius: Int, sigma: Double, spacing: Double) -> [Double] {
  if radius == 0 { return [1] }
  return (0...radius).map { j in
    let d = Double(j) * spacing
    return exp(-(d * d) / (2 * sigma * sigma))
  }
}

/// 折れ線を一定の弧長間隔で歩き、点を出力する。
struct ArcWalker {
  let spacing: Double
  private var last: InkSample?
  private var carry: Double = 0

  init(spacing: Double) {
    self.spacing = spacing
  }

  mutating func start(_ s: InkSample, into out: inout [InkSample]) {
    last = s
    carry = 0
    out.append(s)
  }

  mutating func walk(to v: InkSample, into out: inout [InkSample]) {
    guard var from = last else {
      start(v, into: &out)
      return
    }
    var dx = v.x - from.x
    var dy = v.y - from.y
    var remaining = (dx * dx + dy * dy).squareRoot()
    if remaining < 1e-12 {
      last = InkSample(x: from.x, y: from.y, p: v.p)
      return
    }
    while carry + remaining >= spacing {
      let step = spacing - carry
      let t = step / remaining
      let next = InkSample(
        x: from.x + dx * t,
        y: from.y + dy * t,
        p: from.p + (v.p - from.p) * t)
      out.append(next)
      from = next
      dx = v.x - from.x
      dy = v.y - from.y
      remaining -= step
      carry = 0
    }
    carry += remaining
    last = v
  }

  /// 最後の点(ペン先)を必ず出力に含める。
  mutating func finish(_ tip: InkSample, into out: inout [InkSample]) {
    walk(to: tip, into: &out)
    if carry > spacing * 0.05 {
      out.append(tip)
    } else if !out.isEmpty {
      out[out.count - 1] = tip
    }
    carry = 0
    last = tip
  }
}

/// 点列chainの区間segment(chain[i]→chain[i+1])を、
/// 向心Catmull-Rom曲線で細かく分割して歩く。
func walkCatmullRom(
  _ chain: [InkSample], _ segment: Int, _ walker: inout ArcWalker, _ out: inout [InkSample]
) {
  let p1 = chain[segment]
  let p2 = chain[segment + 1]
  let p0 =
    segment > 0
    ? chain[segment - 1] : InkSample(x: 2 * p1.x - p2.x, y: 2 * p1.y - p2.y, p: p1.p)
  let p3 =
    segment + 2 < chain.count
    ? chain[segment + 2] : InkSample(x: 2 * p2.x - p1.x, y: 2 * p2.y - p1.y, p: p2.p)
  let chord = hypot(p2.x - p1.x, p2.y - p1.y)
  let steps = max(1, min(64, Int((chord / (walker.spacing * 0.5)).rounded(.up))))
  for k in 1...steps {
    let t = Double(k) / Double(steps)
    var point = centripetalCatmullRom(p0, p1, p2, p3, t)
    point.p = p1.p + (p2.p - p1.p) * t
    walker.walk(to: point, into: &out)
  }
}

/// Barry-Goldman法による向心Catmull-Rom補間(alpha=0.5)。
/// 曲線がループやオーバーシュートを作りにくい。
func centripetalCatmullRom(
  _ p0: InkSample, _ p1: InkSample, _ p2: InkSample, _ p3: InkSample, _ u: Double
) -> InkSample {
  func knot(_ a: InkSample, _ b: InkSample) -> Double {
    let d = (a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)
    return pow(d, 0.25)
  }
  let d01 = knot(p0, p1)
  let d12 = knot(p1, p2)
  let d23 = knot(p2, p3)
  if d01 < 1e-6 || d12 < 1e-6 || d23 < 1e-6 {
    return InkSample(x: p1.x + (p2.x - p1.x) * u, y: p1.y + (p2.y - p1.y) * u, p: 0)
  }
  let t0 = 0.0
  let t1 = t0 + d01
  let t2 = t1 + d12
  let t3 = t2 + d23
  let t = t1 + (t2 - t1) * u
  func lerp(_ a: (Double, Double), _ b: (Double, Double), _ ta: Double, _ tb: Double)
    -> (Double, Double)
  {
    let wa = (tb - t) / (tb - ta)
    let wb = (t - ta) / (tb - ta)
    return (a.0 * wa + b.0 * wb, a.1 * wa + b.1 * wb)
  }
  let q0 = (p0.x, p0.y)
  let q1 = (p1.x, p1.y)
  let q2 = (p2.x, p2.y)
  let q3 = (p3.x, p3.y)
  let a1 = lerp(q0, q1, t0, t1)
  let a2 = lerp(q1, q2, t1, t2)
  let a3 = lerp(q2, q3, t2, t3)
  let b1 = lerp(a1, a2, t0, t2)
  let b2 = lerp(a2, a3, t1, t3)
  let c = lerp(b1, b2, t1, t2)
  return InkSample(x: c.0, y: c.1, p: 0)
}

// MARK: - 輪郭生成

/// 筆圧0...1を線幅の倍率に変換する。p=0.5で1倍。
func inkPressureFactor(_ p: Double, _ style: InkOutlineStyle) -> Double {
  let response = 1.3 * min(max(p, 0), 1) - 0.65
  return max(0.12, 1 + style.sensitivity * style.pressureGain * response)
}

/// 中心線から、塗りつぶし用の多角形群を作る。
///
/// 返す多角形はすべて同じ向き(画像座標で符号付き面積が負)で閉じている。
/// 非ゼロ規則で塗ると全体の和集合になり、半透明でも重なりが濃くならない。
func inkOutline(
  _ samples: [InkSample], style: InkOutlineStyle, finished: Bool
) -> [[InkPoint]] {
  let n = samples.count
  if n == 0 { return [] }
  let halfWidth = style.width / 2

  var arc = [Double](repeating: 0, count: n)
  for i in 1..<max(n, 1) {
    arc[i] = arc[i - 1] + hypot(samples[i].x - samples[i - 1].x, samples[i].y - samples[i - 1].y)
  }
  let total = arc[n - 1]

  // 書き始め・書き終わりの細り(ペン先の鋭さ)。
  let taperLength = style.sharpness * 4 * style.width
  let taperMin = 1 - 0.85 * style.sharpness
  func taper(_ d: Double) -> Double {
    guard taperLength > 0 else { return 1 }
    let u = min(max(d / taperLength, 0), 1)
    return taperMin + (1 - taperMin) * (u * u * (3 - 2 * u))
  }
  var radii = [Double](repeating: 0, count: n)
  for i in 0..<n {
    var r = halfWidth * inkPressureFactor(samples[i].p, style)
    r *= taper(arc[i])
    if finished { r *= taper(total - arc[i]) }
    radii[i] = r
  }

  let spacing = max(style.spacing, 1e-6)
  if n == 1 || total < spacing * 0.5 {
    let r = radii.max() ?? halfWidth
    return [inkCircle(InkPoint(x: samples[0].x, y: samples[0].y), r, spacing)]
  }

  var polygons: [[InkPoint]] = []
  switch style.pattern {
  case .solid:
    appendPiece(samples, radii, 0, n - 1, spacing, &polygons)
  case .dashed:
    let on = max(3 * style.width, spacing * 2)
    let period = on + max(2.2 * style.width, spacing * 2)
    var start: Int? = nil
    for i in 0..<n {
      let drawing = arc[i].truncatingRemainder(dividingBy: period) < on
      if drawing, start == nil { start = i }
      if !drawing || i == n - 1, let s = start {
        let end = drawing ? i : i - 1
        if end > s {
          appendPiece(samples, radii, s, end, spacing, &polygons)
        } else {
          polygons.append(
            inkCircle(InkPoint(x: samples[s].x, y: samples[s].y), radii[s], spacing))
        }
        start = nil
      }
    }
  case .dotted:
    let period = max(2.2 * style.width, spacing * 2)
    var lastCell = -1
    for i in 0..<n {
      let cell = Int(arc[i] / period)
      if cell != lastCell {
        lastCell = cell
        polygons.append(
          inkCircle(InkPoint(x: samples[i].x, y: samples[i].y), radii[i], spacing))
      }
    }
  }
  return polygons
}

private func appendPiece(
  _ c: [InkSample], _ radii: [Double], _ a: Int, _ b: Int, _ spacing: Double,
  _ polygons: inout [[InkPoint]]
) {
  let count = b - a + 1
  var tangents = [InkPoint](repeating: InkPoint(x: 1, y: 0), count: count)
  var previous = InkPoint(x: 1, y: 0)
  for i in a...b {
    let prev = c[max(a, i - 1)]
    let next = c[min(b, i + 1)]
    let dx = next.x - prev.x
    let dy = next.y - prev.y
    let len = hypot(dx, dy)
    let t = len > 1e-12 ? InkPoint(x: dx / len, y: dy / len) : previous
    tangents[i - a] = t
    previous = t
  }

  var left: [InkPoint] = []
  var right: [InkPoint] = []
  left.reserveCapacity(count)
  right.reserveCapacity(count)
  for i in a...b {
    let t = tangents[i - a]
    let r = radii[i]
    left.append(InkPoint(x: c[i].x - t.y * r, y: c[i].y + t.x * r))
    right.append(InkPoint(x: c[i].x + t.y * r, y: c[i].y - t.x * r))
  }

  var polygon: [InkPoint] = []
  polygon.reserveCapacity(count * 2 + 64)
  polygon.append(contentsOf: left)
  // 終端キャップ: 左→前方→右へ、角度が減る向きに半円を描く。
  let tb = tangents[count - 1]
  appendArc(
    &polygon, center: c[b], radius: radii[b], from: atan2(tb.x, -tb.y), spacing: spacing)
  polygon.append(contentsOf: right.reversed())
  // 始端キャップ: 右→後方→左へ。
  let ta = tangents[0]
  appendArc(
    &polygon, center: c[a], radius: radii[a], from: atan2(-ta.x, ta.y), spacing: spacing)
  polygons.append(polygon)

  // 急な曲がりで内側の輪郭が折り返す箇所は、円を重ねて穴を防ぐ。
  var lastCircle = -1
  for k in a..<b {
    let dx = c[k + 1].x - c[k].x
    let dy = c[k + 1].y - c[k].y
    let li = k - a
    let leftBack =
      (left[li + 1].x - left[li].x) * dx + (left[li + 1].y - left[li].y) * dy < 0
    let rightBack =
      (right[li + 1].x - right[li].x) * dx + (right[li + 1].y - right[li].y) * dy < 0
    let reversal =
      tangents[li].x * tangents[li + 1].x + tangents[li].y * tangents[li + 1].y < 0
    if leftBack || rightBack || reversal {
      for idx in [k, k + 1] where idx > lastCircle {
        polygons.append(inkCircle(InkPoint(x: c[idx].x, y: c[idx].y), radii[idx], spacing))
        lastCircle = idx
      }
    }
  }
}

/// 中心からradiusの半円(角度fromからfrom-πへ)の中間点を追加する。両端は含めない。
private func appendArc(
  _ out: inout [InkPoint], center: InkSample, radius: Double, from: Double, spacing: Double
) {
  let segments = max(3, min(32, Int((Double.pi * radius / (2 * spacing)).rounded(.up))))
  for j in 1..<segments {
    let theta = from - Double.pi * Double(j) / Double(segments)
    out.append(InkPoint(x: center.x + radius * cos(theta), y: center.y + radius * sin(theta)))
  }
}

/// 輪郭と同じ向き(角度が減る向き)の円。
func inkCircle(_ center: InkPoint, _ radius: Double, _ spacing: Double) -> [InkPoint] {
  let segments = max(8, min(64, Int((Double.pi * radius / spacing).rounded(.up))))
  return (0..<segments).map { k in
    let theta = -2 * Double.pi * Double(k) / Double(segments)
    return InkPoint(x: center.x + radius * cos(theta), y: center.y + radius * sin(theta))
  }
}
