import 'dart:math' as math;
import 'dart:ui';

// 手書きインクの幾何エンジン。
//
// ios/Runner/InkEngine.swift と同じアルゴリズムを実装している。
// iPadではネイティブ側でライブ描画し、確定した中心線をこちらで描き直す。
// 同じ輪郭生成を使うため、確定の瞬間に見た目が変わらない。
// どちらかを変更したら、もう一方も必ず同じように変更すること。

class InkSample {
  const InkSample(this.x, this.y, this.p);

  final double x;
  final double y;

  /// 筆圧 0...1。
  final double p;

  InkSample withPressure(double pressure) => InkSample(x, y, pressure);
}

enum InkPattern { solid, dashed, dotted }

InkPattern inkPatternFromName(Object? name) {
  for (final pattern in InkPattern.values) {
    if (pattern.name == name) return pattern;
  }
  return InkPattern.solid;
}

class InkOutlineStyle {
  const InkOutlineStyle({
    required this.width,
    required this.sensitivity,
    required this.pressureGain,
    required this.sharpness,
    required this.pattern,
    required this.spacing,
  });

  /// 基準の線幅(直径、画像座標)。
  final double width;

  /// 筆圧感度 0...1。0なら線幅一定(ボールペン)。
  final double sensitivity;

  /// 筆圧による太さ変化の倍率。ブラシペンは1より大きくする。
  final double pressureGain;

  /// ペン先の鋭さ 0...1。書き始め・書き終わりの細くなり方。
  final double sharpness;
  final InkPattern pattern;

  /// 画面上約1ptに相当する画像座標の長さ。円弧の分割数に使う。
  final double spacing;
}

// ---- 安定化(手ぶれ補正) ----

/// 生の入力点列を、等間隔に再サンプリングしてから中心化ガウス平滑化する。
///
/// 平滑化の窓は点の両側で対称にとり、端では窓を縮める。そのため
/// 書き始めの点とペン先の点は常に入力どおりの位置になり、遅延が増えない。
/// ペン先の少し後ろの線は、書き進めるにつれて滑らかな位置へ落ち着く。
class InkStabilizer {
  /// [spacing]は再サンプリング間隔(画像座標、画面上1pt未満にする)。
  /// [sigma]は位置の平滑化の強さ(画像座標の標準偏差)。
  factory InkStabilizer({required double spacing, required double sigma}) {
    final h = math.max(spacing, 1e-6);
    // 補正0%でも、再サンプリング間隔程度のセンサーノイズだけは除く
    // (見た目の遅れにはならない量)。
    final s = math.max(sigma, h);
    // 筆圧は位置を補正しない設定でも、センサーのノイズだけは除く。
    final ps = math.max(s, 3 * h);
    final positionRadius = inkKernelRadius(s, h);
    final pressureRadius = inkKernelRadius(ps, h);
    return InkStabilizer._(
      h,
      s,
      positionRadius,
      pressureRadius,
      inkGaussianWeights(positionRadius, s, h),
      inkGaussianWeights(pressureRadius, ps, h),
    );
  }

  InkStabilizer._(
    this.spacing,
    this.sigma,
    this._positionRadius,
    this._pressureRadius,
    this._positionWeights,
    this._pressureWeights,
  ) : _walker = ArcWalker(spacing);

  final double spacing;
  final double sigma;
  final int _positionRadius;
  final int _pressureRadius;
  final List<double> _positionWeights;
  final List<double> _pressureWeights;

  final List<InkSample> raw = [];
  final Set<int> _pendingPressure = {};

  /// 確定済みの再サンプリング点(以後変わらない)。
  final List<InkSample> _resampled = [];
  ArcWalker _walker;

  /// _resampledへ取り込み済みの生入力の区間数(raw[i]→raw[i+1]がi番目)。
  int _finalizedSegments = 0;
  final List<InkSample> _smoothedCache = [];

  bool get isEmpty => raw.isEmpty;

  /// 入力点を追加し、そのインデックスを返す。
  /// [pressurePending]は、後から筆圧の確定値が届く点。
  int add(InkSample sample, {bool pressurePending = false}) {
    if (raw.isNotEmpty && raw.last.x == sample.x && raw.last.y == sample.y) {
      // 同じ位置の重複点は曲線計算を不安定にするため、筆圧だけ更新する。
      raw[raw.length - 1] = raw.last.withPressure(sample.p);
      if (pressurePending) _pendingPressure.add(raw.length - 1);
      return raw.length - 1;
    }
    raw.add(sample);
    final index = raw.length - 1;
    if (pressurePending) _pendingPressure.add(index);
    _finalizeSegments();
    return index;
  }

  /// 推定値だった筆圧の確定値を反映する。
  void updatePressure(int index, double pressure) {
    if (index < 0 || index >= raw.length) return;
    raw[index] = raw[index].withPressure(pressure);
    _pendingPressure.remove(index);
    _finalizeSegments();
  }

  /// 現在の中心線を返す。[predicted]は表示にだけ使う予測点。
  List<InkSample> centerline({
    List<InkSample> predicted = const [],
    required bool finished,
  }) {
    if (raw.isEmpty) return const [];
    if (finished) _pendingPressure.clear();

    // 未確定の区間(と予測点)を、確定済みの歩行状態の続きから仮に描く。
    final tailWalker = _walker.copy();
    final all = List<InkSample>.of(_resampled);
    final chain = finished ? raw : [...raw, ...predicted];
    if (all.isEmpty) tailWalker.start(chain[0], all);
    for (var segment = _finalizedSegments;
        segment < chain.length - 1;
        segment++) {
      walkCatmullRom(chain, segment, tailWalker, all);
    }
    tailWalker.finish(chain[chain.length - 1], all);
    return _smooth(all, finished ? all.length : _resampled.length);
  }

  void _finalizeSegments() {
    // 区間iは、次の点raw[i+2]が来て曲線形が決まり、両端の筆圧が確定したら確定できる。
    var firstPending = 1 << 62;
    for (final index in _pendingPressure) {
      if (index < firstPending) firstPending = index;
    }
    while (_finalizedSegments + 2 < raw.length &&
        _finalizedSegments + 1 < firstPending) {
      // 書き始めの点も筆圧が確定してから取り込む。
      if (_resampled.isEmpty) _walker.start(raw[0], _resampled);
      walkCatmullRom(raw, _finalizedSegments, _walker, _resampled);
      _finalizedSegments++;
    }
  }

  List<InkSample> _smooth(List<InkSample> points, int finalLimit) {
    final n = points.length;
    if (n <= 2) return points;
    final k = math.max(_positionRadius, _pressureRadius);

    // 窓全体が確定済みの点は結果も変わらないため、キャッシュする。
    final cacheable = finalLimit == n ? 0 : math.max(0, finalLimit - k);
    for (var i = _smoothedCache.length; i < cacheable; i++) {
      _smoothedCache.add(_smoothPoint(points, i));
    }
    final out = <InkSample>[
      ..._smoothedCache.take(math.min(_smoothedCache.length, n)),
    ];
    for (var i = out.length; i < n; i++) {
      out.add(_smoothPoint(points, i));
    }
    return out;
  }

  InkSample _smoothPoint(List<InkSample> points, int i) {
    final n = points.length;
    final edge = math.min(i, n - 1 - i);
    final rp = math.min(_positionRadius, edge);
    final rq = math.min(_pressureRadius, edge);
    var x = points[i].x * _positionWeights[0];
    var y = points[i].y * _positionWeights[0];
    var wSum = _positionWeights[0];
    for (var j = 1; j <= rp; j++) {
      final w = _positionWeights[j];
      x += (points[i - j].x + points[i + j].x) * w;
      y += (points[i - j].y + points[i + j].y) * w;
      wSum += 2 * w;
    }
    var p = points[i].p * _pressureWeights[0];
    var pSum = _pressureWeights[0];
    for (var j = 1; j <= rq; j++) {
      final w = _pressureWeights[j];
      p += (points[i - j].p + points[i + j].p) * w;
      pSum += 2 * w;
    }
    return InkSample(x / wSum, y / wSum, p / pSum);
  }
}

int inkKernelRadius(double sigma, double spacing) =>
    sigma <= 0 ? 0 : (3 * sigma / spacing).ceil();

List<double> inkGaussianWeights(int radius, double sigma, double spacing) {
  if (radius == 0) return const [1];
  return [
    for (var j = 0; j <= radius; j++)
      math.exp(-((j * spacing) * (j * spacing)) / (2 * sigma * sigma)),
  ];
}

/// 折れ線を一定の弧長間隔で歩き、点を出力する。
class ArcWalker {
  ArcWalker(this.spacing);

  final double spacing;
  InkSample? _last;
  double _carry = 0;

  ArcWalker copy() => ArcWalker(spacing)
    .._last = _last
    .._carry = _carry;

  void start(InkSample s, List<InkSample> out) {
    _last = s;
    _carry = 0;
    out.add(s);
  }

  void walk(InkSample v, List<InkSample> out) {
    final last = _last;
    if (last == null) {
      start(v, out);
      return;
    }
    var from = last;
    var dx = v.x - from.x;
    var dy = v.y - from.y;
    var remaining = math.sqrt(dx * dx + dy * dy);
    if (remaining < 1e-12) {
      _last = InkSample(from.x, from.y, v.p);
      return;
    }
    while (_carry + remaining >= spacing) {
      final step = spacing - _carry;
      final t = step / remaining;
      final next = InkSample(
        from.x + dx * t,
        from.y + dy * t,
        from.p + (v.p - from.p) * t,
      );
      out.add(next);
      from = next;
      dx = v.x - from.x;
      dy = v.y - from.y;
      remaining -= step;
      _carry = 0;
    }
    _carry += remaining;
    _last = v;
  }

  /// 最後の点(ペン先)を必ず出力に含める。
  void finish(InkSample tip, List<InkSample> out) {
    walk(tip, out);
    if (_carry > spacing * 0.05) {
      out.add(tip);
    } else if (out.isNotEmpty) {
      out[out.length - 1] = tip;
    }
    _carry = 0;
    _last = tip;
  }
}

/// 点列chainの区間segment(chain[i]→chain[i+1])を、
/// 向心Catmull-Rom曲線で細かく分割して歩く。
void walkCatmullRom(
  List<InkSample> chain,
  int segment,
  ArcWalker walker,
  List<InkSample> out,
) {
  final p1 = chain[segment];
  final p2 = chain[segment + 1];
  final p0 = segment > 0
      ? chain[segment - 1]
      : InkSample(2 * p1.x - p2.x, 2 * p1.y - p2.y, p1.p);
  final p3 = segment + 2 < chain.length
      ? chain[segment + 2]
      : InkSample(2 * p2.x - p1.x, 2 * p2.y - p1.y, p2.p);
  final chord = _hypot(p2.x - p1.x, p2.y - p1.y);
  final steps =
      math.max(1, math.min(64, (chord / (walker.spacing * 0.5)).ceil()));
  for (var k = 1; k <= steps; k++) {
    final t = k / steps;
    final point = centripetalCatmullRom(p0, p1, p2, p3, t);
    walker.walk(InkSample(point.x, point.y, p1.p + (p2.p - p1.p) * t), out);
  }
}

/// Barry-Goldman法による向心Catmull-Rom補間(alpha=0.5)。
/// 曲線がループやオーバーシュートを作りにくい。
InkSample centripetalCatmullRom(
  InkSample p0,
  InkSample p1,
  InkSample p2,
  InkSample p3,
  double u,
) {
  double knot(InkSample a, InkSample b) {
    final d = (a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y);
    return math.pow(d, 0.25).toDouble();
  }

  final d01 = knot(p0, p1);
  final d12 = knot(p1, p2);
  final d23 = knot(p2, p3);
  if (d01 < 1e-6 || d12 < 1e-6 || d23 < 1e-6) {
    return InkSample(p1.x + (p2.x - p1.x) * u, p1.y + (p2.y - p1.y) * u, 0);
  }
  const t0 = 0.0;
  final t1 = t0 + d01;
  final t2 = t1 + d12;
  final t3 = t2 + d23;
  final t = t1 + (t2 - t1) * u;
  (double, double) lerp(
    (double, double) a,
    (double, double) b,
    double ta,
    double tb,
  ) {
    final wa = (tb - t) / (tb - ta);
    final wb = (t - ta) / (tb - ta);
    return (a.$1 * wa + b.$1 * wb, a.$2 * wa + b.$2 * wb);
  }

  final a1 = lerp((p0.x, p0.y), (p1.x, p1.y), t0, t1);
  final a2 = lerp((p1.x, p1.y), (p2.x, p2.y), t1, t2);
  final a3 = lerp((p2.x, p2.y), (p3.x, p3.y), t2, t3);
  final b1 = lerp(a1, a2, t0, t2);
  final b2 = lerp(a2, a3, t1, t3);
  final c = lerp(b1, b2, t1, t2);
  return InkSample(c.$1, c.$2, 0);
}

double _hypot(double x, double y) => math.sqrt(x * x + y * y);

// ---- 輪郭生成 ----

/// 筆圧0...1を線幅の倍率に変換する。p=0.5で1倍。
double inkPressureFactor(double p, InkOutlineStyle style) {
  final response = 1.3 * p.clamp(0.0, 1.0).toDouble() - 0.65;
  return math.max(0.12, 1 + style.sensitivity * style.pressureGain * response);
}

/// 中心線から、塗りつぶし用の多角形群を作る。
///
/// 返す多角形はすべて同じ向き(画像座標で符号付き面積が負)で閉じている。
/// 非ゼロ規則で塗ると全体の和集合になり、半透明でも重なりが濃くならない。
List<List<Offset>> inkOutline(
  List<InkSample> samples,
  InkOutlineStyle style, {
  required bool finished,
}) {
  final n = samples.length;
  if (n == 0) return const [];
  final halfWidth = style.width / 2;

  final arc = List<double>.filled(n, 0);
  for (var i = 1; i < n; i++) {
    arc[i] = arc[i - 1] +
        _hypot(
            samples[i].x - samples[i - 1].x, samples[i].y - samples[i - 1].y);
  }
  final total = arc[n - 1];

  // 書き始め・書き終わりの細り(ペン先の鋭さ)。
  final taperLength = style.sharpness * 4 * style.width;
  final taperMin = 1 - 0.85 * style.sharpness;
  double taper(double d) {
    if (taperLength <= 0) return 1;
    final u = (d / taperLength).clamp(0.0, 1.0).toDouble();
    return taperMin + (1 - taperMin) * (u * u * (3 - 2 * u));
  }

  final radii = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    var r = halfWidth * inkPressureFactor(samples[i].p, style);
    r *= taper(arc[i]);
    if (finished) r *= taper(total - arc[i]);
    radii[i] = r;
  }

  final spacing = math.max(style.spacing, 1e-6);
  if (n == 1 || total < spacing * 0.5) {
    final r = radii.reduce(math.max);
    return [inkCircle(Offset(samples[0].x, samples[0].y), r, spacing)];
  }

  final polygons = <List<Offset>>[];
  switch (style.pattern) {
    case InkPattern.solid:
      _appendPiece(samples, radii, 0, n - 1, spacing, polygons);
    case InkPattern.dashed:
      final on = math.max(3 * style.width, spacing * 2);
      final period = on + math.max(2.2 * style.width, spacing * 2);
      int? start;
      for (var i = 0; i < n; i++) {
        final drawing = arc[i] % period < on;
        if (drawing && start == null) start = i;
        final s = start;
        if ((!drawing || i == n - 1) && s != null) {
          final end = drawing ? i : i - 1;
          if (end > s) {
            _appendPiece(samples, radii, s, end, spacing, polygons);
          } else {
            polygons.add(inkCircle(
                Offset(samples[s].x, samples[s].y), radii[s], spacing));
          }
          start = null;
        }
      }
    case InkPattern.dotted:
      final period = math.max(2.2 * style.width, spacing * 2);
      var lastCell = -1;
      for (var i = 0; i < n; i++) {
        final cell = (arc[i] / period).floor();
        if (cell != lastCell) {
          lastCell = cell;
          polygons.add(
              inkCircle(Offset(samples[i].x, samples[i].y), radii[i], spacing));
        }
      }
  }
  return polygons;
}

void _appendPiece(
  List<InkSample> c,
  List<double> radii,
  int a,
  int b,
  double spacing,
  List<List<Offset>> polygons,
) {
  final count = b - a + 1;
  final tx = List<double>.filled(count, 1);
  final ty = List<double>.filled(count, 0);
  var px = 1.0, py = 0.0;
  for (var i = a; i <= b; i++) {
    final prev = c[math.max(a, i - 1)];
    final next = c[math.min(b, i + 1)];
    final dx = next.x - prev.x;
    final dy = next.y - prev.y;
    final len = _hypot(dx, dy);
    if (len > 1e-12) {
      px = dx / len;
      py = dy / len;
    }
    tx[i - a] = px;
    ty[i - a] = py;
  }

  final left = <Offset>[];
  final right = <Offset>[];
  for (var i = a; i <= b; i++) {
    final r = radii[i];
    final t = i - a;
    left.add(Offset(c[i].x - ty[t] * r, c[i].y + tx[t] * r));
    right.add(Offset(c[i].x + ty[t] * r, c[i].y - tx[t] * r));
  }

  final polygon = <Offset>[...left];
  // 終端キャップ: 左→前方→右へ、角度が減る向きに半円を描く。
  _appendArc(polygon, c[b], radii[b], math.atan2(tx[count - 1], -ty[count - 1]),
      spacing);
  polygon.addAll(right.reversed);
  // 始端キャップ: 右→後方→左へ。
  _appendArc(polygon, c[a], radii[a], math.atan2(-tx[0], ty[0]), spacing);
  polygons.add(polygon);

  // 急な曲がりで内側の輪郭が折り返す箇所は、円を重ねて穴を防ぐ。
  var lastCircle = -1;
  for (var k = a; k < b; k++) {
    final dx = c[k + 1].x - c[k].x;
    final dy = c[k + 1].y - c[k].y;
    final li = k - a;
    final leftBack = (left[li + 1].dx - left[li].dx) * dx +
            (left[li + 1].dy - left[li].dy) * dy <
        0;
    final rightBack = (right[li + 1].dx - right[li].dx) * dx +
            (right[li + 1].dy - right[li].dy) * dy <
        0;
    final reversal = tx[li] * tx[li + 1] + ty[li] * ty[li + 1] < 0;
    if (leftBack || rightBack || reversal) {
      for (final idx in [k, k + 1]) {
        if (idx <= lastCircle) continue;
        polygons
            .add(inkCircle(Offset(c[idx].x, c[idx].y), radii[idx], spacing));
        lastCircle = idx;
      }
    }
  }
}

/// 中心からradiusの半円(角度fromからfrom-πへ)の中間点を追加する。両端は含めない。
void _appendArc(
  List<Offset> out,
  InkSample center,
  double radius,
  double from,
  double spacing,
) {
  final segments =
      math.max(3, math.min(32, (math.pi * radius / (2 * spacing)).ceil()));
  for (var j = 1; j < segments; j++) {
    final theta = from - math.pi * j / segments;
    out.add(Offset(
      center.x + radius * math.cos(theta),
      center.y + radius * math.sin(theta),
    ));
  }
}

/// 輪郭と同じ向き(角度が減る向き)の円。
List<Offset> inkCircle(Offset center, double radius, double spacing) {
  final segments =
      math.max(8, math.min(64, (math.pi * radius / spacing).ceil()));
  return [
    for (var k = 0; k < segments; k++)
      Offset(
        center.dx + radius * math.cos(-2 * math.pi * k / segments),
        center.dy + radius * math.sin(-2 * math.pi * k / segments),
      ),
  ];
}

/// 多角形群を、非ゼロ規則で塗る1つのPathにまとめる。
Path inkPolygonsToPath(List<List<Offset>> polygons) {
  final path = Path()..fillType = PathFillType.nonZero;
  for (final polygon in polygons) {
    if (polygon.length < 3) continue;
    path.addPolygon(polygon, true);
  }
  return path;
}
