import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart'
    show
        DeviceGestureSettings,
        PointerPanZoomEndEvent,
        PointerPanZoomStartEvent,
        PointerPanZoomUpdateEvent,
        PointerScrollEvent,
        PointerSignalEvent,
        VelocityTracker;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../data/claude_service.dart';
import '../data/closed_stroke.dart';
import '../data/freeboard_layout.dart';
import '../data/handwriting_recognition_service.dart';
import 'loading_dialog.dart';
import '../data/import_service.dart';
import '../data/marker_suggestion_service.dart';
import '../data/flashcards.dart';
import '../data/page_text_layout.dart';
import '../data/repository.dart';
import '../data/share_helper.dart';
import '../data/stroke_shape_recognizer.dart';
import '../ink/ink_exclusion.dart';
import '../ink/ink_geometry.dart';
import '../ink/native_ink_bridge.dart';
import '../models/models.dart';
import '../state/document_controller.dart';
import 'erase_bitmap.dart';
import 'image_note_thumb.dart';
import 'liquid_glass_backdrop.dart';
import 'page_column.dart';
import 'page_painter.dart';
import 'selection_frame.dart';
import 'sticker_visual.dart';
import 'text_note_style.dart';
import 'translation_sheet.dart';
import '../data/perf_log.dart';

/// 1ページ分の編集キャンバス。
/// 表示モード: 1本指パン+ピンチズーム / 描画モード: 1本指描画+2本指ズーム
/// 選択のドラッグで動いたことを知らせるだけの通知(値は持たない)。
class _SelectionDragTick extends ChangeNotifier {
  void fire() => notifyListeners();
}

/// キャンバスを作り直した回数(テストで「他のページの手書きで作り直さない」を確かめる用)。
@visibleForTesting
int editorCanvasBuilds = 0;

/// キーボードでの拡大・縮小の操作。
enum ZoomCommand {
  /// 少し拡大(⌘+)。
  zoomIn,

  /// 少し縮小(⌘-)。
  zoomOut,

  /// ページが画面に収まる大きさに戻す(⌘0)。
  fit,

  /// ページの幅を画面の幅に合わせる(⌘9)。
  fitWidth,
}

/// テキストボックスで選べるフォント(表示名, フォント名。空は標準)。iOS・macOSに入っているもの。
const textFontChoices = <(String, String)>[
  ('標準', ''),
  ('ヒラギノ角ゴ', 'Hiragino Sans'),
  ('ヒラギノ明朝', 'Hiragino Mincho ProN'),
  ('丸ゴシック', 'Hiragino Maru Gothic ProN'),
  ('等幅', 'Menlo'),
];

const _bullet = '・';

/// すべての空でない行が「・」で始まっているか。
bool hasBullets(String text) {
  final lines = text.split('\n').where((l) => l.trim().isNotEmpty);
  return lines.isNotEmpty && lines.every((l) => l.startsWith(_bullet));
}

/// 行頭の「・」をつける(すでに全部ついていれば外す)。
String toggleBullets(String text) {
  final remove = hasBullets(text);
  return text
      .split('\n')
      .map((l) => l.trim().isEmpty
          ? l
          : remove
              ? l.substring(_bullet.length)
              : '$_bullet$l')
      .join('\n');
}

class EditorCanvas extends StatefulWidget {
  const EditorCanvas({
    super.key,
    required this.page,
    required this.onStickerTap,
    required this.onImageNoteTap,
    required this.onImageNoteCrop,
    required this.onQuestionTap,
    this.vocabulary = const [],
    this.onVocabularyTap,
    this.onPageSwipe,
    this.onHandwritingChanged,
    this.pageSwipeAxis = Axis.horizontal,
    this.sharedZoom,
    this.column,
    this.onPanBy,
    this.onPanEnd,
    this.onPasteAt,
    this.onInsertPhotoAt,
  });

  /// 長押しメニューの「ペースト」で、アプリ内クリップボードが空のとき(ほかのアプリでコピーした画像)の貼り付け。
  /// 引数はページの画像座標。
  final void Function(Offset pagePoint)? onPasteAt;

  /// 長押しメニューの「写真を入れる」。ページの画像座標と、押した画面上の位置(メニューの出し先)。
  final void Function(Offset pagePoint, Offset globalPoint)? onInsertPhotoAt;

  final StudyPage page;

  /// 縦スクロール表示(ページが上下につながる帯)。あれば、拡大縮小・移動は
  /// 外側([PageColumn])がページ全体でまとめて行い、このキャンバスは自分では拡大しない。
  final PageColumnController? column;

  /// Pencil使用中の指のドラッグ: 画面上の移動量(指と同じ向き)。拡大中のページは
  /// ページの中を先に動かし、端で動かせなかった残りだけが届く。横めくりでは横方向だけ。
  final void Function(Offset delta)? onPanBy;

  /// 指を離したときの速さ(画面上、毎秒)。[onPanBy]を呼んだ指のときだけ。
  final void Function(Offset velocity)? onPanEnd;

  /// 見開きのように、ほかのページと一緒に拡大縮小するときの共有のズーム。
  /// あれば、このキャンバスは自分では拡大縮小しない([SharedZoomViewer]が行う)。
  final SharedCanvasZoom? sharedZoom;
  final void Function(Sticker sticker) onStickerTap;
  final void Function(ImageNote note) onImageNoteTap;
  final void Function(ImageNote note) onImageNoteCrop;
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

  /// 表示中のキャンバス(ページIDごと)。ドラッグで落とした画像の置き場所を求めるのに使う。
  static final Map<String, _EditorCanvasState> _live = {};

  /// キーボードの拡大・縮小(⌘+ ⌘- ⌘0 ⌘9)。ページ[pageId]の表示を動かせたらtrue。
  static bool zoomPage(String pageId, ZoomCommand command) {
    final state = _live[pageId];
    if (state == null) return false;
    state._zoomCommand(command);
    return true;
  }

  /// 画面上の位置[global]が、ページ[pageId]の上ならその画像座標(ボードの外ならnull)。
  static Offset? imagePointAt(String pageId, Offset global) =>
      _live[pageId]?._imagePointAtGlobal(global);

  /// ページ[pageId]で、いま何かを選んでいるか(⌘C・⌘X・⌘D・Deleteの対象があるか)。
  static bool hasSelection(String pageId) =>
      _live[pageId]?._activeSelection != null;

  /// 選んでいるものをアプリ内クリップボードへコピーする([cut]なら切り取り)。選んでいなければ false。
  static bool copySelection(String pageId, {bool cut = false}) =>
      _live[pageId]?._copyActive(cut: cut) ?? false;

  /// 選んでいるものを複製する(複製が新しい選択になる)。選んでいなければ false。
  static bool duplicateSelection(String pageId) =>
      _live[pageId]?._duplicateActive() ?? false;

  /// 選んでいるものを削除する。選んでいなければ false。
  static bool deleteSelection(String pageId) =>
      _live[pageId]?._deleteActive() ?? false;

  /// ページの中身をすべて選ぶ(⌘A。投げ縄に切り替わる)。選べるものが無ければ false。
  static bool selectAll(String pageId) =>
      _live[pageId]?._selectAllActive() ?? false;

  /// 選びを外す(Esc)。選んでいなければ false。
  static bool clearSelection(String pageId) =>
      _live[pageId]?._deselectActive() ?? false;
}

class _EditorCanvasState extends State<EditorCanvas>
    with SingleTickerProviderStateMixin
    implements NativeInkClient {
  ui.Image? _image;
  String? _imageLoadError;
  Stroke? _active;
  int _activePointer = -1;
  ui.PointerDeviceKind? _activePointerKind;
  int _pointerCountValue = 0;
  bool _glassBusy = false;

  /// 触れている指・ペンの数。触れている間は、上に重なるリキッドガラスの屈折を止める(重さ対策)。
  int get _pointerCount => _pointerCountValue;
  set _pointerCount(int v) {
    _pointerCountValue = v;
    final busy = v > 0;
    if (busy == _glassBusy) return;
    _glassBusy = busy;
    LiquidGlassShader.busy.value += busy ? 1 : -1;
  }

  final Set<int> _rejectedPalmPointers = {};
  final Set<int> _pendingStylusPointers = {};
  final Set<int> _navigationTouchPointers = {};
  VelocityTracker? _scrollVelocity;
  int _navigationPointer = -1;
  Offset? _navigationLast;
  Offset _navigationDelta = Offset.zero;
  bool _navigationHandedOff = false;
  bool? _navigationAlong;

  /// ページ送り・スクロールへ渡し始めてからの速さ(ページの中を動かしていた分は含めない)。
  VelocityTracker? _handoffVelocity;

  /// ページ送り・スクロールへ渡した距離(画面の長さ)と、拡大中のページの中を先に動かしたか。
  double _navigationHandedOffDistance = 0;
  bool _navigationZoomedHandoff = false;

  /// 拡大中のページの端で、はじいてページをめくる/ページを足すために必要な、渡した距離。
  static const double minHandoffForFlick = 40;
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
  FrameHandle? _imageDragMode;
  TextNote? _textDragNote;

  /// テキストツールで選んでいる箱(編集中の箱も含む)。枠とオブジェクトメニューを出す。
  TextNote? _selectedTextNote;

  /// 押した箱が、押す前から選ばれていたか(もう一度タップ=編集)。
  bool _downTextWasSelected = false;

  /// 「Aa」の書式のパネルを開いているか。
  bool _textFormatOpen = false;
  bool _textDefaultsSaved = false;
  double _textDragStartRotation = 0;
  double _textDragStartFontSize = 0;

  /// 動かしている間の、そろえ線(画像座標。中心=点線、端=実線)。
  List<GuideLine> _guides = const [];
  FrameHandle? _textDragMode;
  Rect? _textDragStartRect;
  Offset? _textDragStartPoint;
  Rect? _imageDragStartRect;
  double _imageDragStartRotation = 0;
  Offset? _imageDragStartPoint;

  /// 回転のつまみの、画像の上の辺からの距離(画面上のpt)。

  // ---- 手書き入力の安定化(Flutterで描く場合) ----
  InkStabilizer? _inkStabilizer;
  final StrokeShapeRecognizer _shapeRecognizer = const StrokeShapeRecognizer();
  final ValueNotifier<int> _liveStrokeRepaint = ValueNotifier(0);
  bool _shapeDrawing = false; // 図形ツール(自動)で描いている最中
  Duration? _lastStrokeMoveTime;
  Offset? _lastStillPoint;

  // 描いて止めた図形を、止めたままペンを動かして大きさ・向きを調整する(Goodnotes)。
  Timer? _holdTimer;
  Stroke? _holdBase; // 認識した直後の図形
  Offset? _holdAnchor; // 描き始めの点(拡大縮小・回転の中心)
  Offset? _holdPenAt; // 認識した瞬間のペンの位置

  void _cancelHold() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _holdBase = null;
    _holdAnchor = null;
    _holdPenAt = null;
  }

  void _armHold(DocumentController ctrl) {
    _holdTimer?.cancel();
    if (!ctrl.shapeCorrectionEnabled || !ctrl.currentPenStyle.holdToShape) {
      return;
    }
    _holdTimer = Timer(const Duration(milliseconds: 350), () {
      final active = _active;
      final still = _lastStillPoint;
      if (!mounted || active == null || still == null || _holdBase != null) {
        return;
      }
      final corrected = _shapeRecognizer.correct(
        active,
        minimumLength: widget.page.imageWidth * 0.045,
      );
      if (corrected == null) return;
      HapticFeedback.selectionClick();
      setState(() {
        _holdBase = corrected;
        // 線・円弧は始点を中心に。閉じた図形は始点とペンが同じ所にあるので、図形の中心を中心にする。
        final box = _pointsBounds(corrected.points);
        _holdAnchor = (still - active.points.first).distance >
                box.longestSide * 0.3
            ? active.points.first
            : box.center;
        _holdPenAt = still;
        _active = corrected;
      });
    });
  }

  Rect _pointsBounds(List<Offset> points) {
    var r = Rect.fromPoints(points.first, points.first);
    for (final p in points) {
      r = r.expandToInclude(Rect.fromPoints(p, p));
    }
    return r;
  }

  /// 図形を認識したあとのペンの動き。始点からの距離で拡大縮小、向きで回転する。
  void _adjustHeldShape(Offset point) {
    final base = _holdBase, anchor = _holdAnchor, from = _holdPenAt;
    if (base == null || anchor == null || from == null) return;
    final v0 = from - anchor;
    final v = point - anchor;
    if (v0.distance < 1 || v.distance < 1) return;
    var rotation = v.direction - v0.direction;
    if (rotation.abs() < 0.05) rotation = 0; // 少しの揺れでは回さない
    setState(() {
      _active = StrokeShapeGeometry.transformed(
        base,
        anchor: anchor,
        scale: v.distance / v0.distance,
        rotation: rotation,
      );
    });
  }

  // ---- iPadのApple Pencilはネイティブ側で描く(lib/ink/native_ink_bridge.dart) ----
  final GlobalKey _canvasKey = GlobalKey();
  final GlobalKey _viewportKey = GlobalKey();
  final Set<int> _nativeInkPointers = {};

  /// ネイティブ側が受け付けたか確認中のPencilの接触。受け付けられなかったら、
  /// ここに溜めた入力でFlutterの描画に切り替える(線を失わない)。
  final Map<int, _PendingNativeDown> _nativePending = {};
  final Map<int, String> _nativeIdOfPointer = {};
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
    // 縦つなぎ: ページ全体の拡大は外側(PageColumn)が行い、キャンバスはその大きさで
    // レイアウトされる。キャンバス自身の拡大は1のままなので、PageColumnの倍率を使う
    // (使わないと、消しゴムの半径などが拡大するほど画面上で大きくなる)。
    final column = widget.column;
    if (column != null && column.scale > 0) return column.scale;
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

  /// 選んでいる手書き・画像・テキスト。
  SelectionSet _sel = SelectionSet();
  Rect? _selectionRect; // 画像ピクセル座標

  /// 四角の投げ縄で、ドラッグを始めた点。
  Offset? _lassoRectStart;
  bool _draggingSelection = false;
  bool _selColorsOpen = false; // 投げ縄のメニューで「色」を開いている

  /// 選択の枠(画像座標・回転つき)。手書きの外接矩形から始まり、拡大縮小・回転のたびに更新する。
  FrameGeometry? _selFrame;

  /// 枠をドラッグしている間の、つまみと、ドラッグ中の枠。離すまでデータは動かさない。
  FrameHandle? _selHandle;
  FrameGeometry? _selDragFrame;
  Offset? _selDragStartPoint;

  /// 選択をドラッグしている間、動いたことだけを知らせる(値は [_selDragFrame] を読む)。
  /// 画面全体は作り直さず、選んだ線の描き直し・枠・そろえ線・選んだ画像/テキストの位置だけを更新する。
  final _SelectionDragTick _selDragTick = _SelectionDragTick();
  late final Listenable _strokesRepaint =
      Listenable.merge([_eraseRepaint, _selDragTick]);

  /// 選んだときの、このページの [DocumentController.pageRevision]。元に戻す・やり直しで中身が変わったら枠を作り直す。
  /// (ノート全体の版だと、別のページの保存・他の端末の取り込みでも回した枠が戻ってしまう。)
  int _selRevision = 0;

  // ---- 文字選択(Pencilで書いている間、指で文字を長押しして選ぶ) ----
  PageTextLayout? _textLayout;
  /// Pencilで書いている最中・直後(1秒以内。浮かせている間も含む)か。
  /// このあいだに触れた指は手のひらなので、ページを動かさない。
  bool _pencilJustUsed(Offset touchAt) {
    if (_nativeInkPointers.isNotEmpty ||
        _nativePending.isNotEmpty ||
        _activePointerKind == ui.PointerDeviceKind.stylus) {
      _palmReason = 'writing';
      return true;
    }
    final now = DateTime.now();
    // 実際に画面に触れていたのが1秒以内(手のひらは、書き終えた直後も置かれたまま)。
    final a = _lastPencilTouchAt, b = _ctrl.lastPencilContactAt;
    final contact = a == null ? b : (b == null || a.isAfter(b) ? a : b);
    if (contact != null &&
        now.difference(contact) < const Duration(seconds: 1)) {
      _palmReason = 'contact';
      return true;
    }
    // 浮かせているだけ(触れていない)のPencilは、そのペン先の近くに触れた指だけを手のひらとする。
    // 離れた所を動かす指(もう片方の手でスクロールする)まで止めない。
    final hover = _lastPencilHoverAt;
    final hoverPos = _lastPencilHoverPos;
    if (hover != null &&
        hoverPos != null &&
        now.difference(hover) < const Duration(seconds: 1) &&
        (touchAt - hoverPos).distance < 160) {
      _palmReason = 'hover-near';
      return true;
    }
    return false;
  }

  String _palmReason = '';
  DateTime? _lastPencilTouchAt; // Pencilが画面に触れた最後の時刻
  DateTime? _lastPencilHoverAt; // Pencilが浮いていた最後の時刻
  Offset? _lastPencilHoverPos;

  DateTime? _lastPencilAt; // Pencilが最後に触れた・浮いていた時刻(手のひらの長押しを無視する)
  bool _textLayoutLoading = false;
  String? _textLayoutMessage;
  OcrCaret? _textAnchor;
  OcrCaret? _textExtent;
  int _textHandleDrag = 0; // 0: なし / 1: 始点のつまみ / 2: 終点のつまみ
  bool _textDragging = false;
  Offset? _textDownPoint;
  Timer? _textPressTimer; // 長押しの判定

  // ---- 丸で囲んで選ぶ(Circle to Lasso): 閉じた線を書いて1.5秒以内に長押し ----
  Stroke? _lastClosedStroke;
  Timer? _closedExpiryTimer;
  Timer? _circlePressTimer;
  int _circlePressPointer = -1;
  Offset? _circlePressStart; // 画面(global)の位置。拡大・スクロールで動くので画面で測る
  final Set<int> _circlePressFired = {};

  /// 書き終えた線が閉じた丸なら覚える(1.5秒)。違えば前のものも忘れる。
  void _rememberClosedStroke(DocumentController ctrl, Stroke stroke) {
    _closedExpiryTimer?.cancel();
    _closedExpiryTimer = null;
    _lastClosedStroke = null;
    if (!ctrl.circleToLasso || stroke.isMarker || stroke.shape != null) return;
    if (!isClosedStroke(stroke.points,
        minSize: widget.page.imageWidth * 0.02)) {
      return;
    }
    _lastClosedStroke = stroke;
    _closedExpiryTimer = Timer(const Duration(milliseconds: 1500), () {
      _lastClosedStroke = null;
      _closedExpiryTimer = null;
    });
  }

  void _cancelCirclePress() {
    _circlePressTimer?.cancel();
    _circlePressTimer = null;
    _circlePressPointer = -1;
    _circlePressStart = null;
  }

  /// 押し始めが覚えている丸の線の近く(画面で16px)なら、0.4秒の長押しを待つ。
  /// ページの長押しメニュー(0.5秒)より先に決まるので、丸の上の長押しが勝つ。
  void _armCirclePress(
      PointerDownEvent e, DocumentController ctrl, double scale) {
    final stroke = _lastClosedStroke;
    if (_f.downs.isNotEmpty || _circlePressPointer >= 0) {
      _cancelCirclePress();
      return;
    }
    if (stroke == null ||
        !ctrl.circleToLasso ||
        !isDrawingTool(ctrl.tool) ||
        !widget.page.strokes.contains(stroke)) {
      return;
    }
    final p = _toImagePoint(e.localPosition, scale);
    if (distanceToPolyline(p, stroke.points) * _displayScale(scale) > 16) {
      return;
    }
    _closedExpiryTimer?.cancel(); // 押している間に忘れない
    _closedExpiryTimer = null;
    _circlePressPointer = e.pointer;
    _circlePressStart = e.position;
    _circlePressTimer = Timer(
      const Duration(milliseconds: 400),
      () => _fireCirclePress(ctrl),
    );
  }

  void _trackCirclePress(PointerMoveEvent e) {
    if (e.pointer != _circlePressPointer) return;
    final start = _circlePressStart;
    // 中身が指についてくる(スクロール・拡大中の移動)ときも、画面上の距離で測る。
    if (start != null && (e.position - start).distance > 10) {
      _cancelCirclePress();
    }
  }

  void _fireCirclePress(DocumentController ctrl) {
    final pointer = _circlePressPointer;
    final stroke = _lastClosedStroke;
    _cancelCirclePress();
    if (!mounted || pointer < 0 || stroke == null) return;
    _lastClosedStroke = null;
    if (!widget.page.strokes.contains(stroke)) return;
    _cancelPagePress(); // 長押しメニューは出さない
    _circlePressFired.add(pointer);
    if (!_nativeInkPointers.contains(pointer)) _pagePressFired.add(pointer);
    HapticFeedback.selectionClick();
    final polygon = List<Offset>.of(stroke.points);
    setState(_cancelInProgressPointerEdit);
    ctrl.discardStroke(widget.page, stroke);
    _commitEditingTextNote();
    ctrl.setTool(EditorTool.lasso);
    _selectedImageNote = null;
    _selectIn(polygon);
  }

  // ---- ページの長押しメニュー(指だけ。ペースト / ここに文字を入力 / 写真を入れる) ----
  Timer? _pagePressTimer;
  int _pagePressPointer = -1;
  Offset? _pagePressStart; // 押し始めのlocalPosition
  Offset? _pagePressGlobal;
  final Set<int> _pagePressFired = {}; // メニューを出した指(離すまでキャンバスの操作にしない)
  Offset? _pageMenuPoint; // メニューを出している点(画像座標)
  Offset? _pageMenuGlobal;
  bool _pageMenuHasSystemImage = false;
  int _textPressPointer = -1;
  Offset? _textPressStartGlobal; // 画面の位置(動いたかの判定用)
  Offset? _textPressLast;
  int _textTouchPointer = -1; // 文字を選んでいる指
  OcrSelection? _textPressWord; // 長押しで最初に選んだ語
  bool _textPressWaiting = false; // 読み取り中・読み取れなかったことを知らせている
  Timer? _textMessageTimer;

  // ---- 指のタップジェスチャ(2本指で元に戻す、3本指でやり直す) ----
  // 縦つなぎでは、ページをまたいで触れた指を1つの操作として数えるため、PageColumnと共有する。
  final FingerTapTracker _ownFingers = FingerTapTracker();
  FingerTapTracker get _f => widget.column?.fingerTap ?? _ownFingers;

  void _fingerGestureDown(PointerDownEvent e) {
    if (e.kind != ui.PointerDeviceKind.touch) return;
    if (_f.downs.isEmpty) {
      _f.tapStart = e.timeStamp;
      _f.tapMoved = false;
      _f.tapCount = 0;
    }
    _f.downs[e.pointer] = e.position;
    _f.tapCount = math.max(_f.tapCount, _f.downs.length);
    _f.tapCenter = _f.downs.values.fold(Offset.zero, (a, b) => a + b) /
        _f.downs.length.toDouble();
  }

  void _fingerGestureMove(PointerMoveEvent e) {
    final start = _f.downs[e.pointer];
    if (start != null && (e.position - start).distance > 18) {
      _f.tapMoved = true;
    }
  }

  void _fingerGestureEnd(PointerEvent e) {
    if (_f.downs.remove(e.pointer) == null) return;
    if (e is PointerCancelEvent) _f.tapMoved = true;
    if (_f.downs.isNotEmpty) return;
    final start = _f.tapStart;
    if (_f.tapMoved ||
        start == null ||
        e.timeStamp - start > const Duration(milliseconds: 350)) {
      return;
    }
    final ctrl = _ctrl;
    // 手のひらが付いただけのタップで、直前の線を消さない:
    // Pencilを使った直後(1秒以内。浮かせている間も含む)・文字の入力中は無視する。
    // (palmRejectionActive は「Pencil使用歴あり」で常時trueのため条件に使わない。)
    if (_pencilJustUsed(e.position)) return;
    if (_editingTextNoteId != null) return;
    // Goodnotes と同じ: 2本指のダブルタップで元に戻す、3本指のダブルタップでやり直す。
    // 1回目のタップは記録するだけ。
    final fingers = _f.tapCount;
    // 指1本のダブルタップは拡大縮小(指でページを動かすだけの状態のとき)。
    if (fingers == 1) {
      if (e is PointerUpEvent && _fingerNavigates(ctrl) && _isDoubleTap(e)) {
        _doubleTapZoom(e.position);
      }
      return;
    }
    if (fingers != 2 && fingers != 3) return;
    if (!_f.doubleTap.tap(fingers, e.timeStamp, _f.tapCenter)) return;
    if (fingers == 2 &&
        ctrl.writingFlag('gesture2Undo', fallback: true) &&
        ctrl.canUndo) {
      ctrl.undo();
      HapticFeedback.selectionClick();
    } else if (fingers == 3 &&
        ctrl.writingFlag('gesture3Redo', fallback: true) &&
        ctrl.canRedo) {
      ctrl.redo();
      HapticFeedback.selectionClick();
    }
  }

  // ---- マウスのホイール・トラックパッド・キーボードでの拡大縮小とスクロール ----

  static bool get _commandPressed =>
      HardwareKeyboard.instance.isMetaPressed ||
      HardwareKeyboard.instance.isControlPressed;

  double _wheelPageAccum = 0;
  DateTime _wheelPageAt = DateTime(2000);
  DateTime _wheelPageCooldownUntil = DateTime(2000);
  Timer? _wheelSettleTimer;

  /// ホイール: ふつうはスクロール(拡大中はページの中を動かし、端や等倍では
  /// ページ送り)、⌘(Ctrl)を押しながらなら拡大縮小。縦スクロール表示は外側(PageColumn)が行う。
  void _onPointerSignal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || widget.column != null) return;
    _handleWheel(e);
    // InteractiveViewerは、このあとホイールを拡大縮小として受け取ってしまうので、
    // こちらで決めた表示に戻す(イベントの処理が終わった直後)。
    final intended = Matrix4.copy(_transformationController.value);
    scheduleMicrotask(() {
      if (mounted) _transformationController.value = intended;
    });
  }

  void _handleWheel(PointerScrollEvent e) {
    final delta = e.scrollDelta;
    if (_commandPressed) {
      _zoomAt(e.position, math.exp(-delta.dy / 200), settle: true);
      return;
    }
    final z = _transformationController.value.getMaxScaleOnAxis();
    double primary;
    if (z > 1.01 || widget.page.infiniteBoard) {
      final rest = _panCanvasBy(-delta);
      // 端まで動かして残った分が、ページ送りになる。
      primary = -rest.dx;
    } else {
      primary = delta.dx.abs() > delta.dy.abs() ? delta.dx : delta.dy;
    }
    if (primary.abs() < 0.5 ||
        widget.pageSwipeAxis != Axis.horizontal ||
        widget.onPageSwipe == null) {
      return;
    }
    final now = DateTime.now();
    if (now.difference(_wheelPageAt) > const Duration(milliseconds: 250) ||
        _wheelPageAccum.sign != primary.sign) {
      _wheelPageAccum = 0;
    }
    _wheelPageAt = now;
    _wheelPageAccum += primary;
    if (_wheelPageAccum.abs() >= 50 && now.isAfter(_wheelPageCooldownUntil)) {
      final direction = _wheelPageAccum > 0 ? 1 : -1;
      _wheelPageAccum = 0;
      _wheelPageCooldownUntil = now.add(const Duration(milliseconds: 350));
      widget.onPageSwipe!(direction);
    }
  }

  // トラックパッドの2本指スワイプ(等倍のとき横ならページ送り)。
  Offset _padPan = Offset.zero;
  bool _padPinched = false;

  void _onPadStart(PointerPanZoomStartEvent e) {
    _padPan = Offset.zero;
    _padPinched = false;
  }

  void _onPadUpdate(PointerPanZoomUpdateEvent e) {
    _padPan = e.pan;
    if ((e.scale - 1).abs() > 0.03) _padPinched = true;
  }

  void _onPadEnd(PointerPanZoomEndEvent e) {
    final pan = _padPan;
    _padPan = Offset.zero;
    if (_padPinched ||
        widget.column != null ||
        widget.pageSwipeAxis != Axis.horizontal ||
        widget.onPageSwipe == null ||
        _transformationController.value.getMaxScaleOnAxis() > 1.01 ||
        pan.dx.abs() < 80 ||
        pan.dx.abs() < pan.dy.abs() * 1.5) {
      return;
    }
    final now = DateTime.now();
    if (now.isBefore(_wheelPageCooldownUntil)) return;
    _wheelPageCooldownUntil = now.add(const Duration(milliseconds: 350));
    widget.onPageSwipe!(pan.dx < 0 ? 1 : -1);
  }

  RenderBox? get _zoomBox {
    final box = (widget.sharedZoom?.viewportKey ?? _viewportKey)
        .currentContext
        ?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box : null;
  }

  /// 画面上の[global]を動かさずに、倍率を[factor]倍にする(ホイールの拡大縮小)。
  void _zoomAt(Offset global, double factor, {bool settle = false}) {
    final column = widget.column;
    if (column != null) {
      final box = column.viewportKey.currentContext?.findRenderObject();
      if (box is RenderBox) {
        column.zoomTo(column.scale * factor, box.globalToLocal(global));
      }
      return;
    }
    final box = _zoomBox;
    if (box == null) return;
    final infinite = widget.page.infiniteBoard;
    final view = _canvasViewportSize;
    final min = infinite ? 0.2 : (_ctrl.freeCanvas ? 0.4 : _pageMinZoom);
    final max = infinite
        ? math.max(8.0, 8.0 * _pageFit / _fitScale(view.width, view.height))
        : 8.0;
    final current = _transformationController.value;
    final z = current.getMaxScaleOnAxis();
    final nz = (z * factor).clamp(min, max).toDouble();
    final screen = box.globalToLocal(global);
    final content =
        (screen - Offset(current.storage[12], current.storage[13])) / z;
    final t = screen - content * nz;
    _settleAnimation.stop();
    _transformationController.value = Matrix4.identity()
      ..setEntry(0, 0, nz)
      ..setEntry(1, 1, nz)
      ..setTranslationRaw(t.dx, t.dy, 0);
    if (settle && !infinite && !_ctrl.freeCanvas) {
      // ホイールが止まったら、100%未満は中央へ・拡大中はページの外が見えない位置へ整える。
      _wheelSettleTimer?.cancel();
      _wheelSettleTimer = Timer(const Duration(milliseconds: 180), () {
        if (mounted) _settlePageView();
      });
    }
  }

  void _zoomCommand(ZoomCommand command) {
    final column = widget.column;
    final view = _canvasViewportSize;
    if (view.isEmpty) return;
    final fit = _fitScale(view.width, view.height);
    final widthZoom = math.max(1.0, view.width / (_boardBounds.width * fit));
    if (column != null) {
      final size = column.viewport;
      final focal = Offset(size.width / 2, size.height / 2);
      column.zoomTo(
        switch (command) {
          ZoomCommand.zoomIn => column.scale * 1.25,
          ZoomCommand.zoomOut => column.scale / 1.25,
          ZoomCommand.fit => 1.0,
          ZoomCommand.fitWidth => widthZoom,
        },
        focal,
      );
      return;
    }
    if (widget.page.infiniteBoard) return;
    final box = _zoomBox;
    if (box == null) return;
    final size = box.size;
    final current = _transformationController.value;
    final z = current.getMaxScaleOnAxis();
    final nz = switch (command) {
      ZoomCommand.zoomIn => (z * 1.25).clamp(1.0, 8.0).toDouble(),
      ZoomCommand.zoomOut => (z / 1.25).clamp(1.0, 8.0).toDouble(),
      ZoomCommand.fit => 1.0,
      ZoomCommand.fitWidth => widthZoom.clamp(1.0, 8.0).toDouble(),
    };
    final center = Offset(size.width / 2, size.height / 2);
    final content =
        (center - Offset(current.storage[12], current.storage[13])) / z;
    var t = center - content * nz;
    if (command == ZoomCommand.fit || nz <= 1.0) {
      t = Offset(size.width * (1 - nz) / 2, size.height * (1 - nz) / 2);
    } else if (command == ZoomCommand.fitWidth) {
      // 幅に合わせたら、ページの上端から見せる。
      final top = _boardViewportOrigin.dy * nz;
      t = Offset(size.width * (1 - nz) / 2, -top);
    }
    t = Offset(
      t.dx.clamp(size.width * (1 - nz), 0.0).toDouble(),
      t.dy.clamp(size.height * (1 - nz), 0.0).toDouble(),
    );
    _animateViewTo(Matrix4.identity()
      ..setEntry(0, 0, nz)
      ..setEntry(1, 1, nz)
      ..setTranslationRaw(t.dx, t.dy, 0));
  }

  // ---- 指のダブルタップで拡大・戻す(Goodnotesと同じ。Pencilでは動かない) ----

  Duration? _lastTapAt;
  Offset? _lastTapPos;

  /// 指が書き込みをせず、ページを動かすだけの状態か(表示ツール、または
  /// Pencilで書いていて指は動かす専用のとき)。書く・文字を置くツールの指のタップは
  /// 書き込みになるので、ズームには使わない。
  bool _fingerNavigates(DocumentController ctrl) =>
      ctrl.tool == EditorTool.view ||
      ctrl.shouldRejectPointer(ui.PointerDeviceKind.touch);

  bool _isDoubleTap(PointerEvent e) {
    final previous = _lastTapAt;
    final at = _lastTapPos;
    if (previous != null &&
        at != null &&
        e.timeStamp - previous < const Duration(milliseconds: 300) &&
        (e.position - at).distance < 40) {
      _lastTapAt = null;
      return true;
    }
    _lastTapAt = e.timeStamp;
    _lastTapPos = e.position;
    return false;
  }

  /// 幅いっぱい(100%)なら、タップした点を中心に2倍へ。拡大中なら100%へ戻す。
  void _doubleTapZoom(Offset global) {
    final column = widget.column;
    if (column != null) {
      column.toggleZoomAt(global);
      return;
    }
    if (widget.page.infiniteBoard) return;
    final box = (widget.sharedZoom?.viewportKey ?? _viewportKey)
        .currentContext
        ?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final size = box.size;
    final current = _transformationController.value;
    final z = current.getMaxScaleOnAxis();
    final Matrix4 target;
    if (z <= 1.01) {
      const zoom = 2.0;
      final screen = box.globalToLocal(global);
      final content =
          (screen - Offset(current.storage[12], current.storage[13])) / z;
      final t = screen - content * zoom;
      target = Matrix4.identity()
        ..setEntry(0, 0, zoom)
        ..setEntry(1, 1, zoom)
        ..setTranslationRaw(
          t.dx.clamp(size.width * (1 - zoom), 0.0).toDouble(),
          t.dy.clamp(size.height * (1 - zoom), 0.0).toDouble(),
          0,
        );
    } else {
      target = Matrix4.identity();
    }
    _animateViewTo(target);
  }

  void _animateViewTo(Matrix4 target) {
    _settleFrom = Matrix4.copy(_transformationController.value);
    _settleTo = target;
    _settleAnimation.forward(from: 0);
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

  /// 消しゴムの前回の位置(画像座標)。
  Offset? _eraseLast;

  /// 消しゴムでなぞっている最中か(なぞり終わりに保存・更新をまとめる)。
  bool _erasing = false;

  /// なぞっている間、全体を作り直さず、線の層だけを描き直すための合図。
  final ValueNotifier<int> _eraseRepaint = ValueNotifier(0);

  void _endErase() {
    if (!_erasing) return;
    _erasing = false;
    _eraseLast = null;
    final hadBitmap = _eraseHolder.bitmap != null;
    _eraseHolder.bitmap = null;
    _ctrl.endErase(widget.page);
    // 画像は消した内容に合わせてある。次のなぞりで、そのまま使い回せる。
    if (hadBitmap && _eraseCached != null) {
      _eraseCachedRevision = _ctrl.contentRevision;
    }
    // 線の層を、普通の描き方に戻す。
    _eraseRepaint.value++;
  }

  // ---- 消しゴムでなぞる間の、線の層の画像 ----
  // 線が多いページでだけ使う(少ないときは普通に描くほうが速く、始めの準備も要らない)。

  static const _eraseBitmapMinStrokes = 80;
  final EraseBitmapHolder _eraseHolder = EraseBitmapHolder();
  EraseBitmap? _eraseCached;
  int _eraseCachedRevision = -1;

  void _disposeEraseBitmap() {
    _eraseHolder.bitmap = null;
    _eraseCached?.dispose();
    _eraseCached = null;
  }

  /// このキャンバスのうち画面に見えている範囲(キャンバスの座標)。
  Rect _eraseVisible(RenderBox box, Size size) {
    final viewportBox = _viewportKey.currentContext?.findRenderObject();
    if (viewportBox is! RenderBox ||
        !viewportBox.attached ||
        !viewportBox.hasSize) {
      return Offset.zero & size;
    }
    final global = _visibleGlobalRect(viewportBox);
    final visible = Rect.fromPoints(
        box.globalToLocal(global.topLeft), box.globalToLocal(global.bottomRight));
    final clipped = visible.intersect(Offset.zero & size);
    return clipped.isEmpty ? Offset.zero & size : clipped;
  }

  /// 消しゴムの画像が受け持つ範囲: 見えている範囲に、四方へ25%の余白を足したもの。
  Rect _eraseRegion(RenderBox box, Size size) {
    final v = _eraseVisible(box, size);
    return v
        .inflate(math.max(v.width, v.height) * 0.25)
        .intersect(Offset.zero & size);
  }

  /// なぞり始めに、線の層の画像を用意する(使えないときは何もせず、普通の描き方のまま)。
  void _prepareEraseBitmap(DocumentController ctrl) {
    _eraseHolder.bitmap = null;
    final page = widget.page;
    if (page.strokes.length < _eraseBitmapMinStrokes ||
        _sel.strokes.isNotEmpty ||
        ctrl.redoMode ||
        !page.layerSettings.isVisible(PageLayer.handwriting)) {
      return;
    }
    final box = _canvasKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final size = box.size;
    // 画像の細かさは、キャンバスの1pxが画面で何pxになるかで決まる
    // (縦つなぎは、キャンバス自身がすでに拡大した大きさで作られている)。
    final onScreen = widget.column != null
        ? _columnPinchFactor
        : _visualZoom;
    final wanted =
        MediaQuery.devicePixelRatioOf(context) * math.max(0.5, onScreen);
    // 画像は、画面に見えている範囲(と少しの余白)だけ受け持つ。縦つなぎで幅いっぱいに
    // 大きく表示したページや、拡大したページでも、画像の大きさが画面の大きさで済む
    // (ページ全体で作ると、1回消すたびに描き直す画像が何倍にもなり、遅れる)。
    final region = _eraseRegion(box, size);
    final ratio = EraseBitmap.ratioFor(region.size, wanted);
    // 画面より粗くなってしまう(画面より細かく拡大している)ときは、画像を使わない。
    if (ratio < wanted * 0.9) return;
    final cached = _eraseCached;
    if (cached != null &&
        _eraseCachedRevision == ctrl.contentRevision &&
        cached.size == size &&
        cached.region.contains(_eraseVisible(box, size).topLeft) &&
        cached.region.contains(_eraseVisible(box, size).bottomRight) &&
        (cached.ratio - ratio).abs() < 1e-6) {
      _eraseHolder.bitmap = cached;
      return;
    }
    cached?.dispose();
    _eraseCached = null;
    try {
      _eraseCached = EraseBitmap.build(
        strokes: page.strokes,
        size: size,
        imageSize:
            Size(page.imageWidth.toDouble(), page.imageHeight.toDouble()),
        insets: _boardInsets,
        ratio: ratio,
        night: _night(ctrl),
        multiplyHighlights: ctrl.multiplyHighlights,
        region: region,
      );
      _eraseCachedRevision = ctrl.contentRevision;
      _eraseHolder.bitmap = _eraseCached;
    } catch (error) {
      debugPrint('Erase bitmap unavailable: $error');
      _eraseCached = null;
    }
  }

  /// 消えた範囲だけ、画像を描き直す。
  void _patchEraseBitmap(DocumentController ctrl, Rect damage) {
    final bitmap = _eraseHolder.bitmap;
    if (bitmap == null) return;
    final page = widget.page;
    try {
      final next = bitmap.patched(
        strokes: page.strokes,
        damage: damage,
        boundsOf: ctrl.strokeBounds,
        imageSize:
            Size(page.imageWidth.toDouble(), page.imageHeight.toDouble()),
        insets: _boardInsets,
        night: _night(ctrl),
        multiplyHighlights: ctrl.multiplyHighlights,
      );
      _eraseHolder.bitmap = next;
      _eraseCached = next;
    } catch (error) {
      debugPrint('Erase bitmap patch failed: $error');
      _eraseHolder.bitmap = null;
      _eraseCached = null;
    }
  }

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
  /// 円は消しゴムだけ(本人の希望 2026-10-15。ペンでは浮かせた円が遅れて見えて邪魔)。
  (double, bool)? _tipDiameter(DocumentController ctrl) =>
      ctrl.tool == EditorTool.eraser ? (_eraserRadius(ctrl) * 2, true) : null;

  /// 消しゴムの半径(画像座標)。拡大していても画面上の大きさが変わらないよう、
  /// 拡大率で割る(拡大するほど細かく消せる)。
  double _eraserRadius(DocumentController ctrl) {
    final zoom = _visualZoom;
    return ctrl.eraserRadius(widget.page) / (zoom > 0 ? zoom : 1);
  }

  Widget _hoverTipOverlay(DocumentController ctrl, double scale) {
    if (_tipDiameter(ctrl) == null) return const SizedBox.shrink();
    const color = Color(0x4D8E8E93); // 消しゴムの円(灰色・半透明)
    return Positioned.fill(
      child: IgnorePointer(
        child: ValueListenableBuilder<Offset?>(
          valueListenable: _hoverPoint,
          builder: (context, point, _) {
            // 拡大率は浮かせている間にも変わるので、そのたびに求め直す。
            final tip = _tipDiameter(ctrl);
            if (point == null || tip == null) return const SizedBox.shrink();
            final (diameter, eraser) = tip;
            // 円が動くたびに、まわり(キャンバス全体の層)を描き直させない。
            return RepaintBoundary(
                child: CustomPaint(
              painter: _HoverTipPainter(
                center: point,
                diameter: diameter * scale,
                color: color,
                eraser: eraser,
                zoom: _transformationController.value.getMaxScaleOnAxis(),
              ),
            ));
          },
        ),
      ),
    );
  }

  /// キャンバス上のボタン(AI候補の採用/不採用など)に触れたポインタ。
  /// 描画や選択の操作には使わない。
  final Set<int> _overlayPointers = {};

  late final DocumentController _ctrl;

  /// 入力中の箱は、idで探す(他の端末の変更ややり直しで箱が入れ替わっても、つなぎ直せる)。
  String? _editingTextNoteId;
  TextNote? _editingTextNoteRef;
  TextNote? get _editingTextNote {
    final id = _editingTextNoteId;
    if (id == null) return null;
    for (final t in widget.page.textNotes) {
      if (t.id == id) return _editingTextNoteRef = t;
    }
    return _editingTextNoteRef;
  }

  TextEditingController? _textEditController;
  FocusNode? _textFocusNode;
  bool _newTextNoteWasEmpty = false;

  @override
  void initState() {
    super.initState();
    EditorCanvas._live[widget.page.id] = this;
    _ctrl = context.read<DocumentController>();
    _transformationController.addListener(_scheduleNativeInkConfig);
    widget.column?.addListener(_scheduleNativeInkConfig);
    widget.column?.multiTouch.addListener(_onColumnMultiTouch);
    DocumentController.inkFocus.addListener(_scheduleNativeInkConfig);
    widget.sharedZoom?._inkMembers.add(this);
    if (_followsPageView) {
      // ページをめくっても、前のページと同じ拡大縮小・位置で表示する。
      _ownTransform.value = Matrix4.copy(_ctrl.pageView.value);
      _ownTransform.addListener(_pushPageView);
      _ctrl.pageView.addListener(_pullPageView);
      _ctrl.canvasShell.addListener(_onCurrentPageChanged);
      _wasCurrentPage = _isCurrentPage;
      _pullPageView();
    }
    _loadImage();
  }

  /// ノート共通の表示位置(拡大縮小)に合わせるキャンバスか。見開き・無限ボードは除く。
  bool get _followsPageView =>
      widget.sharedZoom == null &&
      widget.column == null &&
      !widget.page.infiniteBoard;

  bool _wasCurrentPage = false;

  /// 縦スクロールで、ページが上下につながって見える表示か。
  bool get _continuousScroll => widget.column != null;

  int get _pageOffsetFromCurrent {
    final index = _ctrl.doc.pages.indexWhere((p) => p.id == widget.page.id);
    return index < 0 ? 0 : index - _ctrl.pageIndex;
  }

  bool get _isCurrentPage => _pageOffsetFromCurrent == 0;

  void _pushPageView() {
    // 縦スクロールでは、表示位置を決めるのは今のページだけ(前後のページは
    // 下端・上端に合わせた位置なので、それを共通の位置にしない)。
    if (_continuousScroll && !_isCurrentPage) return;
    if (_ctrl.pageView.value != _ownTransform.value) {
      _ctrl.pageView.value = Matrix4.copy(_ownTransform.value);
    }
  }

  void _pullPageView() {
    final next = Matrix4.copy(_ctrl.pageView.value);
    final offset = _continuousScroll ? _pageOffsetFromCurrent : 0;
    final zoom = next.getMaxScaleOnAxis();
    if (offset != 0 && zoom > 1.0) {
      // 拡大中の縦スクロール: 前のページは下端、次のページは上端を見せて、
      // ページの境目が切れずにつながるようにする(横の位置と倍率は共通)。
      final height = _zoomViewportSize.height;
      next.storage[13] = offset < 0 ? height * (1 - zoom) : 0.0;
    }
    if (_ownTransform.value != next) _ownTransform.value = next;
  }

  /// 縦スクロールで今のページが変わったら、新しく今のページになった方の位置を
  /// 共通の位置にし、ほかのページはそれに合わせ直す。
  void _onCurrentPageChanged() {
    if (!_continuousScroll) return;
    final current = _isCurrentPage;
    if (current == _wasCurrentPage) return;
    _wasCurrentPage = current;
    if (current) {
      _pushPageView();
    } else {
      _pullPageView();
    }
  }

  @override
  void didUpdateWidget(covariant EditorCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.column != widget.column) {
      oldWidget.column?.removeListener(_scheduleNativeInkConfig);
      widget.column?.addListener(_scheduleNativeInkConfig);
      oldWidget.column?.multiTouch.removeListener(_onColumnMultiTouch);
      widget.column?.multiTouch.addListener(_onColumnMultiTouch);
    }
    if (oldWidget.sharedZoom != widget.sharedZoom) {
      (oldWidget.sharedZoom?.controller ?? _ownTransform)
          .removeListener(_scheduleNativeInkConfig);
      _transformationController.addListener(_scheduleNativeInkConfig);
      oldWidget.sharedZoom?._inkMembers.remove(this);
      widget.sharedZoom?._inkMembers.add(this);
    }
    if (oldWidget.page.id != widget.page.id) {
      if (identical(EditorCanvas._live[oldWidget.page.id], this)) {
        EditorCanvas._live.remove(oldWidget.page.id);
      }
      EditorCanvas._live[widget.page.id] = this;
      _cancelTextPress();
      _textTouchPointer = -1;
      _textLayout = null;
      _textLayoutMessage = null;
      _textAnchor = null;
      _textExtent = null;
    }
  }

  @override
  void dispose() {
    if (identical(EditorCanvas._live[widget.page.id], this)) {
      EditorCanvas._live.remove(widget.page.id);
    }
    _commitEditingTextNote(notify: false);
    NativeInkBridge.instance.release(this);
    _laserTimer?.cancel();
    _hoverTimer?.cancel();
    _wheelSettleTimer?.cancel();
    _holdTimer?.cancel();
    _textPressTimer?.cancel();
    _pagePressTimer?.cancel();
    _circlePressTimer?.cancel();
    _closedExpiryTimer?.cancel();
    _textMessageTimer?.cancel();
    _hoverPoint.dispose();
    _settleAnimation.dispose();
    _transformationController.removeListener(_scheduleNativeInkConfig);
    widget.column?.removeListener(_scheduleNativeInkConfig);
    widget.column?.multiTouch.removeListener(_onColumnMultiTouch);
    DocumentController.inkFocus.removeListener(_scheduleNativeInkConfig);
    widget.sharedZoom?._inkMembers.remove(this);
    _ownTransform.removeListener(_pushPageView);
    _ctrl.pageView.removeListener(_pullPageView);
    _ctrl.canvasShell.removeListener(_onCurrentPageChanged);
    _ownTransform.dispose();
    _pointerCount = 0;
    _endErase();
    _disposeEraseBitmap();
    _liveStrokeRepaint.dispose();
    _eraseRepaint.dispose();
    _selDragTick.dispose();
    _image?.dispose();
    super.dispose();
  }

  void _startEditingTextNote(TextNote note, {required bool isNew}) {
    _commitEditingTextNote();
    _editingTextNoteId = note.id;
    _editingTextNoteRef = note;
    _selectedTextNote = note;
    _textFormatOpen = false;
    _ctrl.beginTextEdit(note, isNew: isNew);
    _ctrl.textEditCommitter = _commitEditingTextNote;
    _ctrl.textEditCheckpoint = _checkpointEditingTextNote;
    final controller = TextEditingController(text: note.text);
    _textEditController = controller;
    // 文字を打つたびに、枠の高さを文字に合わせる(Googleスライドの「テキストに合わせてサイズを変更」)。
    // あわせて、打った文字を箱に反映して保存を予約する(変換中でも入力欄は書き換えず、読むだけ)。
    controller.addListener(() {
      final current = _editingTextNote;
      if (current == null || _textEditController != controller) return;
      _ctrl.markTextEdited(current, controller.text);
      final fitted = _fittedTextRect(current, current.rect, controller.text);
      if (fitted != current.rect) setState(() => current.rect = fitted);
    });
    final focusNode = FocusNode();
    _textFocusNode = focusNode;
    _newTextNoteWasEmpty = isNew;
    // 前に作った箱も、編集を始めたら高さを文字に合わせる。
    note.rect = _fittedTextRect(note, note.rect, note.text);
    setState(() {});
    // 画面全体をラップするFocus(ページ送り用)が既にフォーカスを持っているため、
    // autofocusだけでは奪えない。次フレームで明示的にフォーカスを移す。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editingTextNoteId == note.id) {
        focusNode.requestFocus();
      }
    });
  }

  /// 元に戻す/やり直しの直前: 入力中の文字を1手として履歴に積む(入力は続ける)。
  void _checkpointEditingTextNote() {
    final note = _editingTextNote;
    final controller = _textEditController;
    if (note == null || controller == null) return;
    _ctrl.checkpointTextEdit(note, controller.text);
  }

  /// 元に戻す/やり直し・他の端末の変更で箱の文字が変わったとき、入力欄を合わせる。
  /// 変換中は入力欄を書き換えない(日本語入力の途中を壊さない)。
  void _syncEditorToNote(TextNote note) {
    final controller = _textEditController;
    if (controller == null || controller.text == note.text) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _textEditController != controller) return;
      final current = _editingTextNote;
      if (current == null ||
          controller.text == current.text ||
          controller.value.composing.isValid) {
        return;
      }
      controller.value = TextEditingValue(
        text: current.text,
        selection: TextSelection.collapsed(offset: current.text.length),
      );
    });
  }

  void _commitEditingTextNote({bool notify = true}) {
    final note = _editingTextNote;
    final controller = _textEditController;
    final focusNode = _textFocusNode;
    if (note == null || controller == null) return;
    _editingTextNoteId = null;
    _editingTextNoteRef = null;
    _textEditController = null;
    _textFocusNode = null;
    if (identical(_ctrl.textEditCommitter, _commitEditingTextNote)) {
      _ctrl.textEditCommitter = null;
      _ctrl.textEditCheckpoint = null;
    }
    final text = controller.text;
    if (_newTextNoteWasEmpty && text.trim().isEmpty) {
      if (_selectedTextNote?.id == note.id) _selectedTextNote = null;
    }
    _ctrl.endTextEdit(widget.page, note, text);
    controller.dispose();
    focusNode?.dispose();
    if (notify && mounted) setState(() {});
  }

  /// 文字の編集を終えて投げ縄に切り替え、その箱を選ぶ。空の箱は消えるので選ばない。
  void _finishTextEditToLasso(DocumentController ctrl) {
    final note = _editingTextNote;
    _commitEditingTextNote();
    ctrl.setTool(EditorTool.lasso);
    if (note != null && widget.page.textNotes.contains(note)) {
      setState(() {
        _sel = SelectionSet(texts: [note]);
        _resetSelectionFrame();
      });
    }
  }

  void _deleteEditingTextNote(TextNote note) {
    if (_selectedTextNote == note) _selectedTextNote = null;
    if (_editingTextNoteId == note.id) {
      _editingTextNoteId = null;
      _editingTextNoteRef = null;
      _textEditController?.dispose();
      _textFocusNode?.dispose();
      _textEditController = null;
      _textFocusNode = null;
      if (identical(_ctrl.textEditCommitter, _commitEditingTextNote)) {
        _ctrl.textEditCommitter = null;
        _ctrl.textEditCheckpoint = null;
      }
      // 入力の記録だけ閉じる(箱はこのあと削除する)。
      _ctrl.endTextEditDiscard();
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
      fitScale *
      _transformationController.value.getMaxScaleOnAxis() *
      _columnPinchFactor;

  /// 縦つなぎのピンチ中だけ、キャンバスの見た目を拡大している倍率(画面の長さ ÷ キャンバスの長さ)。
  /// ピンチを離すとキャンバスをその大きさで作り直すので、ふだんは1。
  double get _columnPinchFactor {
    final column = widget.column;
    if (column == null || column.layoutScale <= 0) return 1;
    return column.scale / column.layoutScale;
  }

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
      _rememberClosedStroke(ctrl, stroke);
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
    if ((e.position - start).distance > 12 ||
        e.timeStamp - time > const Duration(milliseconds: 400)) {
      return false;
    }
    if (ctrl.tool == EditorTool.sticker ||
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

  /// 表示位置は、ページめくりのアニメーション・上下バーの伸縮・回転などで
  /// フレームごとに変わりうる。ネイティブ描画が有効な間は、フレームごとに
  /// 計算し直して、変わったときだけ送る(同じ設定ならbridge側で何もしない)。
  void _scheduleNativeInkConfig() {
    if (!NativeInkBridge.supported || _nativeConfigQueued) return;
    _nativeConfigQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _nativeConfigQueued = false;
      if (!mounted) return;
      final config = _nativeInkConfig();
      NativeInkBridge.instance.configure(this, config);
      // 有効な間は次のフレームでも確かめる(フレームが来なければ何も起きない)。
      if (config != null) _scheduleNativeInkConfig();
    });
  }

  /// 表示中のページ位置とペン設定。ネイティブ描画を止める場合はnull。
  NativeInkConfig? _nativeInkConfig() {
    final ctrl = _ctrl;
    final focus = DocumentController.inkFocus.value;
    // スプリットスクリーンで、もう片方のノートを触っている間は受け持たない。
    if (focus != null && !identical(focus, ctrl)) return null;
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
    final highlighter = ctrl.tool == EditorTool.marker;
    return NativeInkConfig(
      origin: origin,
      scale: scale,
      clip: clip,
      board: board,
      // 蛍光ペンは確定後と同じ重ね方(乗算・ナイト表示ではスクリーン)で書く。
      blend: !highlighter || !ctrl.multiplyHighlights
          ? 'normal'
          : _night(ctrl)
              ? 'screen'
              : 'multiply',
      exclusions: [
        for (final r in InkExclusions.rects())
          if (r.overlaps(clip)) r,
      ],
      // ナイト表示では、確定後と同じ反転した色で書いている途中も描く。
      color: _night(ctrl)
          ? nightColor(Color(ctrl.currentColor)).toARGB32()
          : ctrl.currentColor,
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
    final column = widget.column;
    if (column != null) {
      // 縦スクロール: ページは画面より大きくレイアウトされるので、見えている範囲で切る。
      final rect = MatrixUtils.transformRect(
          viewportBox.getTransformTo(null), Offset.zero & viewportBox.size);
      final outer = column.viewportGlobalRect;
      return outer == null ? rect : rect.intersect(outer);
    }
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

  /// ネイティブで描き終えた線を採用する。
  ///
  /// 線のidは、Pencilが触れたときにネイティブ側が受け付けた通知(began)と
  /// 照合して登録済みのもの。Pencilがツールバーなどキャンバス外の部品に
  /// 触れた場合は、キャンバスが接触を受け取らず登録がないので採用しない。
  /// 色・ペンの種類は、書き始めの時点のものを使う(書いている途中で
  /// ツールを替えても線を失わない)。
  void _acceptNativeStroke(NativeInkStroke stroke, {required int retries}) {
    final bridge = NativeInkBridge.instance;
    if (!mounted) {
      bridge.takeStart(stroke.id);
      bridge.reject(stroke.id);
      return;
    }
    final start = bridge.takeStart(stroke.id);
    if (start == null) {
      if (retries > 0) {
        // 受け付けの照合より先に確定通知が届いた場合に備えて少し待つ。
        Future.delayed(const Duration(milliseconds: 32),
            () => _acceptNativeStroke(stroke, retries: retries - 1));
      } else {
        _nativeShapes.remove(stroke.id);
        bridge.reject(stroke.id);
      }
      return;
    }

    final ctrl = _ctrl;
    if (stroke.points.isEmpty) {
      _nativeShapes.remove(stroke.id);
      bridge.reject(stroke.id);
      return;
    }
    if ((widget.sharedZoom?._inkMembers.length ?? 0) > 1 &&
        _commitAcrossPages(ctrl, stroke, start)) {
      _commitNativeAfterPresented(stroke.id);
      return;
    }
    final style = start.style;
    final freehand = Stroke(
      id: newId(),
      color: start.color,
      width: stroke.width,
      isMarker: start.isMarker,
      kind: strokeKindFor(style.kind),
      points: stroke.points,
      pressures: stroke.pressures,
      ink: style.strokeStyle(stroke.spacing),
    );
    // 図形に直した表示を見せたまま離したときだけ、図形で保存する。
    final shape = _nativeShapes.remove(stroke.id);
    _commitStroke(
        ctrl,
        stroke.snapped && shape != null
            ? shape
            : (start.isMarker && style.straightLine
                ? StrokeShapeRecognizer.straightLine(freehand) ?? freehand
                : freehand));
    if (!freehand.isMarker) widget.onHandwritingChanged?.call();
    _commitNativeAfterPresented(stroke.id);
  }

  /// 見開きで描いた線を、通ったページごとに分けて保存する。
  /// 左のページから右のページへ続けて書いた線は、両方のページに入る。
  /// このページだけに収まる線ならfalse(ふつうに保存する)。
  bool _commitAcrossPages(
      DocumentController ctrl, NativeInkStroke stroke, NativeStrokeStart start) {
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
    final style = start.style;
    for (final (member, (mOrigin, mScale), indices) in runs) {
      final ratio = scale / mScale;
      final part = Stroke(
        id: newId(),
        color: start.color,
        width: stroke.width * ratio,
        isMarker: start.isMarker,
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
  /// 見える。線を保存したフレームのあとさらに2フレーム進め(描画パイプラインは
  /// 2段なので、そのころには線を含むフレームが画面に出ている)、すぐ消す。
  /// 半透明の線は重なっている間だけ濃く見えるため、待ちはこれ以上伸ばさない。
  /// (FrameTimingは数十〜数百msまとめて届くので、消す合図には使えない。)
  void _commitNativeAfterPresented(String id) {
    final bridge = NativeInkBridge.instance;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) async {
      for (var i = 0; i < 2; i++) {
        binding.scheduleFrame();
        await binding.endOfFrame;
      }
      bridge.commit(id);
    });
  }

  /// 図形ツール(自動): 描き終えた線を図形に直して置き、投げ縄に切り替えてその図形を選ぶ。
  /// 図形と判定できなければ、描いた線のまま置く(点だけのタップは何も置かない)。
  void _finishShapeDrawing(DocumentController ctrl, Stroke drawn) {
    if (drawn.points.length < 3) {
      setState(() {});
      return;
    }
    final shape = _shapeRecognizer.correct(
          drawn,
          minimumLength: widget.page.imageWidth * 0.03,
        ) ??
        drawn;
    ctrl.addStroke(widget.page, shape);
    ctrl.setTool(EditorTool.lasso);
    _selectedImageNote = null;
    setState(() {
      _sel = SelectionSet(strokes: [shape]);
      _resetSelectionFrame();
    });
  }

  /// 蛍光ペンの「直線で引く」がオンなら、描き終えた線を直線にする。
  Stroke _straightened(DocumentController ctrl, Stroke stroke) {
    if (!stroke.isMarker || !ctrl.currentPenStyle.straightLine) return stroke;
    return StrokeShapeRecognizer.straightLine(stroke) ?? stroke;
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
    NativeInkBridge.instance
        .showShape(id, outline, closed: closed, alpha: _shapeAlpha(ctrl));
  }

  /// 図形の不透明度。確定後のページの描画(PagePainter)と同じ規則。
  /// 図形は種類を保たないので、蛍光ペンだけ0.4、ほかは色のままで描かれる。
  double _shapeAlpha(DocumentController ctrl) =>
      Color(ctrl.currentColor).a * (ctrl.tool == EditorTool.marker ? 0.40 : 1);

  /// 補正後の図形を、ネイティブ側のプレビュー用の折れ線にする。
  (List<Offset>, bool) _shapePolyline(Stroke shape) =>
      StrokeShapeGeometry.polyline(shape);

  void _clearSelection() {
    _lasso = null;
    _lassoRectStart = null;
    _sel = SelectionSet();
    _selectionRect = null;
    _selFrame = null;
    _selDragFrame = null;
    _selHandle = null;
    _selDragStartPoint = null;
    _guides = const [];
    _draggingSelection = false;
    _selColorsOpen = false;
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
        EditorTool.view || EditorTool.laser => null,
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

  /// 縦つなぎで2本目の指が(どのページにでも)触れた: このキャンバスの描きかけ・長押し待ち・
  /// ページを動かす操作をやめる。2本指の操作(ピンチ・2本指タップ)はPageColumnが受け持つ。
  void _onColumnMultiTouch() {
    if (!mounted) return;
    _cancelPagePress();
    _cancelCirclePress();
    _cancelTextPress();
    _navigationPointer = -1;
    _navigationLast = null;
    _navigationDelta = Offset.zero;
    _navigationHandedOff = false;
    _navigationAlong = null;
    _scrollVelocity = null;
    _handoffVelocity = null;
    final hadEdit = _activePointer >= 0;
    if (hadEdit) {
      // 指の動きは以後無視する(離したときの後始末は、そのまま動く)。
      _activePointer = -1;
      _activePointerKind = null;
    }
    setState(_cancelInProgressPointerEdit);
  }

  void _cancelInProgressPointerEdit() {
    _endErase();
    _active = null;
    _cancelHold();
    _rubberStart = null;
    _rubberEnd = null;
    _downQuestion = null;
    _downTextNote = null;
    _downVocabulary = null;
    _downPosition = null;
    _lasso = null;
    _lassoRectStart = null;
    _selDragFrame = null;
    _selHandle = null;
    _selDragStartPoint = null;
    _guides = const [];
    _draggingSelection = false;
    _cancelStickerDrag();
    _cancelImageDrag();
    _cancelTextDrag();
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
      note.rotation = _imageDragStartRotation;
    }
    _imageDragMode = null;
    _imageDragStartRect = null;
    _imageDragStartPoint = null;
    _guides = const [];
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
      if (t.contains(imagePoint)) return t;
    }
    return null;
  }

  ImageNote? _imageNoteAt(Offset imagePoint) {
    for (final i in widget.page.imageNotes.reversed) {
      if (i.contains(imagePoint)) return i;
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
      // 画面上の位置で測る。localPositionは動かす中身の座標なので、拡大率で変わり、
      // 中身が動くたびにずれて、指と画面の動きが合わなくなる。
      _navigationLast = event.position;
      _navigationDelta = Offset.zero;
      _navigationHandedOff = false;
      _navigationAlong = null;
      _handoffVelocity = null;
      _navigationHandedOffDistance = 0;
      _navigationZoomedHandoff = false;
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
    _navigationLast = event.position;
    if (previous == null) return;
    final delta = event.position - previous;
    _scrollVelocity?.addPosition(event.timeStamp, event.position);
    final zoom = _transformationController.value.getMaxScaleOnAxis();
    final scroll = widget.onPanBy;
    void handOff(Offset d) {
      if (d.distanceSquared < 1e-6) return;
      _navigationHandedOff = true;
      _navigationHandedOffDistance += d.distance;
      (_handoffVelocity ??= VelocityTracker.withKind(event.kind))
          .addPosition(event.timeStamp, event.position);
      scroll!(d);
    }

    final horizontalTurn =
        widget.column == null && widget.pageSwipeAxis == Axis.horizontal;
    if (zoom > 1.01 || widget.page.infiniteBoard) {
      _navigationZoomedHandoff = true;
      final rest = _panCanvasBy(delta);
      // ページの端まで動かして残った分は、ページ送り(横)・スクロール(縦)へ回す。
      if (scroll != null) {
        handOff(horizontalTurn ? Offset(rest.dx, 0) : rest);
      }
    } else if (scroll != null) {
      if (!horizontalTurn) {
        handOff(delta);
      } else {
        // 横めくり: 横になぞり始めたら指についてくる。縦なぞりは動かさない。
        _navigationDelta += delta;
        if (_navigationAlong == null && _navigationDelta.distance > 10) {
          _navigationAlong =
              _navigationDelta.dx.abs() >= _navigationDelta.dy.abs() &&
                  _ctrl.writingFlag('gestureSwipePage', fallback: true);
          if (_navigationAlong!) handOff(Offset(_navigationDelta.dx, 0));
        } else if (_navigationAlong == true) {
          handOff(Offset(delta.dx, 0));
        }
      }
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
    final zoom = ui.lerpDouble(from.storage[0], to.storage[0], t)!;
    final next = Matrix4.copy(from)
      ..setEntry(0, 0, zoom)
      ..setEntry(1, 1, zoom)
      ..setTranslationRaw(
        ui.lerpDouble(from.storage[12], to.storage[12], t)!,
        ui.lerpDouble(from.storage[13], to.storage[13], t)!,
        0,
      );
    _transformationController.value = next;
  }

  /// 指で動かし始めるまでの距離(標準 touchSlop 18 → panSlop 36)を短くした設定。
  static const _panGestureSettings = DeviceGestureSettings(touchSlop: 3);

  /// 拡大中のページを動かす。ページの端で止まって動かせなかった縦の量を返す。
  Offset _panCanvasBy(Offset delta) {
    final current = _transformationController.value;
    final zoom = current.getMaxScaleOnAxis();
    if (widget.page.infiniteBoard) {
      // 無限フリーボードは、どこへでも指に合わせて(1:1で)動かせる。ページの端はない。
      _transformationController.value = Matrix4.copy(current)
        ..setTranslationRaw(
            current.storage[12] + delta.dx, current.storage[13] + delta.dy, 0);
      return Offset.zero;
    }
    if (zoom <= 1.0) return delta;
    final size = _zoomViewportSize;
    final minX = size.width * (1 - zoom);
    final minY = size.height * (1 - zoom);
    final tx = (current.storage[12] + delta.dx).clamp(minX, 0.0).toDouble();
    final ty = (current.storage[13] + delta.dy).clamp(minY, 0.0).toDouble();
    final next = Matrix4.copy(current)..setTranslationRaw(tx, ty, 0);
    _transformationController.value = next;
    return Offset(current.storage[12] + delta.dx - tx,
        current.storage[13] + delta.dy - ty);
  }

  void _endTouchNavigation(PointerEvent event) {
    final wasNavigationPointer = _navigationPointer == event.pointer;
    final delta = _navigationDelta;
    _navigationTouchPointers.remove(event.pointer);
    _navigationPointer = -1;
    _navigationLast = null;
    _navigationDelta = Offset.zero;
    _scrollVelocity = null;
    final handoff = _handoffVelocity;
    _handoffVelocity = null;
    if (wasNavigationPointer && widget.onPanEnd != null) {
      final handedOff = _navigationHandedOff;
      final distance = _navigationHandedOffDistance;
      final zoomedFirst = _navigationZoomedHandoff;
      _navigationHandedOff = false;
      _navigationHandedOffDistance = 0;
      _navigationZoomedHandoff = false;
      _navigationAlong = null;
      // はじきの速さは、ページ送り・スクロールに渡し始めてからの動きだけで測る。
      // 拡大中にページの中を速く動かして端に着いただけでは、ページをめくらない・足さない
      // (渡した距離が短いときは、はじきとは見なさず、近いページに合わせるだけ)。
      final flick = handedOff && (!zoomedFirst || distance >= minHandoffForFlick);
      widget.onPanEnd!(
          flick ? handoff?.getVelocity().pixelsPerSecond ?? Offset.zero : Offset.zero);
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
    _lastPencilAt = DateTime.now();
    if (event is PointerHoverEvent) {
      _lastPencilHoverAt = _lastPencilAt;
      _lastPencilHoverPos = event.position;
    } else {
      _lastPencilTouchAt = _lastPencilAt;
    }
    final activeTouchPointer =
        _activePointerKind == ui.PointerDeviceKind.touch ? _activePointer : -1;
    ctrl.recordPencilInput(contact: event is! PointerHoverEvent);
    if (activeTouchPointer < 0) return;

    // Pencil Proのhoverまたは初回接触より先に手が触れていても、
    // その指の描きかけを破棄してPencilを主入力へ即時昇格する。
    _rejectedPalmPointers.add(activeTouchPointer);
    setState(_cancelInProgressPointerEdit);
    _activePointer = -1;
    _activePointerKind = null;
    _pointerCount = 0;
  }

  /// 縦つなぎ: 触れたページを「いまのページ」にする(見開きと同じ)。取り消し・ページの全消去・
  /// 貼り付けなどが、画面の真ん中ではなく触れているページに効くように。
  /// ネイティブ描画の担当の切り替えは、書いている間は保留される(bridge側)。
  void _makeCurrentInColumn(DocumentController ctrl) {
    if (widget.column == null) return;
    final index = ctrl.doc.pages.indexWhere((p) => p.id == widget.page.id);
    if (index >= 0 && index != ctrl.pageIndex) ctrl.setPageIndex(index);
  }

  void _onPointerDown(
      PointerDownEvent e, DocumentController ctrl, double scale) {
    if (_overlayPointers.contains(e.pointer)) return;
    _makeCurrentInColumn(ctrl);
    if (_pageMenuPoint != null) setState(_closePageMenu);
    _armCirclePress(e, ctrl, scale);
    _armPagePress(e, scale);
    if (PerfLog.enabled && _isPencil(e)) {
      PerfLog.add(
          'PERF pencil down tool=${ctrl.tool.name} native=${_nativeInkHandles(ctrl)}');
    }
    _fingerGestureDown(e);
    final column = widget.column;
    if (column != null &&
        e.kind == ui.PointerDeviceKind.touch &&
        _f.downs.length >= 2) {
      // 縦つなぎ: 2本目の指が(別のページに)触れた。全ページの1本指の操作をやめ、
      // この指も1本指の操作にはしない(2本指の1つの操作としてPageColumnが扱う)。
      column.multiTouch.value++;
      _rejectedPalmPointers.add(e.pointer);
      return;
    }
    _recordPencilPresence(e, ctrl);
    _tapCandidates[e.pointer] = (e.position, e.timeStamp);
    if (_isPencil(e) && _textSelection != null) _clearTextSelection();

    if (_isPencil(e) && _nativeInkHandles(ctrl)) {
      // 線はネイティブ側が描く。ただしネイティブ側が受け付けない場合もあるので、
      // 受け付けた通知(began)を待ち、来なければFlutterで描く。
      _nativeInkPointers.add(e.pointer);
      _beginNativeHandshake(e, ctrl, scale);
      return;
    }
    _continuePointerDown(e, ctrl, scale);
  }

  /// ネイティブ描画が受け付けたかを確かめる間、入力を溜めておく。
  void _beginNativeHandshake(
      PointerDownEvent e, DocumentController ctrl, double scale) {
    final pending = _PendingNativeDown(e, scale);
    _nativePending[e.pointer] = pending;
    final start = NativeStrokeStart(
      color: ctrl.currentColor,
      style: ctrl.currentPenStyle,
      isMarker: ctrl.tool == EditorTool.marker,
    );
    final bridge = NativeInkBridge.instance;
    bridge.awaitTouch(e.timeStamp).then((id) {
      if (!identical(_nativePending[e.pointer], pending)) return;
      _nativePending.remove(e.pointer);
      if (id == null) {
        _fallBackToFlutterInk(pending);
        return;
      }
      bridge.registerStart(id, start);
      _nativeIdOfPointer[e.pointer] = id;
      // 確認中に指(ペン)がもう離れていたら、ここで後始末する。
      if (pending.later.any((ev) => ev is! PointerMoveEvent)) {
        _nativeInkPointers.remove(e.pointer);
        _nativeIdOfPointer.remove(e.pointer);
      }
    });
  }

  /// ネイティブ側が受け付けなかったPencilの入力を、Flutterの描画で続ける。
  /// 確認中に溜めた点も順に流し込むので、書き始めの部分も失われない。
  void _fallBackToFlutterInk(_PendingNativeDown pending) {
    _nativeInkPointers.remove(pending.down.pointer);
    if (!mounted) return;
    final ctrl = _ctrl;
    _continuePointerDown(pending.down, ctrl, pending.scale);
    for (final event in pending.later) {
      if (event is PointerMoveEvent) {
        _onPointerMove(event, ctrl, pending.scale);
      } else {
        _onPointerEnd(event, ctrl, pending.scale);
      }
    }
  }

  void _continuePointerDown(
      PointerDownEvent e, DocumentController ctrl, double scale) {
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
    if (ctrl.shouldRejectPointer(e.kind) ||
        _fingerNavigatesSticker(e, ctrl, scale) ||
        _viewToolTouch(e, ctrl)) {
      _rejectedPalmPointers.add(e.pointer);
      if (e.kind == ui.PointerDeviceKind.touch && _pencilJustUsed(e.position)) {
        if (PerfLog.enabled) PerfLog.add('PERF finger rejected as palm reason=$_palmReason');
        // Pencilで書いている最中・直後の指は手のひら。ページを動かさない。
        return;
      }
      if (e.kind == ui.PointerDeviceKind.touch) {
        // Pencilで書いている間の指: ふだんはページを動かし、文字の長押しで選択。
        if (_beginTextTouch(e, scale)) return;
        _startTouchNavigation(e);
      } else if (_viewToolTouch(e, ctrl)) {
        // 表示ツールのマウス・Pencilのドラッグも、ページを動かす。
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

  /// 表示ツール(読み取り専用を含む)の指: 書き込みはないので、動かす・ページを送る
  /// 操作(_startTouchNavigation)に回す。InteractiveViewer/PageColumnは指1本のドラッグを
  /// 受け取らない(二重に動かないように)。
  bool _viewToolTouch(PointerDownEvent e, DocumentController ctrl) =>
      ctrl.tool == EditorTool.view;

  /// 暗記付箋のツールで、Pencilを使っているときの指: 付箋に触れたら選ぶ・動かす・開く、
  /// 何もないところはページの移動にする(なぞって付箋を作るのはPencilだけ)。
  bool _fingerNavigatesSticker(
      PointerDownEvent e, DocumentController ctrl, double scale) {
    return e.kind == ui.PointerDeviceKind.touch &&
        ctrl.tool == EditorTool.sticker &&
        ctrl.palmRejectionActive &&
        _stickerAt(_toImagePoint(e.localPosition, scale)) == null;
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
        _cancelHold();
        _armHold(ctrl);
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
        _eraseLast = p;
        _erasing = true;
        ctrl.beginErase(widget.page);
        _prepareEraseBitmap(ctrl);
        final firstDamage =
            ctrl.eraseAlongQuiet(widget.page, p, p, _eraserRadius(ctrl));
        if (firstDamage != null) {
          _patchEraseBitmap(ctrl, firstDamage);
          _eraseRepaint.value++;
        }
      case EditorTool.lasso:
        final frame = _selFrame;
        final handle = frame == null
            ? null
            : hitFrameHandle(frame, p, _displayScale(scale),
                enabled: _selectionHandles, movePadding: 20);
        if (frame != null && handle != null) {
          // 枠の中=移動、四隅=拡大縮小、上のつまみ=回転。
          setState(() {
            _draggingSelection = true;
            _selHandle = handle;
            _selDragStartPoint = p;
            _selDragFrame = frame;
          });
        } else {
          final start = _clampToBoard(p);
          setState(() {
            _sel = SelectionSet();
            _selectionRect = null;
            _selFrame = null;
            if (ctrl.lassoRect) {
              _lassoRectStart = start;
              _lasso = _rectPolygon(start, start);
            } else {
              _lasso = [start];
            }
          });
        }
      case EditorTool.shape:
      case EditorTool.ruler:
        if (ctrl.tool == EditorTool.shape && ctrl.shapeAuto) {
          // Goodnotes: 手で描いた形を図形に直す。描いている間は普通の線。
          final start = _clampToBoard(p);
          _shapeDrawing = true;
          setState(() {
            _active = Stroke(
              id: newId(),
              color: ctrl.penColor,
              width: ctrl.strokeWidth(widget.page),
              isMarker: false,
              points: [start],
            );
          });
          break;
        }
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
        // 選んでいる(または編集中の)箱のつまみは、いつでも使える。
        // 編集中の箱の中は、カーソル移動などを TextField 自身に任せる(再編集開始による中断を防ぐ)。
        final current = _selectedTextNote;
        if (current != null && widget.page.textNotes.contains(current)) {
          final handle = _textHandleAt(current, p, scale);
          if (handle != null) {
            _beginTextDrag(current, handle, p);
            break;
          }
          if (current == _editingTextNote && current.contains(p)) break;
        }
        final hit = _textNoteAt(p);
        if (hit != null) {
          _downTextNote = hit;
          _downTextWasSelected = hit == _selectedTextNote;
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
          final handle = hitFrameHandle(
              FrameGeometry(selected.rect, selected.rotation),
              p,
              _displayScale(scale));
          if (handle != null) {
            _beginImageDrag(selected, handle, p);
            break;
          }
        }
        final hit = _imageNoteAt(p);
        if (hit != null) {
          setState(() => _selectedImageNote = hit);
          _beginImageDrag(hit, FrameHandle.move, p);
        } else {
          // Goodnotesと同じく、何もないところは選びを外すだけ(枠も引かない)。
          setState(() => _selectedImageNote = null);
        }
      case EditorTool.laser:
        setState(() => _laserTrail = [p]);
      case EditorTool.view:
        break;
    }
  }

  void _beginImageDrag(ImageNote note, FrameHandle handle, Offset p) {
    _imageDragMode = handle;
    _imageDragStartRect = note.rect;
    _imageDragStartRotation = note.rotation;
    _imageDragStartPoint = p;
  }

  void _beginTextDrag(TextNote note, FrameHandle handle, Offset p) {
    _textDragNote = note;
    _textDragMode = handle;
    _textDragStartRect = note.rect;
    _textDragStartRotation = note.rotation;
    _textDragStartFontSize = note.fontSize;
    _textDragStartPoint = p;
  }

  /// 選んでいるテキストボックスで使うつまみ: 四隅(文字ごと拡大縮小)・左右の辺(幅)・回転。
  /// 高さは文字に合わせて決まるので、上下の辺のつまみは無い(Googleスライドと同じ)。
  static const _textHandles = {
    FrameHandle.rotate,
    ...frameCornerHandles,
    FrameHandle.left,
    FrameHandle.right,
  };

  /// 選んでいる箱のつまみ・(編集中は)枠への当たり判定。回していても、回転を戻した座標で判定する。
  /// 編集中の箱の中は文字の入力に任せる。選んだだけの箱は、本体を押して動かす。
  FrameHandle? _textHandleAt(TextNote note, Offset p, double scale) {
    final g = FrameGeometry(note.rect, note.rotation);
    final ds = _displayScale(scale);
    final handle = hitFrameHandle(g, p, ds, enabled: _textHandles);
    if (handle != null) return handle;
    if (note == _editingTextNote) {
      final local = g.toLocal(p);
      final band = 12 / ds;
      final r = note.rect;
      if (r.inflate(band).contains(local) &&
          !r.deflate(band / 3).contains(local)) {
        return FrameHandle.move;
      }
    }
    return null;
  }

  /// ドラッグ中の箱を更新する。移動はそろえ線に吸い付き、角は文字ごと同じ比率で拡大縮小、
  /// 左右の辺は幅だけ変え、高さは文字に合わせ直す(止まっている側は動かない)。回転は15°ごとに吸い付く。
  void _applyTextDrag(TextNote note, Offset p, double scale) {
    final mode = _textDragMode!;
    final startRect = _textDragStartRect!;
    final start = FrameGeometry(startRect, _textDragStartRotation);
    final from = _textDragStartPoint!;
    final to = mode == FrameHandle.move ? p : _clampToBoard(p);
    final next =
        _dragFrameSnapped(start, mode, from, to, scale, excludeText: note);
    if (mode == FrameHandle.move) {
      note.rect = _clampedMove(next.rect);
      return;
    }
    if (mode == FrameHandle.rotate) {
      note.rotation = next.rotation;
      return;
    }
    final base = _ctrl.textFontSize(widget.page);
    var fontSize = _textDragStartFontSize;
    var width = next.rect.width;
    if (frameCornerHandles.contains(mode)) {
      final k = (width / startRect.width)
          .clamp(base * 6 / 18 / fontSize, base * 108 / 18 / fontSize)
          .toDouble();
      width = startRect.width * k;
      fontSize = _textDragStartFontSize * k;
    } else {
      width = math.max(width, fontSize * 2);
    }
    note.fontSize = fontSize;
    final text = note == _editingTextNote
        ? (_textEditController?.text ?? note.text)
        : note.text;
    final height =
        _fittedTextRect(note, Rect.fromLTWH(0, 0, width, 1), text).height;
    note.rect = _anchoredTextRect(start, mode, width, height);
  }

  /// 幅 [width]・高さ [height] にした枠。動かしていない側(角なら対角、辺なら反対の辺と上)が
  /// ページ上で動かないように、回転も考えて位置を直す。
  Rect _anchoredTextRect(
      FrameGeometry start, FrameHandle mode, double width, double height) {
    final r = start.rect;
    final movesLeft = mode == FrameHandle.left ||
        mode == FrameHandle.topLeft ||
        mode == FrameHandle.bottomLeft;
    final movesTop =
        mode == FrameHandle.topLeft || mode == FrameHandle.topRight;
    final fixed =
        Offset(movesLeft ? r.right : r.left, movesTop ? r.bottom : r.top);
    final next = Rect.fromLTWH(
      movesLeft ? fixed.dx - width : fixed.dx,
      movesTop ? fixed.dy - height : fixed.dy,
      width,
      height,
    );
    if (start.rotation == 0) return next;
    final now = FrameGeometry.rotateAround(fixed, next.center, start.rotation);
    return next.shift(start.toPage(fixed) - now);
  }

  /// 枠 [r] を [handle] で動かしているときの吸い付き(中身は selection_frame.dart の [snapFrame])。
  /// 相手はページの端と中央、ほかのテキストボックス、回していない画像の端と中央。
  Rect _snapRect(
    Rect r,
    FrameHandle handle,
    double scale, {
    TextNote? excludeText,
    ImageNote? excludeImage,
    SelectionSet? excludeSelection,
  }) {
    // 動かしている本人(投げ縄で選んだものも含む)には吸い付かない。
    final targets = [
      for (final t in widget.page.textNotes)
        if (t != excludeText &&
            !(excludeSelection?.texts.contains(t) ?? false) &&
            t.rotation == 0)
          t.rect,
      for (final i in widget.page.imageNotes)
        if (i != excludeImage &&
            !(excludeSelection?.images.contains(i) ?? false) &&
            i.rotation == 0)
          i.rect,
    ];
    final snapped = snapFrame(
      r,
      handle,
      targets,
      Size(widget.page.imageWidth.toDouble(),
          widget.page.imageHeight.toDouble()),
      frameSnapPixels / _displayScale(scale),
    );
    _guides = snapped.lines;
    return snapped.rect;
  }

  /// 枠 [start] を [handle] でドラッグしたときの枠(そろえ線の吸い付きつき)。
  /// 移動は回した枠の外接矩形、角の拡大縮小は(回していないとき)動かす角を、そろえ線へ吸い付ける。
  FrameGeometry _dragFrameSnapped(
    FrameGeometry start,
    FrameHandle handle,
    Offset from,
    Offset to,
    double scale, {
    ImageNote? excludeImage,
    TextNote? excludeText,
    SelectionSet? excludeSelection,
  }) {
    final raw = dragFrame(start, handle, from, to);
    if (handle == FrameHandle.rotate) {
      _guides = const [];
      return raw;
    }
    if (handle == FrameHandle.move) {
      final b = raw.bounds;
      final snapped = _snapRect(b, handle, scale,
          excludeImage: excludeImage,
          excludeText: excludeText,
          excludeSelection: excludeSelection);
      return raw.copyWith(rect: raw.rect.shift(snapped.topLeft - b.topLeft));
    }
    if (start.rotation == 0 &&
        (handle == FrameHandle.left || handle == FrameHandle.right)) {
      // 左右の辺は幅だけ変える(辺を、そろえ線へ吸い付ける)。
      return raw.copyWith(
          rect: _snapRect(raw.rect, handle, scale,
              excludeImage: excludeImage,
              excludeText: excludeText,
              excludeSelection: excludeSelection));
    }
    if (start.rotation != 0 || !frameCornerHandles.contains(handle)) {
      _guides = const [];
      return raw;
    }
    // 比率を保つので、吸い付いた角をつまみの位置として、もう一度枠を求める。
    final snapped = _snapRect(raw.rect, handle, scale,
        excludeImage: excludeImage,
        excludeText: excludeText,
        excludeSelection: excludeSelection);
    final cornerBefore = switch (handle) {
      FrameHandle.topLeft => raw.rect.topLeft,
      FrameHandle.topRight => raw.rect.topRight,
      FrameHandle.bottomLeft => raw.rect.bottomLeft,
      _ => raw.rect.bottomRight,
    };
    final cornerAfter = switch (handle) {
      FrameHandle.topLeft => snapped.topLeft,
      FrameHandle.topRight => snapped.topRight,
      FrameHandle.bottomLeft => snapped.bottomLeft,
      _ => snapped.bottomRight,
    };
    final result =
        dragFrame(start, handle, from, to + (cornerAfter - cornerBefore));
    // 比率を保った結果とずれた線は出さない。
    final rr = result.rect;
    bool matches(GuideLine l) {
      final values = l.vertical
          ? [rr.left, rr.center.dx, rr.right]
          : [rr.top, rr.center.dy, rr.bottom];
      return values.any((v) => (v - l.at).abs() < 0.01);
    }

    _guides = _guides.where(matches).toList();
    return result;
  }

  /// テキストボックスの中の余白・文字のスタイルは text_note_style.dart で決める(PDF・サムネイルと共通)。
  double _textPadding(TextNote t) => t.padding;

  TextStyle _textStyle(TextNote t, double scale) => t.style(scale);

  StrutStyle _textStrut(TextNote t, double scale) => t.strut(scale);

  /// 横幅はそのままで、高さを文字に合わせた枠(画像座標)。
  Rect _fittedTextRect(TextNote t, Rect r, String text) {
    final pad = _textPadding(t);
    final painter = TextPainter(
      text: TextSpan(text: text.isEmpty ? ' ' : text, style: _textStyle(t, 1)),
      strutStyle: _textStrut(t, 1),
      textAlign: t.textAlign,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: math.max(1, r.width - pad * 2));
    var height = painter.height;
    // 最後が改行のときは、次の行のぶんも空ける(カーソルがはみ出さないように)。
    if (text.endsWith('\n')) height += t.fontSize * 1.25;
    painter.dispose();
    return Rect.fromLTWH(r.left, r.top, r.width, height + pad * 2);
  }

  /// テキストボックスのドラッグを、元の位置・大きさに戻して中断する。
  void _cancelTextDrag() {
    final note = _textDragNote;
    final rect = _textDragStartRect;
    if (note != null && rect != null) {
      note.rect = rect;
      note.rotation = _textDragStartRotation;
      note.fontSize = _textDragStartFontSize;
    }
    _textDragNote = null;
    _textDragMode = null;
    _textDragStartRect = null;
    _textDragStartPoint = null;
    _guides = const [];
  }

  void _onPointerMove(
      PointerMoveEvent e, DocumentController ctrl, double scale) {
    if (_overlayPointers.contains(e.pointer)) return;
    _trackPagePress(e);
    _trackCirclePress(e);
    _fingerGestureMove(e);
    final tapStart = _tapCandidates[e.pointer];
    if (tapStart != null && (e.position - tapStart.$1).distance > 12) {
      _tapCandidates.remove(e.pointer);
    }
    if (_nativeInkPointers.contains(e.pointer)) {
      _nativePending[e.pointer]?.later.add(e);
      return;
    }
    if (_pendingStylusPointers.contains(e.pointer)) {
      if (!_stylusIsInContact(e)) return;
      _pendingStylusPointers.remove(e.pointer);
      _beginPointerEdit(e, ctrl, scale);
    }
    if (e.pointer == _textTouchPointer) {
      _moveTextTouch(_toImagePoint(e.localPosition, scale), scale);
      return;
    }
    if (_rejectedPalmPointers.contains(e.pointer)) {
      _trackTextPress(e);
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
        if (_holdBase != null) {
          _adjustHeldShape(point);
          return;
        }
        stabilizer.add(InkSample(point.dx, point.dy, _pressureOf(e)));
        final still = _lastStillPoint;
        if (still == null ||
            (point - still).distance > 2.5 / _displayScale(scale)) {
          // 描き終わりで止めたかどうかの判定(図形補正)に使う。
          _lastStillPoint = point;
          _lastStrokeMoveTime = e.timeStamp;
          _armHold(ctrl);
        }
        _replaceActiveCenterline(
            active, stabilizer.centerline(finished: false));
        // キャンバス全体をbuildせず、描画中の線だけを再描画する。
        _liveStrokeRepaint.value++;
      case EditorTool.eraser:
        // 前の位置から今の位置までの間も消す(速く動かしても線を飛ばさない)。
        final last = _eraseLast ?? p;
        _eraseLast = p;
        if (_erasing) {
          final damage =
              ctrl.eraseAlongQuiet(widget.page, last, p, _eraserRadius(ctrl));
          if (damage != null) {
            _patchEraseBitmap(ctrl, damage);
            _eraseRepaint.value++;
          }
        }
      case EditorTool.lasso:
        if (_draggingSelection) {
          final start = _selFrame;
          final handle = _selHandle;
          final from = _selDragStartPoint;
          if (start != null && handle != null && from != null) {
            // ドラッグ中は見た目だけ変える。データは離したときに1回で確定する。
            final to = handle == FrameHandle.move ? p : _clampToBoard(p);
            // 画面全体は作り直さず、選んだものの見た目だけを更新する。
            _selDragFrame = _dragFrameSnapped(start, handle, from, to, scale,
                excludeSelection: _sel);
            _selDragTick.fire();
          }
        } else if (_lasso != null) {
          final imgP = _clampToBoard(p);
          final rectStart = _lassoRectStart;
          if (rectStart != null) {
            setState(() => _lasso = _rectPolygon(rectStart, imgP));
          } else if ((imgP - _lasso!.last).distance >= 2.0 / scale) {
            setState(() => _lasso!.add(imgP));
          }
        }
      case EditorTool.shape:
        final drawing = _active;
        if (_shapeDrawing && drawing != null) {
          final point = _clampToBoard(p);
          if ((point - drawing.points.last).distance > 0.75 / _displayScale(scale)) {
            drawing.points.add(point);
            _liveStrokeRepaint.value++;
          }
        } else if (_rubberStart != null) {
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
        final dragNote = _textDragNote;
        final downText = _downTextNote;
        if (dragNote != null && _textDragMode != null) {
          setState(() => _applyTextDrag(dragNote, p, scale));
        } else if (downText != null) {
          if ((p - _downPosition!).distance > 12 / scale) {
            // 編集していないテキストボックスは、押してそのまま動かすと移動する(選ばれる)。
            _downTextNote = null;
            if (downText != _editingTextNote) _commitEditingTextNote();
            _selectedTextNote = downText;
            _beginTextDrag(downText, FrameHandle.move, _downPosition!);
            setState(() => _applyTextDrag(downText, p, scale));
          }
        } else if (_rubberStart != null) {
          setState(() => _rubberEnd = _clampToBoard(p));
        }
      case EditorTool.image:
        final mode = _imageDragMode;
        final note = _selectedImageNote;
        final startRect = _imageDragStartRect;
        final from = _imageDragStartPoint;
        if (mode != null && note != null && startRect != null && from != null) {
          setState(() {
            final start = FrameGeometry(startRect, _imageDragStartRotation);
            final to = mode == FrameHandle.move ? p : _clampToBoard(p);
            final next = _dragFrameSnapped(start, mode, from, to, scale,
                excludeImage: note);
            note.rect =
                mode == FrameHandle.move ? _clampedMove(next.rect) : next.rect;
            note.rotation = next.rotation;
          });
        } else if (_rubberStart != null) {
          setState(() => _rubberEnd = _clampToBoard(p));
        }
      case EditorTool.laser:
        final trail = _laserTrail;
        if (trail != null) setState(() => trail.add(p));
      case EditorTool.view:
        break;
    }
  }

  Offset? _imagePointAtGlobal(Offset global) {
    final box = _canvasKey.currentContext?.findRenderObject();
    final size = _canvasViewportSize;
    if (box is! RenderBox || !box.attached || size.isEmpty) return null;
    final p = _toImagePoint(
        box.globalToLocal(global), _fitScale(size.width, size.height));
    return _boardBounds.contains(p) ? p : null;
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

  void _onPointerEnd(PointerEvent e, DocumentController ctrl, double scale) {
    if (_overlayPointers.remove(e.pointer)) {
      _tapCandidates.remove(e.pointer);
      return;
    }
    if (e.pointer == _circlePressPointer) _cancelCirclePress();
    _cancelPagePressIf(e.pointer);
    if (_circlePressFired.remove(e.pointer) &&
        _nativeInkPointers.remove(e.pointer)) {
      // ネイティブで書いたPencilの長押し: 点の線は届いても、採用しない。
      _nativePending.remove(e.pointer);
      final id = _nativeIdOfPointer.remove(e.pointer);
      if (id != null) NativeInkBridge.instance.takeStart(id);
      _fingerGestureEnd(e);
      _tapCandidates.remove(e.pointer);
      return;
    }
    if (_pagePressFired.remove(e.pointer)) {
      // 長押しメニューを出した指: 離しても、描く・選ぶ・文字を作るなどはしない。
      _fingerGestureEnd(e);
      _tapCandidates.remove(e.pointer);
      if (_rejectedPalmPointers.remove(e.pointer)) {
        _endTouchNavigation(e);
      } else {
        if (_pointerCount > 0) _pointerCount--;
        if (e.pointer == _activePointer) {
          _activePointer = -1;
          _activePointerKind = null;
        }
      }
      return;
    }
    _fingerGestureEnd(e);
    final revealedSticker = _handleStickerTap(e, ctrl, scale);
    final waiting = _nativePending[e.pointer];
    if (waiting != null) {
      // ネイティブ側の返事待ち。受け付けられなかったときに流し込むので溜めておく。
      waiting.later.add(e);
      return;
    }
    _nativeIdOfPointer.remove(e.pointer);
    if (_nativeInkPointers.remove(e.pointer)) return;
    if (_pendingStylusPointers.remove(e.pointer)) return;
    if (e.pointer == _textTouchPointer) {
      _rejectedPalmPointers.remove(e.pointer);
      _navigationTouchPointers.remove(e.pointer);
      _endTextTouch();
      return;
    }
    if (_rejectedPalmPointers.remove(e.pointer)) {
      if (e.pointer == _textPressPointer) {
        // 長押しになる前に離した(タップ)なら、選択を解除する。
        final tapped = _textPressTimer?.isActive == true;
        _cancelTextPress();
        if (tapped && _textSelection != null) _clearTextSelection();
      }
      _endTouchNavigation(e);
      return;
    }
    if (_pointerCount > 0) _pointerCount--;
    if (e.pointer != _activePointer) return;
    _activePointer = -1;
    _activePointerKind = null;
    _endErase();

    if (_shapeDrawing) {
      _shapeDrawing = false;
      final drawn = _active;
      _active = null;
      if (drawn != null) _finishShapeDrawing(ctrl, drawn);
    }
    final active = _active;
    if (active != null && revealedSticker) {
      // 付箋をめくるための指タップは、点として書き込まない。
      _active = null;
      _inkStabilizer = null;
      _lastStillPoint = null;
    } else if (active != null) {
      // 離した瞬間のイベントは筆圧0なので点として加えず、確定だけ行う。
      final heldShape = _holdBase != null;
      _cancelHold();
      final stabilizer = _inkStabilizer;
      if (stabilizer != null && !heldShape) {
        _replaceActiveCenterline(active, stabilizer.centerline(finished: true));
      }
      _active = null;
      _inkStabilizer = null;
      _lastStillPoint = null;
      final held = e.timeStamp - (_lastStrokeMoveTime ?? e.timeStamp) >=
          const Duration(milliseconds: 280);
      final corrected = heldShape
          ? null
          : ctrl.shapeCorrectionEnabled && ctrl.currentPenStyle.holdToShape && held
              ? _shapeRecognizer.correct(
                  active,
                  minimumLength: widget.page.imageWidth * 0.045,
                )
              : null;
      _lastStrokeMoveTime = null;
      _commitStroke(ctrl,
          corrected ?? (heldShape ? active : _straightened(ctrl, active)));
      if (!active.isMarker) widget.onHandwritingChanged?.call();
    }

    if (_draggingSelection) {
      _draggingSelection = false;
      final from = _selFrame;
      final to = _selDragFrame;
      _selDragFrame = null;
      _selHandle = null;
      _selDragStartPoint = null;
      _guides = const [];
      if (from != null && to != null && to != from && _sel.isNotEmpty) {
        // 1回の操作として確定する(元に戻すも1回で戻る)。手書き・画像・テキストがまとめて動く。
        ctrl.transformSelection(widget.page, _sel, from, to);
        _selFrame = to;
        _selectionRect = to.bounds;
        _selRevision = ctrl.pageRevision(widget.page.id);
      }
      setState(() {});
    }

    final lasso = _lasso;
    if (lasso != null) {
      _lasso = null;
      _lassoRectStart = null;
      _selectIn(lasso);
    }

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

    final dragText = _textDragNote;
    if (dragText != null) {
      final startRect = _textDragStartRect;
      _textDragNote = null;
      _textDragMode = null;
      _textDragStartRect = null;
      _textDragStartPoint = null;
      _guides = const [];
      if (startRect != null) {
        _ctrl.commitTextNoteRect(dragText, startRect,
            oldRotation: _textDragStartRotation,
            oldFontSize: _textDragStartFontSize);
      }
      setState(() {});
    }

    final downText = _downTextNote;
    if (downText != null) {
      _downTextNote = null;
      if (_downTextWasSelected) {
        // 選んである箱をもう一度タップ=編集。
        _startEditingTextNote(downText, isNew: false);
      } else {
        // 1回目のタップは選ぶだけ(枠とメニューを出す。キーボードは出さない)。
        _commitEditingTextNote();
        setState(() {
          _selectedTextNote = downText;
          _textFormatOpen = false;
        });
      }
    }

    final downVocabulary = _downVocabulary;
    if (downVocabulary != null) {
      _downVocabulary = null;
      widget.onVocabularyTap?.call(downVocabulary);
    }

    if (_imageDragMode != null) {
      final note = _selectedImageNote;
      final startRect = _imageDragStartRect;
      final mode = _imageDragMode;
      _imageDragMode = null;
      _imageDragStartRect = null;
      _imageDragStartPoint = null;
      _guides = const [];
      if (note != null && mode == FrameHandle.rotate) {
        _ctrl.commitImageNoteRotation(note, _imageDragStartRotation);
      } else if (note != null && startRect != null) {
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
      }
      if (rect.width >= minSize && rect.height >= minSize) {
        if (ctrl.tool == EditorTool.sticker) {
          final sticker = ctrl.addSticker(widget.page, _clampedMove(rect));
          setState(() => _selectedSticker = sticker);
        } else if (ctrl.tool == EditorTool.text && _editingTextNote != null) {
          // Goodnotes: 文字を入れ終えたら(ほかの所をタップ)投げ縄に戻り、その箱が選ばれる。
          _finishTextEditToLasso(ctrl);
        } else if (ctrl.tool == EditorTool.text) {
          final note = ctrl.addTextNote(widget.page, rect);
          // 高さは1行ぶん(文字に合わせる)。横幅は引いた幅のまま。
          note.rect = _clampedMove(_fittedTextRect(note, rect, ''));
          _startEditingTextNote(note, isNew: true);
        } else if (ctrl.tool == EditorTool.question) {
          final marker = ctrl.addQuestionMarker(widget.page, rect);
          widget.onQuestionTap(marker);
        }
      } else {
        setState(() {});
      }
    }
  }

  /// 四角の投げ縄の囲み(対角の2点から4点の多角形を作る。最後に始点へ戻る)。
  List<Offset> _rectPolygon(Offset a, Offset b) =>
      [a, Offset(b.dx, a.dy), b, Offset(a.dx, b.dy), a];

  /// 投げ縄の多角形で選ぶ。手書きは1点でも中に入っているもの、画像・テキストは枠の中心が中に入っているもの
  /// (付箋と質問マーカーは選ばない)。設定でオフにした種類と、ロック・非表示の層は選ばない。
  void _selectIn(List<Offset> polygon) {
    final ctrl = _ctrl;
    final settings = widget.page.layerSettings;
    bool usable(PageLayer layer) =>
        settings.isVisible(layer) && !settings.isLocked(layer);
    _sel = SelectionSet();
    _selectionRect = null;
    _selFrame = null;
    if (polygon.length >= 3) {
      if (ctrl.lassoPicksStrokes) {
        for (final s in widget.page.strokes) {
          if (s.points.any((pt) => _inPolygon(pt, polygon))) {
            _sel.strokes.add(s);
          }
        }
      }
      if (ctrl.lassoPicksImages && usable(PageLayer.images)) {
        for (final i in widget.page.imageNotes) {
          if (_inPolygon(i.rect.center, polygon)) _sel.images.add(i);
        }
      }
      if (ctrl.lassoPicksTexts && usable(PageLayer.text)) {
        for (final t in widget.page.textNotes) {
          if (_inPolygon(t.rect.center, polygon)) _sel.texts.add(t);
        }
      }
    }
    _resetSelectionFrame();
    if (mounted) setState(() {});
  }

  /// 選んだものの外接矩形に枠を合わせ直す。
  void _resetSelectionFrame() {
    _selectionRect = _sel.bounds();
    _selFrame = _selectionRect == null ? null : FrameGeometry(_selectionRect!);
    _selRevision = _ctrl.pageRevision(widget.page.id);
  }

  /// 枠で使うつまみ(移動・回転・四隅)。テキストも回せる。
  Set<FrameHandle> get _selectionHandles => frameDefaultHandles;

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

  /// いま選んでいるもの。投げ縄の選択、なければ写真ツールで選んだ画像。
  SelectionSet? get _activeSelection {
    if (_sel.isNotEmpty) return _sel;
    final note = _selectedImageNote;
    if (note != null && widget.page.imageNotes.contains(note)) {
      return SelectionSet(images: [note]);
    }
    // 文字を打っている間は、⌘C などは TextField に任せる。
    final text = _selectedTextNote;
    if (text != null &&
        _editingTextNote == null &&
        widget.page.textNotes.contains(text)) {
      return SelectionSet(texts: [text]);
    }
    return null;
  }

  /// 選択を [next] に入れ替える(写真ツールなら画像1枚、投げ縄なら枠も合わせ直す)。
  void _adoptSelection(SelectionSet next) {
    setState(() {
      if (_ctrl.tool == EditorTool.image) {
        _selectedImageNote = next.images.isEmpty ? null : next.images.first;
      } else if (_ctrl.tool == EditorTool.text) {
        _selectedTextNote = next.texts.isEmpty ? null : next.texts.first;
      } else {
        _sel = next;
        _resetSelectionFrame();
        if (next.isEmpty) _clearSelection();
      }
    });
  }

  void _dropSelection() {
    setState(() {
      if (_ctrl.tool == EditorTool.image) {
        _selectedImageNote = null;
        _imageDragMode = null;
        _imageDragStartRect = null;
        _imageDragStartPoint = null;
      } else if (_ctrl.tool == EditorTool.text) {
        _selectedTextNote = null;
        _textFormatOpen = false;
      } else {
        _clearSelection();
      }
    });
  }

  bool _copyActive({bool cut = false}) {
    final sel = _activeSelection;
    if (sel == null) return false;
    if (cut) {
      _ctrl.cutSelection(widget.page, sel);
      _dropSelection();
    } else {
      _ctrl.copySelection(widget.page, sel);
    }
    return true;
  }

  bool _duplicateActive() {
    final sel = _activeSelection;
    if (sel == null) return false;
    _adoptSelection(_ctrl.duplicateSelection(widget.page, sel));
    return true;
  }

  bool _selectAllActive() {
    final ctrl = _ctrl;
    final settings = widget.page.layerSettings;
    bool usable(PageLayer layer) =>
        settings.isVisible(layer) && !settings.isLocked(layer);
    final all = SelectionSet(
      strokes: usable(PageLayer.handwriting) ? widget.page.strokes : const [],
      images: usable(PageLayer.images) ? widget.page.imageNotes : const [],
      texts: usable(PageLayer.text) ? widget.page.textNotes : const [],
    );
    if (all.isEmpty) return false;
    _commitEditingTextNote();
    ctrl.setTool(EditorTool.lasso);
    setState(() {
      _selectedImageNote = null;
      _selectedTextNote = null;
      _sel = all;
      _resetSelectionFrame();
    });
    return true;
  }

  bool _deselectActive() {
    if (_activeSelection == null) return false;
    _dropSelection();
    return true;
  }

  bool _deleteActive() {
    final sel = _activeSelection;
    if (sel == null) return false;
    _ctrl.deleteSelection(widget.page, sel);
    _dropSelection();
    return true;
  }

  /// 選んだ手書きを文字に読み取って、テキストボックスに置き換える。
  Future<void> _convertActiveToText() async {
    final sel = _activeSelection;
    if (sel == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final note = await withLoadingDialog(
      context,
      '文字に変換しています…',
      () => _ctrl.convertSelectionToText(
        widget.page,
        sel,
        HandwritingRecognitionService().recognizePng,
      ),
    );
    if (!mounted) return;
    if (note == null) {
      messenger.showSnackBar(
          const SnackBar(content: Text('文字に変換できませんでした')));
      return;
    }
    _dropSelection();
  }

  void _reorderActive({required bool toFront}) {
    final sel = _activeSelection;
    if (sel == null) return;
    _ctrl.reorderSelection(widget.page, sel, toFront: toFront);
    setState(() {});
  }

  /// 選んだ範囲を画像にして、共有シート(「画像を保存」など)に渡す。
  Future<void> _saveActiveAsImage() async {
    final sel = _activeSelection;
    if (sel == null) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final png = await _ctrl.renderSelectionImage(widget.page, sel);
      if (png == null) return;
      final dir = await getTemporaryDirectory();
      final file = File(
          '${dir.path}/selection_${DateTime.now().millisecondsSinceEpoch}.png');
      await file.writeAsBytes(png);
      if (!mounted) return;
      // iPadの共有シートは出す位置が要る。選択範囲のあるページの枠を基準にする。
      await shareFilesWithOrigin(
        files: [XFile(file.path, mimeType: 'image/png')],
        context: _canvasKey.currentContext ?? context,
      );
    } catch (error) {
      debugPrint('画像として保存: $error');
      messenger.showSnackBar(const SnackBar(content: Text('画像を作れませんでした')));
    }
  }

  void _recolorSelection(int color) {
    _ctrl.recolorSelection(widget.page, _sel, color);
    setState(() {});
  }

  /// このページのキャンバスが作り直されるきっかけ: 画面の枠([DocumentController.canvasShell]。
  /// ツールや設定の変更を含む)と、このページの中身の変更。
  /// ほかのページの手書き・消しゴム・移動では作り直さない。
  Listenable? _changes;
  String? _changesPageId;

  Listenable _changesFor(DocumentController ctrl) {
    final id = widget.page.id;
    if (_changes == null || _changesPageId != id) {
      _changesPageId = id;
      _changes = Listenable.merge([ctrl.canvasShell, ctrl.pageContent(id)]);
    }
    return _changes!;
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = _ctrl;
    return ListenableBuilder(
      listenable: _changesFor(ctrl),
      builder: (context, _) => _buildCanvas(context, ctrl),
    );
  }

  Widget _buildCanvas(BuildContext context, DocumentController ctrl) {
    editorCanvasBuilds++;
    _routeIsCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    _scheduleNativeInkConfig();
    if ((_sel.isNotEmpty || _lasso != null) &&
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
      _imageDragStartPoint = null;
    }
    if (_selFrame != null &&
        _sel.isNotEmpty &&
        !_draggingSelection &&
        _selRevision != ctrl.pageRevision(widget.page.id)) {
      // 元に戻す・やり直しで中身が変わったので、消えたものを外し、枠を選んだものの位置に合わせ直す。
      _sel.retainOn(widget.page);
      _resetSelectionFrame();
      if (_sel.isEmpty) _clearSelection();
    }
    if (_selectedSticker != null &&
        (ctrl.tool != EditorTool.sticker ||
            !_canEditWithTool(EditorTool.sticker) ||
            !widget.page.stickers.contains(_selectedSticker))) {
      _selectedSticker = null;
      _cancelStickerDrag();
    }
    // 入れたばかりの画像は、選んだ状態にする(つまみで大きさ・向きをすぐ変えられる)。
    if (ctrl.tool == EditorTool.image) {
      final added = ctrl.takeJustAddedImage(widget.page);
      if (added != null) _selectedImageNote = added;
    } else if (ctrl.tool == EditorTool.lasso && _canEditWithTool(ctrl.tool)) {
      // Goodnotesと同じく、入れた画像は投げ縄の選択になる。
      final added = ctrl.takeJustAddedImage(widget.page);
      if (added != null) {
        _sel = SelectionSet(images: [added]);
        _lasso = null;
        _resetSelectionFrame();
      }
    }
    if (ctrl.tool == EditorTool.lasso && _canEditWithTool(ctrl.tool)) {
      // 貼り付けたものは投げ縄の選択になる。
      final pasted = ctrl.takePendingSelection(widget.page);
      if (pasted != null) {
        _sel = pasted;
        _lasso = null;
        _resetSelectionFrame();
      }
    }
    if (_textDragNote != null &&
        (ctrl.tool != EditorTool.text || !_canEditWithTool(EditorTool.text))) {
      _cancelTextDrag();
    }
    if (_selectedTextNote != null &&
        (ctrl.tool != EditorTool.text ||
            !_canEditWithTool(EditorTool.text) ||
            !widget.page.textNotes.contains(_selectedTextNote))) {
      // ツール切り替え、または消えた箱の選択は解除する。
      _selectedTextNote = null;
      _textFormatOpen = false;
    }
    if (_editingTextNote != null &&
        (ctrl.tool != EditorTool.text || !_canEditWithTool(EditorTool.text))) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _commitEditingTextNote();
      });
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
      // 読み込み中も、ページの枠(白い紙)をその大きさのまま出す
      // (縦つなぎで、まだ描けていないページがすき間に見えないように)。
      return const ColoredBox(
        color: Colors.white,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return LayoutBuilder(builder: (context, constraints) {
      final vw = constraints.maxWidth;
      final vh = constraints.maxHeight;
      final scale = _fitScale(vw, vh);
      final fw = _boardBounds.width * scale;
      final fh = _boardBounds.height * scale;
      if (_canvasViewportSize != Size(vw, vh) &&
          _followsPageView &&
          _continuousScroll &&
          !_isCurrentPage) {
        // 前後のページの上端・下端の位置は画面の高さで決まるので、合わせ直す。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _pullPageView();
        });
      }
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
                  onPointerSignal: _onPointerSignal,
                  onPointerPanZoomStart: _onPadStart,
                  onPointerPanZoomUpdate: _onPadUpdate,
                  onPointerPanZoomEnd: _onPadEnd,
                  onPointerDown: (e) {
                    ctrl.pointerContact(e.pointer, down: true);
                    _hideHover();
                    _onPointerDown(e, ctrl, scale);
                    _followEraser(e, ctrl);
                  },
                  onPointerMove: (e) {
                    _onPointerMove(e, ctrl, scale);
                    _followEraser(e, ctrl);
                  },
                  onPointerUp: (e) {
                    ctrl.pointerContact(e.pointer, down: false);
                    _onPointerEnd(e, ctrl, scale);
                    if (e.pointer == _eraserPointer) _stopFollowingEraser();
                  },
                  onPointerCancel: (e) {
                    ctrl.pointerContact(e.pointer, down: false);
                    _onPointerEnd(e, ctrl, scale);
                    if (e.pointer == _eraserPointer) _stopFollowingEraser();
                  },
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: PagePainter(
                              night: _night(ctrl),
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
                      // 重ね順: 背景 → 取り込み画像 → 手書き → テキスト(Goodnotesと同じ)
                      if (!ctrl.redoMode &&
                          widget.page.layerSettings.isVisible(PageLayer.images))
                        for (final i in widget.page.imageNotes)
                          _imageNoteOverlay(ctrl, i, scale),
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: EraseAwareStrokesPainter(
                              holder: _eraseHolder,
                              repaint: _strokesRepaint,
                              normal: PagePainter(
                                night: _night(ctrl),
                                image: image,
                                strokes: ctrl.redoMode ||
                                        !widget.page.layerSettings
                                            .isVisible(PageLayer.handwriting)
                                    ? const []
                                    : widget.page.strokes,
                                drawImage: false,
                                revision:
                                    ctrl.pageBaseRevision(widget.page.id),
                                lassoPoints: _lasso,
                                selected:
                                    _sel.strokes.isEmpty ? null : _sel.strokes,
                                selectionTransformBuilder: () {
                                  final drag = _selDragFrame;
                                  final frame = _selFrame;
                                  return drag == null || frame == null
                                      ? null
                                      : FrameTransform(frame, drag).matrix;
                                },
                                workspaceInsets: _boardInsets,
                                multiplyHighlights: ctrl.multiplyHighlights,
                              ),
                            ),
                            isComplex: true,
                          ),
                        ),
                      ),
                      if (!ctrl.redoMode &&
                          widget.page.layerSettings.isVisible(PageLayer.text))
                        for (final t in widget.page.textNotes)
                          _textNoteOverlay(ctrl, t, scale),
                      ListenableBuilder(
                        listenable: _selDragTick,
                        builder: (context, _) => _guides.isEmpty
                            ? const SizedBox.shrink()
                            : _guideLinesOverlay(scale),
                      ),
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
                      if (_textSelection != null || _textPressWaiting)
                        ..._textSelectionOverlays(scale, fw),
                      if (ctrl.searchQuery.trim().isNotEmpty)
                        ..._searchHighlights(ctrl.searchQuery, scale),
                      for (final s in ctrl.markerSuggestionsFor(widget.page))
                        _suggestionBox(s, scale),
                      for (final s in ctrl.markerSuggestionsFor(widget.page))
                        _suggestionControls(ctrl, s, scale),
                      if (ctrl.tool == EditorTool.lasso && _selFrame != null)
                        ListenableBuilder(
                          listenable: _selDragTick,
                          builder: (context, _) {
                            final frame = _selDragFrame ?? _selFrame;
                            return frame == null
                                ? const SizedBox.shrink()
                                : _selectionFrame(frame, scale,
                                    thin: _draggingSelection);
                          },
                        ),
                      if (ctrl.tool == EditorTool.text &&
                          _selectedTextNote != null)
                        _selectionFrame(
                            FrameGeometry(_selectedTextNote!.rect,
                                _selectedTextNote!.rotation),
                            scale,
                            handles: {
                              ...frameCornerHandles,
                              FrameHandle.left,
                              FrameHandle.right,
                            },
                            thin: _textDragMode != null),
                      if (ctrl.tool == EditorTool.image &&
                          _selectedImageNote != null)
                        _selectionFrame(
                            FrameGeometry(_selectedImageNote!.rect,
                                _selectedImageNote!.rotation),
                            scale,
                            thin: _imageDragMode != null),
                      if (ctrl.tool == EditorTool.lasso &&
                          _selectionRect != null &&
                          !_draggingSelection)
                        _selectionToolbar(scale),
                      if (ctrl.tool == EditorTool.image &&
                          _selectedImageNote != null &&
                          _imageDragMode == null)
                        _imageSelectionToolbar(
                            ctrl, _selectedImageNote!, scale),
                      if (ctrl.tool == EditorTool.text &&
                          _selectedTextNote != null &&
                          _editingTextNote == null &&
                          _textDragMode == null)
                        _textSelectionToolbar(_selectedTextNote!, scale),
                      if (ctrl.tool == EditorTool.text &&
                          _selectedTextNote != null &&
                          _textFormatOpen &&
                          _textDragMode == null)
                        _textFormatPanel(_selectedTextNote!, scale),
                      if (_pageMenuPoint != null)
                        _pageLongPressMenu(ctrl, scale),
                    ],
                  ),
                )),
          ),
        ),
      );
      if (shared != null || widget.column != null) {
        // 見開き・縦スクロール: 拡大縮小は外側(SharedZoomViewer・PageColumn)で
        // ページ全体まとめて行う。
        return KeyedSubtree(key: _viewportKey, child: content);
      }
      final outerMedia = MediaQuery.of(context);
      return MediaQuery(
        // 指で動かし始めるまでの距離(標準36px)を短くして、画面が指についてくるようにする。
        // 中の部品(ボタンなど)は元の設定に戻す(タップが少しの指の揺れで取り消されないように)。
        data: outerMedia.copyWith(gestureSettings: _panGestureSettings),
        child: InteractiveViewer(
          key: _viewportKey,
          transformationController: _transformationController,
          // 指1本の移動・ページ送りはキャンバスの_startTouchNavigationが行う(表示ツールも)。
          // ここは2本指の拡大縮小だけ受け持つ(二重に動かさない)。
          panEnabled: false,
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
          child: MediaQuery(data: outerMedia, child: content),
        ),
      );
    });
  }

  /// コンテンツのナイト表示: ダークモードのとき、ページと書き込みの明るさを
  /// 反転する(色相は保つので、赤ペンは赤のまま)。描き方は PagePainter.night。
  bool _night(DocumentController ctrl) =>
      ctrl.nightContent && Theme.of(context).brightness == Brightness.dark;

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
      _syncEditorToNote(t);
      return KeyedSubtree(
          key: ValueKey('text-${t.id}'),
          child: _editingTextOverlay(t, r, scale));
    }
    final textMode = ctrl.tool == EditorTool.text;
    final lassoPicked = ctrl.tool == EditorTool.lasso && _sel.texts.contains(t);
    // テキストツールで選んでいる箱の枠は、共通の選択の枠(_selectionFrame)で描く。
    final outlined = (textMode && t != _selectedTextNote) || lassoPicked;
    return Positioned.fromRect(
      key: ValueKey('text-${t.id}'),
      rect: r,
      child: IgnorePointer(
        child: _selectionDragTransform(
          lassoPicked,
          r,
          scale,
          Transform.rotate(
            angle: t.rotation * math.pi / 180,
            child: Container(
              padding: EdgeInsets.all(_textPadding(t) * scale),
              decoration: t.fillDecoration(scale),
              foregroundDecoration: t.borderDecoration(scale),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(4),
                  border: outlined
                      ? Border.all(
                          color: Theme.of(context)
                              .colorScheme
                              .primary
                              .withValues(alpha: 0.6),
                          width: 1.2,
                        )
                      : null,
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: Text(
                    t.text,
                    textAlign: t.textAlign,
                    style: _textStyle(t, scale),
                    strutStyle: _textStrut(t, scale),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 投げ縄で選んだものを動かしている間、その見た目だけを枠の変換にそろえる
  /// (データは離したときに1回で変える)。[canvasRect] はそのもののキャンバス上の枠。
  Widget _selectionDragTransform(
      bool picked, Rect canvasRect, double scale, Widget child) {
    if (!picked) return child;
    // ドラッグ中は、画面全体を作り直さずに、この動かす部分だけを更新する。
    return ListenableBuilder(
      listenable: _selDragTick,
      child: child,
      builder: (context, child) {
        final from = _selFrame;
        final to = _selDragFrame;
        if (from == null || to == null) return child!;
        final m = FrameTransform(
          FrameGeometry(_toCanvasRect(from.rect, scale), from.rotation),
          FrameGeometry(_toCanvasRect(to.rect, scale), to.rotation),
        ).matrix;
        // 変換はキャンバスの座標で組んであるので、このウィジェットの左上を原点にした座標へ直す。
        final tl = canvasRect.topLeft;
        return Transform(
          transform: Matrix4.translationValues(-tl.dx, -tl.dy, 0) *
              m *
              Matrix4.translationValues(tl.dx, tl.dy, 0),
          child: child,
        );
      },
    );
  }

  Widget _editingTextOverlay(TextNote t, Rect r, double scale) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fromRect(
          rect: r,
          child: Transform.rotate(
            angle: t.rotation * math.pi / 180,
            child: Container(
              padding: EdgeInsets.all(_textPadding(t) * scale),
              decoration: t.boxStyle == 1
                  ? t.fillDecoration(scale)
                  : BoxDecoration(
                      borderRadius: BorderRadius.circular(4),
                      color: Theme.of(context)
                          .colorScheme
                          .surface
                          .withValues(alpha: 0.92),
                    ),
              foregroundDecoration: t.borderDecoration(scale),
              child: CallbackShortcuts(
                bindings: {
                  for (final mod in [true, false])
                    SingleActivator(LogicalKeyboardKey.keyB,
                        meta: mod, control: !mod): () => _ctrl.setTextNoteFormat(
                        t,
                        bold: !t.bold,
                        refit: (n) =>
                            _fittedTextRect(n, n.rect, _editingText(n))),
                  for (final mod in [true, false])
                    SingleActivator(LogicalKeyboardKey.keyI,
                        meta: mod, control: !mod): () => _ctrl.setTextNoteFormat(
                        t,
                        italic: !t.italic,
                        refit: (n) =>
                            _fittedTextRect(n, n.rect, _editingText(n))),
                  for (final mod in [true, false])
                    SingleActivator(LogicalKeyboardKey.keyU,
                        meta: mod, control: !mod): () => _ctrl.setTextNoteFormat(
                        t,
                        underline: !t.underline,
                        refit: (n) =>
                            _fittedTextRect(n, n.rect, _editingText(n))),
                },
                child: TextField(
                controller: _textEditController,
                focusNode: _textFocusNode,
                autofocus: true,
                maxLines: null,
                minLines: 1,
                textAlign: t.textAlign,
                style: _textStyle(t, scale),
                strutStyle: _textStrut(t, scale),
                cursorColor: Color(t.color),
                // 枠やつまみを触ったときは、入力をやめない(キーボードを閉じない)。
                onTapOutside: (event) {
                  if (_textDragNote != null) return;
                  _textFocusNode?.unfocus();
                },
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              ),
            ),
          ),
        ),
        // 道具の帯を触った指・ペンで、新しいテキストボックスを作らない。
        if (_textDragMode == null)
          _floatingBarAt(
              _toCanvasRect(FrameGeometry(t.rect, t.rotation).bounds, scale),
              Listener(
                onPointerDown: (e) => _overlayPointers.add(e.pointer),
                child: _textEditToolbar(t),
              )),
      ],
    );
  }

  /// そろえ線(ページの上から下・左から右まで。中心=点線、端=実線)。
  Widget _guideLinesOverlay(double scale) {
    return SelectionGuideLines(
      lines: _guides,
      page: Rect.fromLTWH(0, 0, widget.page.imageWidth.toDouble(),
          widget.page.imageHeight.toDouble()),
      toCanvas: (p) => _toCanvasPoint(p, scale),
      zoom: _transformationController.value.getMaxScaleOnAxis(),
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
            const SizedBox(width: 6),
            _fontSizeButton(t, smaller: true),
            SizedBox(
              width: 26,
              child: Text(
                '${_fontPoints(t)}',
                key: const ValueKey('text-font-size'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            _fontSizeButton(t, smaller: false),
            const SizedBox(width: 2),
            TextButton(
              key: const ValueKey('text-format-button'),
              onPressed: () =>
                  setState(() => _textFormatOpen = !_textFormatOpen),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                minimumSize: const Size(32, 32),
                padding: const EdgeInsets.symmetric(horizontal: 6),
              ),
              child: const Text('Aa',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            ),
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

  /// 文字の大きさ(ポイント。ふつうの大きさを18とする)。
  int _fontPoints(TextNote t) =>
      (t.fontSize / _ctrl.textFontSize(widget.page) * 18).round();

  /// 文字を1ポイントずつ小さく・大きくするボタン(6〜108)。高さは文字に合わせる。
  Widget _fontSizeButton(TextNote t, {required bool smaller}) {
    final base = _ctrl.textFontSize(widget.page);
    return GestureDetector(
      onTap: () {
        final points = (_fontPoints(t) + (smaller ? -1 : 1)).clamp(6, 108);
        final next = base * points / 18;
        final old = t.fontSize;
        t.fontSize = next;
        final rect =
            _fittedTextRect(t, t.rect, _textEditController?.text ?? t.text);
        t.fontSize = old;
        _ctrl.setTextNoteFontSize(t, next, rect: rect);
        setState(() {});
      },
      child: Tooltip(
        message: smaller ? '文字を小さく' : '文字を大きく',
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
          child: Text(
            'A',
            style: TextStyle(
              fontSize: smaller ? 12 : 18,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
      ),
    );
  }

  /// 選んだテキストボックスの上に出す、黒い角丸のオブジェクトメニュー(先頭は書式の「Aa」)。
  Widget _textSelectionToolbar(TextNote note, double scale) {
    final r =
        _toCanvasRect(FrameGeometry(note.rect, note.rotation).bounds, scale);
    return _objectMenu(
        r, _objectMenuItems(SelectionSet(texts: [note]), textFormat: true));
  }

  /// 「Aa」の書式パネル: 色 / サイズ / B・I・U / 揃え / 箱のスタイル / 既定として保存。
  Widget _textFormatPanel(TextNote t, double scale) {
    final z = _transformationController.value.getMaxScaleOnAxis();
    final r = _toCanvasRect(FrameGeometry(t.rect, t.rotation).bounds, scale);
    final scheme = Theme.of(context).colorScheme;

    Widget swatch(int c, bool on, VoidCallback onTap) => GestureDetector(
          onTap: onTap,
          child: Container(
            width: 22,
            height: 22,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Color(c),
              border: Border.all(
                color: on ? scheme.onSurface : Colors.black26,
                width: on ? 2 : 1,
              ),
            ),
          ),
        );

    Widget toggle(String key, IconData icon, bool on, VoidCallback onTap) =>
        IconButton(
          key: ValueKey(key),
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          iconSize: 22,
          isSelected: on,
          style: IconButton.styleFrom(
            backgroundColor: on ? scheme.primaryContainer : null,
          ),
          icon: Icon(icon),
          onPressed: onTap,
        );

    Widget label(String text) => Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 2),
          child: Text(text,
              style: Theme.of(context)
                  .textTheme
                  .labelSmall
                  ?.copyWith(color: scheme.onSurfaceVariant)),
        );

    void format({
      int? color,
      bool? bold,
      bool? italic,
      bool? underline,
      bool? strike,
      String? fontFamily,
      int? align,
      int? boxStyle,
      int? boxColor,
    }) {
      _ctrl.setTextNoteFormat(t,
          color: color,
          bold: bold,
          italic: italic,
          underline: underline,
          strike: strike,
          fontFamily: fontFamily,
          align: align,
          boxStyle: boxStyle,
          boxColor: boxColor,
          refit: (n) =>
              _fittedTextRect(n, n.rect, _textEditController?.text ?? n.text));
      setState(() => _textDefaultsSaved = false);
    }

    final panel = Listener(
      key: const ValueKey('text-format-panel'),
      onPointerDown: (e) => _overlayPointers.add(e.pointer),
      child: Material(
        elevation: 6,
        color: scheme.surface,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
          child: SizedBox(
            width: 280,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                label('文字の色'),
                Row(children: [
                  for (final c in penColors)
                    swatch(c, t.color == c, () => format(color: c)),
                ]),
                label('サイズ'),
                Row(children: [
                  _fontSizeButton(t, smaller: true),
                  SizedBox(
                    width: 34,
                    child: Text('${_fontPoints(t)}',
                        key: const ValueKey('text-format-size'),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.labelLarge),
                  ),
                  _fontSizeButton(t, smaller: false),
                  const Spacer(),
                  toggle('text-bold', Icons.format_bold, t.bold,
                      () => format(bold: !t.bold)),
                  toggle('text-italic', Icons.format_italic, t.italic,
                      () => format(italic: !t.italic)),
                  toggle('text-underline', Icons.format_underlined, t.underline,
                      () => format(underline: !t.underline)),
                  toggle('text-strike', Icons.format_strikethrough, t.strike,
                      () => format(strike: !t.strike)),
                ]),
                label('フォント'),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    for (final (i, (name, family)) in textFontChoices.indexed)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: GestureDetector(
                          key: ValueKey('text-font-$i'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () => format(fontFamily: family),
                          child: Container(
                            height: 44,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: t.fontFamily == family
                                  ? scheme.primaryContainer
                                  : scheme.onSurface.withValues(alpha: 0.06),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(name,
                                style: TextStyle(
                                    fontFamily: family.isEmpty ? null : family,
                                    fontSize: 14)),
                          ),
                        ),
                      ),
                  ]),
                ),
                label('揃え'),
                Row(children: [
                  toggle('text-align-0', Icons.format_align_left, t.align == 0,
                      () => format(align: 0)),
                  toggle('text-align-1', Icons.format_align_center,
                      t.align == 1, () => format(align: 1)),
                  toggle('text-align-2', Icons.format_align_right, t.align == 2,
                      () => format(align: 2)),
                  const Spacer(),
                  toggle(
                      'text-bullets',
                      Icons.format_list_bulleted,
                      t.text.isNotEmpty && hasBullets(_editingText(t)),
                      () => _toggleBullets(t)),
                ]),
                label('箱'),
                Row(children: [
                  for (final (i, name) in const ['なし', '背景', '枠線'].indexed)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        key: ValueKey('text-box-$i'),
                        label: Text(name),
                        selected: t.boxStyle == i,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => format(boxStyle: i),
                      ),
                    ),
                ]),
                if (t.boxStyle != 0) ...[
                  const SizedBox(height: 6),
                  Row(children: [
                    for (final c in _textBoxColors)
                      swatch(c, t.boxColor == c, () => format(boxColor: c)),
                  ]),
                ],
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.tonal(
                    key: const ValueKey('text-save-defaults'),
                    onPressed: () {
                      _ctrl.saveTextDefaults(widget.page, t);
                      setState(() => _textDefaultsSaved = true);
                    },
                    child: Text(_textDefaultsSaved ? '保存しました' : '既定として保存'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    // メニュー(枠の上)のさらに上に出す。入らなければ枠の下。
    return _floatingBarAt(
        Rect.fromLTRB(r.left, r.top - (_editingTextNote != null ? 100 : 48) / z,
            r.right, r.bottom),
        panel);
  }

  /// いま編集中の文字(編集していなければ箱の文字)。
  String _editingText(TextNote t) => _textEditController?.text ?? t.text;

  /// 行頭の「・」をつける/外す(全部の行が「・」で始まっていれば外す)。
  void _toggleBullets(TextNote t) {
    final text = _editingText(t);
    final next = toggleBullets(text);
    final controller = _textEditController;
    if (controller != null && _editingTextNote == t) {
      controller.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
    } else {
      _ctrl.updateTextNote(t, text: next);
      t.rect = _fittedTextRect(t, t.rect, next);
    }
    setState(() {});
  }

  static const _textBoxColors = [
    0xFFFFF59D,
    0xFFFFCCBC,
    0xFFBBDEFB,
    0xFFC8E6C9,
    0xFFE0E0E0,
    0xFF202124,
  ];

  Widget _imageNoteOverlay(
      DocumentController ctrl, ImageNote note, double scale) {
    final r = _toCanvasRect(note.rect, scale);
    final imageMode = ctrl.tool == EditorTool.image;
    final selected = imageMode && note == _selectedImageNote;
    final lassoPicked =
        ctrl.tool == EditorTool.lasso && _sel.images.contains(note);
    final color = Theme.of(context).colorScheme.primary;
    return Positioned.fromRect(
      key: ValueKey('image-${note.id}'),
      rect: r,
      child: IgnorePointer(
        child: _selectionDragTransform(
          lassoPicked,
          r,
          scale,
          Transform.rotate(
            angle: note.rotation * math.pi / 180,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4),
                    // 選んでいるときの枠は、投げ縄と同じ選択の枠(_selectionFrame)で描く。
                    border: imageMode && !selected
                        ? Border.all(
                            color: color.withValues(alpha: 0.6),
                            width: 1.2,
                          )
                        : null,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: ImageNoteThumb(imageKey: note.imageKey),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 選択中の画像メモの上に出す、Goodnotesと同じ黒い角丸のオブジェクトメニュー。
  Widget _imageSelectionToolbar(
      DocumentController ctrl, ImageNote note, double scale) {
    final r = _toCanvasRect(note.rect, scale);
    return _objectMenu(r, _objectMenuItems(SelectionSet(images: [note])));
  }

  /// オブジェクトメニューの中身。画像1枚: 切り抜き | 切り取り / コピー / 複製 / 削除 / …。
  /// 手書き・テキストを含むときは先頭に 色。「…」の中は 前面へ / 背面へ / 画像として保存。
  List<Widget> _objectMenuItems(SelectionSet sel, {bool textFormat = false}) {
    final single =
        sel.strokes.isEmpty && sel.texts.isEmpty && sel.images.length == 1
            ? sel.images.first
            : null;
    final hasInk = sel.strokes.isNotEmpty || sel.texts.isNotEmpty;
    return [
      if (single != null) ...[
        _menuText('切り抜き', () => widget.onImageNoteCrop(single)),
        _menuDivider(),
      ],
      if (textFormat) ...[
        _menuText(
            'Aa', () => setState(() => _textFormatOpen = !_textFormatOpen)),
        _menuDivider(),
      ] else if (hasInk) ...[
        _menuText('色', () => setState(() => _selColorsOpen = !_selColorsOpen)),
        if (_selColorsOpen)
          for (final color in penColors)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _recolorSelection(color),
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      color: Color(color),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white54),
                    ),
                  ),
                ),
              ),
            ),
        _menuDivider(),
      ],
      _menuIcon('切り取り', Icons.content_cut, () => _copyActive(cut: true)),
      _menuIcon('コピー', Icons.copy_outlined, _copyActive),
      _menuIcon('複製', Icons.control_point_duplicate, _duplicateActive),
      _menuIcon('削除', Icons.delete_outline, _deleteActive, color: _menuRed),
      PopupMenuButton<String>(
        tooltip: 'その他',
        padding: EdgeInsets.zero,
        iconSize: 20,
        iconColor: Colors.white,
        icon: const Icon(Icons.more_horiz, color: Colors.white),
        // オブジェクトメニューと同じ、黒い角丸のメニュー。
        color: const Color(0xF21C1C1E),
        elevation: 8,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        onSelected: (v) {
          switch (v) {
            case 'toText':
              unawaited(_convertActiveToText());
            case 'front':
              _reorderActive(toFront: true);
            case 'back':
              _reorderActive(toFront: false);
            case 'save':
              unawaited(_saveActiveAsImage());
            case 'info':
              if (single != null) widget.onImageNoteTap(single);
          }
        },
        itemBuilder: (_) => [
          if (sel.strokes.any((s) => !s.isMarker))
            _darkMenuItem('toText', 'テキストに変換'),
          _darkMenuItem('front', '前面へ'),
          _darkMenuItem('back', '背面へ'),
          _darkMenuItem('save', '画像として保存'),
          if (single != null) _darkMenuItem('info', '画像のメニュー'),
        ],
      ),
    ];
  }

  static const _menuRed = Color(0xFFFF453A);

  PopupMenuItem<String> _darkMenuItem(String value, String label) =>
      PopupMenuItem(
        value: value,
        height: 44,
        child: Text(label,
            style: const TextStyle(color: Colors.white, fontSize: 15)),
      );

  Widget _menuIcon(String tooltip, IconData icon, VoidCallback onTap,
          {Color color = Colors.white}) =>
      IconButton(
        visualDensity: VisualDensity.compact,
        iconSize: 20,
        tooltip: tooltip,
        icon: Icon(icon, color: color),
        onPressed: onTap,
      );

  Widget _menuText(String label, VoidCallback onTap) => TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          foregroundColor: Colors.white,
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 10),
        ),
        child: Text(label,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
      );

  Widget _menuDivider() => Container(
        width: 1,
        height: 20,
        margin: const EdgeInsets.symmetric(horizontal: 2),
        color: Colors.white24,
      );

  /// 枠の上に出す黒い角丸のメニュー。枠の下の回転つまみに重ならないよう、下に逃がすときはその分あける。
  /// 触れた指・ペンは、キャンバスの選択・描画には使わない。
  Widget _objectMenu(Rect canvasRect, List<Widget> children,
      {bool hasRotate = true, Key menuKey = const ValueKey('object-menu')}) {
    final z = _transformationController.value.getMaxScaleOnAxis();
    final anchor = hasRotate
        ? Rect.fromLTRB(canvasRect.left, canvasRect.top, canvasRect.right,
            canvasRect.bottom + (frameRotateKnobGap + frameRotateKnobSize) / z)
        : canvasRect;
    return _floatingBarAt(
      anchor,
      Listener(
        key: menuKey,
        onPointerDown: (e) => _overlayPointers.add(e.pointer),
        child: Material(
          color: Colors.black,
          elevation: 0,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * 0.82,
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Row(mainAxisSize: MainAxisSize.min, children: children),
            ),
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

  /// ページの文字の配置を読み取っておく(このページで1回だけ)。
  ///
  /// 線を書くたびに読み直すと、ページ全体を画像にして文字認識し直すので重い
  /// (書く・消すたびにラグが出ていた)。印刷の文字は変わらないので、前の結果を使う。
  void _ensureTextLayout() {
    if (_textLayout != null ||
        _textLayoutLoading ||
        _textLayoutMessage != null) {
      return;
    }
    final service = PageTextLayoutService.instance;
    final cached = service.cached(widget.page);
    if (cached != null) {
      _textLayout = cached;
      return;
    }
    // 自動の文字起こしで保存された配置があれば、それを使う(Vision を呼ばない)。
    if (PageTextLayoutService.hasStoredLayout(widget.page)) {
      _textLayoutLoading = true;
      WidgetsBinding.instance.scheduleFrame();
      final page = widget.page;
      final repo = context.read<StudyRepository>();
      unawaited(() async {
        PageTextLayout? stored;
        try {
          stored = await service.storedLayoutFor(page, repo.ensureBlobBytes);
        } catch (error) {
          debugPrint('Stored text layout failed: $error');
        }
        _textLayoutLoading = false;
        if (!mounted || page.id != widget.page.id) return;
        if (stored == null) {
          // 読み込めなければ、これまでどおり端末で読み取る。
          setState(_recognizeTextLayoutHere);
          return;
        }
        setState(() {
          _textLayout = stored;
          _textAnchor = null;
          _textExtent = null;
          if (stored!.isEmpty) {
            _textLayoutMessage = 'このページでは文字が見つかりませんでした';
          }
        });
      }());
      return;
    }
    _recognizeTextLayoutHere();
  }

  /// 端末の文字認識(iOS)で、ページ画像と手書きから文字の配置を読み取る。
  void _recognizeTextLayoutHere() {
    final service = PageTextLayoutService.instance;
    final image = _image;
    if (image == null) return;
    if (!PageTextLayoutService.isAvailablePlatform) {
      _textLayoutMessage = '文字の選択はiPad・iPhoneで使えます';
      return;
    }
    _textLayoutLoading = true;
    WidgetsBinding.instance.scheduleFrame();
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

  /// Pencilで書いている間に指が触れた。選択のつまみなら、そのまま動かす(trueを返す)。
  /// それ以外は長押しを待ちながら、ふだんどおりページを動かす。
  bool _beginTextTouch(PointerDownEvent e, double scale) {
    // 書いている最中・直後に触れたのは手のひら。長押しにしない。
    final pencil = _lastPencilAt;
    if (pencil != null &&
        DateTime.now().difference(pencil) <
            const Duration(milliseconds: 1200)) {
      return false;
    }
    if (_textPressPointer >= 0 || _navigationTouchPointers.isNotEmpty) {
      // 2本目の指(ピンチ・取り消しのタップ)では選ばない。
      _cancelTextPress();
      return false;
    }
    final layout = _textLayout;
    final selection = _textSelection;
    final p = _toImagePoint(e.localPosition, scale);
    if (layout != null && selection != null) {
      final rects = layout.rectsFor(selection);
      if (rects.isNotEmpty) {
        final reach = 30 / _displayScale(scale);
        final toStart = (rects.first.centerLeft - p).distance;
        final toEnd = (rects.last.centerRight - p).distance;
        if (toStart <= reach || toEnd <= reach) {
          _textTouchPointer = e.pointer;
          _textDownPoint = p;
          _textDragging = false;
          _textHandleDrag = toStart < toEnd ? 1 : 2;
          return true;
        }
      }
    }
    _textPressPointer = e.pointer;
    _textPressStartGlobal = e.position;
    _textPressLast = e.localPosition;
    _textPressTimer = Timer(
      const Duration(milliseconds: 420),
      () => _fireTextPress(scale),
    );
    return false;
  }

  // ---- ページの長押しメニュー ----

  void _closePageMenu() {
    _pageMenuPoint = null;
    _pageMenuGlobal = null;
    _pageMenuHasSystemImage = false;
  }

  /// 指1本の押し始めで0.5秒のタイマーを始める。Pencilは対象外(書いている途中の誤動作を防ぐ)。
  void _armPagePress(PointerDownEvent e, double scale) {
    if (e.kind != ui.PointerDeviceKind.touch) return;
    // 読み取り専用では、ペースト・写真・文字を入れるメニューを出さない。
    if (_ctrl.readOnly) return;
    if (_f.downs.isNotEmpty) {
      // 2本目の指が触れたら取り消す。
      _cancelPagePress();
      return;
    }
    _cancelPagePress();
    _pagePressPointer = e.pointer;
    _pagePressStart = e.localPosition;
    _pagePressGlobal = e.position;
    _pagePressTimer = Timer(
      const Duration(milliseconds: 500),
      () => _firePagePress(scale),
    );
  }

  void _trackPagePress(PointerMoveEvent e) {
    if (e.pointer != _pagePressPointer) return;
    final start = _pagePressGlobal;
    // 画面上で10pt動いたら長押しではない(中身が指と一緒に動く間もlocal座標では動いて見えない)。
    if (start != null && (e.position - start).distance > 10) {
      _cancelPagePress();
    }
  }

  void _cancelPagePressIf(int pointer) {
    if (pointer == _pagePressPointer) _cancelPagePress();
  }

  void _cancelPagePress() {
    _pagePressTimer?.cancel();
    _pagePressTimer = null;
    _pagePressPointer = -1;
    _pagePressStart = null;
    _pagePressGlobal = null;
  }

  void _firePagePress(double scale) {
    final pointer = _pagePressPointer;
    final local = _pagePressStart;
    final global = _pagePressGlobal;
    _cancelPagePress();
    if (!mounted || pointer < 0 || local == null || global == null) return;
    // 印刷の文字を選んでいる最中や、写真・文字のつまみを操作している最中は譲る。
    if (_textSelection != null ||
        _textPressWaiting ||
        _textTouchPointer == pointer ||
        _downVocabulary != null) {
      return;
    }
    final ctrl = _ctrl;
    final p = _toImagePoint(local, scale);
    _pagePressFired.add(pointer);
    // 指で描き始めていたら、その線は捨てる。
    setState(_cancelInProgressPointerEdit);

    final inSelection = ctrl.tool == EditorTool.lasso &&
        _sel.isNotEmpty &&
        (_selectionRect?.contains(p) ?? false);
    if (inSelection) return; // すでに選んである: オブジェクトメニューがそのまま出ている

    final text = _textNoteAt(p);
    final image = text == null ? _imageNoteAt(p) : null;
    if (text != null || image != null) {
      _commitEditingTextNote();
      setState(() {
        if (image != null && ctrl.tool == EditorTool.image) {
          _selectedImageNote = image;
          return;
        }
        if (!_canEditWithTool(EditorTool.lasso)) return;
        ctrl.setTool(EditorTool.lasso);
        _selectedImageNote = null;
        _sel = SelectionSet(
          images: [if (image != null) image],
          texts: [if (text != null) text],
        );
        _lasso = null;
        _resetSelectionFrame();
      });
      return;
    }

    setState(() {
      _pageMenuPoint = p;
      _pageMenuGlobal = global;
      _pageMenuHasSystemImage = false;
    });
    unawaited(ImportService.hasClipboardImage().then((has) {
      if (mounted && has && _pageMenuPoint == p) {
        setState(() => _pageMenuHasSystemImage = true);
      }
    }));
  }

  Widget _pageLongPressMenu(DocumentController ctrl, double scale) {
    final p = _pageMenuPoint!;
    final c = _toCanvasPoint(p, scale);
    final canPaste = ctrl.hasClipboardContent || _pageMenuHasSystemImage;
    return _objectMenu(
      Rect.fromLTWH(c.dx - 110, c.dy - 20, 220, 40),
      [
        if (canPaste) ...[
          _menuText('ペースト', () => _pageMenuPaste(ctrl, p)),
          _menuDivider(),
        ],
        _menuText('ここに文字を入力', () => _pageMenuText(ctrl, p)),
        _menuDivider(),
        _menuText('写真を入れる', () => _pageMenuPhoto(p)),
      ],
      hasRotate: false,
      menuKey: const ValueKey('page-long-press-menu'),
    );
  }

  void _pageMenuPaste(DocumentController ctrl, Offset p) {
    setState(_closePageMenu);
    if (ctrl.hasClipboardContent) {
      ctrl.pasteAt(widget.page, p);
    } else {
      widget.onPasteAt?.call(p);
    }
  }

  void _pageMenuText(DocumentController ctrl, Offset p) {
    setState(_closePageMenu);
    if (!_canEditWithTool(EditorTool.text)) {
      _showLayerBlockedMessage(EditorTool.text, ctrl);
      return;
    }
    _commitEditingTextNote();
    ctrl.setTool(EditorTool.text);
    final rect = Rect.fromLTWH(
      p.dx,
      p.dy,
      widget.page.imageWidth * 0.22,
      widget.page.imageHeight * 0.06,
    );
    final note = ctrl.addTextNote(widget.page, _clampedMove(rect));
    // 高さは1行ぶん(文字に合わせる)。
    note.rect = _clampedMove(_fittedTextRect(note, note.rect, ''));
    _startEditingTextNote(note, isNew: true);
  }

  void _pageMenuPhoto(Offset p) {
    final global = _pageMenuGlobal ?? Offset.zero;
    setState(_closePageMenu);
    widget.onInsertPhotoAt?.call(p, global);
  }

  void _trackTextPress(PointerMoveEvent e) {
    if (e.pointer != _textPressPointer) return;
    _textPressLast = e.localPosition;
    final start = _textPressStartGlobal;
    // 指を動かしたらスクロール。画面上で10pt動いたら長押しではない。
    if (start != null && (e.position - start).distance > 10) {
      _cancelTextPress();
    }
  }

  void _cancelTextPress() {
    _textPressTimer?.cancel();
    _textPressTimer = null;
    _textPressPointer = -1;
    _textPressStartGlobal = null;
    _textPressLast = null;
  }

  void _fireTextPress(double scale) {
    final pointer = _textPressPointer;
    final at = _textPressLast;
    _textPressTimer = null;
    _textPressPointer = -1;
    if (!mounted || pointer < 0 || at == null) return;
    // 文字の読み取りは、長押しされたときに初めて始める(ページ全体を画像にして
    // 文字認識するので重く、触れるたびにやると書く・消す操作が重くなる)。
    // 読み取り済み(キャッシュ)なら、すぐに使える。
    _ensureTextLayout();
    final layout = _textLayout;
    if (layout == null) {
      _showTextMessage();
      return;
    }
    final p = _toImagePoint(at, scale);
    final caret = layout.hit(p, slop: 10 / _displayScale(scale));
    if (caret == null) return; // 文字の上でなければ、何もしない
    // この指はページを動かすのをやめ、文字を選ぶのに使う。
    _textTouchPointer = pointer;
    _navigationPointer = -1;
    _navigationLast = null;
    _navigationDelta = Offset.zero;
    _scrollVelocity = null;
    final word = layout.wordAt(caret);
    HapticFeedback.selectionClick();
    setState(() {
      _textPressWord = word;
      _textAnchor = word.start;
      _textExtent = word.end;
      _textDownPoint = p;
      _textDragging = false;
      _textHandleDrag = 0;
    });
  }

  void _showTextMessage() {
    _textMessageTimer?.cancel();
    setState(() => _textPressWaiting = true);
    _textMessageTimer = Timer(const Duration(milliseconds: 1800), () {
      if (mounted) setState(() => _textPressWaiting = false);
    });
  }

  void _moveTextTouch(Offset p, double scale) {
    final word = _textPressWord;
    final layout = _textLayout;
    if (word == null || layout == null) {
      _textPointerMove(p, scale); // つまみを動かしている
      return;
    }
    final down = _textDownPoint;
    if (!_textDragging &&
        down != null &&
        (p - down).distance * _displayScale(scale) < 6) {
      return;
    }
    _textDragging = true;
    final caret = layout.nearest(p);
    if (caret == null) return;
    setState(() {
      // 長押しした語を含めたまま、指のほうへ広げる。
      if (caret.compareTo(word.start) < 0) {
        _textAnchor = word.end;
        _textExtent = caret;
      } else {
        _textAnchor = word.start;
        _textExtent = caret.compareTo(word.end) > 0 ? caret : word.end;
      }
    });
  }

  void _endTextTouch() {
    _textTouchPointer = -1;
    _textPressWord = null;
    _textDownPoint = null;
    _textDragging = false;
    _textHandleDrag = 0;
    setState(() {});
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

  /// iOSの「調べる」(辞書・Siriの知識など)を、選んだ文字の位置に出す。
  void _lookUpTextSelection() {
    final layout = _textLayout;
    final selection = _textSelection;
    final box = _canvasKey.currentContext?.findRenderObject() as RenderBox?;
    if (layout == null || selection == null || box == null) return;
    final rects = layout.rectsFor(selection);
    if (rects.isEmpty) return;
    final scale =
        _fitScale(_canvasViewportSize.width, _canvasViewportSize.height);
    final local =
        _toCanvasRect(rects.reduce((a, b) => a.expandToInclude(b)), scale);
    final global = Rect.fromPoints(
      box.localToGlobal(local.topLeft),
      box.localToGlobal(local.bottomRight),
    );
    final text = layout.textFor(selection);
    unawaited(PageTextLayoutService.lookUp(text, global));
    _recordLookup(layout, selection, text);
  }

  /// 調べた・訳した英単語を「わからない単語」に登録する(カードの束「調べた英単語」へ)。
  void _recordLookup(
      PageTextLayout layout, OcrSelection selection, String text) {
    final context = [
      for (var i = selection.start.line;
          i <= selection.end.line && i < layout.lines.length;
          i++)
        layout.lines[i].text,
    ].join(' ');
    final word = FlashcardStore.instance.recordLookup(text, context: context);
    if (word == null || !mounted) return;
    ScaffoldMessenger.maybeOf(this.context)?.showSnackBar(SnackBar(
      content: Text('「$word」をわからない単語に登録しました（明日からカードで復習）'),
      duration: const Duration(milliseconds: 1800),
    ));
  }

  Future<void> _translateTextSelection() async {
    final layout = _textLayout;
    final selection = _textSelection;
    if (layout == null || selection == null) return;
    final text = layout.textFor(selection);
    _recordLookup(layout, selection, text);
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
    final message = !_textPressWaiting
        ? null
        : _textLayoutLoading
            ? '文字を読み取っています…'
            : _textLayoutMessage ?? '文字を読み取っています…';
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
                if (PageTextLayoutService.isAvailablePlatform)
                  _pillButton('調べる', _lookUpTextSelection),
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
      InkExclusionZone(
          child: Listener(
        onPointerDown: (e) => _overlayPointers.add(e.pointer),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: child,
        ),
      ));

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
      // 縦つなぎは、ページ全体のスクロール・拡大でも見えている範囲が変わる。
      child: ListenableBuilder(
        listenable: Listenable.merge([
          _transformationController,
          if (widget.column != null) widget.column!,
        ]),
        builder: (context, _) {
          final m = _transformationController.value;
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
              child: InkExclusionZone(child: bar),
            ),
          );
        },
      ),
    );
  }

  /// 見開き・縦つなぎで、このページのうち画面に見えている範囲(キャンバスの座標)。
  /// キャンバス自身の変換は使えない(外側が拡大・スクロールしている)ので、
  /// 外側の見えている範囲(画面の座標)をキャンバスの座標に直して使う。
  Rect? _sharedVisibleBounds() {
    final outer =
        widget.sharedZoom?.viewportGlobalRect ?? widget.column?.viewportGlobalRect;
    final canvas = _canvasKey.currentContext?.findRenderObject();
    if (outer == null || canvas is! RenderBox || !canvas.attached) return null;
    return Rect.fromPoints(
      canvas.globalToLocal(outer.topLeft),
      canvas.globalToLocal(outer.bottomRight),
    );
  }

  /// 選んだものの枠(投げ縄・画像で共通。つまみの大きさは拡大しても画面で同じ)。
  Widget _selectionFrame(FrameGeometry g, double scale,
      {bool showRotate = true,
      bool thin = false,
      Set<FrameHandle> handles = frameCornerHandles}) {
    return SelectionFrameOverlay(
      key: const ValueKey('selection-frame'),
      rect: _toCanvasRect(g.rect, scale),
      rotation: g.rotation,
      handles: handles,
      showRotate: showRotate,
      thin: thin,
      zoom: _transformationController.value.getMaxScaleOnAxis(),
    );
  }

  /// 選択範囲の上に出す、黒い角丸のオブジェクトメニュー(投げ縄の選択。画像1枚なら画像のメニュー)。
  Widget _selectionToolbar(double scale) {
    final screen = _toCanvasRect(_selectionRect!, scale);
    return _objectMenu(screen, _objectMenuItems(_sel));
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

  // 既定のままだと、帯がキャンバス全体の大きさに引き伸ばされ、
  // 背景の板がページ全体を覆ってしまう。中身の大きさにする。
  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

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
      case StrokeShape.polygon || StrokeShape.curve:
        break;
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

/// 文字選択の表示: 選んだ範囲だけを薄く塗り、両端につまみ。ページ全体は覆わない。
class _TextSelectionPainter extends CustomPainter {
  const _TextSelectionPainter({
    required this.selection,
    required this.color,
    required this.zoom,
    required this.showHandles,
  });

  final List<Rect> selection;
  final Color color;
  final double zoom;
  final bool showHandles;

  @override
  void paint(Canvas canvas, Size size) {
    final z = zoom <= 0 ? 1.0 : zoom;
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

/// ネイティブ描画の受け付けを待っているPencilの接触と、その間の入力。
class _PendingNativeDown {
  _PendingNativeDown(this.down, this.scale);
  final PointerDownEvent down;
  final double scale;
  final List<PointerEvent> later = [];
}

/// 見開きの2ページを1枚の紙のように拡大縮小するための、共有のズーム。
class SharedCanvasZoom {
  final TransformationController controller = TransformationController();
  final GlobalKey viewportKey = GlobalKey();

  /// 一緒に表示しているページのキャンバス(Pencilの線をページをまたいで書くため)。
  final List<_EditorCanvasState> _inkMembers = [];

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
      final outerMedia = MediaQuery.of(context);
      return MediaQuery(
        data: outerMedia.copyWith(
            gestureSettings: _EditorCanvasState._panGestureSettings),
        child: InteractiveViewer(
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
          child: MediaQuery(
            data: outerMedia,
            child: SizedBox.fromSize(size: size, child: widget.child),
          ),
        ),
      );
    });
  }
}
