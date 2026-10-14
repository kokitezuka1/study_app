import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../data/claude_service.dart';
import '../data/freeboard_layout.dart';
import '../data/marker_suggestion_service.dart';
import '../data/page_text_layout.dart';
import '../data/repository.dart';
import '../data/stroke_shape_recognizer.dart';
import '../ink/ink_geometry.dart';
import '../ink/native_ink_bridge.dart';
import '../models/models.dart';
import '../state/document_controller.dart';
import 'image_note_thumb.dart';
import 'page_painter.dart';
import 'sticker_visual.dart';
import 'translation_sheet.dart';

/// 画像メモのドラッグ操作の種類。
enum _ImageHandle { move, topLeft, topRight, bottomLeft, bottomRight }

/// 1ページ分の編集キャンバス。
/// 表示モード: 1本指パン+ピンチズーム / 描画モード: 1本指描画+2本指ズーム
class EditorCanvas extends StatefulWidget {
  const EditorCanvas({
    super.key,
    required this.page,
    required this.onStickerTap,
    required this.onImageNoteTap,
    required this.onImageNoteCrop,
    required this.onImageRectPicked,
    required this.onQuestionTap,
    this.vocabulary = const [],
    this.onVocabularyTap,
    this.onPageSwipe,
    this.onHandwritingChanged,
    this.pageSwipeAxis = Axis.horizontal,
    this.sharedZoom,
    this.onScrollBy,
    this.onScrollEnd,
  });

  final StudyPage page;

  /// 縦に続けてスクロールする表示: 指でなぞった分だけ全体を動かす(ページ単位でめくらない)。
  /// 値は画面上の移動量(下へなぞると正)。
  final void Function(double delta)? onScrollBy;

  /// 指を離したときの速さ(画面上、毎秒)。慣性で少し流すのに使う。
  final void Function(double velocity)? onScrollEnd;

  /// 見開きのように、ほかのページと一緒に拡大縮小するときの共有のズーム。
  /// あれば、このキャンバスは自分では拡大縮小しない([SharedZoomViewer]が行う)。
  final SharedCanvasZoom? sharedZoom;
  final void Function(Sticker sticker) onStickerTap;
  final void Function(ImageNote note) onImageNoteTap;
  final void Function(ImageNote note) onImageNoteCrop;
  final void Function(Rect rect) onImageRectPicked;
  final void Function(QuestionMarker marker) onQuestionTap;
  final List<VocabularyEntry> vocabulary;
  final void Function(VocabularyEntry entry)? onVocabularyTap;
  final VoidCallback? onHandwritingChanged;

  /// -1で前、+1で次のページ。Pencil専用描画中の1本指スワイプ用。
  final void Function(int direction)? onPageSwipe;

  /// ページ送りのスワイプ方向(ページのめくり方が「垂直」なら上下)。
  final Axis pageSwipeAxis;

  @override
  State<EditorCanvas> createState() => _EditorCanvasState();
}

class _EditorCanvasState extends State<EditorCanvas>
    with SingleTickerProviderStateMixin
    implements NativeInkClient {
  ui.Image? _image;
  String? _imageLoadError;
  Stroke? _active;
  int _activePointer = -1;
  ui.PointerDeviceKind? _activePointerKind;
  int _pointerCount = 0;
  final Set<int> _rejectedPalmPointers = {};
  final Set<int> _pendingStylusPointers = {};
  final Set<int> _navigationTouchPointers = {};
  VelocityTracker? _scrollVelocity;
  int _navigationPointer = -1;
  Offset? _navigationLast;
  Offset _navigationDelta = Offset.zero;
  Offset? _rubberStart;
  Offset? _rubberEnd;
  Sticker? _downSticker;
  Sticker? _selectedSticker;
  Rect? _stickerDragStartRect;
  Offset? _stickerDragStartPoint;
  bool _stickerMoved = false;
  QuestionMarker? _downQuestion;
  TextNote? _downTextNote;
  Offset? _downPosition;
  VocabularyEntry? _downVocabulary;

  // ---- 画像メモの選択・移動・リサイズ ----
  ImageNote? _selectedImageNote;
  _ImageHandle? _imageDragMode;
  Rect? _imageDragStartRect;
  Offset? _imageDragLast;

  // ---- 手書き入力の安定化(Flutterで描く場合) ----
  InkStabilizer? _inkStabilizer;
  final StrokeShapeRecognizer _shapeRecognizer = const StrokeShapeRecognizer();
  final ValueNotifier<int> _liveStrokeRepaint = ValueNotifier(0);
  Duration? _lastStrokeMoveTime;
  Offset? _lastStillPoint;

  // ---- iPadのApple Pencilはネイティブ側で描く(lib/ink/native_ink_bridge.dart) ----
  final GlobalKey _canvasKey = GlobalKey();
  final GlobalKey _viewportKey = GlobalKey();
  final Set<int> _nativeInkPointers = {};
  final List<Duration> _ownInkDowns = [];

  /// Pencilの接触時刻。見開きでは2ページで共有する(右で書き始めた線を
  /// 左のページが受け取ることもあるため)。
  List<Duration> get _nativeInkDowns =>
      widget.sharedZoom?.inkDowns ?? _ownInkDowns;
  final Map<String, Stroke> _nativeShapes = {};
  bool _nativeConfigQueued = false;
  bool _routeIsCurrent = true;

  // ---- 暗記マーカー(付箋ツールでなぞって作る付箋) ----
  InkStabilizer? _markerStabilizer;
  List<Offset>? _markerDraft;

  /// タップ判定用の接触開始位置(付箋のめくり操作)。
  final Map<int, (Offset, Duration)> _tapCandidates = {};

  // ---- レーザーペン(書いた跡が少し経つと消える。保存しない) ----
  List<Offset>? _laserTrail;
  final List<(List<Offset>, DateTime)> _fadingLasers = [];
  Timer? _laserTimer;
  static const _laserHold = Duration(milliseconds: 600);
  static const _laserFade = Duration(milliseconds: 500);
  final TransformationController _ownTransform = TransformationController();

  /// 拡大縮小の状態。見開きでは2ページで共有する。
  TransformationController get _transformationController =>
      widget.sharedZoom?.controller ?? _ownTransform;

  /// 拡大縮小している範囲(見開きでは2ページ全体)の大きさ。
  Size get _zoomViewportSize =>
      widget.sharedZoom?.viewportSize ?? _canvasViewportSize;
  DateTime? _lastLayerWarningAt;
  Size _canvasViewportSize = Size.zero;
  Offset _boardViewportOrigin = Offset.zero;

  /// 普通のページで、ピンチを離した後に表示を整える(100%未満は中央へ、
  /// 拡大中はページの外が見えないところまで戻す)アニメーション。
  late final AnimationController _settleAnimation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..addListener(_onSettleTick);
  Matrix4? _settleFrom;
  Matrix4? _settleTo;

  /// 普通のページで縮小できる下限。上のツールバーにページが隠れないよう、
  /// 100%未満まで小さくできる。
  static const double _pageMinZoom = 0.5;

  // 無限フリーボード: 広がったときに、見ている位置と大きさを保つための前回の値。
  bool _boardViewReady = false;
  EdgeInsets? _lastBoardInsets;
  double _lastFit = 0;
  Offset _lastCenterOffset = Offset.zero;

  /// ページ(元の紙)が画面にちょうど収まる倍率。
  double get _pageFit {
    final v = _canvasViewportSize;
    if (v.isEmpty) return 1;
    return math.min(
        v.width / widget.page.imageWidth, v.height / widget.page.imageHeight);
  }

  /// 見た目の拡大率(1でページが画面に収まる)。無限フリーボードはボードが
  /// 広がっても変わらないよう、ボード全体の倍率ではなくページを基準にする。
  double get _visualZoom {
    final zoom = _transformationController.value.getMaxScaleOnAxis();
    if (!widget.page.infiniteBoard || _lastFit <= 0) return zoom;
    return zoom * _lastFit / _pageFit;
  }

  /// 無限フリーボードの表示を合わせる。最初はページが画面に収まるように、
  /// ボードが広がったとき(・画面の大きさが変わったとき)は見た目を動かさない。
  /// コントローラの行列を直接書き換える(この後に描かれるので通知は要らない)。
  void _syncInfiniteBoardView(
      double vw, double vh, double fit, double fw, double fh) {
    final insets = _boardInsets;
    final center = Offset((vw - fw) / 2, (vh - fh) / 2);
    final origin = Offset(insets.left, insets.top);
    final matrix = _transformationController.value;
    Matrix4 at(double zoom, Offset t) => Matrix4.identity()
      ..setEntry(0, 0, zoom)
      ..setEntry(1, 1, zoom)
      ..setTranslationRaw(t.dx, t.dy, 0);
    if (!_boardViewReady) {
      _boardViewReady = true;
      final page = widget.page;
      final pageFit = math.min(vw / page.imageWidth, vh / page.imageHeight);
      final zoom = pageFit / fit;
      final pageCenter = Offset(page.imageWidth / 2, page.imageHeight / 2);
      final t = Offset(vw / 2, vh / 2) -
          (center + (origin + pageCenter) * fit) * zoom;
      matrix.setFrom(at(zoom, t));
    } else if (_lastBoardInsets != insets || _lastFit != fit) {
      final previous = _lastBoardInsets!;
      final zoom = matrix.getMaxScaleOnAxis();
      final t = Offset(matrix.storage[12], matrix.storage[13]);
      final nextZoom = zoom * _lastFit / fit;
      final next = t +
          (_lastCenterOffset + Offset(previous.left, previous.top) * _lastFit) *
              zoom -
          (center + origin * fit) * nextZoom;
      matrix.setFrom(at(nextZoom, next));
    }
    _lastBoardInsets = insets;
    _lastFit = fit;
    _lastCenterOffset = center;
  }

  // ---- 投げ縄選択 ----
  List<Offset>? _lasso;
  final Set<Stroke> _selected = {};
  Rect? _selectionRect; // 画像ピクセル座標
  bool _draggingSelection = false;
  Offset? _dragLast;
  Offset _dragOffset = Offset.zero;

  // ---- 文字選択(読み取った文字をWebの文章のようになぞって選ぶ) ----
  PageTextLayout? _textLayout;
  bool _textLayoutLoading = false;
  String? _textLayoutMessage;
  OcrCaret? _textAnchor;
  OcrCaret? _textExtent;
  int _textHandleDrag = 0; // 0: なし / 1: 始点のつまみ / 2: 終点のつまみ
  bool _textDragging = false;
  Offset? _textDownPoint;

  // ---- 指のタップジェスチャ(2本指で元に戻す、3本指でやり直す) ----
  final Map<int, Offset> _fingerDowns = {};
  int _fingerTapCount = 0;
  Duration? _fingerTapStart;
  bool _fingerTapMoved = false;

  void _fingerGestureDown(PointerDownEvent e) {
    if (e.kind != ui.PointerDeviceKind.touch) return;
    if (_fingerDowns.isEmpty) {
      _fingerTapStart = e.timeStamp;
      _fingerTapMoved = false;
      _fingerTapCount = 0;
    }
    _fingerDowns[e.pointer] = e.position;
    _fingerTapCount = math.max(_fingerTapCount, _fingerDowns.length);
  }

  void _fingerGestureMove(PointerMoveEvent e) {
    final start = _fingerDowns[e.pointer];
    if (start != null && (e.position - start).distance > 18) {
      _fingerTapMoved = true;
    }
  }

  void _fingerGestureEnd(PointerEvent e) {
    if (_fingerDowns.remove(e.pointer) == null) return;
    if (e is PointerCancelEvent) _fingerTapMoved = true;
    if (_fingerDowns.isNotEmpty) return;
    final start = _fingerTapStart;
    if (_fingerTapMoved ||
        start == null ||
        e.timeStamp - start > const Duration(milliseconds: 350)) {
      return;
    }
    final ctrl = _ctrl;
    if (_fingerTapCount == 2 &&
        ctrl.writingFlag('gesture2Undo', fallback: true) &&
        ctrl.canUndo) {
      ctrl.undo();
      HapticFeedback.selectionClick();
    } else if (_fingerTapCount == 3 &&
        ctrl.writingFlag('gesture3Redo', fallback: true) &&
        ctrl.canRedo) {
      ctrl.redo();
      HapticFeedback.selectionClick();
    }
  }

  // ---- Pencilを浮かせているときの、ペン先の大きさの表示 ----
  final ValueNotifier<Offset?> _hoverPoint = ValueNotifier(null);
  Timer? _hoverTimer;

  void _onPointerHover(PointerHoverEvent e, DocumentController ctrl) {
    _recordPencilPresence(e, ctrl);
    // iPadのApple Pencilの浮かせは、Flutterにはマウスの移動として届くことがある。
    if (!_isPencil(e) && e.kind != ui.PointerDeviceKind.mouse) return;
    _hoverPoint.value = e.localPosition;
    // 離れるとexitが届いて消える。届かなかったときのために、しばらく動かなければ消す。
    _hoverTimer?.cancel();
    _hoverTimer = Timer(const Duration(seconds: 3), _hideHover);
  }

  void _hideHover() {
    _hoverTimer?.cancel();
    _hoverPoint.value = null;
  }

  /// 消しゴムで消しているあいだも、消す範囲の円をペン先に出す。
  int? _eraserPointer;

  void _followEraser(PointerEvent e, DocumentController ctrl) {
    if (ctrl.tool != EditorTool.eraser) return;
    // 指は、指でも書く設定のときだけ(手のひらの誤タッチで出さない)。
    final finger = e.kind == ui.PointerDeviceKind.touch;
    if (finger ? ctrl.palmRejectionActive : !_isPencilOrMouse(e)) return;
    if (_eraserPointer != null && _eraserPointer != e.pointer) return;
    if (_rejectedPalmPointers.contains(e.pointer)) return;
    _eraserPointer = e.pointer;
    _hoverTimer?.cancel();
    _hoverPoint.value = e.localPosition;
  }

  void _stopFollowingEraser() {
    _eraserPointer = null;
    _hideHover();
  }

  /// Pencil・マウス(指の誤タッチや手のひらでは円を出さない)。
  bool _isPencilOrMouse(PointerEvent e) =>
      _isPencil(e) || e.kind == ui.PointerDeviceKind.mouse;

  /// いまのツールで、ペン先が覆う直径(画像座標)。表示しないツールならnull。
  (double, bool)? _tipDiameter(DocumentController ctrl) {
    final page = widget.page;
    if (isDrawingTool(ctrl.tool)) return (ctrl.strokeWidth(page), false);
    return switch (ctrl.tool) {
      EditorTool.eraser => (_eraserRadius(ctrl) * 2, true),
      EditorTool.sticker => (ctrl.markerStickerWidth(page), false),
      EditorTool.laser => (ctrl.laserWidth(page), false),
      // 図形・定規はペンの太さで描く。
      EditorTool.shape || EditorTool.ruler => (ctrl.strokeWidth(page), false),
      // なげなわは太さがないので、ペン先の位置だけを小さな点で示す。
      EditorTool.lasso => (0.0, false),
      _ => null,
    };
  }

  /// 消しゴムの半径(画像座標)。拡大していても画面上の大きさが変わらないよう、
  /// 拡大率で割る(拡大するほど細かく消せる)。
  double _eraserRadius(DocumentController ctrl) {
    final zoom = _visualZoom;
    return ctrl.eraserRadius(widget.page) / (zoom > 0 ? zoom : 1);
  }

  Widget _hoverTipOverlay(DocumentController ctrl, double scale) {
    if (_tipDiameter(ctrl) == null) return const SizedBox.shrink();
    // 書いたときと同じ見え方にする(マーカーは半透明、鉛筆は少し薄い)。
    final color = switch (ctrl.tool) {
      EditorTool.eraser => const Color(0xFF8E8E93).withValues(alpha: 0.3),
      EditorTool.sticker =>
        Color(ctrl.markerStickerColor).withValues(alpha: 0.5),
      EditorTool.laser => Color(ctrl.laserColor),
      EditorTool.lasso =>
        Theme.of(context).colorScheme.primary.withValues(alpha: 0.6),
      EditorTool.marker => Color(ctrl.currentColor).withValues(alpha: 0.40),
      EditorTool.pencil => Color(ctrl.currentColor).withValues(alpha: 0.72),
      _ => Color(ctrl.currentColor),
    };
    return Positioned.fill(
      child: IgnorePointer(
        child: ValueListenableBuilder<Offset?>(
          valueListenable: _hoverPoint,
          builder: (context, point, _) {
            // 拡大率は浮かせている間にも変わるので、そのたびに求め直す。
            final tip = _tipDiameter(ctrl);
            if (point == null || tip == null) return const SizedBox.shrink();
            final (diameter, eraser) = tip;
            return CustomPaint(
              painter: _HoverTipPainter(
                center: point,
                diameter: diameter * scale,
                color: color,
                eraser: eraser,
                zoom: _transformationController.value.getMaxScaleOnAxis(),
              ),
            );
          },
        ),
      ),
    );
  }

  /// キャンバス上のボタン(AI候補の採用/不採用など)に触れたポインタ。
  /// 描画や選択の操作には使わない。
  final Set<int> _overlayPointers = {};

  late final DocumentController _ctrl;
  TextNote? _editingTextNote;
  TextEditingController? _textEditController;
  FocusNode? _textFocusNode;
  bool _newTextNoteWasEmpty = false;

  @override
  void initState() {
    super.initState();
    _ctrl = context.read<DocumentController>();
    _transformationController.addListener(_scheduleNativeInkConfig);
    widget.sharedZoom?._inkMembers.add(this);
    if (_followsPageView) {
      // ページをめくっても、前のページと同じ拡大縮小・位置で表示する。
      _ownTransform.value = Matrix4.copy(_ctrl.pageView.value);
      _ownTransform.addListener(_pushPageView);
      _ctrl.pageView.addListener(_pullPageView);
    }
    _loadImage();
  }

  /// ノート共通の表示位置(拡大縮小)に合わせるキャンバスか。見開き・無限ボードは除く。
  bool get _followsPageView =>
      widget.sharedZoom == null && !widget.page.infiniteBoard;

  void _pushPageView() {
    if (_ctrl.pageView.value != _ownTransform.value) {
      _ctrl.pageView.value = Matrix4.copy(_ownTransform.value);
    }
  }

  void _pullPageView() {
    if (_ownTransform.value != _ctrl.pageView.value) {
      _ownTransform.value = Matrix4.copy(_ctrl.pageView.value);
    }
  }

  @override
  void didUpdateWidget(covariant EditorCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sharedZoom != widget.sharedZoom) {
      (oldWidget.sharedZoom?.controller ?? _ownTransform)
          .removeListener(_scheduleNativeInkConfig);
      _transformationController.addListener(_scheduleNativeInkConfig);
      oldWidget.sharedZoom?._inkMembers.remove(this);
      widget.sharedZoom?._inkMembers.add(this);
    }
  }

  @override
  void dispose() {
    _commitEditingTextNote(notify: false);
    NativeInkBridge.instance.release(this);
    _laserTimer?.cancel();
    _hoverTimer?.cancel();
    _hoverPoint.dispose();
    _settleAnimation.dispose();
    _transformationController.removeListener(_scheduleNativeInkConfig);
    widget.sharedZoom?._inkMembers.remove(this);
    _ownTransform.removeListener(_pushPageView);
    _ctrl.pageView.removeListener(_pullPageView);
    _ownTransform.dispose();
    _liveStrokeRepaint.dispose();
    _image?.dispose();
    super.dispose();
  }

  void _startEditingTextNote(TextNote note, {required bool isNew}) {
    _commitEditingTextNote();
    _editingTextNote = note;
    _textEditController = TextEditingController(text: note.text);
    final focusNode = FocusNode();
    _textFocusNode = focusNode;
    _newTextNoteWasEmpty = isNew;
    setState(() {});
    // 画面全体をラップするFocus(ページ送り用)が既にフォーカスを持っているため、
    // autofocusだけでは奪えない。次フレームで明示的にフォーカスを移す。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editingTextNote == note) {
        focusNode.requestFocus();
      }
    });
  }

  void _commitEditingTextNote({bool notify = true}) {
    final note = _editingTextNote;
    final controller = _textEditController;
    final focusNode = _textFocusNode;
    if (note == null || controller == null) return;
    _editingTextNote = null;
    _textEditController = null;
    _textFocusNode = null;
    final text = controller.text;
    if (_newTextNoteWasEmpty && text.trim().isEmpty) {
      _ctrl.deleteTextNote(widget.page, note);
    } else if (text != note.text) {
      _ctrl.updateTextNote(note, text: text);
    }
    controller.dispose();
    focusNode?.dispose();
    if (notify && mounted) setState(() {});
  }

  void _deleteEditingTextNote(TextNote note) {
    if (_editingTextNote == note) {
      _editingTextNote = null;
      _textEditController?.dispose();
      _textFocusNode?.dispose();
      _textEditController = null;
      _textFocusNode = null;
    }
    _ctrl.deleteTextNote(widget.page, note);
    setState(() {});
  }

  void _setEditingColor(TextNote note, int color) {
    _ctrl.updateTextNote(note, color: color);
    setState(() {});
  }

  Future<void> _loadImage() async {
    final repo = context.read<StudyRepository>();
    try {
      final img = await repo.uiImage(widget.page.imageKey);
      if (!mounted) {
        img.dispose();
        return;
      }
      final previous = _image;
      setState(() {
        _image = img;
        _imageLoadError = null;
      });
      previous?.dispose();
    } catch (e) {
      if (mounted) setState(() => _imageLoadError = e.toString());
    }
  }

  /// 挿入ページの周囲に確保するフリーボード領域。
  ///
  /// 保存済みデータは従来どおりページ左上を(0, 0)とし、左・上の余白は
  /// 負の座標として扱う。これにより既存の書き込み位置を変えずに拡張できる。

  Rect get _boardBounds => freeboardBounds(widget.page);

  EdgeInsets get _boardInsets => freeboardInsets(widget.page);

  /// ページ左上(画像座標の0,0)が、ボードの左上からどれだけ離れているか。
  Offset get _boardOrigin => Offset(_boardInsets.left, _boardInsets.top);

  Offset _clampToBoard(Offset p) => Offset(
        p.dx.clamp(_boardBounds.left, _boardBounds.right),
        p.dy.clamp(_boardBounds.top, _boardBounds.bottom),
      );

  Offset _toImagePoint(Offset canvasPoint, double scale) =>
      canvasPoint / scale - _boardOrigin;

  Offset _toCanvasPoint(Offset imagePoint, double scale) =>
      (imagePoint + _boardOrigin) * scale;

  Rect _toCanvasRect(Rect imageRect, double scale) => Rect.fromLTWH(
        (imageRect.left + _boardInsets.left) * scale,
        (imageRect.top + _boardInsets.top) * scale,
        imageRect.width * scale,
        imageRect.height * scale,
      );

  double _displayScale(double fitScale) =>
      fitScale * _transformationController.value.getMaxScaleOnAxis();

  /// 筆圧0...1。筆圧のない指・マウスは中間の0.5として扱う。
  double _pressureOf(PointerEvent e) => _isPencil(e)
      ? normalizedPenPressure(e.pressure, e.pressureMin, e.pressureMax)
      : 0.5;

  void _replaceActiveCenterline(Stroke active, List<InkSample> centerline) {
    if (centerline.isEmpty) return;
    active.points
      ..clear()
      ..addAll(inkSamplePoints(centerline));
    active.pressures
      ?..clear()
      ..addAll(centerline.map((sample) => sample.p));
  }

  /// 書いた線を保存する。隠している付箋の上で書き始めた線は、その付箋のヒントになる。
  void _commitStroke(DocumentController ctrl, Stroke stroke) {
    if (ctrl.scribbleToErase && !stroke.isMarker && stroke.shape == null) {
      final erased = _strokesUnderScribble(stroke);
      if (erased.isNotEmpty) {
        ctrl.deleteStrokes(widget.page, erased);
        return;
      }
    }
    final sticker = stroke.points.isEmpty || stroke.isMarker
        ? null
        : _hiddenStickerAt(ctrl, stroke.points.first);
    if (sticker != null) {
      ctrl.addStickerHint(widget.page, sticker, stroke);
    } else {
      ctrl.addStroke(widget.page, stroke);
    }
  }

  /// こすって消去: 往復を繰り返して塗りつぶすように書いた線なら、
  /// その範囲にある線を返す。普通の線や、下に何もない場合は空。
  List<Stroke> _strokesUnderScribble(Stroke scribble) {
    final points = scribble.points;
    if (points.length < 12) return const [];
    var left = points.first.dx, right = left;
    var top = points.first.dy, bottom = top;
    var length = 0.0;
    for (var i = 0; i < points.length; i++) {
      final p = points[i];
      left = math.min(left, p.dx);
      right = math.max(right, p.dx);
      top = math.min(top, p.dy);
      bottom = math.max(bottom, p.dy);
      if (i > 0) length += (p - points[i - 1]).distance;
    }
    final bounds = Rect.fromLTRB(left, top, right, bottom);
    final size = bounds.longestSide;
    if (size <= 0 || length < size * 3) return const [];

    // 長い方向に沿って、向きが反転した回数を数える。
    final horizontal = bounds.width >= bounds.height;
    double coord(Offset p) => horizontal ? p.dx : p.dy;
    final threshold = size * 0.08;
    var anchor = coord(points.first);
    var direction = 0;
    var flips = 0;
    for (final p in points.skip(1)) {
      final c = coord(p);
      if (direction == 0) {
        if ((c - anchor).abs() >= threshold) {
          direction = c > anchor ? 1 : -1;
          anchor = c;
        }
      } else if ((c - anchor) * direction > 0) {
        anchor = c;
      } else if ((anchor - c) * direction >= threshold) {
        flips++;
        direction = -direction;
        anchor = c;
      }
    }
    if (flips < 4) return const [];

    final area = bounds.inflate(scribble.width);
    return [
      for (final stroke in widget.page.strokes)
        if (stroke.points.isNotEmpty &&
            stroke.points.where(area.contains).length * 2 >=
                stroke.points.length)
          stroke,
    ];
  }

  Sticker? _hiddenStickerAt(DocumentController ctrl, Offset imagePoint) {
    for (final sticker in widget.page.stickers.reversed) {
      if (ctrl.isStickerHidden(widget.page, sticker) &&
          sticker.hitTest(imagePoint)) {
        return sticker;
      }
    }
    return null;
  }

  /// 指(または表示ツール)のタップで、付箋を1枚めくる/隠し直す。
  /// めくった場合はtrueを返す。
  bool _handleStickerTap(
      PointerEvent e, DocumentController ctrl, double scale) {
    final candidate = _tapCandidates.remove(e.pointer);
    if (candidate == null || e is! PointerUpEvent) return false;
    final (start, time) = candidate;
    if ((e.localPosition - start).distance > 12 ||
        e.timeStamp - time > const Duration(milliseconds: 400)) {
      return false;
    }
    if (ctrl.tool == EditorTool.sticker ||
        ctrl.tool == EditorTool.textSelect ||
        (e.kind != ui.PointerDeviceKind.touch &&
            ctrl.tool != EditorTool.view)) {
      return false;
    }
    final p = _toImagePoint(e.localPosition, scale);
    final tolerance = 6 / _displayScale(scale);
    for (final sticker in widget.page.stickers.reversed) {
      if (sticker.hitTest(p, tolerance: tolerance)) {
        ctrl.toggleStickerRevealed(widget.page, sticker);
        return true;
      }
    }
    return false;
  }

  // ---- ネイティブ描画との連携 ----

  /// このキャンバスで、Pencilの線をネイティブ側が描いている状態か。
  bool _nativeInkHandles(DocumentController ctrl) =>
      (NativeInkBridge.instance.readyFor(this) ||
          // 見開きでは、もう片方のページのために動いていても、こちらの線も描く。
          (widget.sharedZoom?._inkMembers
                  .any(NativeInkBridge.instance.readyFor) ??
              false)) &&
      isDrawingTool(ctrl.tool) &&
      _canEditWithTool(ctrl.tool);

  void _scheduleNativeInkConfig() {
    if (!NativeInkBridge.supported || _nativeConfigQueued) return;
    _nativeConfigQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _nativeConfigQueued = false;
      if (mounted) {
        NativeInkBridge.instance.configure(this, _nativeInkConfig());
      }
    });
  }

  /// 表示中のページ位置とペン設定。ネイティブ描画を止める場合はnull。
  NativeInkConfig? _nativeInkConfig() {
    final ctrl = _ctrl;
    if (!_routeIsCurrent ||
        ctrl.currentPage.id != widget.page.id ||
        ctrl.redoMode ||
        !isDrawingTool(ctrl.tool) ||
        !_canEditWithTool(ctrl.tool)) {
      return null;
    }
    final canvasBox = _canvasKey.currentContext?.findRenderObject();
    final viewportBox = _viewportKey.currentContext?.findRenderObject();
    if (canvasBox is! RenderBox ||
        viewportBox is! RenderBox ||
        !canvasBox.attached ||
        !viewportBox.attached ||
        !canvasBox.hasSize ||
        !viewportBox.hasSize) {
      return null;
    }
    final frame = _imageFrame();
    if (frame == null) return null;
    final (origin, scale) = frame;
    var clip = _visibleGlobalRect(viewportBox);
    var board = _boardBounds;
    // 見開き: 隣のページまで続けて書けるように、受け付ける範囲を2ページ分にする。
    // 線は書き終わったときに、ページごとに分けて保存する(_commitAcrossPages)。
    for (final other
        in widget.sharedZoom?._inkMembers ?? const <_EditorCanvasState>[]) {
      if (identical(other, this)) continue;
      final otherClip = other._visibleClip();
      final otherBoard = other._boardGlobalRect();
      if (otherClip == null || otherBoard == null) continue;
      clip = clip.expandToInclude(otherClip);
      board = board.expandToInclude(Rect.fromPoints(
        (otherBoard.topLeft - origin) / scale,
        (otherBoard.bottomRight - origin) / scale,
      ));
    }
    final style = ctrl.currentPenStyle;
    return NativeInkConfig(
      origin: origin,
      scale: scale,
      clip: clip,
      board: board,
      color: ctrl.currentColor,
      width: ctrl.strokeWidth(widget.page),
      style: style,
      holdToShape: style.holdToShape && ctrl.shapeCorrectionEnabled,
    );
  }

  /// 画像座標(0,0)の画面上の位置と、画像1単位あたりの画面上の長さ。
  /// 拡大縮小(見開きでは外側の拡大も)を含む。
  (Offset, double)? _imageFrame() {
    final canvasBox = _canvasKey.currentContext?.findRenderObject();
    if (canvasBox is! RenderBox || !canvasBox.attached || !canvasBox.hasSize) {
      return null;
    }
    final origin = canvasBox.localToGlobal(Offset.zero);
    final zoom = canvasBox.localToGlobal(const Offset(1, 0)).dx - origin.dx;
    if (zoom <= 0) return null;
    final scale = zoom * canvasBox.size.width / _boardBounds.width;
    return (origin + _boardOrigin * scale, scale);
  }

  /// 書き込める範囲(画面の座標)。
  Rect? _boardGlobalRect() {
    final frame = _imageFrame();
    if (frame == null) return null;
    final (origin, scale) = frame;
    return Rect.fromPoints(origin + _boardBounds.topLeft * scale,
        origin + _boardBounds.bottomRight * scale);
  }

  Rect? _visibleClip() {
    final viewportBox = _viewportKey.currentContext?.findRenderObject();
    if (viewportBox is! RenderBox ||
        !viewportBox.attached ||
        !viewportBox.hasSize) {
      return null;
    }
    return _visibleGlobalRect(viewportBox);
  }

  /// このキャンバスのうち、画面に見えている範囲(画面の座標)。
  Rect _visibleGlobalRect(RenderBox viewportBox) {
    final shared = widget.sharedZoom;
    if (shared == null) {
      return viewportBox.localToGlobal(Offset.zero) & viewportBox.size;
    }
    // 見開きでは外側で拡大しているので、拡大後の位置を求め、見えている範囲で切る。
    final rect = MatrixUtils.transformRect(
        viewportBox.getTransformTo(null), Offset.zero & viewportBox.size);
    final outer = shared.viewportGlobalRect;
    return outer == null ? rect : rect.intersect(outer);
  }

  @override
  void onNativeStrokeEnded(NativeInkStroke stroke) =>
      _acceptNativeStroke(stroke, retries: 2);

  /// ネイティブで描き終えた線を、このキャンバスへのPencil入力と照合して採用する。
  ///
  /// Pencilがツールバーなどキャンバス外の部品に触れた場合も、ネイティブ側は
  /// 一瞬線を描き始める。キャンバスのListenerが同じ時刻のPencil接触を
  /// 受け取っていなければ、その線は採用しない。
  void _acceptNativeStroke(NativeInkStroke stroke, {required int retries}) {
    final bridge = NativeInkBridge.instance;
    if (!mounted) {
      bridge.reject(stroke.id);
      return;
    }
    var best = -1;
    var bestDelta = 1 << 62;
    for (var i = 0; i < _nativeInkDowns.length; i++) {
      final delta = (_nativeInkDowns[i] - stroke.began).inMicroseconds.abs();
      if (delta < bestDelta) {
        best = i;
        bestDelta = delta;
      }
    }
    // 50ms以内なら同じ接触。10秒以上ずれる場合は時計の基準が違うとみなし、
    // 古い接触から順に対応づける。
    final matched = best >= 0 && (bestDelta < 50000 || bestDelta > 10000000);
    if (!matched) {
      if (retries > 0) {
        // 接触イベントより先に確定通知が届いた場合に備えて少し待つ。
        Future.delayed(const Duration(milliseconds: 32),
            () => _acceptNativeStroke(stroke, retries: retries - 1));
      } else {
        _nativeShapes.remove(stroke.id);
        bridge.reject(stroke.id);
      }
      return;
    }
    _nativeInkDowns.removeAt(bestDelta > 10000000 ? 0 : best);

    final ctrl = _ctrl;
    if (!isDrawingTool(ctrl.tool) || stroke.points.isEmpty) {
      _nativeShapes.remove(stroke.id);
      bridge.reject(stroke.id);
      return;
    }
    if ((widget.sharedZoom?._inkMembers.length ?? 0) > 1 &&
        _commitAcrossPages(ctrl, stroke)) {
      _commitNativeAfterPresented(stroke.id);
      return;
    }
    final style = ctrl.currentPenStyle;
    final freehand = Stroke(
      id: newId(),
      color: ctrl.currentColor,
      width: stroke.width,
      isMarker: ctrl.tool == EditorTool.marker,
      kind: strokeKindFor(style.kind),
      points: stroke.points,
      pressures: stroke.pressures,
      ink: style.strokeStyle(stroke.spacing),
    );
    _commitStroke(ctrl, _nativeShapes.remove(stroke.id) ?? freehand);
    if (!freehand.isMarker) widget.onHandwritingChanged?.call();
    _commitNativeAfterPresented(stroke.id);
  }

  /// 見開きで描いた線を、通ったページごとに分けて保存する。
  /// 左のページから右のページへ続けて書いた線は、両方のページに入る。
  /// このページだけに収まる線ならfalse(ふつうに保存する)。
  bool _commitAcrossPages(DocumentController ctrl, NativeInkStroke stroke) {
    final frame = _imageFrame();
    if (frame == null) return false;
    final origin = stroke.viewOrigin ?? frame.$1;
    final scale = stroke.viewScale ?? frame.$2;
    final pages = <(_EditorCanvasState, (Offset, double), Rect)>[];
    for (final member in widget.sharedZoom!._inkMembers) {
      final f = member._imageFrame();
      final board = member._boardGlobalRect();
      if (f != null && board != null) pages.add((member, f, board));
    }
    // 点ごとに、画面上でどのページの上にあるかを調べ、続いている区間に分ける。
    final runs = <(_EditorCanvasState, (Offset, double), List<int>)>[];
    for (var i = 0; i < stroke.points.length; i++) {
      final global = origin + stroke.points[i] * scale;
      final hit = pages.where((p) => p.$3.contains(global)).firstOrNull;
      if (hit == null) continue; // 綴じ目など、どのページでもない所は書かない。
      if (runs.isEmpty || !identical(runs.last.$1, hit.$1)) {
        runs.add((hit.$1, hit.$2, [i]));
      } else {
        runs.last.$3.add(i);
      }
    }
    if (runs.isEmpty) return false;
    if (runs.length == 1 &&
        identical(runs.single.$1, this) &&
        (scale - frame.$2).abs() < 1e-6 &&
        (origin - frame.$1).distance < 0.01) {
      return false;
    }
    _nativeShapes.remove(stroke.id);
    final style = ctrl.currentPenStyle;
    for (final (member, (mOrigin, mScale), indices) in runs) {
      final ratio = scale / mScale;
      final part = Stroke(
        id: newId(),
        color: ctrl.currentColor,
        width: stroke.width * ratio,
        isMarker: ctrl.tool == EditorTool.marker,
        kind: strokeKindFor(style.kind),
        points: [
          for (final i in indices)
            (origin + stroke.points[i] * scale - mOrigin) / mScale,
        ],
        pressures: [
          for (final i in indices)
            if (i < stroke.pressures.length) stroke.pressures[i],
        ],
        ink: style.strokeStyle(stroke.spacing * ratio),
      );
      member._commitStroke(ctrl, part);
      if (!part.isMarker) member.widget.onHandwritingChanged?.call();
    }
    // 書き終えたページを「今のページ」にする(ツールバーの操作が効くページ)。
    final last = runs.last.$1.widget.page.id;
    final index = ctrl.doc.pages.indexWhere((p) => p.id == last);
    if (index >= 0 && index != ctrl.pageIndex) ctrl.setPageIndex(index);
    return true;
  }

  /// Flutter側で描いた線が実際に画面へ出てから、ネイティブ側の線を消す。
  ///
  /// 消すのが早すぎると、線が一瞬消えてから現れ「ふわっと遅れて出る」ように
  /// 見える。線を描いたフレームのあと、さらに数フレーム描画を進めてから消す
  /// (60Hzに落ちているときや、書き込みが多く描画に時間がかかるときも間に合う)。
  void _commitNativeAfterPresented(String id) {
    final bridge = NativeInkBridge.instance;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) async {
      for (var i = 0; i < 3; i++) {
        binding.scheduleFrame();
        await binding.endOfFrame;
      }
      await Future<void>.delayed(const Duration(milliseconds: 17));
      bridge.commit(id);
    });
  }

  @override
  void onNativeHold(String id, List<Offset> points) {
    final ctrl = _ctrl;
    if (!mounted ||
        !ctrl.shapeCorrectionEnabled ||
        !ctrl.currentPenStyle.holdToShape ||
        points.length < 3) {
      return;
    }
    final probe = Stroke(
      id: newId(),
      color: ctrl.currentColor,
      width: ctrl.strokeWidth(widget.page),
      isMarker: ctrl.tool == EditorTool.marker,
      points: points,
    );
    final corrected = _shapeRecognizer.correct(
      probe,
      minimumLength: widget.page.imageWidth * 0.045,
    );
    if (corrected == null) return;
    _nativeShapes[id] = corrected;
    final (outline, closed) = _shapePolyline(corrected);
    NativeInkBridge.instance.showShape(id, outline, closed: closed);
  }

  /// 補正後の図形を、ネイティブ側のプレビュー用の折れ線にする。
  (List<Offset>, bool) _shapePolyline(Stroke shape) {
    final rect = Rect.fromPoints(shape.points.first, shape.points.last);
    switch (shape.shape) {
      case StrokeShape.rectangle:
        return (
          [rect.topLeft, rect.topRight, rect.bottomRight, rect.bottomLeft],
          true
        );
      case StrokeShape.ellipse:
        return (
          [
            for (var i = 0; i < 72; i++)
              Offset(
                rect.center.dx + rect.width / 2 * math.cos(i * math.pi / 36),
                rect.center.dy + rect.height / 2 * math.sin(i * math.pi / 36),
              ),
          ],
          true,
        );
      default:
        return ([shape.points.first, shape.points.last], false);
    }
  }

  void _clearSelection() {
    _lasso = null;
    _selected.clear();
    _selectionRect = null;
    _draggingSelection = false;
    _dragLast = null;
    _dragOffset = Offset.zero;
  }

  bool _isPencil(PointerEvent event) =>
      event.kind == ui.PointerDeviceKind.stylus ||
      event.kind == ui.PointerDeviceKind.invertedStylus;

  /// hoverから接触へ移る境界で届く筆圧0のイベントは描画開始に使わない。
  /// 実際にペン先が画面へ触れ、正の筆圧が届いた時点で線を開始する。
  bool _stylusIsInContact(PointerEvent event) {
    if (!_isPencil(event)) return true;
    final range = event.pressureMax - event.pressureMin;
    final threshold = range > 0 ? math.max(0.001, range * 0.002) : 0.001;
    return event.pressure > event.pressureMin + threshold;
  }

  PageLayer? _layerForTool(EditorTool tool) => switch (tool) {
        EditorTool.pen ||
        EditorTool.pencil ||
        EditorTool.fountainPen ||
        EditorTool.marker ||
        EditorTool.eraser ||
        EditorTool.lasso ||
        EditorTool.shape ||
        EditorTool.ruler =>
          PageLayer.handwriting,
        EditorTool.image => PageLayer.images,
        EditorTool.text => PageLayer.text,
        EditorTool.sticker || EditorTool.question => PageLayer.studyMarks,
        EditorTool.view || EditorTool.laser || EditorTool.textSelect => null,
      };

  bool _canEditWithTool(EditorTool tool) {
    final layer = _layerForTool(tool);
    if (layer == null) return true;
    final settings = widget.page.layerSettings;
    return settings.isVisible(layer) && !settings.isLocked(layer);
  }

  void _showLayerBlockedMessage(EditorTool tool, DocumentController ctrl) {
    final layer = _layerForTool(tool);
    if (layer == null) return;
    final now = DateTime.now();
    final previous = _lastLayerWarningAt;
    if (previous != null && now.difference(previous).inMilliseconds < 1400) {
      return;
    }
    _lastLayerWarningAt = now;
    final settings = widget.page.layerSettings;
    final hidden = !settings.isVisible(layer);
    final locked = settings.isLocked(layer);
    final label = switch (layer) {
      PageLayer.handwriting => '手書き',
      PageLayer.images => '画像',
      PageLayer.text => 'テキスト',
      PageLayer.studyMarks => '学習マーク',
      PageLayer.background => '背景',
    };
    final reason = hidden && locked
        ? '非表示・ロック中です'
        : hidden
            ? '非表示です'
            : 'ロック中です';
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text('$labelレイヤーは$reason'),
        duration: const Duration(seconds: 3),
        action: SnackBarAction(
          label: hidden && locked
              ? '表示・解除'
              : hidden
                  ? '表示'
                  : 'ロック解除',
          onPressed: () {
            if (hidden) {
              ctrl.setLayerVisibility(widget.page, layer, true);
            }
            if (locked) {
              ctrl.setLayerLocked(widget.page, layer, false);
            }
          },
        ),
      ),
    );
  }

  void _cancelInProgressPointerEdit() {
    _active = null;
    _rubberStart = null;
    _rubberEnd = null;
    _downQuestion = null;
    _downTextNote = null;
    _downVocabulary = null;
    _downPosition = null;
    _lasso = null;
    _draggingSelection = false;
    _dragLast = null;
    _dragOffset = Offset.zero;
    _cancelStickerDrag();
    _cancelImageDrag();
    _inkStabilizer = null;
    _markerStabilizer = null;
    _markerDraft = null;
    _laserTrail = null;
  }

  void _cancelStickerDrag() {
    final sticker = _downSticker;
    final oldRect = _stickerDragStartRect;
    if (_stickerMoved && sticker != null && oldRect != null) {
      sticker.rect = oldRect;
    }
    _downSticker = null;
    _stickerDragStartRect = null;
    _stickerDragStartPoint = null;
    _stickerMoved = false;
  }

  /// 画像メモのドラッグ中(移動・リサイズ)を、元の矩形に戻して中断する。
  void _cancelImageDrag() {
    final rect = _imageDragStartRect;
    final note = _selectedImageNote;
    if (rect != null && note != null) {
      note.rect = rect;
    }
    _imageDragMode = null;
    _imageDragStartRect = null;
    _imageDragLast = null;
  }

  Sticker? _stickerAt(Offset imagePoint) {
    for (final s in widget.page.stickers.reversed) {
      if (s.rect.contains(imagePoint)) return s;
    }
    return null;
  }

  QuestionMarker? _questionAt(Offset imagePoint) {
    for (final q in widget.page.questionMarkers.reversed) {
      if (q.rect.contains(imagePoint)) return q;
    }
    return null;
  }

  TextNote? _textNoteAt(Offset imagePoint) {
    for (final t in widget.page.textNotes.reversed) {
      if (t.rect.contains(imagePoint)) return t;
    }
    return null;
  }

  ImageNote? _imageNoteAt(Offset imagePoint) {
    for (final i in widget.page.imageNotes.reversed) {
      if (i.rect.contains(imagePoint)) return i;
    }
    return null;
  }

  VocabularyEntry? _vocabularyAt(Offset imagePoint) {
    for (final entry in widget.vocabulary.reversed) {
      if (entry.pageId == widget.page.id &&
          entry.sourceRect?.contains(imagePoint) == true) {
        return entry;
      }
    }
    return null;
  }

  void _startTouchNavigation(PointerDownEvent event) {
    _navigationTouchPointers.add(event.pointer);
    if (_navigationTouchPointers.length == 1) {
      _navigationPointer = event.pointer;
      _navigationLast = event.localPosition;
      _navigationDelta = Offset.zero;
      _scrollVelocity = VelocityTracker.withKind(event.kind)
        ..addPosition(event.timeStamp, event.position);
    } else {
      // 2本指はInteractiveViewerのピンチズームへ完全に譲る。
      _navigationPointer = -1;
      _navigationLast = null;
      _navigationDelta = Offset.zero;
    }
  }

  void _updateTouchNavigation(PointerMoveEvent event) {
    if (_navigationPointer != event.pointer ||
        _navigationTouchPointers.length != 1) {
      return;
    }
    final previous = _navigationLast;
    _navigationLast = event.localPosition;
    if (previous == null) return;
    final delta = event.localPosition - previous;
    _scrollVelocity?.addPosition(event.timeStamp, event.position);
    final zoom = _transformationController.value.getMaxScaleOnAxis();
    final scroll = widget.onScrollBy;
    if (zoom > 1.01) {
      final rest = _panCanvasBy(delta);
      // ページの端まで動かしたら、残りで次のページへ続けてスクロールする。
      if (scroll != null && rest.abs() > 0.01) scroll(rest);
    } else if (scroll != null) {
      scroll(delta.dy);
    } else {
      _navigationDelta += delta;
    }
  }

  /// 普通のページの表示位置を整える。100%以下ならページを画面の中央に、
  /// 拡大中は画面がページの外にはみ出さない位置へ戻す。
  void _settlePageView() {
    final size = _canvasViewportSize;
    if (size.isEmpty) return;
    final current = _transformationController.value;
    final zoom = current.getMaxScaleOnAxis();
    final tx = current.storage[12];
    final ty = current.storage[13];
    final double nx;
    final double ny;
    if (zoom <= 1.0) {
      nx = size.width * (1 - zoom) / 2;
      ny = size.height * (1 - zoom) / 2;
    } else {
      nx = tx.clamp(size.width * (1 - zoom), 0.0).toDouble();
      ny = ty.clamp(size.height * (1 - zoom), 0.0).toDouble();
    }
    if ((nx - tx).abs() < 0.5 && (ny - ty).abs() < 0.5) return;
    _settleFrom = Matrix4.copy(current);
    _settleTo = Matrix4.copy(current)..setTranslationRaw(nx, ny, 0);
    _settleAnimation.forward(from: 0);
  }

  void _onSettleTick() {
    final from = _settleFrom;
    final to = _settleTo;
    if (from == null || to == null) return;
    final t = Curves.easeOutCubic.transform(_settleAnimation.value);
    final next = Matrix4.copy(from)
      ..setTranslationRaw(
        ui.lerpDouble(from.storage[12], to.storage[12], t)!,
        ui.lerpDouble(from.storage[13], to.storage[13], t)!,
        0,
      );
    _transformationController.value = next;
  }

  /// 拡大中のページを動かす。ページの端で止まって動かせなかった縦の量を返す。
  double _panCanvasBy(Offset delta) {
    final current = _transformationController.value;
    final zoom = current.getMaxScaleOnAxis();
    if (zoom <= 1.0) return delta.dy;
    final size = _zoomViewportSize;
    final minX = size.width * (1 - zoom);
    final minY = size.height * (1 - zoom);
    final tx = (current.storage[12] + delta.dx).clamp(minX, 0.0).toDouble();
    final ty = (current.storage[13] + delta.dy).clamp(minY, 0.0).toDouble();
    final next = Matrix4.copy(current)..setTranslationRaw(tx, ty, 0);
    _transformationController.value = next;
    return current.storage[13] + delta.dy - ty;
  }

  void _endTouchNavigation(PointerEvent event) {
    final wasNavigationPointer = _navigationPointer == event.pointer;
    final delta = _navigationDelta;
    _navigationTouchPointers.remove(event.pointer);
    _navigationPointer = -1;
    _navigationLast = null;
    _navigationDelta = Offset.zero;
    final tracker = _scrollVelocity;
    _scrollVelocity = null;
    if (wasNavigationPointer && widget.onScrollEnd != null) {
      final v = tracker?.getVelocity().pixelsPerSecond.dy ?? 0;
      widget.onScrollEnd!(
          _transformationController.value.getMaxScaleOnAxis() > 1.01 ? 0 : v);
      return;
    }
    if (!wasNavigationPointer ||
        _transformationController.value.getMaxScaleOnAxis() > 1.01) {
      return;
    }
    final along = widget.pageSwipeAxis == Axis.horizontal ? delta.dx : delta.dy;
    final across =
        widget.pageSwipeAxis == Axis.horizontal ? delta.dy : delta.dx;
    if (along.abs() >= 64 &&
        along.abs() > across.abs() * 1.25 &&
        _ctrl.writingFlag('gestureSwipePage', fallback: true)) {
      widget.onPageSwipe?.call(along < 0 ? 1 : -1);
    }
  }

  void _recordPencilPresence(
    PointerEvent event,
    DocumentController ctrl,
  ) {
    if (!_isPencil(event)) return;
    final activeTouchPointer =
        _activePointerKind == ui.PointerDeviceKind.touch ? _activePointer : -1;
    ctrl.recordPencilInput();
    if (activeTouchPointer < 0) return;

    // Pencil Proのhoverまたは初回接触より先に手が触れていても、
    // その指の描きかけを破棄してPencilを主入力へ即時昇格する。
    _rejectedPalmPointers.add(activeTouchPointer);
    setState(_cancelInProgressPointerEdit);
    _activePointer = -1;
    _activePointerKind = null;
    _pointerCount = 0;
  }

  void _onPointerDown(
      PointerDownEvent e, DocumentController ctrl, double scale) {
    if (_overlayPointers.contains(e.pointer)) return;
    _fingerGestureDown(e);
    _recordPencilPresence(e, ctrl);
    _tapCandidates[e.pointer] = (e.localPosition, e.timeStamp);

    if (_isPencil(e) && _nativeInkHandles(ctrl)) {
      // 線はネイティブ側が描く。確定通知との照合用に接触時刻だけ記録する。
      _nativeInkPointers.add(e.pointer);
      _nativeInkDowns.add(e.timeStamp);
      if (_nativeInkDowns.length > 8) _nativeInkDowns.removeAt(0);
      return;
    }

    if (e.kind == ui.PointerDeviceKind.touch &&
        widget.onVocabularyTap != null) {
      final vocabulary = _vocabularyAt(_toImagePoint(e.localPosition, scale));
      if (vocabulary != null) {
        _pointerCount++;
        _activePointer = e.pointer;
        _activePointerKind = e.kind;
        _downVocabulary = vocabulary;
        _downPosition = _toImagePoint(e.localPosition, scale);
        return;
      }
    }
    if (ctrl.shouldRejectPointer(e.kind)) {
      _rejectedPalmPointers.add(e.pointer);
      if (e.kind == ui.PointerDeviceKind.touch) {
        _startTouchNavigation(e);
      }
      return;
    }
    if (_isPencil(e) && !_stylusIsInContact(e)) {
      _pendingStylusPointers.add(e.pointer);
      return;
    }

    _beginPointerEdit(e, ctrl, scale);
  }

  void _beginPointerEdit(
      PointerEvent e, DocumentController ctrl, double scale) {
    _pointerCount++;
    if (_pointerCount > 1) {
      // 2本目の指が触れたらピンチ操作に譲る(描きかけ・囲みかけは破棄)
      setState(_cancelInProgressPointerEdit);
      return;
    }
    _activePointer = e.pointer;
    _activePointerKind = e.kind;
    final p = _toImagePoint(e.localPosition, scale);
    if (!_isPencil(e)) {
      final vocabulary = _vocabularyAt(p);
      if (vocabulary != null) {
        _downVocabulary = vocabulary;
        _downPosition = p;
        return;
      }
    }
    if (ctrl.tool == EditorTool.view) return;
    if (!_canEditWithTool(ctrl.tool)) {
      _showLayerBlockedMessage(ctrl.tool, ctrl);
      return;
    }
    switch (ctrl.tool) {
      case EditorTool.pen:
      case EditorTool.pencil:
      case EditorTool.fountainPen:
      case EditorTool.marker:
        _lastStrokeMoveTime = e.timeStamp;
        final style = ctrl.currentPenStyle;
        final displayScale = _displayScale(scale);
        // ネイティブ側と同じく、画面上0.75pt間隔・画面上の長さで安定化する。
        final spacing = 0.75 / displayScale;
        final stabilizer = InkStabilizer(
          spacing: spacing,
          sigma: style.stabilization * 12 / displayScale,
        );
        _inkStabilizer = stabilizer;
        final point = _clampToBoard(p);
        final pressure = _pressureOf(e);
        stabilizer.add(InkSample(point.dx, point.dy, pressure));
        _lastStillPoint = point;
        setState(() {
          _active = Stroke(
            id: newId(),
            color: ctrl.currentColor,
            width: ctrl.strokeWidth(widget.page),
            isMarker: ctrl.tool == EditorTool.marker,
            kind: strokeKindFor(style.kind),
            points: [point],
            pressures: [pressure],
            ink: style.strokeStyle(spacing),
          );
        });
      case EditorTool.eraser:
        ctrl.eraseAt(widget.page, p, _eraserRadius(ctrl));
      case EditorTool.lasso:
        final selRect = _selectionRect;
        if (selRect != null && selRect.inflate(20 / scale).contains(p)) {
          // 選択範囲の中からドラッグ開始→移動
          _draggingSelection = true;
          _dragLast = p;
          _dragOffset = Offset.zero;
        } else {
          setState(() {
            _selected.clear();
            _selectionRect = null;
            _lasso = [_clampToBoard(p)];
          });
        }
      case EditorTool.shape:
      case EditorTool.ruler:
        setState(() {
          _rubberStart = _clampToBoard(p);
          _rubberEnd = _clampToBoard(p);
        });
      case EditorTool.sticker:
        final hit = _stickerAt(p);
        if (hit != null) {
          setState(() {
            _selectedSticker = hit;
            _downSticker = hit;
            _downPosition = p;
            _stickerDragStartPoint = p;
            _stickerDragStartRect = hit.rect;
            _stickerMoved = false;
          });
        } else {
          // 暗記マーカー: なぞった形の付箋を作る。
          final point = _clampToBoard(p);
          final display = _displayScale(scale);
          _markerStabilizer =
              InkStabilizer(spacing: 1.5 / display, sigma: 4 / display)
                ..add(InkSample(point.dx, point.dy, 0.5));
          setState(() {
            _selectedSticker = null;
            _markerDraft = [point];
          });
        }
      case EditorTool.question:
        final hit = _questionAt(p);
        if (hit != null) {
          _downQuestion = hit;
          _downPosition = p;
        } else {
          setState(() {
            _rubberStart = _clampToBoard(p);
            _rubberEnd = _clampToBoard(p);
          });
        }
      case EditorTool.text:
        // 編集中のテキストボックス内をタップした場合は、カーソル移動などを
        // TextField自身に任せ、こちらでは何もしない(再編集開始による中断を防ぐ)。
        if (_editingTextNote != null && _editingTextNote!.rect.contains(p)) {
          break;
        }
        final hit = _textNoteAt(p);
        if (hit != null) {
          _downTextNote = hit;
          _downPosition = p;
        } else {
          setState(() {
            _rubberStart = _clampToBoard(p);
            _rubberEnd = _clampToBoard(p);
          });
        }
      case EditorTool.image:
        final selected = _selectedImageNote;
        if (selected != null && widget.page.imageNotes.contains(selected)) {
          final handle = _imageHandleAt(selected.rect, p, scale);
          if (handle != null) {
            _imageDragMode = handle;
            _imageDragStartRect = selected.rect;
            _imageDragLast = p;
            break;
          }
          if (selected.rect.contains(p)) {
            _imageDragMode = _ImageHandle.move;
            _imageDragStartRect = selected.rect;
            _imageDragLast = p;
            break;
          }
        }
        final hit = _imageNoteAt(p);
        if (hit != null) {
          setState(() => _selectedImageNote = hit);
          _imageDragMode = _ImageHandle.move;
          _imageDragStartRect = hit.rect;
          _imageDragLast = p;
        } else {
          setState(() {
            _selectedImageNote = null;
            _rubberStart = _clampToBoard(p);
            _rubberEnd = _clampToBoard(p);
          });
        }
      case EditorTool.laser:
        setState(() => _laserTrail = [p]);
      case EditorTool.textSelect:
        _textPointerDown(p, scale);
      case EditorTool.view:
        break;
    }
  }

  /// 画像メモのリサイズハンドル(四隅)への当たり判定。画像ピクセル座標系。
  _ImageHandle? _imageHandleAt(Rect rect, Offset p, double scale) {
    final hitR = 18 / scale;
    if ((rect.topLeft - p).distance <= hitR) return _ImageHandle.topLeft;
    if ((rect.topRight - p).distance <= hitR) return _ImageHandle.topRight;
    if ((rect.bottomLeft - p).distance <= hitR) return _ImageHandle.bottomLeft;
    if ((rect.bottomRight - p).distance <= hitR) {
      return _ImageHandle.bottomRight;
    }
    return null;
  }

  void _onPointerMove(
      PointerMoveEvent e, DocumentController ctrl, double scale) {
    if (_overlayPointers.contains(e.pointer)) return;
    _fingerGestureMove(e);
    final tapStart = _tapCandidates[e.pointer];
    if (tapStart != null && (e.localPosition - tapStart.$1).distance > 12) {
      _tapCandidates.remove(e.pointer);
    }
    if (_nativeInkPointers.contains(e.pointer)) return;
    if (_pendingStylusPointers.contains(e.pointer)) {
      if (!_stylusIsInContact(e)) return;
      _pendingStylusPointers.remove(e.pointer);
      _beginPointerEdit(e, ctrl, scale);
    }
    if (_rejectedPalmPointers.contains(e.pointer)) {
      _updateTouchNavigation(e);
      return;
    }
    if (e.pointer != _activePointer || _pointerCount > 1) return;
    final p = _toImagePoint(e.localPosition, scale);
    final downVocabulary = _downVocabulary;
    if (downVocabulary != null) {
      if ((p - _downPosition!).distance > 12 / scale) {
        _downVocabulary = null;
      }
      return;
    }
    switch (ctrl.tool) {
      case EditorTool.pen:
      case EditorTool.pencil:
      case EditorTool.fountainPen:
      case EditorTool.marker:
        final active = _active;
        final stabilizer = _inkStabilizer;
        if (active == null || stabilizer == null) return;
        final point = _clampToBoard(p);
        stabilizer.add(InkSample(point.dx, point.dy, _pressureOf(e)));
        final still = _lastStillPoint;
        if (still == null ||
            (point - still).distance > 2.5 / _displayScale(scale)) {
          // 描き終わりで止めたかどうかの判定(図形補正)に使う。
          _lastStillPoint = point;
          _lastStrokeMoveTime = e.timeStamp;
        }
        _replaceActiveCenterline(
            active, stabilizer.centerline(finished: false));
        // キャンバス全体をbuildせず、描画中の線だけを再描画する。
        _liveStrokeRepaint.value++;
      case EditorTool.eraser:
        ctrl.eraseAt(widget.page, p, _eraserRadius(ctrl));
      case EditorTool.lasso:
        if (_draggingSelection) {
          final last = _dragLast;
          if (last != null) {
            setState(() {
              _dragOffset += p - last;
              _dragLast = p;
            });
          }
        } else if (_lasso != null) {
          final imgP = _clampToBoard(p);
          if ((imgP - _lasso!.last).distance >= 2.0 / scale) {
            setState(() => _lasso!.add(imgP));
          }
        }
      case EditorTool.shape:
        if (_rubberStart != null) {
          setState(() => _rubberEnd = _clampToBoard(p));
        }
      case EditorTool.ruler:
        if (_rubberStart != null) {
          setState(() {
            _rubberEnd = _snapRulerPoint(
              _rubberStart!,
              _clampToBoard(p),
              ctrl.rulerAngleDegrees,
            );
          });
        }
      case EditorTool.sticker:
        final sticker = _downSticker;
        final startPoint = _stickerDragStartPoint;
        final startRect = _stickerDragStartRect;
        if (sticker != null && startPoint != null && startRect != null) {
          final delta = p - startPoint;
          if (_stickerMoved || delta.distance > 5 / scale) {
            setState(() {
              _stickerMoved = true;
              sticker.rect = _clampedMove(startRect.shift(delta));
            });
          }
        } else if (_markerStabilizer != null) {
          final point = _clampToBoard(p);
          final stabilizer = _markerStabilizer!
            ..add(InkSample(point.dx, point.dy, 0.5));
          setState(() => _markerDraft =
              inkSamplePoints(stabilizer.centerline(finished: false)));
        }
      case EditorTool.question:
        if (_downQuestion != null) {
          if ((p - _downPosition!).distance > 12 / scale) {
            _downQuestion = null;
          }
        } else if (_rubberStart != null) {
          setState(() => _rubberEnd = _clampToBoard(p));
        }
      case EditorTool.text:
        if (_downTextNote != null) {
          if ((p - _downPosition!).distance > 12 / scale) {
            _downTextNote = null;
          }
        } else if (_rubberStart != null) {
          setState(() => _rubberEnd = _clampToBoard(p));
        }
      case EditorTool.image:
        final mode = _imageDragMode;
        final note = _selectedImageNote;
        final startRect = _imageDragStartRect;
        final last = _imageDragLast;
        if (mode != null && note != null && startRect != null && last != null) {
          setState(() {
            if (mode == _ImageHandle.move) {
              note.rect = _clampedMove(note.rect.shift(p - last));
            } else {
              note.rect = _resizedRect(startRect, mode, p);
            }
            _imageDragLast = p;
          });
        } else if (_rubberStart != null) {
          setState(() => _rubberEnd = _clampToBoard(p));
        }
      case EditorTool.laser:
        final trail = _laserTrail;
        if (trail != null) setState(() => trail.add(p));
      case EditorTool.textSelect:
        _textPointerMove(p, scale);
      case EditorTool.view:
        break;
    }
  }

  /// 移動先の矩形をフリーボード範囲内に収める。
  Rect _clampedMove(Rect r) {
    final bounds = _boardBounds;
    final maxLeft = bounds.right - r.width;
    final maxTop = bounds.bottom - r.height;
    final left = r.left.clamp(
      maxLeft < bounds.left ? maxLeft : bounds.left,
      maxLeft < bounds.left ? bounds.left : maxLeft,
    );
    final top = r.top.clamp(
      maxTop < bounds.top ? maxTop : bounds.top,
      maxTop < bounds.top ? bounds.top : maxTop,
    );
    return Rect.fromLTWH(left, top, r.width, r.height);
  }

  Offset _snapRulerPoint(Offset start, Offset rawEnd, double degrees) {
    final radians = degrees * math.pi / 180;
    final direction = Offset(math.cos(radians), math.sin(radians));
    final delta = rawEnd - start;
    final projected = delta.dx * direction.dx + delta.dy * direction.dy;
    return _clampToBoard(start + direction * projected);
  }

  /// 対角のハンドルを固定点にして、縦横比を保ったままリサイズした矩形を返す。
  Rect _resizedRect(Rect start, _ImageHandle handle, Offset rawP) {
    late final Offset anchor;
    late final double signX;
    late final double signY;
    switch (handle) {
      case _ImageHandle.topLeft:
        anchor = start.bottomRight;
        signX = -1;
        signY = -1;
      case _ImageHandle.topRight:
        anchor = start.bottomLeft;
        signX = 1;
        signY = -1;
      case _ImageHandle.bottomLeft:
        anchor = start.topRight;
        signX = -1;
        signY = 1;
      case _ImageHandle.bottomRight:
        anchor = start.topLeft;
        signX = 1;
        signY = 1;
      case _ImageHandle.move:
        return start;
    }
    final p = _clampToBoard(rawP);
    final scaleX = (p.dx - anchor.dx).abs() / start.width;
    final scaleY = (p.dy - anchor.dy).abs() / start.height;
    final scale = (scaleX > scaleY ? scaleX : scaleY).clamp(0.15, 20.0);
    final corner = Offset(
      anchor.dx + signX * start.width * scale,
      anchor.dy + signY * start.height * scale,
    );
    return Rect.fromPoints(anchor, corner);
  }

  void _onPointerEnd(PointerEvent e, DocumentController ctrl, double scale) {
    if (_overlayPointers.remove(e.pointer)) {
      _tapCandidates.remove(e.pointer);
      return;
    }
    _fingerGestureEnd(e);
    final revealedSticker = _handleStickerTap(e, ctrl, scale);
    if (_nativeInkPointers.remove(e.pointer)) return;
    if (_pendingStylusPointers.remove(e.pointer)) return;
    if (_rejectedPalmPointers.remove(e.pointer)) {
      _endTouchNavigation(e);
      return;
    }
    if (_pointerCount > 0) _pointerCount--;
    if (e.pointer != _activePointer) return;
    _activePointer = -1;
    _activePointerKind = null;

    final active = _active;
    if (active != null && revealedSticker) {
      // 付箋をめくるための指タップは、点として書き込まない。
      _active = null;
      _inkStabilizer = null;
      _lastStillPoint = null;
    } else if (active != null) {
      // 離した瞬間のイベントは筆圧0なので点として加えず、確定だけ行う。
      final stabilizer = _inkStabilizer;
      if (stabilizer != null) {
        _replaceActiveCenterline(active, stabilizer.centerline(finished: true));
      }
      _active = null;
      _inkStabilizer = null;
      _lastStillPoint = null;
      final held = e.timeStamp - (_lastStrokeMoveTime ?? e.timeStamp) >=
          const Duration(milliseconds: 280);
      final corrected = ctrl.shapeCorrectionEnabled && held
          ? _shapeRecognizer.correct(
              active,
              minimumLength: widget.page.imageWidth * 0.045,
            )
          : null;
      _lastStrokeMoveTime = null;
      _commitStroke(ctrl, corrected ?? active);
      if (!active.isMarker) widget.onHandwritingChanged?.call();
    }

    if (_draggingSelection) {
      _draggingSelection = false;
      final delta = _dragOffset;
      _dragOffset = Offset.zero;
      _dragLast = null;
      final rect = _selectionRect;
      if (delta != Offset.zero && rect != null && _selected.isNotEmpty) {
        _selectionRect = rect.shift(delta);
        ctrl.translateStrokes(widget.page, _selected.toList(), delta);
      }
      setState(() {});
    }

    final lasso = _lasso;
    if (lasso != null) {
      _lasso = null;
      _selectStrokesIn(lasso);
    }

    if (_textDownPoint != null) _textPointerUp();

    final laser = _laserTrail;
    if (laser != null) {
      _laserTrail = null;
      _fadingLasers.add((laser, DateTime.now()));
      _laserTimer ??= Timer.periodic(const Duration(milliseconds: 33), (_) {
        final now = DateTime.now();
        _fadingLasers.removeWhere(
            (trail) => now.difference(trail.$2) > _laserHold + _laserFade);
        if (_fadingLasers.isEmpty) {
          _laserTimer?.cancel();
          _laserTimer = null;
        }
        if (mounted) setState(() {});
      });
      setState(() {});
    }

    final markerStabilizer = _markerStabilizer;
    if (markerStabilizer != null) {
      final points =
          inkSamplePoints(markerStabilizer.centerline(finished: true));
      _markerStabilizer = null;
      _markerDraft = null;
      var length = 0.0;
      for (var i = 1; i < points.length; i++) {
        length += (points[i] - points[i - 1]).distance;
      }
      // 画面上でほとんど動いていないタップでは付箋を作らない。
      if (length * _displayScale(scale) >= 6) {
        final sticker = ctrl.addMarkerSticker(
          widget.page,
          points,
          ctrl.markerStickerWidth(widget.page),
        );
        setState(() => _selectedSticker = sticker);
      } else {
        setState(() {});
      }
    }

    final downSticker = _downSticker;
    if (downSticker != null) {
      final oldRect = _stickerDragStartRect;
      final moved = _stickerMoved;
      _downSticker = null;
      _stickerDragStartRect = null;
      _stickerDragStartPoint = null;
      _stickerMoved = false;
      if (moved && oldRect != null) {
        ctrl.commitStickerRect(downSticker, oldRect);
      } else {
        widget.onStickerTap(downSticker);
      }
      setState(() {});
    }

    final downQuestion = _downQuestion;
    if (downQuestion != null) {
      _downQuestion = null;
      widget.onQuestionTap(downQuestion);
    }

    final downText = _downTextNote;
    if (downText != null) {
      _downTextNote = null;
      _startEditingTextNote(downText, isNew: false);
    }

    final downVocabulary = _downVocabulary;
    if (downVocabulary != null) {
      _downVocabulary = null;
      widget.onVocabularyTap?.call(downVocabulary);
    }

    if (_imageDragMode != null) {
      final note = _selectedImageNote;
      final startRect = _imageDragStartRect;
      _imageDragMode = null;
      _imageDragLast = null;
      _imageDragStartRect = null;
      if (note != null && startRect != null) {
        _ctrl.commitImageNoteRect(note, startRect);
      }
      setState(() {});
    }

    final rs = _rubberStart;
    final re = _rubberEnd;
    if (rs != null && re != null) {
      _rubberStart = null;
      _rubberEnd = null;
      var rect = Rect.fromPoints(rs, re);
      // 感度を上げ、小さい付箋も作れるようにする(以前は24px相当)。
      final minSize = 10 / scale;
      if (ctrl.tool == EditorTool.shape || ctrl.tool == EditorTool.ruler) {
        if ((re - rs).distance >= minSize) {
          ctrl.addStroke(
            widget.page,
            Stroke(
              id: newId(),
              color: ctrl.penColor,
              width: ctrl.strokeWidth(widget.page),
              isMarker: false,
              points: [rs, re],
              shape: ctrl.tool == EditorTool.ruler
                  ? StrokeShape.line
                  : ctrl.shapeTool,
            ),
          );
        } else {
          setState(() {});
        }
      } else if (ctrl.tool == EditorTool.text &&
          (rect.width < minSize || rect.height < minSize)) {
        // ただのタップの場合は、その場にデフォルトサイズのテキストボックスを置く。
        rect = _clampedMove(
          Rect.fromLTWH(
            rs.dx,
            rs.dy,
            widget.page.imageWidth * 0.22,
            widget.page.imageHeight * 0.06,
          ),
        );
      } else if (ctrl.tool == EditorTool.image &&
          (rect.width < minSize || rect.height < minSize)) {
        // ただのタップの場合は、その場にデフォルトサイズの画像枠を置く。
        rect = _clampedMove(
          Rect.fromLTWH(
            rs.dx,
            rs.dy,
            widget.page.imageWidth * 0.35,
            widget.page.imageHeight * 0.25,
          ),
        );
      }
      if (rect.width >= minSize && rect.height >= minSize) {
        if (ctrl.tool == EditorTool.sticker) {
          final sticker = ctrl.addSticker(widget.page, _clampedMove(rect));
          setState(() => _selectedSticker = sticker);
        } else if (ctrl.tool == EditorTool.text) {
          final note = ctrl.addTextNote(widget.page, rect);
          _startEditingTextNote(note, isNew: true);
        } else if (ctrl.tool == EditorTool.image) {
          widget.onImageRectPicked(rect);
        } else if (ctrl.tool == EditorTool.question) {
          final marker = ctrl.addQuestionMarker(widget.page, rect);
          widget.onQuestionTap(marker);
        }
      } else {
        setState(() {});
      }
    }
  }

  /// 投げ縄の多角形に1点でも入っているストロークを選択する。
  void _selectStrokesIn(List<Offset> polygon) {
    _selected.clear();
    _selectionRect = null;
    if (polygon.length >= 3) {
      for (final s in widget.page.strokes) {
        if (s.points.any((pt) => _inPolygon(pt, polygon))) {
          _selected.add(s);
        }
      }
    }
    if (_selected.isNotEmpty) {
      _selectionRect = _boundsOf(_selected);
    }
    if (mounted) setState(() {});
  }

  /// ray-castingによる点の多角形内包判定。
  bool _inPolygon(Offset p, List<Offset> poly) {
    var inside = false;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final a = poly[i];
      final b = poly[j];
      if ((a.dy > p.dy) != (b.dy > p.dy) &&
          p.dx < (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx) {
        inside = !inside;
      }
    }
    return inside;
  }

  Rect _boundsOf(Iterable<Stroke> strokes) {
    var minX = double.infinity, minY = double.infinity;
    var maxX = -double.infinity, maxY = -double.infinity;
    var maxWidth = 0.0;
    for (final s in strokes) {
      if (s.width > maxWidth) maxWidth = s.width;
      for (final p in s.points) {
        if (p.dx < minX) minX = p.dx;
        if (p.dy < minY) minY = p.dy;
        if (p.dx > maxX) maxX = p.dx;
        if (p.dy > maxY) maxY = p.dy;
      }
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY).inflate(maxWidth);
  }

  void _duplicateSelection() {
    final copies = _ctrl.duplicateStrokes(widget.page, _selected.toList());
    setState(() {
      _selected
        ..clear()
        ..addAll(copies);
      _selectionRect = copies.isEmpty ? null : _boundsOf(copies);
    });
  }

  void _deleteSelection() {
    _ctrl.deleteStrokes(widget.page, _selected.toList());
    setState(_clearSelection);
  }

  void _transformSelection({double scale = 1, double rotation = 0}) {
    _ctrl.transformStrokes(
      widget.page,
      _selected.toList(),
      scale: scale,
      rotationDegrees: rotation,
    );
    setState(() => _selectionRect = _boundsOf(_selected));
  }

  void _recolorSelection(int color) {
    _ctrl.recolorStrokes(widget.page, _selected.toList(), color);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<DocumentController>();
    _routeIsCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    _scheduleNativeInkConfig();
    if ((_selected.isNotEmpty || _lasso != null) &&
        (ctrl.tool != EditorTool.lasso || !_canEditWithTool(ctrl.tool))) {
      // ツールを切り替えたら選択は解除する(build中のローカル状態変更のみ)。
      _clearSelection();
    }
    if (_selectedImageNote != null &&
        (ctrl.tool != EditorTool.image ||
            !_canEditWithTool(EditorTool.image) ||
            !widget.page.imageNotes.contains(_selectedImageNote))) {
      // ツール切り替え、または削除済みの画像メモの選択は解除する。
      _selectedImageNote = null;
      _imageDragMode = null;
      _imageDragStartRect = null;
      _imageDragLast = null;
    }
    if (_selectedSticker != null &&
        (ctrl.tool != EditorTool.sticker ||
            !_canEditWithTool(EditorTool.sticker) ||
            !widget.page.stickers.contains(_selectedSticker))) {
      _selectedSticker = null;
      _cancelStickerDrag();
    }
    if (_editingTextNote != null &&
        (ctrl.tool != EditorTool.text || !_canEditWithTool(EditorTool.text))) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _commitEditingTextNote();
      });
    }
    if (ctrl.tool == EditorTool.textSelect) {
      _ensureTextLayout();
    } else if (_textAnchor != null || _textLayoutMessage != null) {
      _textAnchor = null;
      _textExtent = null;
      _textLayoutMessage = null;
    }
    final image = _image;
    if (image == null) {
      final error = _imageLoadError;
      if (error != null) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.broken_image_outlined, size: 40),
              const SizedBox(height: 8),
              const Text('ページ画像を読み込めませんでした'),
              const SizedBox(height: 8),
              FilledButton.tonal(
                onPressed: () {
                  setState(() => _imageLoadError = null);
                  _loadImage();
                },
                child: const Text('再読み込み'),
              ),
            ],
          ),
        );
      }
      return const Center(child: CircularProgressIndicator());
    }
    return LayoutBuilder(builder: (context, constraints) {
      final vw = constraints.maxWidth;
      final vh = constraints.maxHeight;
      final scale = _fitScale(vw, vh);
      final fw = _boardBounds.width * scale;
      final fh = _boardBounds.height * scale;
      final drawing = ctrl.tool != EditorTool.view;
      _canvasViewportSize = Size(vw, vh);
      _boardViewportOrigin = Offset((vw - fw) / 2, (vh - fh) / 2);
      final infinite = widget.page.infiniteBoard;
      final shared = widget.sharedZoom;
      if (infinite && shared == null) {
        _syncInfiniteBoardView(vw, vh, scale, fw, fh);
      }

      final content = SizedBox(
        width: vw,
        height: vh,
        child: Center(
          child: SizedBox(
            key: _canvasKey,
            width: fw,
            height: fh,
            child: MouseRegion(
                opaque: false,
                onExit: (_) => _hideHover(),
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerHover: (e) => _onPointerHover(e, ctrl),
                  onPointerDown: (e) {
                    _hideHover();
                    _onPointerDown(e, ctrl, scale);
                    _followEraser(e, ctrl);
                  },
                  onPointerMove: (e) {
                    _onPointerMove(e, ctrl, scale);
                    _followEraser(e, ctrl);
                  },
                  onPointerUp: (e) {
                    _onPointerEnd(e, ctrl, scale);
                    if (e.pointer == _eraserPointer) _stopFollowingEraser();
                  },
                  onPointerCancel: (e) {
                    _onPointerEnd(e, ctrl, scale);
                    if (e.pointer == _eraserPointer) _stopFollowingEraser();
                  },
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        child: _nightFilter(
                          ctrl,
                          RepaintBoundary(
                            child: CustomPaint(
                              painter: PagePainter(
                                image: image,
                                strokes: const [],
                                workspaceInsets: _boardInsets,
                                boardColor: Colors.white,
                                seamlessBoard: widget.page.infiniteBoard,
                                pageImageVisible: widget.page.layerSettings
                                    .isVisible(PageLayer.background),
                              ),
                              isComplex: true,
                            ),
                          ),
                        ),
                      ),
                      Positioned.fill(
                        child: _nightFilter(
                          ctrl,
                          RepaintBoundary(
                            child: CustomPaint(
                              painter: PagePainter(
                                image: image,
                                strokes: ctrl.redoMode ||
                                        !widget.page.layerSettings
                                            .isVisible(PageLayer.handwriting)
                                    ? const []
                                    : widget.page.strokes,
                                drawImage: false,
                                revision: ctrl.contentRevision,
                                lassoPoints: _lasso,
                                selected: _selected.isEmpty ? null : _selected,
                                selectionRect:
                                    _selectionRect?.shift(_dragOffset),
                                selectionOffset: _dragOffset,
                                workspaceInsets: _boardInsets,
                                multiplyHighlights: ctrl.multiplyHighlights,
                              ),
                              isComplex: true,
                            ),
                          ),
                        ),
                      ),
                      if (!ctrl.redoMode &&
                          widget.page.layerSettings.isVisible(PageLayer.images))
                        for (final i in widget.page.imageNotes)
                          _imageNoteOverlay(ctrl, i, scale),
                      if (!ctrl.redoMode &&
                          widget.page.layerSettings.isVisible(PageLayer.text))
                        for (final t in widget.page.textNotes)
                          _textNoteOverlay(ctrl, t, scale),
                      if (!ctrl.redoMode &&
                          widget.page.layerSettings
                              .isVisible(PageLayer.studyMarks))
                        for (final entry in widget.vocabulary)
                          if (entry.pageId == widget.page.id &&
                              entry.sourceRect != null)
                            _vocabularyOverlay(entry, scale),
                      if (widget.page.layerSettings
                              .isVisible(PageLayer.studyMarks) &&
                          ctrl.showWeakHeatmap)
                        for (final s in widget.page.stickers)
                          if (s.wrongCount > 0) _heatmapOverlay(s, scale),
                      if (widget.page.layerSettings
                          .isVisible(PageLayer.studyMarks)) ...[
                        for (final (i, s) in widget.page.stickers.indexed)
                          _stickerOverlay(ctrl, s, i, scale),
                        for (final q in widget.page.questionMarkers)
                          _questionOverlay(ctrl, q, scale),
                        for (final s in widget.page.stickers)
                          if (!s.isMarker && s.hints.isNotEmpty)
                            _stickerHintOverlay(s, scale),
                      ],
                      // 隠した付箋の上にヒントを書くときも線が見えるよう、付箋より上に描く。
                      if (_active != null &&
                          widget.page.layerSettings
                              .isVisible(PageLayer.handwriting))
                        Positioned.fill(
                          child: RepaintBoundary(
                            child: CustomPaint(
                              painter: PagePainter(
                                image: image,
                                strokes: const [],
                                drawImage: false,
                                activeStroke: _active,
                                workspaceInsets: _boardInsets,
                                repaint: _liveStrokeRepaint,
                                multiplyHighlights: ctrl.multiplyHighlights,
                              ),
                              willChange: true,
                            ),
                          ),
                        ),
                      if (_markerDraft != null)
                        _markerDraftOverlay(ctrl, scale),
                      _hoverTipOverlay(ctrl, scale),
                      if (_laserTrail != null || _fadingLasers.isNotEmpty)
                        _laserOverlay(ctrl, scale),
                      if (_rubberStart != null && _rubberEnd != null)
                        _rubberBand(ctrl, scale),
                      if (ctrl.tool == EditorTool.textSelect)
                        ..._textSelectionOverlays(scale, fw),
                      if (ctrl.searchQuery.trim().isNotEmpty)
                        ..._searchHighlights(ctrl.searchQuery, scale),
                      for (final s in ctrl.markerSuggestionsFor(widget.page))
                        _suggestionBox(s, scale),
                      for (final s in ctrl.markerSuggestionsFor(widget.page))
                        _suggestionControls(ctrl, s, scale),
                      if (ctrl.tool == EditorTool.lasso &&
                          _selectionRect != null &&
                          !_draggingSelection)
                        _selectionToolbar(scale),
                      if (ctrl.tool == EditorTool.image &&
                          _selectedImageNote != null &&
                          _imageDragMode == null)
                        _imageSelectionToolbar(
                            ctrl, _selectedImageNote!, scale),
                    ],
                  ),
                )),
          ),
        ),
      );
      if (shared != null) {
        // 見開き: 拡大縮小は外側(SharedZoomViewer)で2ページまとめて行う。
        return KeyedSubtree(key: _viewportKey, child: content);
      }
      return InteractiveViewer(
        key: _viewportKey,
        transformationController: _transformationController,
        panEnabled: !drawing,
        scaleEnabled: true,
        // キャンバス自由移動: ページの外まで動かし、小さく縮小もできる。
        // 無限フリーボードは、ボードが広がっても同じだけ拡大できるようにする。
        // 普通のページも100%未満まで縮小できる。縮小の余白ぶんだけ境界を広げ、
        // 指を離したら中央に寄せる(拡大中はページの外を見せない)。
        minScale: infinite ? 0.2 : (ctrl.freeCanvas ? 0.4 : _pageMinZoom),
        maxScale: infinite ? math.max(8.0, 8.0 * _pageFit / scale) : 8.0,
        boundaryMargin: infinite || ctrl.freeCanvas
            ? const EdgeInsets.all(double.infinity)
            : EdgeInsets.symmetric(
                horizontal: vw * (1 / _pageMinZoom - 1) / 2,
                vertical: vh * (1 / _pageMinZoom - 1) / 2,
              ),
        onInteractionStart: (_) => _settleAnimation.stop(),
        onInteractionEnd: (_) {
          if (!infinite && !ctrl.freeCanvas) _settlePageView();
        },
        child: content,
      );
    });
  }

  /// コンテンツのナイト表示: ダークモードのとき、ページと書き込みの明るさを
  /// 反転する(色相は保つので、赤ペンは赤のまま)。
  Widget _nightFilter(DocumentController ctrl, Widget child) {
    if (!ctrl.nightContent || Theme.of(context).brightness != Brightness.dark) {
      return child;
    }
    return ColorFiltered(colorFilter: _nightColorFilter, child: child);
  }

  /// invert(1) と hue-rotate(180deg) を合わせた行列。
  static const _nightColorFilter = ColorFilter.matrix([
    0.574, -1.430, -0.144, 0, 255, //
    -0.426, -0.430, -0.144, 0, 255, //
    -0.426, -1.430, 0.856, 0, 255, //
    0, 0, 0, 1, 0, //
  ]);

  double _fitScale(double vw, double vh) {
    final sx = vw / _boardBounds.width;
    final sy = vh / _boardBounds.height;
    return sx < sy ? sx : sy;
  }

  Widget _vocabularyOverlay(VocabularyEntry entry, double scale) {
    final rect = _toCanvasRect(entry.sourceRect!, scale);
    return Positioned.fromRect(
      key: ValueKey('vocabulary-highlight-${entry.id}'),
      rect: rect,
      child: IgnorePointer(
        child: Semantics(
          button: true,
          label: '${entry.word}の単語カードを開く',
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xFFFFD60A).withValues(alpha: 0.24),
              borderRadius: BorderRadius.circular(3),
              border: const Border(
                bottom: BorderSide(color: Color(0xFFFFB800), width: 2.5),
              ),
            ),
            child: Align(
              alignment: Alignment.topRight,
              child: FractionallySizedBox(
                heightFactor: 0.72,
                child: AspectRatio(
                  aspectRatio: 1,
                  child: DecoratedBox(
                    decoration: const BoxDecoration(
                      color: Color(0xFFEFAF00),
                      shape: BoxShape.circle,
                    ),
                    child: const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Padding(
                        padding: EdgeInsets.all(2),
                        child: Icon(Icons.menu_book_rounded,
                            size: 11, color: Colors.white),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _stickerOverlay(
      DocumentController ctrl, Sticker s, int index, double scale) {
    final hidden = ctrl.isStickerHidden(widget.page, s);
    if (s.isMarker) return _markerStickerOverlay(ctrl, s, scale, hidden);
    final r = _toCanvasRect(s.rect, scale);
    final stickerMode = ctrl.tool == EditorTool.sticker;
    final selected = stickerMode && identical(_selectedSticker, s);
    final color = Color(s.color);
    return Positioned.fromRect(
      key: ValueKey('editor-sticker-${s.id}'),
      rect: r,
      child: IgnorePointer(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          decoration: BoxDecoration(
            color: color.withValues(
                alpha: hidden
                    ? 1
                    : stickerMode
                        ? 0.72
                        : 0.28),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              color: selected
                  ? Theme.of(context).colorScheme.primary
                  : color.withValues(alpha: 0.95),
              width: selected
                  ? 3
                  : stickerMode
                      ? 2
                      : 1,
            ),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: Theme.of(context)
                          .colorScheme
                          .primary
                          .withValues(alpha: 0.26),
                      blurRadius: 8,
                      spreadRadius: 1,
                    ),
                  ]
                : null,
          ),
          child: Stack(
            children: [
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      stickerMode && s.label.isNotEmpty
                          ? s.label
                          : '${index + 1}',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xCC000000),
                      ),
                    ),
                  ),
                ),
              ),
              if (s.lastWrong)
                Positioned(
                  right: 3,
                  top: 3,
                  child: Container(
                    width: 9,
                    height: 9,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: Color(0xFFD93025),
                    ),
                  ),
                ),
              if (selected)
                const Positioned(
                  left: 3,
                  top: 3,
                  child: Icon(
                    Icons.open_with_rounded,
                    size: 13,
                    color: Color(0xAA000000),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 暗記マーカーでなぞった付箋。隠している間は不透明、めくると蛍光ペン風。
  Widget _markerStickerOverlay(
    DocumentController ctrl,
    Sticker s,
    double scale,
    bool hidden,
  ) {
    final selected =
        ctrl.tool == EditorTool.sticker && identical(_selectedSticker, s);
    return Positioned.fromRect(
      key: ValueKey('editor-sticker-${s.id}'),
      rect: _toCanvasRect(s.rect, scale),
      child: IgnorePointer(
        child: CustomPaint(
          painter: StickerMaskPainter(
            sticker: s,
            scale: scale,
            look: hidden ? StickerLook.hidden : StickerLook.revealed,
            imageSize: Size(widget.page.imageWidth, widget.page.imageHeight),
            glowColor: selected
                ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.45)
                : null,
          ),
        ),
      ),
    );
  }

  /// 四角形の付箋の上に書いたヒント。
  Widget _stickerHintOverlay(Sticker s, double scale) => Positioned.fromRect(
        rect: _toCanvasRect(s.rect, scale),
        child: IgnorePointer(
          child: CustomPaint(
            painter: StickerMaskPainter(
              sticker: s,
              scale: scale,
              look: StickerLook.hidden,
              imageSize: Size(widget.page.imageWidth, widget.page.imageHeight),
              paintMask: false,
            ),
          ),
        ),
      );

  /// なぞっている途中の暗記マーカー。
  Widget _markerDraftOverlay(DocumentController ctrl, double scale) =>
      Positioned.fill(
        child: IgnorePointer(
          child: CustomPaint(
            painter: _MarkerDraftPainter(
              points: [for (final p in _markerDraft!) _toCanvasPoint(p, scale)],
              width: ctrl.markerStickerWidth(widget.page) * scale,
              color: Color(ctrl.markerStickerColor),
            ),
          ),
        ),
      );

  Widget _laserOverlay(DocumentController ctrl, double scale) {
    final now = DateTime.now();
    final trails = <(List<Offset>, double)>[
      for (final (points, endedAt) in _fadingLasers)
        (
          [for (final p in points) _toCanvasPoint(p, scale)],
          (1 -
                  (now.difference(endedAt) - _laserHold).inMilliseconds /
                      _laserFade.inMilliseconds)
              .clamp(0.0, 1.0)
              .toDouble(),
        ),
      if (_laserTrail != null)
        ([for (final p in _laserTrail!) _toCanvasPoint(p, scale)], 1.0),
    ];
    return Positioned.fill(
      child: IgnorePointer(
        child: CustomPaint(
          painter: _LaserPainter(
            trails: trails,
            color: Color(ctrl.laserColor),
            width: ctrl.laserWidth(widget.page) * scale,
          ),
        ),
      ),
    );
  }

  Widget _heatmapOverlay(Sticker sticker, double scale) {
    final attempts = sticker.correctCount + sticker.wrongCount;
    final wrongRate = attempts == 0 ? 0.0 : sticker.wrongCount / attempts;
    final strength = (0.18 + wrongRate * 0.42).clamp(0.18, 0.60);
    final inflate = widget.page.imageWidth * 0.025 * scale;
    final r = _toCanvasRect(sticker.rect, scale).inflate(inflate);
    return Positioned.fromRect(
      rect: r,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.red.withValues(alpha: strength * 0.35),
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: Colors.red.withValues(alpha: strength),
                blurRadius: 24,
                spreadRadius: 6,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _questionOverlay(
      DocumentController ctrl, QuestionMarker marker, double scale) {
    final r = _toCanvasRect(marker.rect, scale);
    final active = ctrl.tool == EditorTool.question;
    final color = marker.resolved ? Colors.green : Colors.orange;
    return Positioned.fromRect(
      rect: r,
      child: IgnorePointer(
        child: Container(
          decoration: BoxDecoration(
            color: color.withValues(alpha: active ? 0.18 : 0.08),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: color, width: active ? 2.5 : 1.5),
          ),
          alignment: Alignment.topRight,
          child: Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: Icon(
              marker.resolved ? Icons.check : Icons.question_mark,
              size: 16,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }

  Widget _textNoteOverlay(DocumentController ctrl, TextNote t, double scale) {
    final r = _toCanvasRect(t.rect, scale);
    if (t == _editingTextNote) {
      return _editingTextOverlay(t, r, scale);
    }
    final textMode = ctrl.tool == EditorTool.text;
    return Positioned.fromRect(
      rect: r,
      child: IgnorePointer(
        child: Container(
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(4),
            border: textMode
                ? Border.all(
                    color: Theme.of(context)
                        .colorScheme
                        .primary
                        .withValues(alpha: 0.6),
                    width: 1.2,
                  )
                : null,
          ),
          child: Text(
            t.text,
            style: TextStyle(
              fontSize: t.fontSize * scale,
              color: Color(t.color),
              height: 1.25,
            ),
          ),
        ),
      ),
    );
  }

  Widget _editingTextOverlay(TextNote t, Rect r, double scale) {
    final color = Theme.of(context).colorScheme.primary;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fromRect(
          rect: r,
          child: Container(
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: color, width: 1.5),
              color:
                  Theme.of(context).colorScheme.surface.withValues(alpha: 0.92),
            ),
            child: TextField(
              controller: _textEditController,
              focusNode: _textFocusNode,
              autofocus: true,
              maxLines: null,
              minLines: 1,
              style: TextStyle(
                fontSize: t.fontSize * scale,
                color: Color(t.color),
                height: 1.25,
              ),
              cursorColor: Color(t.color),
              decoration: const InputDecoration(
                border: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ),
        ),
        _floatingBarAt(r, _textEditToolbar(t)),
      ],
    );
  }

  Widget _textEditToolbar(TextNote t) {
    return Material(
      elevation: 4,
      borderRadius: BorderRadius.circular(20),
      color: Theme.of(context).colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final c in penColors)
              GestureDetector(
                onTap: () => _setEditingColor(t, c),
                child: Container(
                  width: 20,
                  height: 20,
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Color(c),
                    border: Border.all(
                      color: t.color == c
                          ? Theme.of(context).colorScheme.onSurface
                          : Colors.black26,
                      width: t.color == c ? 2 : 1,
                    ),
                  ),
                ),
              ),
            const SizedBox(width: 4),
            IconButton(
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              tooltip: '削除',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => _deleteEditingTextNote(t),
            ),
          ],
        ),
      ),
    );
  }

  Widget _imageNoteOverlay(
      DocumentController ctrl, ImageNote note, double scale) {
    final r = _toCanvasRect(note.rect, scale);
    final imageMode = ctrl.tool == EditorTool.image;
    final selected = imageMode && note == _selectedImageNote;
    final color = Theme.of(context).colorScheme.primary;
    return Positioned.fromRect(
      rect: r,
      child: IgnorePointer(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                border: imageMode
                    ? Border.all(
                        color: color.withValues(alpha: selected ? 0.9 : 0.6),
                        width: selected ? 1.6 : 1.2,
                      )
                    : null,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: ImageNoteThumb(imageKey: note.imageKey),
              ),
            ),
            if (selected) ..._imageHandleWidgets(color),
          ],
        ),
      ),
    );
  }

  /// 選択中の画像メモの四隅に出すリサイズハンドル(Appleメモ風の丸ハンドル)。
  List<Widget> _imageHandleWidgets(Color color) {
    const size = 14.0;
    Widget dot(Alignment align) => Positioned(
          left: align.x < 0 ? -size / 2 : null,
          right: align.x > 0 ? -size / 2 : null,
          top: align.y < 0 ? -size / 2 : null,
          bottom: align.y > 0 ? -size / 2 : null,
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Theme.of(context).colorScheme.surface,
              border: Border.all(color: color, width: 2),
            ),
          ),
        );
    return [
      dot(Alignment.topLeft),
      dot(Alignment.topRight),
      dot(Alignment.bottomLeft),
      dot(Alignment.bottomRight),
    ];
  }

  /// 選択中の画像メモの上に出す、大きく表示/削除のフローティングツールバー。
  Widget _imageSelectionToolbar(
      DocumentController ctrl, ImageNote note, double scale) {
    final r = _toCanvasRect(note.rect, scale);
    return _floatingBarAt(
      r,
      Material(
        elevation: 4,
        borderRadius: BorderRadius.circular(20),
        color: Theme.of(context).colorScheme.surface,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                tooltip: '画像メニュー',
                icon: const Icon(Icons.more_horiz),
                onPressed: () => widget.onImageNoteTap(note),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                tooltip: 'トリミング',
                icon: const Icon(Icons.crop),
                onPressed: () => widget.onImageNoteCrop(note),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                tooltip: 'コピー',
                icon: const Icon(Icons.content_copy),
                onPressed: () {
                  ctrl.copyImageNote(note);
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('画像をコピーしました'),
                      duration: Duration(seconds: 1),
                    ),
                  );
                },
              ),
              if (ctrl.hasCopiedImageNote)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  tooltip: '貼り付け',
                  icon: const Icon(Icons.content_paste),
                  onPressed: () {
                    final pasted = ctrl.pasteImageNote(widget.page);
                    if (pasted != null) {
                      setState(() => _selectedImageNote = pasted);
                    }
                  },
                ),
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                tooltip: '削除',
                icon: Icon(Icons.delete_outline, color: Colors.red.shade700),
                onPressed: () {
                  ctrl.deleteImageNote(widget.page, note);
                  setState(() => _selectedImageNote = null);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---- 文字選択 ----

  OcrSelection? get _textSelection {
    final a = _textAnchor;
    final b = _textExtent;
    return a == null || b == null ? null : OcrSelection(a, b);
  }

  /// 文字選択ツールの間、ページの文字の配置を読み取っておく(build中に呼ぶ)。
  void _ensureTextLayout() {
    if (_textLayoutLoading || _textLayoutMessage != null) return;
    final service = PageTextLayoutService.instance;
    final cached = service.cached(widget.page);
    if (cached != null) {
      if (!identical(cached, _textLayout)) {
        _textLayout = cached;
        _textAnchor = null;
        _textExtent = null;
      }
      return;
    }
    final image = _image;
    if (image == null) return;
    if (!PageTextLayoutService.isAvailablePlatform) {
      _textLayoutMessage = '文字の選択はiPad・iPhoneで使えます';
      return;
    }
    _textLayoutLoading = true;
    final copy = image.clone();
    final page = widget.page;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        final layout = await service.layoutFor(page, copy);
        if (!mounted) return;
        setState(() {
          _textLayout = layout;
          _textAnchor = null;
          _textExtent = null;
          if (layout == null || layout.isEmpty) {
            _textLayoutMessage = 'このページでは文字が見つかりませんでした';
          }
        });
      } catch (error) {
        debugPrint('Text layout failed: $error');
        if (mounted) {
          setState(() => _textLayoutMessage = '文字を読み取れませんでした');
        }
      } finally {
        copy.dispose();
        _textLayoutLoading = false;
      }
    });
  }

  void _textPointerDown(Offset p, double scale) {
    final layout = _textLayout;
    if (layout == null) return;
    final display = _displayScale(scale);
    _textDownPoint = p;
    _textDragging = false;
    _textHandleDrag = 0;
    final selection = _textSelection;
    if (selection != null) {
      final rects = layout.rectsFor(selection);
      if (rects.isNotEmpty) {
        final reach = 26 / display;
        final toStart = (rects.first.centerLeft - p).distance;
        final toEnd = (rects.last.centerRight - p).distance;
        if (toStart <= reach || toEnd <= reach) {
          _textHandleDrag = toStart < toEnd ? 1 : 2;
          return;
        }
      }
    }
    final caret = layout.hit(p, slop: 6 / display);
    setState(() {
      _textAnchor = caret;
      _textExtent = caret;
    });
  }

  void _textPointerMove(Offset p, double scale) {
    final layout = _textLayout;
    final down = _textDownPoint;
    if (layout == null || down == null) return;
    if (!_textDragging) {
      if ((p - down).distance * _displayScale(scale) < 6) return;
      _textDragging = true;
      final selection = _textSelection;
      if (_textHandleDrag == 1 && selection != null) {
        _textAnchor = selection.end;
      } else if (_textHandleDrag == 2 && selection != null) {
        _textAnchor = selection.start;
      } else {
        // 文字のない余白からなぞり始めた場合は、最寄りの文字から選ぶ。
        _textAnchor ??= layout.nearest(down);
      }
    }
    final caret = layout.nearest(p);
    if (caret != _textExtent) setState(() => _textExtent = caret);
  }

  void _textPointerUp() {
    final layout = _textLayout;
    final dragged = _textDragging;
    final handle = _textHandleDrag;
    final previous = _textSelection;
    _textDownPoint = null;
    _textDragging = false;
    _textHandleDrag = 0;
    if (layout == null || dragged || handle != 0) {
      setState(() {});
      return;
    }
    final caret = _textAnchor;
    if (caret == null) {
      setState(() => _textExtent = null);
      return;
    }
    // タップ: 語を選ぶ。同じ語をもう一度タップしたら行全体。
    var next = layout.wordAt(caret);
    if (previous != null &&
        previous.start == next.start &&
        previous.end == next.end) {
      next = OcrSelection(
        OcrCaret(caret.line, 0),
        OcrCaret(caret.line, layout.lines[caret.line].chars.length - 1),
      );
    }
    setState(() {
      _textAnchor = next.start;
      _textExtent = next.end;
    });
  }

  void _clearTextSelection() => setState(() {
        _textAnchor = null;
        _textExtent = null;
      });

  Future<void> _copyTextSelection() async {
    final layout = _textLayout;
    final selection = _textSelection;
    if (layout == null || selection == null) return;
    await Clipboard.setData(ClipboardData(text: layout.textFor(selection)));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('コピーしました'),
        duration: Duration(milliseconds: 1200),
      ),
    );
  }

  void _markTextSelection() {
    final layout = _textLayout;
    final selection = _textSelection;
    if (layout == null || selection == null) return;
    final rects = layout.rectsFor(selection);
    for (final rect in rects) {
      _ctrl.addMarkerStickerForRect(
          widget.page, rect.inflate(rect.height * 0.1));
    }
    _clearTextSelection();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('${rects.length}か所を暗記マーカーで隠しました'),
        duration: const Duration(milliseconds: 1400),
      ),
    );
  }

  Future<void> _translateTextSelection() async {
    final layout = _textLayout;
    final selection = _textSelection;
    if (layout == null || selection == null) return;
    final text = layout.textFor(selection);
    await TranslationSheet.show(
      context,
      title: '翻訳',
      initialTarget: TranslationSheet.targetFor(text),
      translate: (to) => ClaudeService().translateText(text, to: to),
    );
  }

  List<Widget> _textSelectionOverlays(double scale, double canvasWidth) {
    final layout = _textLayout;
    final selection = _textSelection;
    final message = _textLayoutLoading ? '文字を読み取っています…' : _textLayoutMessage;
    final status = Rect.fromLTWH(canvasWidth / 2 - 1, 0, 2, 0);
    if (layout == null) {
      return [
        if (message != null)
          _floatingBarAt(status, _GlassPill(child: Text(message))),
      ];
    }
    final selectionRects = selection == null
        ? const <Rect>[]
        : [for (final r in layout.rectsFor(selection)) _toCanvasRect(r, scale)];
    return [
      Positioned.fill(
        child: IgnorePointer(
          child: ValueListenableBuilder<Matrix4>(
            valueListenable: _transformationController,
            builder: (context, m, _) => CustomPaint(
              painter: _TextSelectionPainter(
                lines: [
                  for (final l in layout.lines) _toCanvasRect(l.bounds, scale),
                ],
                selection: selectionRects,
                color: Theme.of(context).colorScheme.primary,
                zoom: m.getMaxScaleOnAxis(),
                showHandles: !_textDragging || _textHandleDrag != 0,
              ),
            ),
          ),
        ),
      ),
      if (selectionRects.isNotEmpty && !_textDragging)
        _floatingBarAt(
          selectionRects.reduce((a, b) => a.expandToInclude(b)),
          _GlassPill(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _pillButton('コピー', _copyTextSelection),
                _pillButton(
                    'すべて選択',
                    () => setState(() {
                          _textAnchor = layout.all.start;
                          _textExtent = layout.all.end;
                        })),
                _pillButton('暗記マーカー', _markTextSelection),
                _pillButton('翻訳', _translateTextSelection),
              ],
            ),
          ),
        ),
    ];
  }

  Widget _pillButton(String label, VoidCallback onTap) => _overlayTap(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Text(
            label,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
          ),
        ),
      );

  /// キャンバス上のボタン。触れたポインタは描画・選択の操作に使わない。
  Widget _overlayTap({required VoidCallback onTap, required Widget child}) =>
      Listener(
        onPointerDown: (e) => _overlayPointers.add(e.pointer),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: child,
        ),
      );

  /// ノート内検索で一致した文字を、蛍光ペンのように光らせる。
  List<Widget> _searchHighlights(String query, double scale) {
    final layout = PageTextLayoutService.instance.cached(widget.page);
    if (layout == null) return const [];
    return [
      for (final rect in layout.findAll(query))
        Positioned.fromRect(
          rect: _toCanvasRect(rect.inflate(rect.height * 0.12), scale),
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xFFFFD60A).withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        ),
    ];
  }

  // ---- AIの暗記マーカー候補 ----

  Widget _suggestionBox(MarkerSuggestion s, double scale) {
    final r = _toCanvasRect(s.rect, scale);
    return Positioned.fromRect(
      key: ValueKey('suggestion-box-${s.id}'),
      rect: r,
      child: IgnorePointer(
        child: CustomPaint(
          painter: _SuggestionBoxPainter(priority: s.priority),
        ),
      ),
    );
  }

  Widget _suggestionControls(
    DocumentController ctrl,
    MarkerSuggestion s,
    double scale,
  ) {
    final r = _toCanvasRect(s.rect, scale);
    final color = _SuggestionBoxPainter.colorFor(s.priority);
    Widget roundButton(IconData icon, Color background, VoidCallback onTap,
            String label) =>
        Semantics(
          button: true,
          label: label,
          child: _overlayTap(
            onTap: onTap,
            child: Container(
              width: 30,
              height: 30,
              margin: const EdgeInsets.only(right: 4),
              decoration: BoxDecoration(
                color: background,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 1.5),
              ),
              child: Icon(icon, size: 17, color: Colors.white),
            ),
          ),
        );
    return Positioned(
      key: ValueKey('suggestion-controls-${s.id}'),
      left: r.left,
      top: r.top,
      child: FractionalTranslation(
        translation: const Offset(0, -1),
        child: ValueListenableBuilder<Matrix4>(
          valueListenable: _transformationController,
          builder: (context, m, child) => Transform.scale(
            scale: 1 / m.getMaxScaleOnAxis(),
            alignment: Alignment.bottomLeft,
            child: child,
          ),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                roundButton(Icons.check_rounded, const Color(0xFF34C759),
                    () => ctrl.acceptMarkerSuggestion(widget.page, s), '採用'),
                roundButton(Icons.close_rounded, const Color(0xFF8E8E93),
                    () => ctrl.rejectMarkerSuggestion(widget.page, s), '不採用'),
                if (s.reason.isNotEmpty)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      s.reason,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 定規で引いている線の長さ。ページの幅をA4(210mm)とみなして測る。
  Widget _rulerLabel(DocumentController ctrl) {
    final pixels = (_rubberEnd! - _rubberStart!).distance;
    final mm = pixels / widget.page.imageWidth * 210;
    final degrees = (math.atan2(-(_rubberEnd!.dy - _rubberStart!.dy),
                _rubberEnd!.dx - _rubberStart!.dx) *
            180 /
            math.pi)
        .round();
    final length = ctrl.rulerInches
        ? '${(mm / 25.4).toStringAsFixed(2)} in'
        : mm >= 100
            ? '${(mm / 10).toStringAsFixed(1)} cm'
            : '${mm.toStringAsFixed(0)} mm';
    return ValueListenableBuilder<Matrix4>(
      valueListenable: _transformationController,
      builder: (context, m, child) => Transform.scale(
        scale: 1 / m.getMaxScaleOnAxis(),
        alignment: Alignment.topLeft,
        child: child,
      ),
      child: _GlassPill(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        child: Text('$length  $degrees°',
            style: const TextStyle(
                fontSize: 13, fontFeatures: [FontFeature.tabularFigures()])),
      ),
    );
  }

  /// キャンバス座標の[anchor]の上(入らなければ下)に、ピンチズームの
  /// 倍率にかかわらず常に同じ画面サイズで浮かぶツールバーを配置する。
  /// ズーム中もValueListenableBuilder経由で追従する。
  Widget _floatingBarAt(Rect anchor, Widget bar) {
    return Positioned.fill(
      child: ValueListenableBuilder<Matrix4>(
        valueListenable: _transformationController,
        builder: (context, m, _) {
          final z = m.getMaxScaleOnAxis();
          final sharedBounds = _sharedVisibleBounds();
          final inverse = Matrix4.inverted(m);
          final visibleTopLeft = MatrixUtils.transformPoint(
                inverse,
                Offset.zero,
              ) -
              _boardViewportOrigin;
          final visibleBottomRight = MatrixUtils.transformPoint(
                inverse,
                Offset(
                  _canvasViewportSize.width,
                  _canvasViewportSize.height,
                ),
              ) -
              _boardViewportOrigin;
          final visibleBounds = sharedBounds ??
              Rect.fromPoints(
                visibleTopLeft,
                visibleBottomRight,
              );
          return CustomSingleChildLayout(
            delegate: _FloatingBarLayoutDelegate(
              anchor: anchor,
              visibleBounds: visibleBounds,
              zoom: z,
            ),
            child: Transform.scale(
              scale: 1 / z,
              alignment: Alignment.topLeft,
              child: bar,
            ),
          );
        },
      ),
    );
  }

  /// 見開きで、このページのうち画面に見えている範囲(ページの座標)。
  Rect? _sharedVisibleBounds() {
    final outer = widget.sharedZoom?.viewportGlobalRect;
    final canvas = _canvasKey.currentContext?.findRenderObject();
    if (outer == null || canvas is! RenderBox || !canvas.attached) return null;
    return Rect.fromPoints(
      canvas.globalToLocal(outer.topLeft),
      canvas.globalToLocal(outer.bottomRight),
    );
  }

  /// 選択範囲の上に出す複製/削除のフローティングツールバー。
  Widget _selectionToolbar(double scale) {
    final r = _selectionRect!;
    final screen = _toCanvasRect(r, scale);
    // 影(elevation)付きの部品はiPadの描画エンジンで不具合の原因になり得るため、
    // 細い境界線だけで浮かせる。
    return _floatingBarAt(
      screen,
      Material(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: Theme.of(context).colorScheme.outline),
        ),
        color: Theme.of(context).colorScheme.surface,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.82,
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  tooltip: '縮小',
                  icon: const Icon(Icons.zoom_out),
                  onPressed: () => _transformSelection(scale: 0.85),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  tooltip: '拡大',
                  icon: const Icon(Icons.zoom_in),
                  onPressed: () => _transformSelection(scale: 1.18),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  tooltip: '15°回転',
                  icon: const Icon(Icons.rotate_right),
                  onPressed: () => _transformSelection(rotation: 15),
                ),
                for (final color in penColors)
                  GestureDetector(
                    onTap: () => _recolorSelection(color),
                    child: Container(
                      width: 18,
                      height: 18,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      decoration: BoxDecoration(
                        color: Color(color),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.black26),
                      ),
                    ),
                  ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  tooltip: '複製',
                  icon: const Icon(Icons.copy_outlined),
                  onPressed: _duplicateSelection,
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  tooltip: '削除',
                  icon: Icon(Icons.delete_outline, color: Colors.red.shade700),
                  onPressed: _deleteSelection,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _rubberBand(DocumentController ctrl, double scale) {
    if (ctrl.tool == EditorTool.shape || ctrl.tool == EditorTool.ruler) {
      final start = _toCanvasPoint(_rubberStart!, scale);
      final end = _toCanvasPoint(_rubberEnd!, scale);
      return Positioned.fill(
        child: IgnorePointer(
          child: Stack(
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _RubberShapePainter(
                    start: start,
                    end: end,
                    shape: ctrl.tool == EditorTool.ruler
                        ? StrokeShape.line
                        : ctrl.shapeTool,
                    color: Color(ctrl.penColor),
                  ),
                ),
              ),
              if (ctrl.tool == EditorTool.ruler)
                Positioned(
                  left: end.dx + 10,
                  top: end.dy - 30,
                  child: _rulerLabel(ctrl),
                ),
            ],
          ),
        ),
      );
    }
    final rect = Rect.fromPoints(
      _toCanvasPoint(_rubberStart!, scale),
      _toCanvasPoint(_rubberEnd!, scale),
    );
    final color = Theme.of(context).colorScheme.primary;
    return Positioned.fromRect(
      rect: rect,
      child: IgnorePointer(
        child: Container(
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.18),
            border: Border.all(color: color, width: 2),
            borderRadius: BorderRadius.circular(4),
          ),
        ),
      ),
    );
  }
}

/// 選択バーを現在画面に見えているキャンバス範囲内へ収める。
///
/// [Transform.scale] はレイアウト上の子サイズを変えないため、実際に
/// キャンバス座標で占める幅・高さはズーム倍率で割って判定する。
class _FloatingBarLayoutDelegate extends SingleChildLayoutDelegate {
  const _FloatingBarLayoutDelegate({
    required this.anchor,
    required this.visibleBounds,
    required this.zoom,
  });

  final Rect anchor;
  final Rect visibleBounds;
  final double zoom;

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final safeZoom = zoom <= 0 ? 1.0 : zoom;
    final padding = 8 / safeZoom;
    final gap = 6 / safeZoom;
    final visualWidth = childSize.width / safeZoom;
    final visualHeight = childSize.height / safeZoom;
    final canvasBounds = Offset.zero & size;
    final visible = visibleBounds.intersect(canvasBounds);
    final bounds = visible.isEmpty ? canvasBounds : visible;

    final minLeft = bounds.left + padding;
    final maxLeft = bounds.right - visualWidth - padding;
    final left = _clampOrCenter(anchor.left, minLeft, maxLeft);

    final minTop = bounds.top + padding;
    final maxTop = bounds.bottom - visualHeight - padding;
    final above = anchor.top - visualHeight - gap;
    final below = anchor.bottom + gap;
    final preferredTop = above >= minTop ? above : below;
    final top = _clampOrCenter(preferredTop, minTop, maxTop);
    return Offset(left, top);
  }

  double _clampOrCenter(double value, double min, double max) {
    if (max >= min) return value.clamp(min, max).toDouble();
    return (min + max) / 2;
  }

  @override
  bool shouldRelayout(_FloatingBarLayoutDelegate oldDelegate) =>
      anchor != oldDelegate.anchor ||
      visibleBounds != oldDelegate.visibleBounds ||
      zoom != oldDelegate.zoom;
}

class _RubberShapePainter extends CustomPainter {
  const _RubberShapePainter({
    required this.start,
    required this.end,
    required this.shape,
    required this.color,
  });

  final Offset start;
  final Offset end;
  final StrokeShape shape;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromPoints(start, end);
    final paint = Paint()
      ..color = color.withValues(alpha: 0.85)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    switch (shape) {
      case StrokeShape.line:
        canvas.drawLine(start, end, paint);
      case StrokeShape.rectangle:
        canvas.drawRect(rect, paint);
      case StrokeShape.ellipse:
        canvas.drawOval(rect, paint);
      case StrokeShape.arrow:
        _arrow(canvas, start, end, paint);
      case StrokeShape.triangle:
        canvas.drawPath(
          Path()
            ..moveTo(rect.left, rect.bottom)
            ..lineTo(rect.right, rect.bottom)
            ..lineTo(rect.left, rect.top)
            ..close(),
          paint,
        );
      case StrokeShape.axes:
        _arrow(canvas, Offset(rect.left, rect.center.dy),
            Offset(rect.right, rect.center.dy), paint);
        _arrow(canvas, Offset(rect.center.dx, rect.bottom),
            Offset(rect.center.dx, rect.top), paint);
    }
  }

  void _arrow(Canvas canvas, Offset from, Offset to, Paint paint) {
    canvas.drawLine(from, to, paint);
    final delta = to - from;
    if (delta.distance < 1) return;
    final direction = delta / delta.distance;
    final normal = Offset(-direction.dy, direction.dx);
    final head = (delta.distance * 0.14).clamp(8.0, 28.0).toDouble();
    canvas.drawLine(to, to - direction * head + normal * head * 0.45, paint);
    canvas.drawLine(to, to - direction * head - normal * head * 0.45, paint);
  }

  @override
  bool shouldRepaint(_RubberShapePainter oldDelegate) =>
      start != oldDelegate.start ||
      end != oldDelegate.end ||
      shape != oldDelegate.shape ||
      color != oldDelegate.color;
}

class _MarkerDraftPainter extends CustomPainter {
  _MarkerDraftPainter({
    required this.points,
    required this.width,
    required this.color,
  });

  final List<Offset> points;
  final double width;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final p in points.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    if (points.length == 1) path.lineTo(points.first.dx, points.first.dy);
    canvas.drawPath(
      path,
      Paint()
        ..color = color.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = width
        ..blendMode = BlendMode.multiply,
    );
  }

  @override
  bool shouldRepaint(_MarkerDraftPainter old) =>
      old.points != points || old.width != width || old.color != color;
}

/// レーザーペンの光る軌跡。
class _LaserPainter extends CustomPainter {
  _LaserPainter({
    required this.trails,
    required this.color,
    required this.width,
  });

  final List<(List<Offset>, double)> trails;
  final Color color;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (points, opacity) in trails) {
      if (points.isEmpty || opacity <= 0) continue;
      final path = Path()..moveTo(points.first.dx, points.first.dy);
      for (final p in points.skip(1)) {
        path.lineTo(p.dx, p.dy);
      }
      if (points.length == 1) path.lineTo(points.first.dx, points.first.dy);
      Paint line(Color c, double w) => Paint()
        ..color = c
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = w;
      // 外側の光、色の芯、白い中心の3層で発光して見せる。
      canvas.drawPath(
        path,
        line(color.withValues(alpha: 0.35 * opacity), width * 3)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, width),
      );
      canvas.drawPath(path, line(color.withValues(alpha: opacity), width));
      canvas.drawPath(
        path,
        line(Colors.white.withValues(alpha: 0.85 * opacity), width * 0.35),
      );
    }
  }

  @override
  bool shouldRepaint(_LaserPainter old) => true;
}

/// 文字選択の表示: 読み取れた行をうっすら、選択範囲を濃く、両端につまみ。
class _TextSelectionPainter extends CustomPainter {
  const _TextSelectionPainter({
    required this.lines,
    required this.selection,
    required this.color,
    required this.zoom,
    required this.showHandles,
  });

  final List<Rect> lines;
  final List<Rect> selection;
  final Color color;
  final double zoom;
  final bool showHandles;

  @override
  void paint(Canvas canvas, Size size) {
    final z = zoom <= 0 ? 1.0 : zoom;
    final faint = Paint()..color = color.withValues(alpha: 0.06);
    for (final r in lines) {
      canvas.drawRRect(
          RRect.fromRectAndRadius(r.inflate(1 / z), Radius.circular(2 / z)),
          faint);
    }
    if (selection.isEmpty) return;
    final fill = Paint()..color = color.withValues(alpha: 0.28);
    for (final r in selection) {
      canvas.drawRect(r, fill);
    }
    if (!showHandles) return;
    final bar = Paint()
      ..color = color
      ..strokeWidth = 2 / z;
    final knob = Paint()..color = color;
    final radius = 5.5 / z;
    final first = selection.first;
    final last = selection.last;
    canvas.drawLine(first.topLeft, first.bottomLeft, bar);
    canvas.drawCircle(first.topLeft - Offset(0, radius), radius, knob);
    canvas.drawLine(last.topRight, last.bottomRight, bar);
    canvas.drawCircle(last.bottomRight + Offset(0, radius), radius, knob);
  }

  @override
  bool shouldRepaint(_TextSelectionPainter old) =>
      old.zoom != zoom ||
      old.showHandles != showHandles ||
      old.color != color ||
      !_sameRects(old.lines, lines) ||
      !_sameRects(old.selection, selection);

  static bool _sameRects(List<Rect> a, List<Rect> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// AIの候補の枠(点線)。重要度で色を変える。
class _SuggestionBoxPainter extends CustomPainter {
  const _SuggestionBoxPainter({required this.priority});

  final int priority;

  static Color colorFor(int priority) => switch (priority) {
        1 => const Color(0xFFAF52DE),
        2 => const Color(0xFF5856D6),
        _ => const Color(0xFF8E8E93),
      };

  @override
  void paint(Canvas canvas, Size size) {
    final color = colorFor(priority);
    final rrect = RRect.fromRectAndRadius(
        Offset.zero & size, Radius.circular(size.height * 0.25));
    canvas.drawRRect(rrect, Paint()..color = color.withValues(alpha: 0.16));
    final border = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    final path = Path()..addRRect(rrect);
    for (final metric in path.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += 9) {
        canvas.drawPath(
            metric.extractPath(d, math.min(d + 5, metric.length)), border);
      }
    }
  }

  @override
  bool shouldRepaint(_SuggestionBoxPainter old) => old.priority != priority;
}

/// キャンバス上に浮かぶ小さなすりガラス風の帯(文字選択のメニューなど)。
class _GlassPill extends StatelessWidget {
  const _GlassPill({
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
  });

  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    // 影やぼかしはiPadの描画で不具合の原因になり得るので、境界線だけで浮かせる。
    return DecoratedBox(
      decoration: BoxDecoration(
        color: dark
            ? const Color(0xFF27272A).withValues(alpha: 0.96)
            : Colors.white.withValues(alpha: 0.97),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: dark
              ? Colors.white.withValues(alpha: 0.12)
              : Colors.black.withValues(alpha: 0.08),
        ),
      ),
      child: Padding(
        padding: padding,
        child: DefaultTextStyle.merge(
          style: TextStyle(
            fontSize: 14,
            color: dark ? const Color(0xFFF4F4F5) : const Color(0xFF18181B),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Pencilを浮かせているときに、ペン先を実際の太さ・色の点で示す(消しゴムなら消える範囲)。
/// 縁取りはしない(書いたときの線と同じ見え方にする)。
class _HoverTipPainter extends CustomPainter {
  const _HoverTipPainter({
    required this.center,
    required this.diameter,
    required this.color,
    required this.eraser,
    required this.zoom,
  });

  final Offset center;
  final double diameter;
  final Color color;
  final bool eraser;
  final double zoom;

  @override
  void paint(Canvas canvas, Size size) {
    final z = zoom <= 0 ? 1.0 : zoom;
    // なげなわ(太さ0)だけは位置が分かるよう、画面上で直径3ptの点にする。
    final radius = diameter > 0 ? diameter / 2 : 1.5 / z;
    canvas.drawCircle(center, radius, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_HoverTipPainter old) =>
      old.center != center ||
      old.diameter != diameter ||
      old.color != color ||
      old.eraser != eraser ||
      old.zoom != zoom;
}

/// 見開きの2ページを1枚の紙のように拡大縮小するための、共有のズーム。
class SharedCanvasZoom {
  final TransformationController controller = TransformationController();
  final GlobalKey viewportKey = GlobalKey();

  /// 一緒に表示しているページのキャンバス(Pencilの線をページをまたいで書くため)。
  final List<_EditorCanvasState> _inkMembers = [];

  /// Pencilの接触時刻(ネイティブで描いた線との照合用)。
  final List<Duration> inkDowns = [];

  RenderBox? get _box {
    final box = viewportKey.currentContext?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box : null;
  }

  Size get viewportSize => _box?.size ?? Size.zero;

  /// 拡大縮小している範囲(画面の座標)。
  Rect? get viewportGlobalRect {
    final box = _box;
    return box == null ? null : box.localToGlobal(Offset.zero) & box.size;
  }

  void reset() => controller.value = Matrix4.identity();

  void dispose() => controller.dispose();
}

/// [SharedCanvasZoom]で、中のページをまとめて拡大縮小する。
/// 1ページのときと同じく、100%未満まで縮小でき、離すと中央に寄る。
class SharedZoomViewer extends StatefulWidget {
  const SharedZoomViewer({
    super.key,
    required this.zoom,
    required this.panEnabled,
    required this.child,
  });

  final SharedCanvasZoom zoom;
  final bool panEnabled;
  final Widget child;

  @override
  State<SharedZoomViewer> createState() => _SharedZoomViewerState();
}

class _SharedZoomViewerState extends State<SharedZoomViewer>
    with SingleTickerProviderStateMixin {
  static const double _minZoom = 0.5;

  late final AnimationController _settle = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..addListener(_onTick);
  Matrix4? _from;
  Matrix4? _to;

  TransformationController get _controller => widget.zoom.controller;

  @override
  void dispose() {
    _settle.dispose();
    super.dispose();
  }

  void _settleView(Size size) {
    if (size.isEmpty) return;
    final current = _controller.value;
    final zoom = current.getMaxScaleOnAxis();
    final tx = current.storage[12];
    final ty = current.storage[13];
    final nx = zoom <= 1.0
        ? size.width * (1 - zoom) / 2
        : tx.clamp(size.width * (1 - zoom), 0.0).toDouble();
    final ny = zoom <= 1.0
        ? size.height * (1 - zoom) / 2
        : ty.clamp(size.height * (1 - zoom), 0.0).toDouble();
    if ((nx - tx).abs() < 0.5 && (ny - ty).abs() < 0.5) return;
    _from = Matrix4.copy(current);
    _to = Matrix4.copy(current)..setTranslationRaw(nx, ny, 0);
    _settle.forward(from: 0);
  }

  void _onTick() {
    final from = _from;
    final to = _to;
    if (from == null || to == null) return;
    final t = Curves.easeOutCubic.transform(_settle.value);
    _controller.value = Matrix4.copy(from)
      ..setTranslationRaw(
        ui.lerpDouble(from.storage[12], to.storage[12], t)!,
        ui.lerpDouble(from.storage[13], to.storage[13], t)!,
        0,
      );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      return InteractiveViewer(
        key: widget.zoom.viewportKey,
        transformationController: _controller,
        panEnabled: widget.panEnabled,
        scaleEnabled: true,
        minScale: _minZoom,
        maxScale: 8.0,
        boundaryMargin: EdgeInsets.symmetric(
          horizontal: size.width * (1 / _minZoom - 1) / 2,
          vertical: size.height * (1 / _minZoom - 1) / 2,
        ),
        onInteractionStart: (_) => _settle.stop(),
        onInteractionEnd: (_) => _settleView(size),
        child: SizedBox.fromSize(size: size, child: widget.child),
      );
    });
  }
}
