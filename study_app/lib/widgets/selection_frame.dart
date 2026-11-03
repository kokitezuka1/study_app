import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../models/models.dart';

/// 選んだものの枠のつまみ。投げ縄・画像・テキストで同じ枠を使う(Goodnotesと同じ手触り)。
enum FrameHandle {
  move,
  rotate,
  topLeft,
  topRight,
  bottomLeft,
  bottomRight,
  left,
  right,
  top,
  bottom,
}

/// 角のつまみ(比率固定で拡大縮小)。
const frameCornerHandles = {
  FrameHandle.topLeft,
  FrameHandle.topRight,
  FrameHandle.bottomLeft,
  FrameHandle.bottomRight,
};

/// 既定で使うつまみ: 移動・回転・四隅。辺のつまみは使うところだけ足す。
const frameDefaultHandles = {
  FrameHandle.move,
  FrameHandle.rotate,
  ...frameCornerHandles,
};

/// 枠の見た目の大きさ(画面のピクセル。拡大してもこの大きさのまま)。
const frameHandleSize = 12.0;
const frameHandleHitRadius = 20.0;
const frameRotateKnobGap = 24.0;
const frameRotateKnobSize = 14.0;
const frameSnapPixels = 7.0;

/// 回転の吸い付き: 15°ごと、±3°以内。
const frameRotateStep = 15.0;
const frameRotateSnapRange = 3.0;

const selectionFrameColor = Color(0xFF3B82F6);
const selectionGuideColor = Color(0xFFE8457A);

/// 選んだもの(画像座標)の枠と回転。[rect] は回転する前の枠で、回転は枠の中心まわり(度、時計回り)。
@immutable
class FrameGeometry {
  const FrameGeometry(this.rect, [this.rotation = 0]);

  final Rect rect;
  final double rotation;

  Offset get center => rect.center;

  /// ページ上の点を、回転する前の枠の座標へ戻す。
  Offset toLocal(Offset p) => rotateAround(p, rect.center, -rotation);

  /// 回転する前の枠の座標の点を、ページ上の位置へ。
  Offset toPage(Offset local) => rotateAround(local, rect.center, rotation);

  /// 回転した枠をすっぽり囲む、軸に平行な矩形。
  Rect get bounds {
    if (rotation == 0) return rect;
    final corners = [
      toPage(rect.topLeft),
      toPage(rect.topRight),
      toPage(rect.bottomLeft),
      toPage(rect.bottomRight),
    ];
    var l = corners.first.dx, t = corners.first.dy;
    var r = l, b = t;
    for (final c in corners) {
      l = math.min(l, c.dx);
      r = math.max(r, c.dx);
      t = math.min(t, c.dy);
      b = math.max(b, c.dy);
    }
    return Rect.fromLTRB(l, t, r, b);
  }

  FrameGeometry copyWith({Rect? rect, double? rotation}) =>
      FrameGeometry(rect ?? this.rect, rotation ?? this.rotation);

  @override
  bool operator ==(Object other) =>
      other is FrameGeometry &&
      other.rect == rect &&
      other.rotation == rotation;

  @override
  int get hashCode => Object.hash(rect, rotation);

  @override
  String toString() => 'FrameGeometry($rect, $rotation°)';

  static Offset rotateAround(Offset p, Offset c, double degrees) {
    if (degrees == 0) return p;
    final a = degrees * math.pi / 180;
    final d = p - c;
    return c +
        Offset(d.dx * math.cos(a) - d.dy * math.sin(a),
            d.dx * math.sin(a) + d.dy * math.cos(a));
  }
}

/// 選んでいるものの集まり(投げ縄で囲んだ手書き・画像・テキスト)。
class SelectionSet {
  SelectionSet({
    Iterable<Stroke> strokes = const [],
    Iterable<ImageNote> images = const [],
    Iterable<TextNote> texts = const [],
  })  : strokes = {...strokes},
        images = {...images},
        texts = {...texts};

  final Set<Stroke> strokes;
  final Set<ImageNote> images;
  final Set<TextNote> texts;

  bool get isEmpty => strokes.isEmpty && images.isEmpty && texts.isEmpty;
  bool get isNotEmpty => !isEmpty;

  /// 選んだものをすっぽり囲む矩形(画像座標)。手書きは太さぶん広げ、画像は回転も含める。
  /// 何も選んでいなければ null。
  Rect? bounds() {
    Rect? out;
    var left = double.infinity, top = double.infinity;
    var right = -double.infinity, bottom = -double.infinity;
    var maxWidth = 0.0;
    for (final s in strokes) {
      if (s.width > maxWidth) maxWidth = s.width;
      for (final p in s.points) {
        left = math.min(left, p.dx);
        top = math.min(top, p.dy);
        right = math.max(right, p.dx);
        bottom = math.max(bottom, p.dy);
      }
    }
    if (left <= right) {
      out = Rect.fromLTRB(left, top, right, bottom).inflate(maxWidth);
    }
    for (final i in images) {
      final r = FrameGeometry(i.rect, i.rotation).bounds;
      out = out == null ? r : out.expandToInclude(r);
    }
    for (final t in texts) {
      final r = FrameGeometry(t.rect, t.rotation).bounds;
      out = out == null ? r : out.expandToInclude(r);
    }
    return out;
  }

  /// ページ上にもう無いもの(元に戻すなどで消えたもの)を外す。
  void retainOn(StudyPage page) {
    strokes.removeWhere((s) => !page.strokes.contains(s));
    images.removeWhere((i) => !page.imageNotes.contains(i));
    texts.removeWhere((t) => !page.textNotes.contains(t));
  }
}

/// 枠 [from] を枠 [to] に写す変換。拡大縮小は枠の幅の比(縦横同じ比率)、回転は中心まわりの差。
class FrameTransform {
  FrameTransform(this.from, this.to)
      : scale = from.rect.width > 0 ? to.rect.width / from.rect.width : 1,
        rotationDegrees = to.rotation - from.rotation;

  final FrameGeometry from;
  final FrameGeometry to;
  final double scale;
  final double rotationDegrees;

  bool get isIdentity => from == to;

  Offset apply(Offset p) {
    final d = (p - from.center) * scale;
    return FrameGeometry.rotateAround(
        to.center + d, to.center, rotationDegrees);
  }

  /// 描画用の行列(画像座標の点に掛ける)。
  Matrix4 get matrix => Matrix4.identity()
    ..translateByDouble(to.center.dx, to.center.dy, 0, 1)
    ..rotateZ(rotationDegrees * math.pi / 180)
    ..scaleByDouble(scale, scale, 1, 1)
    ..translateByDouble(-from.center.dx, -from.center.dy, 0, 1);
}

/// つまみの当たり判定。[p] は画像座標、[displayScale] は画像座標1あたりの画面ピクセル数
/// (拡大してもつまみの大きさは画面で同じなので、この値で換算する)。
/// [movePadding] は、枠のまわり何ピクセル(画面)までを「移動」とみなすか。
FrameHandle? hitFrameHandle(
  FrameGeometry g,
  Offset p,
  double displayScale, {
  Set<FrameHandle> enabled = frameDefaultHandles,
  double movePadding = 0,
}) {
  final ds = displayScale > 0 ? displayScale : 1.0;
  final local = g.toLocal(p);
  final r = g.rect;
  final hit = frameHandleHitRadius / ds;
  if (enabled.contains(FrameHandle.rotate)) {
    final knob = Offset(r.center.dx, r.bottom + frameRotateKnobGap / ds);
    if ((local - knob).distance <= hit) return FrameHandle.rotate;
  }
  final points = {
    FrameHandle.topLeft: r.topLeft,
    FrameHandle.topRight: r.topRight,
    FrameHandle.bottomLeft: r.bottomLeft,
    FrameHandle.bottomRight: r.bottomRight,
    FrameHandle.left: r.centerLeft,
    FrameHandle.right: r.centerRight,
    FrameHandle.top: r.topCenter,
    FrameHandle.bottom: r.bottomCenter,
  };
  // 低い枠では角と辺の中央が近いので、範囲に入ったうち、いちばん近いつまみを選ぶ。
  FrameHandle? nearest;
  var nearestDistance = hit;
  for (final entry in points.entries) {
    if (!enabled.contains(entry.key)) continue;
    final d = (entry.value - local).distance;
    if (d <= nearestDistance) {
      nearest = entry.key;
      nearestDistance = d;
    }
  }
  if (nearest != null) return nearest;
  if (enabled.contains(FrameHandle.move) &&
      r.inflate(movePadding / ds).contains(local)) {
    return FrameHandle.move;
  }
  return null;
}

/// ドラッグ中の新しい枠。[from] はドラッグを始めた点、[to] は今の点(どちらも画像座標)。
/// [keepAspect] なら角は比率固定(対角のすみが止まる)、[fromCenter] なら中心から広げる(Option/Alt)。
/// 回転は15°ごとに±3°以内で吸い付く。
FrameGeometry dragFrame(
  FrameGeometry start,
  FrameHandle h,
  Offset from,
  Offset to, {
  bool keepAspect = true,
  bool fromCenter = false,
  double minSize = 4,
}) {
  final r = start.rect;
  switch (h) {
    case FrameHandle.move:
      return start.copyWith(rect: r.shift(to - from));
    case FrameHandle.rotate:
      final c = r.center;
      double deg(Offset v) => math.atan2(v.dy, v.dx) * 180 / math.pi;
      var angle = (start.rotation + deg(to - c) - deg(from - c)) % 360;
      if (angle < 0) angle += 360;
      final nearest = (angle / frameRotateStep).round() * frameRotateStep;
      if ((angle - nearest).abs() <= frameRotateSnapRange) {
        angle = nearest % 360;
      }
      return start.copyWith(rotation: angle);
    default:
      break;
  }

  // 回転する前の枠の座標で大きさを変える。
  final d = start.toLocal(to) - start.toLocal(from);
  final isCorner = frameCornerHandles.contains(h);
  final movesLeft = h == FrameHandle.left ||
      h == FrameHandle.topLeft ||
      h == FrameHandle.bottomLeft;
  final movesRight = h == FrameHandle.right ||
      h == FrameHandle.topRight ||
      h == FrameHandle.bottomRight;
  final movesTop = h == FrameHandle.top ||
      h == FrameHandle.topLeft ||
      h == FrameHandle.topRight;
  final movesBottom = h == FrameHandle.bottom ||
      h == FrameHandle.bottomLeft ||
      h == FrameHandle.bottomRight;
  final sx = movesLeft ? -1.0 : (movesRight ? 1.0 : 0.0);
  final sy = movesTop ? -1.0 : (movesBottom ? 1.0 : 0.0);

  Rect next;
  if (isCorner && keepAspect) {
    // 動かす角の、止まっている点(対角、または中心)からの距離の比で、全体を同じ比率で拡大縮小する。
    final anchor = fromCenter
        ? r.center
        : Offset(sx < 0 ? r.right : r.left, sy < 0 ? r.bottom : r.top);
    final k = fromCenter ? 2.0 : 1.0;
    final w0 = r.width, h0 = r.height;
    final sxScale = w0 > 0 ? (sx * d.dx * k + w0) / w0 : 1.0;
    final syScale = h0 > 0 ? (sy * d.dy * k + h0) / h0 : 1.0;
    final s = math.max(sxScale, syScale).clamp(0.15, 20.0).toDouble();
    next = fromCenter
        ? Rect.fromCenter(center: anchor, width: w0 * s, height: h0 * s)
        : Rect.fromPoints(anchor, anchor + Offset(sx * w0 * s, sy * h0 * s));
  } else {
    var l = r.left, t = r.top, rr = r.right, b = r.bottom;
    if (movesLeft) {
      l = math.min(l + d.dx, r.right - minSize);
      if (fromCenter) rr = r.right - (l - r.left);
    }
    if (movesRight) {
      rr = math.max(rr + d.dx, r.left + minSize);
      if (fromCenter) l = r.left - (rr - r.right);
    }
    if (movesTop) {
      t = math.min(t + d.dy, r.bottom - minSize);
      if (fromCenter) b = r.bottom - (t - r.top);
    }
    if (movesBottom) {
      b = math.max(b + d.dy, r.top + minSize);
      if (fromCenter) t = r.top - (b - r.bottom);
    }
    next = Rect.fromLTRB(l, t, rr, b);
  }
  if (!fromCenter && start.rotation != 0) {
    // 回した枠でも、止まっている側がページ上で動かないように位置を直す。
    final dc = next.center - r.center;
    final turned = FrameGeometry.rotateAround(dc, Offset.zero, start.rotation);
    next = next.shift(turned - dc);
  }
  return start.copyWith(rect: next);
}

/// そろえ線。[vertical] なら縦線で、[at] はそのx(横線ならy)。[center] は中心がそろった線(点線)。
@immutable
class GuideLine {
  const GuideLine({
    required this.vertical,
    required this.at,
    required this.center,
  });

  final bool vertical;
  final double at;
  final bool center;

  @override
  bool operator ==(Object other) =>
      other is GuideLine &&
      other.vertical == vertical &&
      other.at == at &&
      other.center == center;

  @override
  int get hashCode => Object.hash(vertical, at, center);
}

/// 動かしている辺・中心を、ページの端と中央、[targets] の端と中央に吸い付ける。
/// [tolImage] は吸い付く距離(画像座標)。吸い付いた線は中心なら点線、端なら実線で表示する。
({Rect rect, List<GuideLine> lines}) snapFrame(
  Rect r,
  FrameHandle h,
  List<Rect> targets,
  Size page,
  double tolImage,
) {
  if (h == FrameHandle.rotate) return (rect: r, lines: const <GuideLine>[]);
  // (位置, 中心かどうか)
  final xs = <(double, bool)>[
    (0, false),
    (page.width / 2, true),
    (page.width, false)
  ];
  final ys = <(double, bool)>[
    (0, false),
    (page.height / 2, true),
    (page.height, false)
  ];
  for (final o in targets) {
    xs.addAll([(o.left, false), (o.center.dx, true), (o.right, false)]);
    ys.addAll([(o.top, false), (o.center.dy, true), (o.bottom, false)]);
  }
  final move = h == FrameHandle.move;
  final left = move ||
      h == FrameHandle.left ||
      h == FrameHandle.topLeft ||
      h == FrameHandle.bottomLeft;
  final right = move ||
      h == FrameHandle.right ||
      h == FrameHandle.topRight ||
      h == FrameHandle.bottomRight;
  final top = move ||
      h == FrameHandle.top ||
      h == FrameHandle.topLeft ||
      h == FrameHandle.topRight;
  final bottom = move ||
      h == FrameHandle.bottom ||
      h == FrameHandle.bottomLeft ||
      h == FrameHandle.bottomRight;

  // (動かす線の位置, 吸い付く先, どちらかが中心) のうち、いちばん近いもの。
  (double, double, bool)? best(
      List<(double, bool)> lines, List<(double, bool)> targets) {
    (double, double, bool)? found;
    for (final (line, lineCenter) in lines) {
      for (final (target, targetCenter) in targets) {
        final gap = (target - line).abs();
        if (gap <= tolImage &&
            (found == null || gap < (found.$2 - found.$1).abs())) {
          found = (line, target, lineCenter || targetCenter);
        }
      }
    }
    return found;
  }

  final gx = best([
    if (left) (r.left, false),
    if (move) (r.center.dx, true),
    if (right) (r.right, false),
  ], xs);
  final gy = best([
    if (top) (r.top, false),
    if (move) (r.center.dy, true),
    if (bottom) (r.bottom, false),
  ], ys);

  var out = r;
  if (gx != null) {
    final dx = gx.$2 - gx.$1;
    if (move) {
      out = out.shift(Offset(dx, 0));
    } else if (left && gx.$1 == r.left) {
      out = Rect.fromLTRB(out.left + dx, out.top, out.right, out.bottom);
    } else {
      out = Rect.fromLTRB(out.left, out.top, out.right + dx, out.bottom);
    }
  }
  if (gy != null) {
    final dy = gy.$2 - gy.$1;
    if (move) {
      out = out.shift(Offset(0, dy));
    } else if (top && gy.$1 == r.top) {
      out = Rect.fromLTRB(out.left, out.top + dy, out.right, out.bottom);
    } else {
      out = Rect.fromLTRB(out.left, out.top, out.right, out.bottom + dy);
    }
  }
  return (
    rect: out,
    lines: [
      if (gx != null) GuideLine(vertical: true, at: gx.$2, center: gx.$3),
      if (gy != null) GuideLine(vertical: false, at: gy.$2, center: gy.$3),
    ],
  );
}

/// 選択の枠(青い細い線・四隅の白い四角・下の回転つまみ)。
/// [thin] なら線だけ(ドラッグ中。つまみは隠す)。
/// [rect] はキャンバス上の座標(回転する前の枠)。[zoom] は画面の拡大率で、
/// 拡大してもつまみと線の画面上の大きさが変わらないよう 1 / [zoom] を掛ける。
class SelectionFrameOverlay extends StatelessWidget {
  const SelectionFrameOverlay({
    super.key,
    required this.rect,
    required this.zoom,
    this.rotation = 0,
    this.showRotate = true,
    this.handles = frameCornerHandles,
    this.color = selectionFrameColor,
    this.thin = false,
  });

  final Rect rect;
  final double rotation;
  final double zoom;
  final bool showRotate;
  final Set<FrameHandle> handles;
  final Color color;
  final bool thin;

  @override
  Widget build(BuildContext context) {
    return Positioned.fromRect(
      rect: rect,
      child: IgnorePointer(
        child: Transform.rotate(
          angle: rotation * math.pi / 180,
          child: CustomPaint(
            painter: _FramePainter(
              unit: 1 / (zoom > 0 ? zoom : 1),
              showRotate: showRotate && !thin,
              handles: thin ? const <FrameHandle>{} : handles,
              color: color,
            ),
          ),
        ),
      ),
    );
  }
}

class _FramePainter extends CustomPainter {
  _FramePainter({
    required this.unit,
    required this.showRotate,
    required this.handles,
    required this.color,
  });

  final double unit;
  final bool showRotate;
  final Set<FrameHandle> handles;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 * unit;
    canvas.drawRect(rect, line);
    final fill = Paint()..color = const Color(0xFFFFFFFF);
    final edge = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 * unit;
    final side = frameHandleSize * unit;
    void square(Offset c) {
      final s = Rect.fromCenter(center: c, width: side, height: side);
      canvas.drawRect(s, fill);
      canvas.drawRect(s, edge);
    }

    final points = {
      FrameHandle.topLeft: rect.topLeft,
      FrameHandle.topRight: rect.topRight,
      FrameHandle.bottomLeft: rect.bottomLeft,
      FrameHandle.bottomRight: rect.bottomRight,
      FrameHandle.left: rect.centerLeft,
      FrameHandle.right: rect.centerRight,
      FrameHandle.top: rect.topCenter,
      FrameHandle.bottom: rect.bottomCenter,
    };
    for (final entry in points.entries) {
      if (handles.contains(entry.key)) square(entry.value);
    }
    if (showRotate) {
      // Goodnotesと同じく、枠の下の中央から線を伸ばした先の丸(中に回転の矢印)。
      final knob =
          Offset(rect.center.dx, rect.bottom + frameRotateKnobGap * unit);
      canvas.drawLine(rect.bottomCenter, knob, line);
      final radius = frameRotateKnobSize / 2 * unit;
      canvas.drawCircle(knob, radius, fill);
      canvas.drawCircle(knob, radius, edge);
      // 回転の矢印: 4分の3の円弧と、その端の矢じり。
      final arcR = radius * 0.5;
      final arc = Rect.fromCircle(center: knob, radius: arcR);
      final arrow = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 1.2 * unit;
      const startAngle = -math.pi / 2;
      const sweep = math.pi * 1.5;
      canvas.drawArc(arc, startAngle, sweep, false, arrow);
      final endAngle = startAngle + sweep;
      final end = knob + Offset(math.cos(endAngle), math.sin(endAngle)) * arcR;
      // 弧の終点で、進む向き(時計回りの接線)に矢じりを付ける。
      final tangent = Offset(-math.sin(endAngle), math.cos(endAngle));
      final normal = Offset(-tangent.dy, tangent.dx);
      final head = radius * 0.45;
      canvas.drawLine(end, end - tangent * head + normal * head * 0.6, arrow);
      canvas.drawLine(end, end - tangent * head - normal * head * 0.6, arrow);
    }
  }

  @override
  bool shouldRepaint(_FramePainter old) =>
      old.unit != unit ||
      old.showRotate != showRotate ||
      old.color != color ||
      !setEquals(old.handles, handles);
}

/// そろえ線(ページの上から下・左から右まで。拡大しても画面上で細いまま)。
/// 中心がそろった線は点線、端がそろった線は実線。[toCanvas] は画像座標の点をキャンバスの座標へ。
class SelectionGuideLines extends StatelessWidget {
  const SelectionGuideLines({
    super.key,
    required this.lines,
    required this.page,
    required this.toCanvas,
    required this.zoom,
  });

  final List<GuideLine> lines;

  /// 線を引く範囲(画像座標)。
  final Rect page;
  final Offset Function(Offset) toCanvas;
  final double zoom;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: IgnorePointer(
        child: CustomPaint(
          painter: _GuidePainter(
            lines: lines,
            page: page,
            toCanvas: toCanvas,
            unit: 1 / (zoom > 0 ? zoom : 1),
          ),
        ),
      ),
    );
  }
}

class _GuidePainter extends CustomPainter {
  _GuidePainter({
    required this.lines,
    required this.page,
    required this.toCanvas,
    required this.unit,
  });

  final List<GuideLine> lines;
  final Rect page;
  final Offset Function(Offset) toCanvas;
  final double unit;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = selectionGuideColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2 * unit;
    for (final l in lines) {
      final a = toCanvas(
          l.vertical ? Offset(l.at, page.top) : Offset(page.left, l.at));
      final b = toCanvas(
          l.vertical ? Offset(l.at, page.bottom) : Offset(page.right, l.at));
      if (!l.center) {
        canvas.drawLine(a, b, paint);
        continue;
      }
      // 点線(4px描いて3px空ける。画面上の長さ)。
      final total = (b - a).distance;
      if (total == 0) continue;
      final dir = (b - a) / total;
      final dash = 4 * unit, gap = 3 * unit;
      for (var t = 0.0; t < total; t += dash + gap) {
        canvas.drawLine(
            a + dir * t, a + dir * math.min(t + dash, total), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_GuidePainter old) =>
      old.unit != unit || old.page != page || !listEquals(old.lines, lines);
}
