import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../state/finger_double_tap.dart';

/// 指のタップ(2本指で元に戻す・3本指でやり直す)の数え方。普通は1つのキャンバスが持つが、
/// 縦つなぎではページをまたいで触れた指を1つの操作として数えるため、
/// [PageColumnController.fingerTap] を全キャンバスで共有する。
class FingerTapTracker {
  final Map<int, Offset> downs = {};
  int tapCount = 0;
  Duration? tapStart;
  bool tapMoved = false;
  Offset tapCenter = Offset.zero;
  final FingerDoubleTap doubleTap = FingerDoubleTap();
}

/// 縦スクロール表示(ページが上下につながる表示)の、表示位置と拡大率。
///
/// Goodnotesと同じく、拡大縮小は1ページずつではなく、並んだページ全体(1本の紙の帯)
/// に対して行う。全ページが同じ倍率・同じ横位置を共有し、ページは上下に隙間なくつながる。
///
/// 座標はすべて画面の長さ(pt)。ページ1枚の枠は「画面と同じ大きさ × [scale]」で、
/// その中にページが収まる(従来のPageViewと同じ見た目)。
/// - [scale]: 今の倍率(1 = 幅いっぱい。これより小さくはならない)
/// - [tx]: 横の位置(0 以下)
/// - [y]: 縦のスクロール量(0 以上)
///
/// ページのキャンバスは[layoutScale]の大きさでレイアウトする(ピンチ中は
/// [scale]/[layoutScale] の倍率で表示を拡大縮小するだけで、指を離したら
/// 新しい大きさでレイアウトし直す)。キャンバスの中の座標変換はふだんの
/// (拡大していない)ときと同じなので、書く・消す・選ぶ座標は拡大中も正しい。
class PageColumnController extends ChangeNotifier {
  PageColumnController({this.maxScale = 8.0});

  final double maxScale;

  /// 見えている範囲(画面の座標)を知るための印。
  final GlobalKey viewportKey = GlobalKey();

  /// ページ(キャンバス)をまたいだ、指のタップの数え方(共有)。
  final FingerTapTracker fingerTap = FingerTapTracker();

  /// 2本目の指が触れるたびに増える。各ページのキャンバスは、これを聞いて
  /// 描きかけ・長押し待ち・ページを動かす操作をやめ、ピンチ(PageColumn)に譲る。
  /// (2本の指が、ページの境目をまたいで別々のキャンバスに触れても1つの操作にする。)
  final ValueNotifier<int> multiTouch = ValueNotifier<int>(0);

  Size viewport = Size.zero;

  int _pageCount = 0;
  int get pageCount => _pageCount;
  set pageCount(int value) {
    if (value == _pageCount) return;
    _pageCount = value;
    _invalidateLayout();
  }

  /// ページ[i]の高さ÷幅(ページの形)。決めてあれば、各ページは画面の幅いっぱいで
  /// その形の高さになり、ページ同士は[pageGap]の細いすき間でつながる(Goodnotesと同じ)。
  /// なければ、どのページも画面と同じ大きさ(すき間なし)。
  double Function(int index)? _pageAspect;
  double Function(int index)? get pageAspect => _pageAspect;
  set pageAspect(double Function(int index)? value) {
    _pageAspect = value;
    _invalidateLayout();
  }

  /// ページとページの間のすき間(倍率1のときの長さ。拡大すると一緒に大きくなる)。
  static const double pageGap = 6;

  // 倍率1での、各ページの上端(長さ n+1。最後は帯の終わり)と高さ。ページの位置は
  // すべて倍率に比例するので、拡大縮小のたびに計算し直さなくてよい。
  List<double>? _starts;
  List<double>? _heights;
  int _layoutRevision = 0;

  void _invalidateLayout() {
    _starts = null;
    _heights = null;
    _layoutRevision++;
  }

  double get _gap => _pageAspect == null ? 0 : pageGap;

  void _ensureLayout() {
    if (_starts != null) return;
    final n = math.max(0, _pageCount);
    final starts = List<double>.filled(n + 1, 0);
    final heights = List<double>.filled(n, 0);
    final aspect = _pageAspect;
    var top = 0.0;
    for (var i = 0; i < n; i++) {
      var h = viewport.height;
      if (aspect != null) {
        final a = aspect(i);
        h = viewport.width * (a.isFinite && a > 0 ? a : 1.0);
      }
      starts[i] = top;
      heights[i] = h;
      top += h + _gap;
    }
    starts[n] = top;
    _starts = starts;
    _heights = heights;
  }

  /// 倍率1での、ページ[i]の上端・高さ。
  double _startOf(int i) {
    _ensureLayout();
    return _starts![i];
  }

  double _heightOf(int i) {
    _ensureLayout();
    return _heights![i];
  }

  /// 倍率1での、帯の全体の高さ(最後のページの下のすき間は含めない)。
  double get _totalHeight {
    _ensureLayout();
    return _pageCount <= 0 ? 0 : _starts![_pageCount] - _gap;
  }

  /// 倍率1の縦の位置[b]にあるページ(すき間は前のページに含める)。
  int _indexAt(double b) {
    _ensureLayout();
    final n = _pageCount;
    if (n <= 0) return 0;
    var lo = 0;
    var hi = n - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_starts![mid] <= b) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// [index]のページを見せるときのスクロール量。画面より低いページは真ん中に置く
  /// (画面の真ん中がそのページに入るので、今のページが隣へずれない)。
  double _targetYFor(int index, double s) {
    if (_pageCount <= 0) return 0;
    final i = index.clamp(0, _pageCount - 1).toInt();
    final top = _startOf(i) * s;
    final h = _heightOf(i) * s;
    final extra = viewport.height - h;
    return _clampY(extra > 0 ? top - extra / 2 : top, s);
  }

  /// ページ[index]の、画面の座標での上端と下端(今の倍率・スクロール位置)。
  (double, double) pageSpan(int index) {
    final top = _startOf(index) * scale - y;
    return (top, top + _heightOf(index) * scale);
  }

  /// ページのキャンバスをレイアウトしている倍率(ピンチを離すたびに今の倍率へ更新)。
  double layoutScale = 1;
  double scale = 1;
  double tx = 0;
  double y = 0;

  /// 今のページ(画面の真ん中にあるページ)が変わったとき。
  ValueChanged<int>? onPageChanged;

  _PageColumnState? _state;
  int _reported = 0;

  bool get hasClients => _state != null && !viewport.isEmpty && pageCount > 0;

  double get maxY => math.max(0, _totalHeight * scale - viewport.height);

  /// 小数つきのページ位置(上端が合っていれば整数)。
  double get page {
    if (scale <= 0 || pageCount <= 0 || viewport.isEmpty) return 0;
    final i = _indexAt(y / scale);
    final h = _heightOf(i);
    return i + (h <= 0 ? 0 : (y / scale - _startOf(i)) / h);
  }

  /// 画面の真ん中にあるページ。
  int get currentIndex {
    if (scale <= 0 || pageCount <= 0 || viewport.isEmpty) return 0;
    return _indexAt((y + viewport.height / 2) / scale);
  }

  bool get zoomed => scale > 1.01;

  /// [index]のページが、画面にいくらかでも見えているか。
  bool isPageVisible(int index) {
    if (viewport.isEmpty || index < 0 || index >= pageCount) return false;
    final (top, bottom) = pageSpan(index);
    return bottom > 0.5 && top < viewport.height - 0.5;
  }

  /// 見えている範囲(画面の座標)。
  Rect? get viewportGlobalRect {
    final box = viewportKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  double _clampX(double x, double s) =>
      x.clamp(viewport.width * (1 - s), 0.0).toDouble();

  double _clampY(double v, double s) => v
      .clamp(0.0, math.max(0.0, _totalHeight * s - viewport.height))
      .toDouble();

  void _changed() {
    notifyListeners();
    final index = currentIndex;
    if (index != _reported) {
      _reported = index;
      onPageChanged?.call(index);
    }
  }

  // ---- ページへの移動 ----

  void jumpToPage(int index) {
    if (!hasClients) return;
    _state?._stopMotion();
    y = _targetYFor(index, scale);
    _changed();
  }

  Future<void> animateToPage(int index,
      {Duration duration = const Duration(milliseconds: 260),
      Curve curve = Curves.easeOutCubic}) async {
    if (!hasClients) return;
    final target = _targetYFor(index, scale);
    await _state?._animateY(target, duration, curve);
  }

  // ---- 指・トラックパッドの動き ----

  /// 端を越えて引っ張っている量(上端・下端の外へ出ている分。0なら範囲の中)。
  double get overscroll {
    if (y < 0) return -y;
    if (y > maxY) return y - maxY;
    return 0;
  }

  /// 指でなぞった分だけ動かす(指と同じ向き)。端を越えたら、iOSのように
  /// 引っ張るほど重くなる(離すとゴムのように戻る)。
  void scrollBy(Offset delta, {bool rubber = true}) {
    if (!hasClients) return;
    _state?._stopMotion();
    final nx = _clampX(tx + delta.dx, scale);
    final ny = rubber ? _rubberY(y - delta.dy) : _clampY(y - delta.dy, scale);
    if (nx == tx && ny == y) return;
    tx = nx;
    y = ny;
    _changed();
  }

  /// BouncingScrollPhysicsと同じ、範囲の外では動きを重くする。
  double _rubberY(double target) {
    final max = maxY;
    var pos = y;
    var d = target - y;
    if (d == 0) return y;
    // 範囲の外から戻る向きは、範囲に入るまで1:1。
    if (pos < 0 && d > 0) {
      final s = math.min(d, -pos);
      pos += s;
      d -= s;
    } else if (pos > max && d < 0) {
      final s = math.max(d, max - pos);
      pos += s;
      d -= s;
    }
    if (d == 0) return pos;
    // 範囲の中は、端まで1:1。
    if (pos >= 0 && pos <= max) {
      final edge = d < 0 ? 0.0 : max;
      final room = (edge - pos).abs();
      if (d.abs() <= room) return pos + d;
      pos = edge;
      d -= room * d.sign;
    }
    // 端を越える分は、引っ張るほど重く。
    final over = pos < 0 ? -pos : (pos > max ? pos - max : 0.0);
    final extent = math.max(1.0, viewport.height);
    final f = 0.52 * math.pow(1 - (over / extent).clamp(0.0, 1.0), 2);
    return pos + d * math.max(f, 0.02);
  }

  /// 最後のページをさらに引っ張って離したとき(ページを足す合図)。
  VoidCallback? onPastEnd;

  /// 最後のページをこれだけ引っ張って離したら、ページを足す(画面上の長さ)。
  static const double pullToAddDistance = 60;

  /// 指を離したら、その速さ(画面上の速度)で少し流して止める。
  void fling(Offset velocity) {
    if (!hasClients) return;
    // 下端を実際に引っ張って(ゴムが伸びて)離した: ページを足す。強くはじくだけでは足さない
    // (Goodnotesと同じ。スクロールの勢いで余計なページが増えない)。縦に引っ張ったときだけ。
    final vertical =
        velocity.dy.abs() >= velocity.dx.abs() || velocity.distance < 300;
    final pulled = vertical && y - maxY >= pullToAddDistance;
    _state?._flingY(-velocity.dy);
    if (pulled) onPastEnd?.call();
  }

  Offset? _pinchFocal;
  double _pinchScale = 1;
  double _pinchTx = 0;
  double _pinchY = 0;

  void beginPinch(Offset focal) {
    if (!hasClients) return;
    _state?._stopMotion();
    _pinchFocal = focal;
    _pinchScale = scale;
    _pinchTx = tx;
    _pinchY = y;
  }

  /// ピンチの途中。[focal]は今の指の中心、[factor]は始めからの拡大率。
  /// 始めに指の下にあった紙の点が、今の指の中心の下に来るように動かす。
  void updatePinch(Offset focal, double factor) {
    final start = _pinchFocal;
    if (start == null || !hasClients) return;
    final next = (_pinchScale * factor).clamp(1.0, maxScale).toDouble();
    final cx = (start.dx - _pinchTx) / _pinchScale;
    final cy = (start.dy + _pinchY) / _pinchScale;
    scale = next;
    tx = _clampX(focal.dx - cx * next, next);
    y = _clampY(cy * next - focal.dy, next);
    _changed();
  }

  /// ピンチを離したら、今の倍率でページを描き直す。
  void endPinch() {
    if (_pinchFocal == null) return;
    _pinchFocal = null;
    if (scale > 1 && scale < 1.01) {
      // わずかな拡大(2本指のタップ・スクロールの揺れ)は、幅いっぱいに戻す。
      final base = scale > 0 ? y / scale : 0.0;
      scale = 1;
      tx = 0;
      y = _clampY(base, 1);
      _changed();
    }
    if (layoutScale != scale) {
      layoutScale = scale;
      notifyListeners();
    }
  }

  /// 倍率と位置をまとめて決める(テスト・倍率を戻す操作用)。
  void setView({double? scale, double? tx, double? y}) {
    if (!hasClients) return;
    _state?._stopMotion();
    final s = (scale ?? this.scale).clamp(1.0, maxScale).toDouble();
    this.scale = s;
    layoutScale = s;
    this.tx = _clampX(tx ?? this.tx, s);
    this.y = _clampY(y ?? this.y, s);
    _changed();
  }

  /// ダブルタップ: 幅いっぱいなら、タップした点を中心に2倍へ。拡大中なら幅いっぱいへ戻す。
  /// [global]は画面上のタップ位置。
  void toggleZoomAt(Offset global) {
    final box = viewportKey.currentContext?.findRenderObject();
    if (!hasClients || box is! RenderBox || !box.attached) return;
    zoomTo(zoomed ? 1.0 : 2.0, box.globalToLocal(global));
  }

  /// [focal](見えている範囲の中の位置)を動かさずに、[target]倍までなめらかに拡大縮小する。
  void zoomTo(double target, Offset focal) {
    if (!hasClients) return;
    _state?._animateZoom(focal, target.clamp(1.0, maxScale).toDouble());
  }

  /// 幅いっぱいに戻す(今のページの上端に合わせる)。
  void resetZoom() {
    if (!hasClients) return;
    final index = currentIndex;
    scale = 1;
    layoutScale = 1;
    tx = 0;
    y = _targetYFor(index, 1);
    _changed();
  }

  /// 画面の大きさが変わったとき、見ているページ位置を保つ。
  void _resize(Size size) {
    if (size == viewport) return;
    if (viewport.isEmpty) {
      // 最初のレイアウト: 今のページの上端から。
      viewport = size;
      _invalidateLayout();
      y = _targetYFor(_reported, scale);
      return;
    }
    // 画面の大きさが変わると、ページの高さも変わる。見ているページと、その中の位置を保つ。
    if (_pageCount <= 0) {
      viewport = size;
      _invalidateLayout();
      return;
    }
    final index = _indexAt(y / scale);
    final h = _heightOf(index);
    final within = h > 0 ? (y / scale - _startOf(index)) / h : 0.0;
    viewport = size;
    _invalidateLayout();
    y = _clampY((_startOf(index) + within * _heightOf(index)) * scale, scale);
    tx = _clampX(tx, scale);
  }

  @override
  void dispose() {
    _state = null;
    multiTouch.dispose();
    super.dispose();
  }
}

/// 縦につながったページの帯(縦スクロール表示)。ページ全体を1枚としてまとめて
/// 拡大縮小・移動できる。ピンチと(表示ツールの)1本指のドラッグはここが受け取り、
/// 中のキャンバスは自分では拡大しない。
class PageColumn extends StatefulWidget {
  const PageColumn({
    super.key,
    required this.controller,
    required this.pageCount,
    required this.itemBuilder,
    required this.currentIndex,
    required this.panEnabled,
    this.onPageChanged,
    this.pageAspect,
  });

  /// ページの高さ÷幅。あれば、ページは画面の幅いっぱいでその形になり、細いすき間で
  /// つながる。なければ、どのページも画面と同じ大きさ。
  final double Function(int index)? pageAspect;

  final PageColumnController controller;
  final int pageCount;

  /// ページのキャンバス。幅・高さは「画面の大きさ × 今の倍率」に決まっている。
  final IndexedWidgetBuilder itemBuilder;

  /// ドキュメント側の今のページ。
  final int currentIndex;

  /// 1本指(マウス)のドラッグで動かすか(表示ツールのとき)。ほかのツールでは
  /// 指の動きはキャンバスから受け取る。ピンチはどのツールでも使える。
  final bool panEnabled;
  final ValueChanged<int>? onPageChanged;

  @override
  State<PageColumn> createState() => _PageColumnState();
}

class _PageColumnState extends State<PageColumn> with TickerProviderStateMixin {
  late final AnimationController _motion =
      AnimationController.unbounded(vsync: this);

  PageColumnController get _c => widget.controller;

  final Map<int, Offset> _pointers = {};
  int _panPointer = -1;
  VelocityTracker? _velocity;
  bool _pinching = false;
  double _pinchStartDistance = 1;

  /// 拡大縮小に入ったか。指の間の長さが始めから±4%以内の揺れでは倍率を変えない
  /// (2本指のダブルタップ・2本指のスクロールで、全ページが描き直されたり、
  /// わずかに拡大した扱いになったりしないように)。
  bool _pinchScaling = false;
  static const double pinchSlop = 0.04;

  // トラックパッドのピンチ・2本指スクロール。
  bool _padActive = false;
  Offset _padFocal = Offset.zero;
  double _padStartTx = 0;
  double _padStartY = 0;

  // ページの組み立て結果のキャッシュ(スクロールのたびにキャンバスを作り直さない)。
  Object? _cacheKey;
  Widget? _cacheStack;
  int _epoch = 0;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  void _attach() {
    _c._state = this;
    // 開くたびに幅いっぱい・今のページから(画面の大きさは次のレイアウトで決まる)。
    _c.scale = 1;
    _c.layoutScale = 1;
    _c.tx = 0;
    _c.y = 0;
    _c.viewport = Size.zero;
    _c.pageCount = widget.pageCount;
    _c.pageAspect = widget.pageAspect;
    _c._reported = widget.currentIndex;
    _c.onPageChanged = widget.onPageChanged;
  }

  @override
  void didUpdateWidget(covariant PageColumn oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller._state = null;
      _attach();
    }
    _c.onPageChanged = widget.onPageChanged;
    // ページの形(読み込み・取り込みで変わりうる)を取り直す。
    _c.pageCount = widget.pageCount;
    _c.pageAspect = widget.pageAspect;
    _c.y = _c._clampY(_c.y, _c.scale);
    _c._reported = widget.currentIndex;
    // 親が作り直された(ツールなどが変わった)ので、ページも作り直す。
    _epoch++;
  }

  @override
  void dispose() {
    if (identical(_c._state, this)) _c._state = null;
    _wheelTimer?.cancel();
    _motion.dispose();
    _zoomAnim.dispose();
    super.dispose();
  }

  // ---- 慣性・アニメーション ----

  void _stopScroll() {
    _motion.removeListener(_onMotion);
    if (_motion.isAnimating) _motion.stop();
  }

  void _stopMotion() {
    _stopScroll();
    if (_zoomAnim.isAnimating) {
      _zoomAnim.stop();
      _c.endPinch();
    }
  }

  // ダブルタップなどの、なめらかな拡大縮小。
  late final AnimationController _zoomAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )
    ..addListener(_onZoomTick)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) _c.endPinch();
    });
  Offset _zoomFocal = Offset.zero;
  double _zoomFrom = 1;
  double _zoomTo = 1;

  void _animateZoom(Offset focal, double target) {
    _stopMotion();
    _zoomFocal = focal;
    _zoomFrom = _c.scale;
    _zoomTo = target;
    if ((target - _zoomFrom).abs() < 1e-6) return;
    _c.beginPinch(focal);
    _zoomAnim.forward(from: 0);
  }

  void _onZoomTick() {
    final v = Curves.easeOutCubic.transform(_zoomAnim.value);
    final scale = _zoomFrom + (_zoomTo - _zoomFrom) * v;
    _c.updatePinch(_zoomFocal, scale / _zoomFrom);
  }

  void _onMotion() {
    if (_motion.value != _c.y) {
      _c.y = _motion.value;
      _c._changed();
    }
  }

  /// iOSと同じ慣性(ゆっくり減速し、端では少し行き過ぎてゴムのように戻る)。
  void _flingY(double velocity) {
    _stopScroll();
    final inRange = _c.overscroll == 0;
    if (inRange && velocity.abs() < 50) return;
    _motion.value = _c.y;
    _motion.addListener(_onMotion);
    _motion.animateWith(BouncingScrollSimulation(
      spring: SpringDescription.withDampingRatio(
          mass: 0.5, stiffness: 100.0, ratio: 1.1),
      position: _c.y,
      velocity: velocity,
      leadingExtent: 0,
      trailingExtent: _c.maxY,
      tolerance: const Tolerance(velocity: 1, distance: 0.5),
    ));
  }

  Future<void> _animateY(double target, Duration duration, Curve curve) async {
    _stopScroll();
    if ((target - _c.y).abs() < 0.5) return;
    _motion.value = _c.y;
    _motion.addListener(_onMotion);
    try {
      await _motion
          .animateTo(target, duration: duration, curve: curve)
          .orCancel;
    } on TickerCanceled {
      // 途中で指が触れたなど。
    }
  }

  // ---- 指の動き ----

  static bool _counts(PointerEvent e) =>
      e.kind != ui.PointerDeviceKind.stylus &&
      e.kind != ui.PointerDeviceKind.invertedStylus;

  void _down(PointerDownEvent e) {
    if (!_counts(e)) return;
    _stopMotion();
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length == 1) {
      _panPointer = e.pointer;
      _velocity = VelocityTracker.withKind(e.kind)
        ..addPosition(e.timeStamp, e.localPosition);
    } else if (_pointers.length == 2 && !_pinching) {
      _panPointer = -1;
      _velocity = null;
      _pinching = true;
      _pinchScaling = false;
      final (a, b) = _firstTwo();
      _pinchStartDistance = math.max(1.0, (a - b).distance);
      _c.beginPinch((a + b) / 2);
      _c.multiTouch.value++;
    }
  }

  (Offset, Offset) _firstTwo() {
    final it = _pointers.values.iterator..moveNext();
    final a = it.current;
    it.moveNext();
    return (a, it.current);
  }

  void _move(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.localPosition;
    if (_pinching && _pointers.length >= 2) {
      final (a, b) = _firstTwo();
      var factor = (a - b).distance / _pinchStartDistance;
      if (!_pinchScaling) {
        if ((factor - 1).abs() < pinchSlop) {
          factor = 1; // 2本指のスクロール(位置だけ動かす)
        } else {
          _pinchScaling = true;
        }
      }
      _c.updatePinch((a + b) / 2, factor);
    } else if (e.pointer == _panPointer && widget.panEnabled) {
      _velocity?.addPosition(e.timeStamp, e.localPosition);
      _c.scrollBy(e.delta);
    }
  }

  void _up(PointerEvent e) {
    // キャンバスが先に片付けるが、指が触れている間にキャンバスが無くなった場合に備える。
    _c.fingerTap.downs.remove(e.pointer);
    if (_pointers.remove(e.pointer) == null) return;
    if (_pinching) {
      if (_pointers.length < 2) {
        _pinching = false;
        _c.endPinch();
        // 残った1本の指で、続けて動かせる。
        if (_pointers.length == 1) {
          _panPointer = _pointers.keys.first;
          _velocity = VelocityTracker.withKind(e.kind);
        }
      }
      return;
    }
    if (e.pointer == _panPointer) {
      _panPointer = -1;
      final tracker = _velocity;
      _velocity = null;
      if (widget.panEnabled && e is PointerUpEvent && tracker != null) {
        _c.fling(tracker.getVelocity().pixelsPerSecond);
      }
    }
  }

  void _padStart(PointerPanZoomStartEvent e) {
    _padActive = true;
    _padFocal = e.localPosition;
    _padStartTx = _c.tx;
    _padStartY = _c.y;
    _stopMotion();
    _c.beginPinch(e.localPosition);
  }

  void _padUpdate(PointerPanZoomUpdateEvent e) {
    if (!_padActive) return;
    if ((e.scale - 1).abs() < 1e-6) {
      // 2本指スクロール。
      _c.tx = _c._clampX(_padStartTx + e.pan.dx, _c.scale);
      _c.y = _c._clampY(_padStartY - e.pan.dy, _c.scale);
      _c._changed();
    } else {
      _c.updatePinch(_padFocal + e.pan, e.scale);
    }
  }

  void _padEnd(PointerPanZoomEndEvent e) {
    if (!_padActive) return;
    _padActive = false;
    _c.endPinch();
  }

  void _signal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (event) {
      final scroll = event as PointerScrollEvent;
      final command = HardwareKeyboard.instance.isMetaPressed ||
          HardwareKeyboard.instance.isControlPressed;
      if (command) {
        _wheelZoom(
            scroll.localPosition, math.exp(-scroll.scrollDelta.dy / 200));
      } else {
        _c.scrollBy(-scroll.scrollDelta, rubber: false);
      }
    });
  }

  // ⌘(Ctrl)+ホイールの拡大縮小。ホイールが止まったら、今の倍率でページを描き直す。
  Timer? _wheelTimer;
  bool _wheelZooming = false;
  double _wheelFactor = 1;
  Offset _wheelFocal = Offset.zero;

  void _wheelZoom(Offset focal, double factor) {
    if (!_wheelZooming) {
      _wheelZooming = true;
      _wheelFactor = 1;
      _wheelFocal = focal;
      _stopMotion();
      _c.beginPinch(focal);
    }
    _wheelFactor *= factor;
    _c.updatePinch(_wheelFocal, _wheelFactor);
    _wheelTimer?.cancel();
    _wheelTimer = Timer(const Duration(milliseconds: 150), () {
      _wheelZooming = false;
      _c.endPinch();
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      _c._resize(size);
      return ClipRect(
        child: Listener(
          key: _c.viewportKey,
          behavior: HitTestBehavior.translucent,
          onPointerDown: _down,
          onPointerMove: _move,
          onPointerUp: _up,
          onPointerCancel: _up,
          onPointerPanZoomStart: _padStart,
          onPointerPanZoomUpdate: _padUpdate,
          onPointerPanZoomEnd: _padEnd,
          onPointerSignal: _signal,
          child: SizedBox.fromSize(
            size: size,
            child: ListenableBuilder(
              listenable: _c,
              builder: (context, _) => _layer(context, size),
            ),
          ),
        ),
      );
    });
  }

  Widget _layer(BuildContext context, Size size) {
    final lc = _c.layoutScale;
    final f = _c.scale / lc;
    final n = widget.pageCount;
    if (n == 0 || size.height <= 0 || _c.pageCount != n) {
      return const SizedBox.shrink();
    }
    // ページの位置は倍率1の長さに倍率をかけたもの(すき間も同じ倍率で変わる)。
    final base0 = _c.y / _c.scale;
    final base1 = (_c.y + size.height) / _c.scale;
    final lo = _c._indexAt(base0);
    final hi = math.max(lo, _c._indexAt(base1 - 0.001 / _c.scale));
    final key = (lo, hi, lc, size, n, _epoch, _c._layoutRevision);
    if (_cacheKey != key) {
      _cacheKey = key;
      _cacheStack = Stack(
        clipBehavior: Clip.none,
        children: [
          for (var i = lo; i <= hi; i++)
            Positioned(
              key: ValueKey('page-column-$i'),
              left: 0,
              top: _c._startOf(i) * lc,
              width: size.width * lc,
              height: _c._heightOf(i) * lc,
              child: widget.itemBuilder(context, i),
            ),
        ],
      );
    }
    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        Positioned(
          left: 0,
          top: 0,
          width: size.width * lc,
          height: math.max(1.0, _c._totalHeight * lc),
          child: Transform(
            transform: Matrix4.identity()
              ..translateByDouble(_c.tx, -_c.y, 0, 1)
              ..scaleByDouble(f, f, 1, 1),
            child: _cacheStack,
          ),
        ),
      ],
    );
  }
}
