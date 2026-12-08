import 'dart:convert';
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show TransformationController;

import '../data/app_boxes.dart';
import '../data/doc_crdt.dart';
import '../data/hlc.dart';
import '../data/flatten_png.dart';
import '../data/freeboard_layout.dart';
import '../data/marker_suggestion_service.dart';
import '../data/pen_style_store.dart';
import '../data/pencil_input_service.dart';
import '../data/notebook_template.dart';
import '../data/import_service.dart';
import '../data/repository.dart';
import '../data/toc_service.dart';
import '../data/selection_render.dart';
import '../data/fsrs.dart';
import '../data/srs.dart';
import '../data/version_history.dart';
import '../ink/pen_case.dart';
import '../ink/pen_style.dart';
import '../data/stroke_cutting.dart';
import '../models/models.dart';
import '../widgets/selection_frame.dart';
import 'note_clipboard.dart';

enum EditorTool {
  view,
  pen,
  pencil,
  fountainPen,
  marker,
  eraser,
  lasso,
  shape,
  ruler,
  text,
  sticker,
  image,
  question,

  /// 書いた跡が少し経つと消える、発表用のレーザーペン。
  laser,
}

/// 手書き系(ストロークを描く)ツールか。
/// 消しゴムの種類。
enum EraserType { precise, standard, stroke }

/// 消去フィルタで分けるインクの種類。
enum EraseKind {
  pen('ペン'),
  pencil('鉛筆'),
  highlighter('蛍光ペン');

  const EraseKind(this.label);
  final String label;

  static EraseKind of(Stroke s) => s.isMarker
      ? highlighter
      : s.isPencil
          ? pencil
          : pen;
}

bool isDrawingTool(EditorTool tool) =>
    tool == EditorTool.pen ||
    tool == EditorTool.pencil ||
    tool == EditorTool.fountainPen ||
    tool == EditorTool.marker;

/// ペン系ツールの、初期状態のペンの種類。
const _defaultPenKinds = {
  EditorTool.pen: PenKind.ball,
  EditorTool.fountainPen: PenKind.fountain,
  EditorTool.pencil: PenKind.pencil,
  EditorTool.marker: PenKind.highlighter,
};

/// ストロークに保存するペン種別の文字列(既存データとの互換表記)。
String? strokeKindFor(PenKind kind) => switch (kind) {
      PenKind.ball || PenKind.highlighter => null,
      PenKind.fountain => 'fountain',
      PenKind.pencil => 'pencil',
      PenKind.brush => 'brush',
    };

/// ペンの色パレット
const penColors = [0xFF202124, 0xFFD93025, 0xFF1A73E8, 0xFF188038];

/// マーカーの色パレット(描画時に半透明で塗られる)
const markerColors = [0xFFFFEB3B, 0xFFFF80AB, 0xFF80D8FF, 0xFFB2FF59];

/// 付箋の色パレット(くすんだビンテージ調: マスタード・テラコッタ・
/// ダスティブルー・セージ・ダスティローズ)。前の鮮やかな色は
/// [vintageStickerColor] で読み込み時にこの色へ置き換える。
const stickerColors = [
  0xFFD4A84B,
  0xFFC4704F,
  0xFF6E8FA6,
  0xFF8E9B6A,
  0xFFC98B8B
];

/// 新しいテキストボックスの既定の書式。文字の大きさはポイント(ふつうを18とする)で持ち、ページの大きさによらない。
class TextDefaults {
  const TextDefaults({
    required this.color,
    required this.points,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.align = 0,
    this.boxStyle = 0,
    this.boxColor = 0xFFFFF59D,
  });

  final int color;
  final double points;
  final bool bold;
  final bool italic;
  final bool underline;
  final int align;
  final int boxStyle;
  final int boxColor;

  String encode() => jsonEncode({
        'c': color,
        'pt': points,
        'b': bold,
        'i': italic,
        'u': underline,
        'al': align,
        'bs': boxStyle,
        'bc': boxColor,
      });

  static TextDefaults? decode(String? raw) {
    if (raw == null) return null;
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return null;
      return TextDefaults(
        color: (j['c'] as num?)?.toInt() ?? penColors.first,
        points: (j['pt'] as num?)?.toDouble() ?? 18,
        bold: j['b'] == true,
        italic: j['i'] == true,
        underline: j['u'] == true,
        align: (j['al'] as num?)?.toInt() ?? 0,
        boxStyle: (j['bs'] as num?)?.toInt() ?? 0,
        boxColor: (j['bc'] as num?)?.toInt() ?? 0xFFFFF59D,
      );
    } catch (_) {
      return null;
    }
  }
}

/// 外から鳴らせる、中身のない通知役(画面の一部だけが聞く用)。
class _Signal extends ChangeNotifier {
  void fire() => notifyListeners();
}

class DocumentController extends ChangeNotifier {
  /// アプリ内スプリットスクリーンで、Pencil のネイティブ描画を受け持つノート
  /// (最後に触った側)。null ならどのノートでもよい。
  static final ValueNotifier<DocumentController?> inkFocus =
      ValueNotifier(null);

  DocumentController(
    this._repo,
    this.doc, {
    PencilInputService? pencilInput,
  }) : _pencilInput = pencilInput ?? PencilInputService.inMemory() {
    _remoteSub = _repo.remoteDocumentChanges.listen(_onRemoteChange);
    // この画面が最初に知っている内容: 画面の内容に、Hive の版・墓石を足したもの。
    final model = _safeToJson();
    Map<String, dynamic>? hive;
    try {
      hive = _repo.localDocumentJson(doc.id);
    } catch (_) {
      hive = null; // Hive が無い環境(テスト)では、画面の内容だけ。
    }
    _basis = model == null ? null : DocCrdt.alignBasis(model, hive);
    final seen = hive == null ? null : DocCrdt.maxVersion(hive);
    Hlc.shared.observe(seen);
    _repo.registerSaveHook(
      doc,
      basis: () => _basis,
      onWritten: (written, stamped, merged) {
        // 取り込んだときは、画面が追いつくまで「この画面が知っている内容」=自分が書いた内容を基準にする。
        // (取り込んだ内容を基準にすると、追いつく前の次の保存で他の端末の分を墓石にしてしまう)
        // updated を外して、次の保存でも必ず Hive の最新と見比べさせる。
        _basis = merged
            ? (Map<String, dynamic>.of(stamped)..remove('updated'))
            : written;
        // 他の端末・ウィンドウの書き込みを取り込んで書いた。画面の内容も追いつかせる。
        if (merged) _onRemoteChange(doc.id);
      },
    );
  }

  /// この画面が最後に読んだ/書いたノートの内容(版・墓石つき)。保存のとき、今の内容との差から
  /// 版を付ける基準になる。
  Map<String, dynamic>? _basis;

  Map<String, dynamic>? _safeToJson() {
    try {
      return doc.toJson();
    } catch (_) {
      return null;
    }
  }

  final StudyRepository _repo;
  final PencilInputService _pencilInput;
  final StudyDocument doc;

  EditorTool tool = EditorTool.pen;
  EditorTool _previousTool = EditorTool.eraser;
  int penColor = penColors.first;
  int markerColor = markerColors.first;

  /// ツールごとの太さ係数(スライダーで無段階調整)。
  /// ペン系・マーカー・消しゴムがそれぞれ自分の太さを記憶する。
  final Map<EditorTool, double> _widthFactors = {};

  /// ペン系ツールごとの設定(種類・筆圧感度・鋭さ・安定化など)。
  final Map<EditorTool, PenStyle> _penStyles = {
    for (final entry in PenStyleStore.load({
      for (final e in _defaultPenKinds.entries) e.key.name: e.value,
    }).entries)
      EditorTool.values.byName(entry.key): entry.value,
  };
  int pageIndex = 0;
  bool redoMode = false;
  bool showWeakHeatmap = false;
  bool shapeCorrectionEnabled = true;
  StrokeShape shapeTool = StrokeShape.rectangle;

  /// 図形ツールを「自動」で使う(Goodnotesと同じ。手で描いた形を図形に直す)。
  /// falseのときは[shapeTool]の図形を、ドラッグで引いた範囲に描く。
  bool shapeAuto = true;
  double rulerAngleDegrees = 0;
  int contentRevision = 0;

  // ---- 通知の2系統(1画ごとに画面全体を作り直さないため) ----
  //
  // [notifyListeners] は従来どおり「何かが変わった」を全員に知らせる。
  // それに加えて、聞く側が絞れるよう次の2つを用意する。
  //  * [shell]  ツールバー・ペンケース・タブ・ページ送りなど画面の枠。手書き・消しゴム・
  //             選択の移動など「1ページの中身だけが変わる」操作([_notifyPageContent])では鳴らさない
  //             (「元に戻す」「やり直し」ができるかどうかが変わったときだけは鳴らす)。
  //  * [pageContent] そのページの中身が変わったとき。[shell] が鳴るときは、
  //             キャンバスは [shell] も一緒に聞いているので、そちらでも作り直される。
  // 中身だけの通知を使うのは、下の「手書き・消す・選んだものの移動」系の操作だけ。
  // 迷う操作は従来の [notifyListeners](全員が作り直す=古い表示が残らない側)にしてある。
  final _Signal _shell = _Signal();
  final _Signal _canvasShell = _Signal();
  final Map<String, _Signal> _pageSignals = {};
  bool _shellCanUndo = false;
  bool _shellCanRedo = false;
  int _globalRevision = 0;
  final Map<String, int> _pageRevisions = {};

  /// ツールバーなど画面の枠が聞く通知。1ページの中身だけの変更では鳴らない。
  Listenable get shell => _shell;

  /// 各ページのキャンバスが聞く通知。[shell] と同じだが、「元に戻す/やり直しができるか」
  /// だけが変わったときは鳴らない(キャンバスはそれを使わない)。
  Listenable get canvasShell => _canvasShell;

  /// [pageId] のページの中身だけが変わったときに鳴る通知。
  Listenable pageContent(String pageId) =>
      _pageSignals.putIfAbsent(pageId, _Signal.new);

  /// ページの描き直しの目印。そのページを直したとき、またはノート全体に関わる
  /// 変更(元に戻す・他の端末の取り込みなど)があったときに増える。
  int pageRevision(String pageId) =>
      pageBaseRevision(pageId) + (_pageAppends[pageId] ?? 0);

  /// [pageRevision] から「線を末尾に1本足しただけ」の分を除いた目印。線の絵(PagePainter)の
  /// 作り直しの判定に使う(足しただけなら前の絵に重ねられる)。
  int pageBaseRevision(String pageId) =>
      _globalRevision + (_pageRevisions[pageId] ?? 0);

  final Map<String, int> _pageAppends = {};

  void _bumpContent([StudyPage? page, bool appendOnly = false]) {
    contentRevision++;
    if (appendOnly && page != null) {
      // 線を末尾に1本足しただけ。[pageBaseRevision] は進めない(進めると、ページの線の絵が
      // 毎回作り直しになり、前の絵に重ねる経路が使われない)。
      _pageAppends[page.id] = (_pageAppends[page.id] ?? 0) + 1;
      return;
    }
    if (page == null) {
      _globalRevision++;
    } else {
      _pageRevisions[page.id] = (_pageRevisions[page.id] ?? 0) + 1;
    }
  }

  @override
  void notifyListeners() {
    _shellCanUndo = canUndo;
    _shellCanRedo = canRedo;
    _shell.fire();
    _canvasShell.fire();
    super.notifyListeners();
  }

  /// [page] の手書き・画像・テキストの中身だけが変わったことを知らせる。
  /// 画面の枠([shell])は、元に戻す/やり直しの可否が変わったときだけ作り直す。
  void _notifyPageContent(StudyPage page) {
    if (!doc.pages.contains(page)) {
      notifyListeners();
      return;
    }
    if (canUndo != _shellCanUndo || canRedo != _shellCanRedo) {
      _shellCanUndo = canUndo;
      _shellCanRedo = canRedo;
      _shell.fire();
    }
    _pageSignals[page.id]?.fire();
    // 無限ボードは、保存のとき「いま開いているページ」の広さを変えることがある。
    final current = currentPage;
    if (!identical(current, page) && current.infiniteBoard) {
      _pageSignals[current.id]?.fire();
    }
    super.notifyListeners();
  }

  /// 画像メモ・テキストボックスが載っているページ(無ければ null)。
  StudyPage? _pageHolding(Object note) {
    for (final p in doc.pages) {
      if (note is ImageNote
          ? p.imageNotes.contains(note)
          : p.textNotes.contains(note as TextNote)) {
        return p;
      }
    }
    return null;
  }

  final List<VoidCallback> _undoStack = [];
  Timer? _saveTimer;
  Future<void> _saveTail = Future.value();
  bool _savePending = false;

  /// 貼り付けたばかりの選択。キャンバスが受け取って投げ縄の選択にする。
  SelectionSet? _pendingSelection;
  StudyPage? _pendingSelectionPage;

  bool get canUndo => !readOnly && (_undoStack.isNotEmpty || _editDirty);

  /// 「元に戻す」で戻せる操作の数(AIの変更を入れた直後と比べて、その後に編集したかを調べる)。
  int get undoDepth => _undoStack.length;

  /// アプリ内クリップボードに(手書き・画像・テキストの)何かがあるか。
  bool get hasClipboardContent => NoteClipboard.instance.hasContent;

  /// 以前は画像だけのコピーだった名前。いまはアプリ内クリップボード全体を指す。
  bool get hasCopiedImageNote => hasClipboardContent;

  /// 入れたばかりの画像メモ。キャンバスが受け取って選んだ状態にする(すぐ動かせるように)。
  ImageNote? _justAddedImage;

  /// [page] に入れたばかりの画像メモを受け取る(一度だけ)。
  ImageNote? takeJustAddedImage(StudyPage page) {
    final note = _justAddedImage;
    if (note == null || !page.imageNotes.contains(note)) return null;
    _justAddedImage = null;
    return note;
  }

  bool get palmRejectionEnabled => _pencilInput.palmRejectionEnabled;
  bool get palmRejectionActive => _pencilInput.palmRejectionActive;

  StudyPage get currentPage => doc.pages[pageIndex];

  int get currentColor =>
      activeSlot?.color ??
      switch (tool) {
        EditorTool.marker => markerColor,
        EditorTool.sticker => markerStickerColor,
        _ => penColor,
      };

  // ---- ペンケース(自由ノート方式。ペンを並べて1本ずつ設定を持つ) ----

  final List<PenSlot> penCase = ensureBarSlots(PenStyleStore.loadPenCase());

  /// ペンの仲間のうち、バーに出さない(外した)ツール:
  /// 鉛筆・万年筆のツール単体、蛍光ペン、レーザー。ペン以外の道具は今のまま。
  static const removedTools = {
    EditorTool.pencil,
    EditorTool.fountainPen,
    EditorTool.marker,
    EditorTool.laser,
  };

  /// [t]が外したペンの仲間なら、ペン(ペン1)に戻す。
  static EditorTool sanitizeTool(EditorTool t) =>
      removedTools.contains(t) ? EditorTool.pen : t;

  /// ペン(ペンの種類のうち、蛍光ペン・消しゴム・投げ縄・レーザー以外)か。
  static bool isBarPenType(PenType type) =>
      type.isInk && type != PenType.highlighter;

  /// 保存されたペンケースに、ペン2本・消しゴム・投げ縄が足りなければ補う。
  /// 並びは変えず、足りない分を末尾に足すだけ(保存済みの設定は壊さない)。
  static List<PenSlot> ensureBarSlots(List<PenSlot> slots) {
    final result = List.of(slots);
    final pens = result.where((s) => isBarPenType(s.type)).length;
    for (var i = pens; i < 2; i++) {
      result.add(PenSlot.defaults(PenType.ball,
          id: 'bar-pen-${i + 1}', color: i == 0 ? null : 0xFFD93025));
    }
    if (!result.any((s) => s.type == PenType.eraser)) {
      result.add(PenSlot.defaults(PenType.eraser, id: 'bar-eraser'));
    }
    if (!result.any((s) => s.type == PenType.lasso)) {
      result.add(PenSlot.defaults(PenType.lasso, id: 'bar-lasso'));
    }
    return result;
  }

  /// バーに並べるペンケースの番号。ペン1・ペン2(今の並びの先頭2本)・消しゴム・投げ縄。
  List<int> get barSlotIndices {
    final pens = <int>[];
    var eraser = -1, lasso = -1;
    for (var i = 0; i < penCase.length; i++) {
      final type = penCase[i].type;
      if (isBarPenType(type)) {
        if (pens.length < 2) pens.add(i);
      } else if (type == PenType.eraser && eraser < 0) {
        eraser = i;
      } else if (type == PenType.lasso && lasso < 0) {
        lasso = i;
      }
    }
    return [
      ...pens,
      if (eraser >= 0) eraser,
      if (lasso >= 0) lasso,
    ];
  }

  /// ペン1・ペン2の番号(バーの並びの先頭から)。なければ null。
  int? penSlotIndex(int number) {
    final pens = [
      for (final i in barSlotIndices)
        if (isBarPenType(penCase[i].type)) i
    ];
    return number >= 0 && number < pens.length ? pens[number] : null;
  }

  /// ツールごとに最後に選んだペンケースの1本(Pencilの切り替えで戻すため)。
  final Map<EditorTool, String> _lastSlotByTool = {};

  /// Pencilなどでツールだけ切り替わったとき、そのツールの直前のペンを選び直す。
  void _restoreSlotForTool() {
    if (activeSlot != null) return;
    final id = _lastSlotByTool[tool];
    var index = id == null ? -1 : penCase.indexWhere((s) => s.id == id);
    if (index < 0) {
      index = barSlotIndices.firstWhere(
          (i) => toolForPenType(penCase[i].type) == tool,
          orElse: () => -1);
    }
    if (index >= 0) _activeSlotIndex = index;
  }

  /// 起動時は、今のツール(ペン)に合うペンケースの最初の1本を選んでおく。
  late int? _activeSlotIndex = () {
    final index =
        penCase.indexWhere((slot) => toolForPenType(slot.type) == tool);
    return index < 0 ? null : index;
  }();
  final List<int> customColors = PenStyleStore.loadCustomColors();

  /// ペンケースから選んだペン。別のツールに切り替えると無効になる。
  PenSlot? get activeSlot {
    final index = _activeSlotIndex;
    if (index == null || index < 0 || index >= penCase.length) return null;
    final slot = penCase[index];
    return toolForPenType(slot.type) == tool ? slot : null;
  }

  int? get activeSlotIndex => activeSlot == null ? null : _activeSlotIndex;

  static EditorTool toolForPenType(PenType type) => switch (type) {
        PenType.highlighter => EditorTool.marker,
        PenType.eraser => EditorTool.eraser,
        PenType.lasso => EditorTool.lasso,
        PenType.laser => EditorTool.laser,
        _ => EditorTool.pen,
      };

  void selectPenSlot(int index) {
    if (readOnly || index < 0 || index >= penCase.length) return;
    _activeSlotIndex = index;
    final next = toolForPenType(penCase[index].type);
    _lastSlotByTool[next] = penCase[index].id;
    if (tool != next) _previousTool = tool;
    tool = next;
    notifyListeners();
  }

  void updatePenSlot(int index, PenSlot slot) {
    if (index < 0 || index >= penCase.length) return;
    penCase[index] = slot;
    _savePenCase();
    notifyListeners();
  }

  /// ペンケースの末尾に[type]のペンを足して選ぶ。
  void addPenSlot(PenType type) {
    penCase.add(PenSlot.defaults(type, id: newId()));
    _savePenCase();
    selectPenSlot(penCase.length - 1);
  }

  void removePenSlot(int index) {
    if (penCase.length <= 1 || index < 0 || index >= penCase.length) return;
    penCase.removeAt(index);
    final active = _activeSlotIndex;
    if (active != null) {
      if (active == index) {
        _activeSlotIndex = null;
        tool = EditorTool.view;
      } else if (active > index) {
        _activeSlotIndex = active - 1;
      }
    }
    _savePenCase();
    notifyListeners();
  }

  void movePenSlot(int from, int to) {
    if (from == to || from < 0 || from >= penCase.length) return;
    final activeId = activeSlot?.id;
    final slot = penCase.removeAt(from);
    penCase.insert(to.clamp(0, penCase.length), slot);
    if (activeId != null) {
      _activeSlotIndex = penCase.indexWhere((s) => s.id == activeId);
    }
    _savePenCase();
    notifyListeners();
  }

  void addCustomColor(int color) {
    customColors
      ..remove(color)
      ..add(color);
    PenStyleStore.saveCustomColors(customColors);
    notifyListeners();
  }

  void removeCustomColor(int color) {
    if (!customColors.remove(color)) return;
    PenStyleStore.saveCustomColors(customColors);
    notifyListeners();
  }

  void _savePenCase() => PenStyleStore.savePenCase(penCase);

  // ---- 書き込み設定 ----

  late final Map<String, bool> _writing = PenStyleStore.loadWritingSettings();

  /// ぐしゃぐしゃと塗りつぶすように書くと、その下の線を消す。
  bool get scribbleToErase => _writing['scribbleToErase'] ?? false;

  // ---- ページのめくり方(水平・垂直・2ページ) ----

  PageTurnMode defaultPageTurn =
      PageTurnMode.fromName(PenStyleStore.loadDefaultPageTurn()) ??
          PageTurnMode.horizontal;

  /// このノートのめくり方。ノートで指定がなければデフォルト。
  PageTurnMode get pageTurnMode => doc.pageTurn ?? defaultPageTurn;

  void setNotePageTurn(PageTurnMode mode) {
    doc.pageTurn = mode;
    _save();
    notifyListeners();
  }

  /// 右とじ(右から左へめくる)か。国語の教科書など。
  bool get rightToLeft => doc.rightToLeft;

  void setRightToLeft(bool value) {
    if (doc.rightToLeft == value) return;
    doc.rightToLeft = value;
    _save();
    notifyListeners();
  }

  void setDefaultPageTurn(PageTurnMode mode) {
    defaultPageTurn = mode;
    PenStyleStore.saveDefaultPageTurn(mode.name);
    notifyListeners();
  }

  /// 見開き表示(左に奇数ページ、右に偶数ページを並べる)。
  bool get spreadView => pageTurnMode == PageTurnMode.twoPage;

  /// 見開きの左ページ(0始まりの偶数)。
  int get spreadStart => (pageIndex ~/ 2) * 2;

  /// 自由ノートの設定画面にある、端末ごとのオン/オフ設定。
  ///
  /// - highlightNormal: 蛍光ペンを重ねても濃くしない(ハイライトブレンド「通常」)
  /// - nightContent: ダークモードでページも暗く表示する(コンテンツのナイト表示)
  /// - freeCanvas: ページの外まで自由に動かせる(キャンバス自由移動)
  /// - railLeft: ペンケースを左側に置く(サイドバーの位置)
  /// - aiAssistant: ノート内にAIアシスタントを表示
  bool writingFlag(String key, {bool fallback = false}) =>
      _writing[key] ?? fallback;

  void setWritingFlag(String key, bool value) {
    if (_writing[key] == value) return;
    _writing[key] = value;
    PenStyleStore.saveWritingSettings(_writing);
    notifyListeners();
  }

  /// 文字認識に使う言語(ja / en / zh / ko)。
  String get documentLanguage =>
      PenStyleStore.loadString('documentLanguage') ?? 'ja';

  void setDocumentLanguage(String code) {
    PenStyleStore.saveString('documentLanguage', code);
    notifyListeners();
  }

  /// 定規の単位(metric / inch)。
  bool get rulerInches => PenStyleStore.loadString('rulerUnit') == 'inch';

  void setRulerInches(bool inches) {
    PenStyleStore.saveString('rulerUnit', inches ? 'inch' : 'metric');
    notifyListeners();
  }

  bool get multiplyHighlights => !writingFlag('highlightNormal');
  bool get nightContent => writingFlag('nightContent');
  bool get freeCanvas => writingFlag('freeCanvas');
  bool get railOnLeft => writingFlag('railLeft');

  /// 投げ縄の設定(端末ごと)。形は自由線/四角、選ぶものは手書き・画像・テキストのオンオフ。
  bool get lassoRect => writingFlag('lassoRect');
  bool get lassoPicksStrokes => writingFlag('lassoStrokes', fallback: true);
  bool get lassoPicksImages => writingFlag('lassoImages', fallback: true);

  /// 閉じた丸を書いて1.5秒以内に長押しすると、その丸の中を投げ縄で選ぶ。
  bool get circleToLasso => writingFlag('circleToLasso', fallback: true);
  bool get lassoPicksTexts => writingFlag('lassoTexts', fallback: true);

  /// 選ぶものの種類をオンオフする。全部オフにすると何も選べなくなるので、最後の1つは消さない。
  void setLassoPick(String key, bool value) {
    if (!value) {
      final others = {
        'lassoStrokes': lassoPicksStrokes,
        'lassoImages': lassoPicksImages,
        'lassoTexts': lassoPicksTexts,
      }..remove(key);
      if (!others.values.any((v) => v)) return;
    }
    setWritingFlag(key, value);
  }

  /// ノート内検索の語句。ページ上の一致した文字を光らせる。
  String searchQuery = '';

  void setSearchQuery(String query) {
    if (searchQuery == query) return;
    searchQuery = query;
    notifyListeners();
  }

  /// [undoable] なら、ノート名を変えたことを「元に戻す」で戻せる(AIの編集用)。
  void setDocumentInfo(
      {String? title, String? subject, bool undoable = false}) {
    if (undoable && title != null && title.trim().isNotEmpty) {
      final old = doc.title;
      _pushUndo(() => doc.title = old);
    }
    if (title != null && title.trim().isNotEmpty) doc.title = title.trim();
    if (subject != null) doc.subject = subject.trim();
    _save();
    notifyListeners();
  }

  void setScribbleToErase(bool value) {
    _writing['scribbleToErase'] = value;
    PenStyleStore.saveWritingSettings(_writing);
    notifyListeners();
  }

  /// 太さスライダーが操作する対象ツール。図形・定規はペンの太さを使う。
  EditorTool get _widthToolKey => switch (tool) {
        EditorTool.shape || EditorTool.ruler => EditorTool.pen,
        _ => tool,
      };

  double get widthFactor => _widthFactors[_widthToolKey] ?? 1.0;

  /// ストローク幅(画像ピクセル)。画像の解像度に対する比率で決める。
  double strokeWidth(StudyPage page) {
    final slot = activeSlot;
    if (slot != null && slot.type.isInk) return slot.widthOn(page.imageWidth);
    final base = switch (tool) {
      EditorTool.marker => page.imageWidth * 0.016,
      // 鉛筆は傾けたとき太くなる余地を持たせるためベースをやや太めに取る
      // (通常の筆圧では細めに描かれる)。
      EditorTool.pencil => page.imageWidth * 0.0050,
      _ => page.imageWidth * 0.0035,
    };
    return base * widthFactor;
  }

  double eraserRadius(StudyPage page) {
    final slot = activeSlot;
    if (slot != null && slot.type == PenType.eraser) {
      return slot.widthOn(page.imageWidth);
    }
    return page.imageWidth * 0.014 * (_widthFactors[EditorTool.eraser] ?? 1.0);
  }

  /// レーザーペンの色と太さ(画像座標)。
  int get laserColor => activeSlot?.color ?? 0xFFFF3B30;

  double laserWidth(StudyPage page) =>
      (activeSlot?.widthOn(page.imageWidth)) ?? page.imageWidth * 0.006;

  double textFontSize(StudyPage page) => page.imageWidth * 0.028;

  /// 読み取り専用モード(Goodnotes): 書き込みツールを隠し、ペンでは何も書けない。
  /// 移動・拡大縮小・リンクだけが使える。オンの間はツールを変えられず、オフにすると元のツールに戻る。
  bool readOnly = false;
  EditorTool _toolBeforeReadOnly = EditorTool.pen;

  void setReadOnly(bool value) {
    if (readOnly == value) return;
    if (value) {
      // 入力中の文字は確定してから閉じる。
      textEditCommitter?.call();
      _toolBeforeReadOnly = tool == EditorTool.view ? EditorTool.pen : tool;
      readOnly = true;
      tool = EditorTool.view;
    } else {
      readOnly = false;
      tool = _toolBeforeReadOnly;
    }
    notifyListeners();
  }

  void toggleReadOnly() => setReadOnly(!readOnly);

  void setTool(EditorTool t) {
    if (readOnly) return;
    if (tool == t) return;
    _previousTool = tool;
    tool = t;
    notifyListeners();
  }

  /// Pencilのダブルタップ設定「前のツールに切り替え」に対応する。
  void switchToPreviousTool() {
    if (readOnly) return;
    final next = sanitizeTool(_previousTool);
    _previousTool = tool;
    tool = next;
    _restoreSlotForTool();
    notifyListeners();
  }

  /// Pencilの設定「現在のツールと消しゴムを切り替え」に対応する。
  void toggleEraserTool() {
    if (tool == EditorTool.eraser) {
      switchToPreviousTool();
    } else if (!readOnly) {
      _previousTool = tool;
      tool = EditorTool.eraser;
      _restoreSlotForTool();
      notifyListeners();
    }
  }

  void setColor(int c) {
    if (tool == EditorTool.marker) {
      markerColor = c;
    } else if (tool == EditorTool.sticker) {
      markerStickerColor = c;
    } else {
      penColor = c;
    }
    notifyListeners();
  }

  void setWidthFactor(double f) {
    _widthFactors[_widthToolKey] = f;
    notifyListeners();
  }

  /// ペン系ツールの設定。ペン系以外では既定のボールペン設定を返す。
  PenStyle penStyleFor(EditorTool t) =>
      _penStyles[t] ?? PenStyle.defaults(_defaultPenKinds[t] ?? PenKind.ball);

  PenStyle get currentPenStyle => activeSlot?.penStyle ?? penStyleFor(tool);

  void setPenStyle(EditorTool t, PenStyle style) {
    if (!_defaultPenKinds.containsKey(t)) return;
    _penStyles[t] = style;
    PenStyleStore.save({
      for (final entry in _penStyles.entries) entry.key.name: entry.value,
    });
    notifyListeners();
  }

  void setShapeTool(StrokeShape shape) {
    shapeTool = shape;
    shapeAuto = false;
    if (tool != EditorTool.shape) setTool(EditorTool.shape);
    notifyListeners();
  }

  void setShapeAuto() {
    shapeAuto = true;
    if (tool != EditorTool.shape) setTool(EditorTool.shape);
    notifyListeners();
  }

  void setRulerAngle(double degrees) {
    rulerAngleDegrees = degrees;
    if (tool != EditorTool.ruler) setTool(EditorTool.ruler);
    notifyListeners();
  }

  void toggleShapeCorrection() {
    shapeCorrectionEnabled = !shapeCorrectionEnabled;
    notifyListeners();
  }

  void togglePalmRejection() {
    if (_pencilInput.setPalmRejectionEnabled(!palmRejectionEnabled)) {
      notifyListeners();
    }
  }

  /// どのページでも、Pencilが最後に触れた・浮いていた時刻(縦つなぎで、手のひらが
  /// 別のページに触れても無視するため)。
  DateTime? lastPencilContactAt;

  void recordPencilInput({bool contact = true}) {
    if (contact) lastPencilContactAt = DateTime.now();
    if (_pencilInput.recordPencilInput()) notifyListeners();
  }

  bool shouldRejectPointer(PointerDeviceKind kind) {
    final isFreehandTool = isDrawingTool(tool) ||
        tool == EditorTool.eraser ||
        tool == EditorTool.lasso ||
        tool == EditorTool.shape ||
        tool == EditorTool.ruler;
    return _pencilInput.shouldRejectPointer(
      kind,
      isFreehandTool: isFreehandTool,
    );
  }

  void setPageIndex(int i) {
    pageIndex = i.clamp(0, doc.pages.length - 1);
    // 次にこのノートを開いたとき、このページから開く(この端末だけに覚える)。
    unawaited(AppBoxes.maybe('settings')?.put(
        'lastPage:${doc.id}', doc.pages.isEmpty ? 0 : doc.pages[pageIndex].id));
    notifyListeners();
  }

  /// 前回このノートで最後に開いていたページ(無ければ0)。
  static int lastPageOf(StudyDocument doc) {
    final id = AppBoxes.maybe('settings')?.get('lastPage:${doc.id}');
    final i = doc.pages.indexWhere((p) => p.id == id);
    return i < 0 ? 0 : i;
  }

  /// ページをめくっても同じ拡大縮小を保つための、ノート共通の表示位置。
  /// 各ページのキャンバスが、表示を変えたらここへ書き、ここが変わったら合わせる。
  final TransformationController pageView = TransformationController();

  void toggleRedoMode() {
    redoMode = !redoMode;
    if (redoMode) tool = EditorTool.view;
    notifyListeners();
  }

  void toggleWeakHeatmap() {
    showWeakHeatmap = !showWeakHeatmap;
    notifyListeners();
  }

  // ---- 編集操作(すべてundo対応・即保存) ----

  final Map<String, DateTime> _handwritingEditedAt = {};

  /// ページの手書きを最後に直した時刻(このノートを開いてから)。文字集めが、書いている最中のページを避けるのに使う。
  DateTime? handwritingEditedAt(String pageId) => _handwritingEditedAt[pageId];

  /// 手書きを直した。認識の記録(指紋)があるページは、検索用の文字を残したまま、
  /// 文字集めが指紋の違いを見て(書き終わってから)読み直す。記録のない旧いページだけ、従来どおり捨てて読み直す。
  void _handwritingEdited(StudyPage page) {
    _handwritingEditedAt[page.id] = DateTime.now();
    if (page.readMark?.hw == null) page.handwrittenText = null;
  }

  void addStroke(StudyPage page, Stroke stroke) {
    _handwritingEdited(page);
    page.strokes.add(stroke);
    _pushUndo(() => page.strokes.remove(stroke));
    _lastAddedStroke = stroke;
    _lastAddedUndoDepth = _undoStack.length;
    _save(page, true);
    _notifyPageContent(page);
  }

  Stroke? _lastAddedStroke;
  int _lastAddedUndoDepth = 0;

  /// 直前に書いた線 [stroke] を、取り消しの履歴に残さずに消す(丸で囲んで選ぶ: 丸の線は選択のためだけの線)。
  /// その線を書いた直後(ほかの操作が挟まっていない)なら、書いた記録ごとなかったことにする。
  void discardStroke(StudyPage page, Stroke stroke) {
    if (!page.strokes.remove(stroke)) return;
    if (identical(_lastAddedStroke, stroke) &&
        _undoStack.length == _lastAddedUndoDepth &&
        _undoStack.isNotEmpty) {
      _undoStack.removeLast();
    }
    _lastAddedStroke = null;
    _handwritingEdited(page);
    _bumpContent(page);
    _save(page);
    _notifyPageContent(page);
  }

  void transformStrokes(
    StudyPage page,
    List<Stroke> strokes, {
    double scale = 1,
    double rotationDegrees = 0,
  }) {
    if (strokes.isEmpty || (scale == 1 && rotationDegrees == 0)) return;
    _boundsEpoch++;
    _handwritingEdited(page);
    final oldPoints = {
      for (final stroke in strokes) stroke: List.of(stroke.points)
    };
    final oldWidths = {for (final stroke in strokes) stroke: stroke.width};
    final allPoints = [for (final stroke in strokes) ...stroke.points];
    if (allPoints.isEmpty) return;
    final left = allPoints.map((p) => p.dx).reduce(math.min);
    final right = allPoints.map((p) => p.dx).reduce(math.max);
    final top = allPoints.map((p) => p.dy).reduce(math.min);
    final bottom = allPoints.map((p) => p.dy).reduce(math.max);
    final center = Offset((left + right) / 2, (top + bottom) / 2);
    final radians = rotationDegrees * math.pi / 180;
    final cosine = math.cos(radians);
    final sine = math.sin(radians);
    for (final stroke in strokes) {
      for (var i = 0; i < stroke.points.length; i++) {
        final relative = (stroke.points[i] - center) * scale;
        stroke.points[i] = center +
            Offset(
              relative.dx * cosine - relative.dy * sine,
              relative.dx * sine + relative.dy * cosine,
            );
      }
      stroke.width *= scale.abs();
    }
    _pushUndo(() {
      for (final stroke in strokes) {
        stroke.points
          ..clear()
          ..addAll(oldPoints[stroke]!);
        stroke.width = oldWidths[stroke]!;
      }
    });
    _save(page);
    _notifyPageContent(page);
  }

  /// 選んだものを、枠 [from] から枠 [to] へ写す(移動・拡大縮小・回転をまとめて)。
  /// ドラッグが終わったときに1回だけ呼ぶので、元に戻すも1回で済む。
  /// 手書きは点と太さを、画像・テキストは枠と向き(テキストは文字の大きさも)を変える。
  void transformSelection(
    StudyPage page,
    SelectionSet selection,
    FrameGeometry from,
    FrameGeometry to,
  ) {
    final t = FrameTransform(from, to);
    if (selection.isEmpty || t.isIdentity) return;
    if (selection.strokes.isNotEmpty) _handwritingEdited(page);
    _boundsEpoch++;
    final oldPoints = {for (final s in selection.strokes) s: List.of(s.points)};
    final oldWidths = {for (final s in selection.strokes) s: s.width};
    final oldImages = {
      for (final i in selection.images) i: (i.rect, i.rotation)
    };
    final oldTexts = {
      for (final n in selection.texts) n: (n.rect, n.fontSize, n.rotation)
    };
    for (final s in selection.strokes) {
      for (var i = 0; i < s.points.length; i++) {
        s.points[i] = t.apply(s.points[i]);
      }
      s.width *= t.scale.abs();
    }
    for (final i in selection.images) {
      final c = t.apply(i.rect.center);
      final size = Size(i.rect.width * t.scale, i.rect.height * t.scale);
      i.rect =
          Rect.fromCenter(center: c, width: size.width, height: size.height);
      i.rotation = (i.rotation + t.rotationDegrees) % 360;
      if (i.rotation < 0) i.rotation += 360;
    }
    for (final n in selection.texts) {
      // 中心を写して、比率どおり拡大縮小し、向きも回す。
      final c = t.apply(n.rect.center);
      n.rect = Rect.fromCenter(
          center: c,
          width: n.rect.width * t.scale,
          height: n.rect.height * t.scale);
      n.fontSize *= t.scale.abs();
      n.rotation = (n.rotation + t.rotationDegrees) % 360;
      if (n.rotation < 0) n.rotation += 360;
    }
    _pushUndo(() {
      for (final s in selection.strokes) {
        s.points
          ..clear()
          ..addAll(oldPoints[s]!);
        s.width = oldWidths[s]!;
      }
      for (final i in selection.images) {
        final (rect, rotation) = oldImages[i]!;
        i.rect = rect;
        i.rotation = rotation;
      }
      for (final n in selection.texts) {
        final (rect, fontSize, rotation) = oldTexts[n]!;
        n.rect = rect;
        n.fontSize = fontSize;
        n.rotation = rotation;
      }
    });
    _save(page);
    _notifyPageContent(page);
  }

  /// 選んだ手書き・画像・テキストを少しずらして複製する(元に戻すは1回)。
  /// 戻り値のコピーを新しい選択にできるよう返す。
  SelectionSet duplicateSelection(StudyPage page, SelectionSet selection) {
    if (selection.isEmpty) return SelectionSet();
    final delta = Offset(page.imageWidth * 0.02, page.imageWidth * 0.02);
    final strokes = [
      for (final s in page.strokes)
        if (selection.strokes.contains(s)) _copyStroke(s, delta),
    ];
    final images = [
      for (final i in page.imageNotes)
        if (selection.images.contains(i)) _copyImage(i, delta),
    ];
    final texts = [
      for (final t in page.textNotes)
        if (selection.texts.contains(t)) _copyText(t, delta),
    ];
    if (strokes.isNotEmpty) _handwritingEdited(page);
    page.strokes.addAll(strokes);
    page.imageNotes.addAll(images);
    page.textNotes.addAll(texts);
    _pushUndo(() {
      page.strokes.removeWhere(strokes.contains);
      page.imageNotes.removeWhere(images.contains);
      page.textNotes.removeWhere(texts.contains);
    });
    _save(page);
    _notifyPageContent(page);
    return SelectionSet(strokes: strokes, images: images, texts: texts);
  }

  /// 選んだ手書き・画像・テキストをまとめて消す(元に戻すは1回。並び順も戻る)。
  void deleteSelection(StudyPage page, SelectionSet selection) {
    if (selection.isEmpty) return;
    // 消す前の並び順を覚えておき、元に戻すときに同じ位置へ入れ直す。
    List<(int, T)> take<T>(List<T> list, Set<T> chosen) {
      final removed = <(int, T)>[
        for (var i = 0; i < list.length; i++)
          if (chosen.contains(list[i])) (i, list[i]),
      ];
      list.removeWhere(chosen.contains);
      return removed;
    }

    void restore<T>(List<T> list, List<(int, T)> removed) {
      for (final (index, item) in removed) {
        list.insert(index.clamp(0, list.length), item);
      }
    }

    if (selection.strokes.isNotEmpty) _handwritingEdited(page);
    final strokes = take(page.strokes, selection.strokes);
    final images = take(page.imageNotes, selection.images);
    final texts = take(page.textNotes, selection.texts);
    if (strokes.isEmpty && images.isEmpty && texts.isEmpty) return;
    _pushUndo(() {
      restore(page.strokes, strokes);
      restore(page.imageNotes, images);
      restore(page.textNotes, texts);
    });
    _save(page);
    _notifyPageContent(page);
  }

  /// 選んだ手書きとテキストの色を変える(画像は変わらない。元に戻すは1回)。
  void recolorSelection(StudyPage page, SelectionSet selection, int color) {
    final strokes = [
      for (final s in selection.strokes)
        if (s.color != color) s,
    ];
    final texts = [
      for (final t in selection.texts)
        if (t.color != color) t,
    ];
    if (strokes.isEmpty && texts.isEmpty) return;
    if (strokes.isNotEmpty) _handwritingEdited(page);
    final oldStroke = {for (final s in strokes) s: s.color};
    final oldText = {for (final t in texts) t: t.color};
    for (final s in strokes) {
      s.color = color;
    }
    for (final t in texts) {
      t.color = color;
    }
    _pushUndo(() {
      oldStroke.forEach((s, c) => s.color = c);
      oldText.forEach((t, c) => t.color = c);
    });
    _save(page);
    _notifyPageContent(page);
  }

  void recolorStrokes(StudyPage page, List<Stroke> strokes, int color) {
    if (strokes.isEmpty || strokes.every((stroke) => stroke.color == color)) {
      return;
    }
    _handwritingEdited(page);
    final oldColors = {for (final stroke in strokes) stroke: stroke.color};
    for (final stroke in strokes) {
      stroke.color = color;
    }
    _pushUndo(() {
      for (final stroke in strokes) {
        stroke.color = oldColors[stroke]!;
      }
    });
    _save(page);
    _notifyPageContent(page);
  }

  /// 投げ縄で選択したストロークをまとめて削除する。
  void deleteStrokes(StudyPage page, List<Stroke> strokes) {
    if (strokes.isEmpty) return;
    _handwritingEdited(page);
    page.strokes.removeWhere(strokes.contains);
    _pushUndo(() => page.strokes.addAll(strokes));
    _save(page);
    _notifyPageContent(page);
  }

  /// 指定座標付近のストロークを消す(ストローク単位の消しゴム)
  /// 消しゴムの種類。true=触れた部分だけ削る(ピクセル消しゴム)、
  /// false=触れたストローク全体を消す(オブジェクト消しゴム)。
  /// 触れた部分だけを消す種類(精密・標準)か。
  bool get partialEraser => eraserType != EraserType.stroke;

  void setPartialEraser(bool v) =>
      setEraserType(v ? EraserType.standard : EraserType.stroke);

  /// 消しゴムの種類(Goodnotes: 精密 / 標準 / ストローク)。この端末に覚える。
  /// - 精密: 消しゴムの円に入った部分だけを、円の縁ぴったりで切って消す
  /// - 標準: 円に触れた部分(点・線分)を取り除く
  /// - ストローク: 触れた線をまるごと消す
  EraserType get eraserType {
    if (writingFlag('eraserPrecise')) return EraserType.precise;
    if (writingFlag('eraserStandard')) return EraserType.standard;
    return EraserType.stroke;
  }

  void setEraserType(EraserType type) {
    if (eraserType == type) return;
    _writing['eraserPrecise'] = type == EraserType.precise;
    _writing['eraserStandard'] = type == EraserType.standard;
    PenStyleStore.saveWritingSettings(_writing);
    notifyListeners();
  }

  /// 消去フィルタ: 消す対象にするインクの種類(ペン・鉛筆・蛍光ペン)。既定はすべて。
  bool eraseFilterAllows(EraseKind kind) =>
      writingFlag('eraseFilter.${kind.name}', fallback: true);

  void setEraseFilter(EraseKind kind, bool value) =>
      setWritingFlag('eraseFilter.${kind.name}', value);

  bool _erasable(Stroke s) => eraseFilterAllows(EraseKind.of(s));

  /// 消したら前のツールに戻る(Goodnotesの「自動で選択解除」)。
  bool get eraserAutoDeselect => writingFlag('eraserAutoDeselect');

  void setEraserAutoDeselect(bool v) => setWritingFlag('eraserAutoDeselect', v);

  /// ページのインクをすべて消す(元に戻せる)。
  void clearPageInk(StudyPage page) {
    if (readOnly || page.strokes.isEmpty) return;
    deleteStrokes(page, List<Stroke>.of(page.strokes));
  }

  void eraseAt(StudyPage page, Offset imagePoint, double radius) =>
      eraseAlong(page, imagePoint, imagePoint, radius);

  /// [from] から [to] へ消しゴムを動かしたとき、その間の線も飛ばさず消す(1回だけの操作用)。
  void eraseAlong(StudyPage page, Offset from, Offset to, double radius) {
    beginErase(page);
    eraseAlongQuiet(page, from, to, radius);
    endErase(page);
  }

  // ---- 消しゴムで1回なぞる間 ----
  // なぞっている間は、画面全体の作り直し・保存の予約・元に戻すの記録をせず、
  // 線を取り除くだけにする(文字の多いノートで、1回動かすごとに全体を描き直すと遅れる)。
  // 指を離したとき([endErase])に、保存・更新・元に戻す(1回で戻る)をまとめて行う。

  StudyPage? _erasePage;
  List<Stroke>? _eraseBefore;
  bool _eraseChanged = false;

  /// なぞり始め。
  void beginErase(StudyPage page) {
    if (_erasePage != null) endErase(_erasePage!);
    _erasePage = page;
    _eraseBefore = List<Stroke>.of(page.strokes);
    _eraseChanged = false;
  }

  /// [from] から [to] の間を消す。変わった範囲(画像座標)を返す。何も消えなければ null。
  /// 位置は端末から飛び飛びにしか届かないので、間を消しゴムの半分の幅ごとに埋める。
  Rect? eraseAlongQuiet(StudyPage page, Offset from, Offset to, double radius) {
    if (page.strokes.isEmpty) return null;
    final distance = (to - from).distance;
    // 精密消しゴムは円の縁で切るので、間をより細かく埋めて縁をなめらかにする。
    final spacing = eraserType == EraserType.precise ? 0.2 : 0.5;
    final steps =
        math.max(1, (distance / math.max(1.0, radius * spacing)).ceil());
    Rect? damage;
    for (var i = 1; i <= steps; i++) {
      final point = steps == 1 ? to : from + (to - from) * (i / steps);
      final hit = _eraseStep(page, point, radius);
      if (hit != null) {
        damage = damage == null ? hit : damage.expandToInclude(hit);
      }
    }
    if (damage != null) _eraseChanged = true;
    return damage;
  }

  /// なぞり終わり。消えた線があれば、保存・更新・元に戻す(1回)をまとめて行う。
  void endErase(StudyPage page) {
    final before = _eraseBefore;
    final changed = _eraseChanged;
    _erasePage = null;
    _eraseBefore = null;
    _eraseChanged = false;
    if (before == null || !changed) return;
    // 「自動で選択解除」: 消し終わったら前のツールに戻る。
    final deselect = eraserAutoDeselect && tool == EditorTool.eraser;
    _handwritingEdited(page);
    // ページの線リスト全体を入れ替えず、消えた線・できた切れ端だけを戻す/やり直す
    // (間に別の端末から取り込んだ線を、消してしまわないように)。
    final afterList = List<Stroke>.of(page.strokes);
    final beforeSet = Set<Stroke>.identity()..addAll(before);
    final afterSet = Set<Stroke>.identity()..addAll(afterList);
    final removed = <(int, Stroke)>[
      for (var i = 0; i < before.length; i++)
        if (!afterSet.contains(before[i])) (i, before[i]),
    ];
    final added = <(int, Stroke)>[
      for (var i = 0; i < afterList.length; i++)
        if (!beforeSet.contains(afterList[i])) (i, afterList[i]),
    ];
    void insertAll(List<(int, Stroke)> items) {
      for (final (index, stroke) in items) {
        if (page.strokes.any((x) => identical(x, stroke))) continue;
        page.strokes.insert(math.min(index, page.strokes.length), stroke);
      }
    }

    void dropAll(List<(int, Stroke)> items) {
      final drop = Set<Stroke>.identity()..addAll(items.map((e) => e.$2));
      page.strokes.removeWhere(drop.contains);
    }

    _pushStructuralUndo(() {
      dropAll(added);
      insertAll(removed);
    }, () {
      dropAll(removed);
      insertAll(added);
    });
    _save(page);
    _notifyPageContent(page);
    if (deselect && _previousTool != EditorTool.eraser) switchToPreviousTool();
  }

  /// ストロークの外接する四角(画像座標)。
  Rect strokeBounds(Stroke s) => _boundsOf(s);

  /// ストロークの外接する四角(点が増えたら作り直す)。消しゴムから遠いものを素早く除く。
  /// 点の数だけでなく、先頭・中ほど・末尾の点と[_boundsEpoch]も照らす
  /// (投げ縄の移動・回転・拡大縮小や取り消しで点が同じ数のまま動いても、古い範囲を使わない)。
  final Expando<(int, Offset, Offset, Offset, int, Rect)> _strokeBounds =
      Expando();

  /// 点を直接書き換える操作(移動・回転・拡大縮小・取り消し・やり直し)のたびに進める。
  int _boundsEpoch = 0;

  Rect _boundsOf(Stroke s) {
    final cached = _strokeBounds[s];
    final pts = s.points;
    final n = pts.length;
    final first = n == 0 ? Offset.zero : pts.first;
    final mid = n == 0 ? Offset.zero : pts[n ~/ 2];
    final last = n == 0 ? Offset.zero : pts.last;
    if (cached != null &&
        cached.$1 == n &&
        cached.$2 == first &&
        cached.$3 == mid &&
        cached.$4 == last &&
        cached.$5 == _boundsEpoch) {
      return cached.$6;
    }
    var left = double.infinity, top = double.infinity;
    var right = -double.infinity, bottom = -double.infinity;
    for (final p in s.points) {
      if (p.dx < left) left = p.dx;
      if (p.dx > right) right = p.dx;
      if (p.dy < top) top = p.dy;
      if (p.dy > bottom) bottom = p.dy;
    }
    final rect =
        s.points.isEmpty ? Rect.zero : Rect.fromLTRB(left, top, right, bottom);
    _strokeBounds[s] = (n, first, mid, last, _boundsEpoch, rect);
    return rect;
  }

  /// 1点ぶん消す。何か変わったら、変わった範囲(画像座標)を返す(画面の更新などは呼んだ側でまとめる)。
  Rect? _eraseStep(StudyPage page, Offset p, double radius) {
    if (eraserType == EraserType.precise) {
      return _erasePreciseStep(page, p, radius);
    }
    if (partialEraser) return _erasePartialStep(page, p, radius);
    Rect? damage;
    page.strokes.removeWhere((s) {
      if (!_erasable(s)) return false;
      if (s.shape == null &&
          !_boundsOf(s).inflate(radius + s.width / 2).contains(p)) {
        return false;
      }
      final hit = _strokeHit(s, p, radius);
      if (hit) {
        final r = _boundsOf(s).inflate(s.width);
        damage = damage == null ? r : damage!.expandToInclude(r);
      }
      return hit;
    });
    return damage;
  }

  /// 触れた部分の点だけを取り除き、ストロークを分割する部分消しゴム。
  /// 図形(直線・円など)は部分削除の意味が薄いため、従来どおり全体を消す。
  Rect? _erasePartialStep(StudyPage page, Offset p, double radius) {
    Rect? damage;
    var changed = false;
    final result = <Stroke>[];
    for (final s in page.strokes) {
      if (!_erasable(s)) {
        result.add(s);
        continue;
      }
      if (s.shape != null) {
        if (_strokeHit(s, p, radius)) {
          changed = true;
          // 図形は線の元になった点より外へ広がることがあるので、大きめに見る。
          final b = _boundsOf(s);
          final r = b.inflate(s.width + math.max(b.width, b.height) * 0.5);
          damage = damage == null ? r : damage.expandToInclude(r);
        } else {
          result.add(s);
        }
        continue;
      }
      final threshold = radius + s.width / 2;
      if (!_boundsOf(s).inflate(threshold).contains(p)) {
        result.add(s);
        continue;
      }
      final t2 = threshold * threshold;
      final keep = [for (final pt in s.points) (pt - p).distanceSquared > t2];
      // 点と点の間が遠いとき、円を横切る線分は両端ごと取り除く(すり抜けさせない)。
      for (var i = 0; i + 1 < s.points.length; i++) {
        if (keep[i] &&
            keep[i + 1] &&
            _segmentDistanceSquared(p, s.points[i], s.points[i + 1]) <= t2) {
          keep[i] = false;
          keep[i + 1] = false;
        }
      }
      if (!keep.contains(false)) {
        result.add(s);
        continue;
      }
      changed = true;
      final r = _boundsOf(s).inflate(s.width);
      damage = damage == null ? r : damage.expandToInclude(r);
      // 残った点の連続区間ごとに新しいストロークへ分割する。
      var start = -1;
      void flush(int end) {
        // 1点だけの切れ端は点として残ってしまうため捨てる。
        if (start < 0 || end - start < 2) return;
        result.add(Stroke(
          id: newId(),
          color: s.color,
          width: s.width,
          isMarker: s.isMarker,
          kind: s.kind,
          points: s.points.sublist(start, end),
          // pressuresがpointsと長さ違いの不正データでも落とさない。
          pressures: s.pressures != null && s.pressures!.length >= end
              ? s.pressures!.sublist(start, end)
              : null,
          ink: s.ink,
        ));
      }

      for (var i = 0; i < keep.length; i++) {
        if (keep[i]) {
          if (start < 0) start = i;
        } else {
          flush(i);
          start = -1;
        }
      }
      flush(keep.length);
    }
    if (!changed) return null;
    page.strokes
      ..clear()
      ..addAll(result);
    return damage;
  }

  /// 精密消しゴム: 円の縁ぴったりで線を切り、円の中だけを消す。
  Rect? _erasePreciseStep(StudyPage page, Offset p, double radius) {
    Rect? damage;
    var changed = false;
    final result = <Stroke>[];
    for (final s in page.strokes) {
      final threshold = radius + s.width / 2;
      if (!_erasable(s) ||
          s.points.isEmpty ||
          (s.shape == null && !_boundsOf(s).inflate(threshold).contains(p))) {
        result.add(s);
        continue;
      }
      final pieces = cutStrokeByCircle(s, p, threshold);
      if (pieces == null) {
        result.add(s);
        continue;
      }
      changed = true;
      final b = _boundsOf(s);
      final r = b.inflate(
          s.width + (s.shape != null ? math.max(b.width, b.height) * 0.5 : 0));
      damage = damage == null ? r : damage.expandToInclude(r);
      result.addAll(pieces);
    }
    if (!changed) return null;
    page.strokes
      ..clear()
      ..addAll(result);
    return damage;
  }

  bool _strokeHit(Stroke s, Offset p, double radius) {
    final threshold = radius + s.width / 2;
    final t2 = threshold * threshold;
    if (s.shape != null && s.points.length >= 2) {
      for (final (from, to) in _shapeSegments(s)) {
        if (_segmentDistanceSquared(p, from, to) <= t2) return true;
      }
      return false;
    }
    for (var i = 0; i < s.points.length; i++) {
      if ((s.points[i] - p).distanceSquared <= t2) return true;
      if (i + 1 < s.points.length) {
        if (_segmentDistanceSquared(p, s.points[i], s.points[i + 1]) <= t2) {
          return true;
        }
      }
    }
    return false;
  }

  List<(Offset, Offset)> _shapeSegments(Stroke stroke) {
    final first = stroke.points.first;
    final last = stroke.points.last;
    final rect = Rect.fromPoints(first, last);
    switch (stroke.shape!) {
      case StrokeShape.line:
      case StrokeShape.arrow:
        return [(first, last)];
      case StrokeShape.rectangle:
        return [
          (rect.topLeft, rect.topRight),
          (rect.topRight, rect.bottomRight),
          (rect.bottomRight, rect.bottomLeft),
          (rect.bottomLeft, rect.topLeft),
        ];
      case StrokeShape.triangle:
        return [
          (rect.bottomLeft, rect.bottomRight),
          (rect.bottomRight, rect.topLeft),
          (rect.topLeft, rect.bottomLeft),
        ];
      case StrokeShape.axes:
        return [
          (
            Offset(rect.left, rect.center.dy),
            Offset(rect.right, rect.center.dy)
          ),
          (
            Offset(rect.center.dx, rect.bottom),
            Offset(rect.center.dx, rect.top)
          ),
        ];
      case StrokeShape.polygon:
        return [
          for (var i = 0; i < stroke.points.length; i++)
            (stroke.points[i], stroke.points[(i + 1) % stroke.points.length]),
        ];
      case StrokeShape.curve:
        return [
          for (var i = 1; i < stroke.points.length; i++)
            (stroke.points[i - 1], stroke.points[i]),
        ];
      case StrokeShape.ellipse:
        final points = <Offset>[];
        for (var i = 0; i <= 36; i++) {
          final angle = math.pi * 2 * i / 36;
          points.add(Offset(
            rect.center.dx + math.cos(angle) * rect.width / 2,
            rect.center.dy + math.sin(angle) * rect.height / 2,
          ));
        }
        return [
          for (var i = 1; i < points.length; i++) (points[i - 1], points[i]),
        ];
    }
  }

  double _segmentDistanceSquared(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.distanceSquared;
    if (len2 == 0) return (p - a).distanceSquared;
    var t = ((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2;
    t = t.clamp(0.0, 1.0);
    final proj = a + ab * t;
    return (p - proj).distanceSquared;
  }

  Sticker addSticker(StudyPage page, Rect rect, {String label = ''}) {
    final sticker = Sticker(
      id: newId(),
      rect: rect,
      color: stickerColors[page.stickers.length % stickerColors.length],
      label: label,
    );
    page.stickers.add(sticker);
    _pushUndo(() => page.stickers.remove(sticker));
    _save();
    notifyListeners();
    return sticker;
  }

  /// 暗記マーカーでなぞった形の付箋を作る。[points]は画像座標の中心線。
  Sticker addMarkerSticker(
    StudyPage page,
    List<Offset> points,
    double width, {
    int? color,
  }) {
    final bounds = _pointsBounds(points).inflate(width / 2);
    final sticker = Sticker(
      id: newId(),
      rect: bounds,
      color: color ?? markerStickerColor,
      maskPoints: [for (final p in points) p - bounds.topLeft],
      maskWidth: width,
    );
    page.stickers.add(sticker);
    _pushUndo(() => page.stickers.remove(sticker));
    _save();
    notifyListeners();
    return sticker;
  }

  /// 矩形(文字の範囲)を覆う、横一本の暗記マーカーを作る。
  Sticker addMarkerStickerForRect(StudyPage page, Rect rect) {
    final h = rect.height;
    final cy = rect.center.dy;
    var left = rect.left + h * 0.3;
    var right = rect.right - h * 0.3;
    if (right <= left) {
      left = rect.center.dx - 0.5;
      right = rect.center.dx + 0.5;
    }
    return addMarkerSticker(page, [Offset(left, cy), Offset(right, cy)], h);
  }

  // ---- AIの暗記マーカー候補(ページ上で採用/不採用を選ぶ) ----

  final Map<String, List<MarkerSuggestion>> _markerSuggestions = {};

  List<MarkerSuggestion> markerSuggestionsFor(StudyPage page) =>
      _markerSuggestions[page.id] ?? const [];

  void setMarkerSuggestions(StudyPage page, List<MarkerSuggestion> list) {
    if (list.isEmpty) {
      _markerSuggestions.remove(page.id);
    } else {
      _markerSuggestions[page.id] = [...list];
    }
    notifyListeners();
  }

  void rejectMarkerSuggestion(StudyPage page, MarkerSuggestion suggestion) {
    final list = _markerSuggestions[page.id];
    if (list == null) return;
    list.remove(suggestion);
    if (list.isEmpty) _markerSuggestions.remove(page.id);
    notifyListeners();
  }

  Sticker acceptMarkerSuggestion(StudyPage page, MarkerSuggestion suggestion) {
    final list = _markerSuggestions[page.id];
    list?.remove(suggestion);
    if (list != null && list.isEmpty) _markerSuggestions.remove(page.id);
    return addMarkerStickerForRect(page, suggestion.rect);
  }

  int acceptAllMarkerSuggestions(StudyPage page) {
    final list = _markerSuggestions.remove(page.id) ?? const [];
    for (final suggestion in list) {
      addMarkerStickerForRect(page, suggestion.rect);
    }
    notifyListeners();
    return list.length;
  }

  Rect _pointsBounds(List<Offset> points) {
    var left = points.first.dx, right = left;
    var top = points.first.dy, bottom = top;
    for (final p in points) {
      if (p.dx < left) left = p.dx;
      if (p.dx > right) right = p.dx;
      if (p.dy < top) top = p.dy;
      if (p.dy > bottom) bottom = p.dy;
    }
    return Rect.fromLTRB(left, top, right, bottom);
  }

  /// 暗記マーカーの色(付箋ツールのパレットで選ぶ)。
  int markerStickerColor = stickerColors.first;

  /// 暗記マーカーの線幅(画像座標)。付箋ツールの太さスライダーで調整する。
  double markerStickerWidth(StudyPage page) =>
      page.imageWidth * 0.022 * (_widthFactors[EditorTool.sticker] ?? 1.0);

  /// 隠した付箋の上に書いた線を、その付箋のヒントとして保存する。
  void addStickerHint(StudyPage page, Sticker sticker, Stroke stroke) {
    final origin = sticker.rect.topLeft;
    final hint = Stroke(
      id: stroke.id,
      color: stroke.color,
      width: stroke.width,
      isMarker: stroke.isMarker,
      kind: stroke.kind,
      points: [for (final p in stroke.points) p - origin],
      pressures: stroke.pressures,
      shape: stroke.shape,
      ink: stroke.ink,
    );
    sticker.hints.add(hint);
    _pushUndo(() => sticker.hints.remove(hint));
    _save();
    notifyListeners();
  }

  // ---- 付箋の表示/非表示(自由ノート方式) ----
  //
  // 付箋は作った瞬間から隠れている。タップで1枚ずつめくり、
  // ページのボタンで「すべて隠す/すべて表示」を切り替える。
  // めくった状態はノートを開き直すと隠れた状態に戻る。

  /// めくって中身を見せている付箋。
  final Set<String> _revealedStickers = {};

  /// ページに隠れている付箋が1枚でもあるか(ページのボタンの表示に使う)。
  bool stickersHidden(StudyPage page) =>
      page.stickers.any((s) => !_revealedStickers.contains(s.id));

  /// 付箋が今、中身を隠しているか。
  bool isStickerHidden(StudyPage page, Sticker sticker) =>
      !_revealedStickers.contains(sticker.id);

  /// ページの付箋をすべて隠す/すべて表示する。
  void setStickersHidden(StudyPage page, bool hidden) {
    for (final sticker in page.stickers) {
      if (hidden) {
        _revealedStickers.remove(sticker.id);
      } else {
        _revealedStickers.add(sticker.id);
      }
    }
    notifyListeners();
  }

  /// 1枚だけめくる/隠し直す。
  void toggleStickerRevealed(StudyPage page, Sticker sticker) {
    if (!_revealedStickers.remove(sticker.id)) {
      _revealedStickers.add(sticker.id);
    }
    notifyListeners();
  }

  void updateSticker(Sticker sticker, {String? label, int? color}) {
    if (label != null) sticker.label = label;
    if (color != null) sticker.color = color;
    _save();
    notifyListeners();
  }

  /// 付箋のドラッグ移動を確定し、undoと同期保存へ反映する。
  void commitStickerRect(Sticker sticker, Rect oldRect) {
    if (sticker.rect == oldRect) return;
    _pushUndo(() => sticker.rect = oldRect);
    _save();
    notifyListeners();
  }

  void deleteSticker(StudyPage page, Sticker sticker) {
    final index = page.stickers.indexOf(sticker);
    if (index < 0) return;
    page.stickers.removeAt(index);
    _pushUndo(() =>
        page.stickers.insert(index.clamp(0, page.stickers.length), sticker));
    _save();
    notifyListeners();
  }

  QuestionMarker addQuestionMarker(StudyPage page, Rect rect) {
    final marker = QuestionMarker(id: newId(), rect: rect);
    page.questionMarkers.add(marker);
    _pushUndo(() => page.questionMarkers.remove(marker));
    _save();
    notifyListeners();
    return marker;
  }

  void updateQuestionMarker(
    QuestionMarker marker, {
    String? question,
    bool? resolved,
  }) {
    if (question != null) marker.question = question;
    if (resolved != null) marker.resolved = resolved;
    _save();
    notifyListeners();
  }

  void deleteQuestionMarker(StudyPage page, QuestionMarker marker) {
    final index = page.questionMarkers.indexOf(marker);
    if (index < 0) return;
    page.questionMarkers.removeAt(index);
    _pushUndo(() => page.questionMarkers
        .insert(index.clamp(0, page.questionMarkers.length), marker));
    _save();
    notifyListeners();
  }

  TextNote addTextNote(StudyPage page, Rect rect) {
    final d = textDefaults;
    final note = TextNote(
      id: newId(),
      rect: rect,
      text: '',
      color: d?.color ?? penColors.first,
      fontSize:
          d == null ? textFontSize(page) : textFontSize(page) * d.points / 18,
      bold: d?.bold ?? false,
      italic: d?.italic ?? false,
      underline: d?.underline ?? false,
      align: d?.align ?? 0,
      boxStyle: d?.boxStyle ?? 0,
      boxColor: d?.boxColor ?? 0xFFFFF59D,
    );
    page.textNotes.add(note);
    _pushUndo(() => page.textNotes.remove(note));
    _save();
    notifyListeners();
    return note;
  }

  TextDefaults? _textDefaults;
  bool _textDefaultsLoaded = false;

  /// 新しいテキストボックスの既定の書式(端末ごと。書き込み設定と同じ保存先)。無ければ null。
  TextDefaults? get textDefaults {
    if (!_textDefaultsLoaded) {
      _textDefaultsLoaded = true;
      _textDefaults =
          TextDefaults.decode(PenStyleStore.loadString(_textDefaultsKey));
    }
    return _textDefaults;
  }

  static const _textDefaultsKey = 'textDefaults';

  /// [note] の書式を、新しい箱の既定として保存する。
  void saveTextDefaults(StudyPage page, TextNote note) {
    final d = TextDefaults(
      color: note.color,
      points: note.fontSize / textFontSize(page) * 18,
      bold: note.bold,
      italic: note.italic,
      underline: note.underline,
      align: note.align,
      boxStyle: note.boxStyle,
      boxColor: note.boxColor,
    );
    _textDefaults = d;
    _textDefaultsLoaded = true;
    PenStyleStore.saveString(_textDefaultsKey, d.encode());
  }

  /// 書式をまとめて変える(元に戻せる)。[refit] を渡すと、変えたあとの枠(文字に合わせた高さ)を求めて反映する。
  void setTextNoteFormat(
    TextNote note, {
    int? color,
    double? fontSize,
    bool? bold,
    bool? italic,
    bool? underline,
    bool? strike,
    String? fontFamily,
    int? align,
    int? boxStyle,
    int? boxColor,
    Rect Function(TextNote)? refit,
  }) {
    final old = (
      note.strike,
      note.fontFamily,
      note.color,
      note.fontSize,
      note.bold,
      note.italic,
      note.underline,
      note.align,
      note.boxStyle,
      note.boxColor,
      note.rect,
    );
    note.color = color ?? note.color;
    note.fontSize = fontSize ?? note.fontSize;
    note.bold = bold ?? note.bold;
    note.italic = italic ?? note.italic;
    note.underline = underline ?? note.underline;
    note.strike = strike ?? note.strike;
    note.fontFamily = fontFamily ?? note.fontFamily;
    note.align = align ?? note.align;
    note.boxStyle = boxStyle ?? note.boxStyle;
    note.boxColor = boxColor ?? note.boxColor;
    if (refit != null) note.rect = refit(note);
    final changed = old !=
        (
          note.strike,
          note.fontFamily,
          note.color,
          note.fontSize,
          note.bold,
          note.italic,
          note.underline,
          note.align,
          note.boxStyle,
          note.boxColor,
          note.rect,
        );
    if (!changed) return;
    _pushUndo(() {
      note.strike = old.$1;
      note.fontFamily = old.$2;
      note.color = old.$3;
      note.fontSize = old.$4;
      note.bold = old.$5;
      note.italic = old.$6;
      note.underline = old.$7;
      note.align = old.$8;
      note.boxStyle = old.$9;
      note.boxColor = old.$10;
      note.rect = old.$11;
    });
    _save();
    notifyListeners();
  }

  void updateTextNote(TextNote note, {String? text, int? color}) {
    if (text != null && text != note.text) {
      note.text = text;
      note.editedAt = DateTime.now().millisecondsSinceEpoch;
    }
    if (color != null) note.color = color;
    _save();
    notifyListeners();
  }

  // ---- テキストボックスの入力中 ----

  String? _editingTextNoteId;
  String _editStartText = '';
  bool _editIsNew = false;

  /// 入力中で、まだ「元に戻す」の履歴に積んでいない文字があるか。
  bool _editDirty = false;
  VoidCallback? _editNewNoteUndo;

  /// 画面(キャンバス)が、入力中の箱を確定するために登録する口。バックグラウンドへ回る前などに呼ぶ。
  VoidCallback? textEditCommitter;

  /// 入力中の文字を「元に戻せる1手」として確定するが、入力は続ける口。
  /// 元に戻す/やり直しの前に呼ぶ(打った文字が、無言で消える・巻き込まれるのを防ぐ)。
  VoidCallback? textEditCheckpoint;

  /// 入力中の箱の、ここまでの文字を取り消しの履歴に積む(入力は続く)。
  void checkpointTextEdit(TextNote note, String text) {
    if (_editingTextNoteId == null || text == _editStartText) return;
    final start = _editStartText;
    final id = note.id;
    _editStartText = text;
    _editDirty = false;
    markTextEdited(note, text);
    _pushUndo(() {
      for (final p in doc.pages) {
        for (final t in p.textNotes) {
          if (t.id == id) {
            t.text = start;
            t.editedAt = DateTime.now().millisecondsSinceEpoch;
          }
        }
      }
    });
  }

  /// いま文字を入力中の箱のid(なければnull)。入力中は他の端末の変更の取り込みを後回しにする。
  String? get editingTextNoteId => _editingTextNoteId;

  /// [note]の入力を始める。新しい箱なら[isNew]。
  void beginTextEdit(TextNote note, {required bool isNew}) {
    _editingTextNoteId = note.id;
    _editStartText = note.text;
    _editDirty = false;
    _editIsNew = isNew;
    _editNewNoteUndo = isNew && _undoStack.isNotEmpty ? _undoStack.last : null;
  }

  /// 入力の途中経過を箱に反映して保存を予約する(裏に回す・強制終了でも失われないように)。
  /// 変換中の文字も含めて読むだけで、入力欄の中身は書き換えない。
  void markTextEdited(TextNote note, String text) {
    if (note.text == text) return;
    note.text = text;
    note.editedAt = DateTime.now().millisecondsSinceEpoch;
    _save();
    final dirty = _editingTextNoteId != null && text != _editStartText;
    if (dirty != _editDirty) {
      _editDirty = dirty;
      // 「元に戻す」ボタンの有効・無効だけ更新する(1文字ごとには通知しない)。
      notifyListeners();
    }
  }

  /// 入力の記録だけ閉じる(箱を削除するときなど)。
  void endTextEditDiscard() {
    _editDirty = false;
    _editingTextNoteId = null;
    _editNewNoteUndo = null;
    _editIsNew = false;
  }

  /// 入力を終える。確定した文字[text]を箱に書き、「前の文字に戻す」を取り消しの履歴に積む。
  /// 新しい箱を空のまま閉じたときは、箱ごと(作成の履歴も)なかったことにする。
  void endTextEdit(StudyPage page, TextNote note, String text) {
    final start = _editStartText;
    final isNew = _editIsNew;
    final newUndo = _editNewNoteUndo;
    _editDirty = false;
    _editingTextNoteId = null;
    _editNewNoteUndo = null;
    _editIsNew = false;
    // 他の端末の変更で箱が入れ替わっていても、idで今の箱を探す。
    var target = note;
    for (final candidate in page.textNotes) {
      if (candidate.id == note.id) target = candidate;
    }
    if (isNew && text.trim().isEmpty) {
      final index = page.textNotes.indexWhere((t) => t.id == note.id);
      if (index >= 0) page.textNotes.removeAt(index);
      if (newUndo != null && _undoStack.isNotEmpty) {
        if (identical(_undoStack.last, newUndo)) _undoStack.removeLast();
      }
      _save();
      notifyListeners();
      return;
    }
    if (!page.textNotes.any((t) => t.id == note.id)) {
      // 入力中に箱が消えていた(想定外)。打った文字を失わないよう戻す。
      page.textNotes.add(target);
    }
    final changed = text != start || target.text != text;
    if (target.text != text) {
      target.text = text;
      target.editedAt = DateTime.now().millisecondsSinceEpoch;
    }
    if (changed && text != start) {
      final id = note.id;
      _pushUndo(() {
        for (final p in doc.pages) {
          for (final t in p.textNotes) {
            if (t.id == id) {
              t.text = start;
              t.editedAt = DateTime.now().millisecondsSinceEpoch;
            }
          }
        }
      });
    }
    if (changed) _save();
    notifyListeners();
  }

  /// 文と枠をまとめて書き換える(元に戻せる。AIの編集など)。
  void replaceTextNote(TextNote note,
      {required String text, required Rect rect}) {
    final oldText = note.text;
    final oldRect = note.rect;
    if (oldText == text && oldRect == rect) return;
    note.text = text;
    note.rect = rect;
    _pushUndo(() {
      note.text = oldText;
      note.rect = oldRect;
    });
    _save();
    notifyListeners();
  }

  /// テキストボックスの移動・大きさの変更を確定する(元に戻せる)。
  /// 回転・文字の大きさ(角のつまみで文字ごと拡大縮小したとき)も一緒に戻せる。
  void commitTextNoteRect(TextNote note, Rect oldRect,
      {double? oldRotation, double? oldFontSize}) {
    final rotation = oldRotation ?? note.rotation;
    final fontSize = oldFontSize ?? note.fontSize;
    if (note.rect == oldRect &&
        note.rotation == rotation &&
        note.fontSize == fontSize) {
      return;
    }
    _pushUndo(() {
      note.rect = oldRect;
      note.rotation = rotation;
      note.fontSize = fontSize;
    });
    final page = _pageHolding(note);
    _save(page);
    if (page == null) {
      notifyListeners();
    } else {
      _notifyPageContent(page);
    }
  }

  /// 文字の大きさを変える(元に戻せる)。
  /// [rect] を渡すと、枠(文字に合わせた高さ)も一緒に変える。
  void setTextNoteFontSize(TextNote note, double fontSize, {Rect? rect}) {
    final old = note.fontSize;
    final oldRect = note.rect;
    if (fontSize == old) return;
    note.fontSize = fontSize;
    if (rect != null) note.rect = rect;
    _pushUndo(() {
      note.fontSize = old;
      note.rect = oldRect;
    });
    _save();
    notifyListeners();
  }

  void deleteTextNote(StudyPage page, TextNote note) {
    final index = page.textNotes.indexOf(note);
    if (index < 0) return;
    page.textNotes.removeAt(index);
    _pushUndo(() =>
        page.textNotes.insert(index.clamp(0, page.textNotes.length), note));
    _save();
    notifyListeners();
  }

  /// 画像を[rect]の中に、縦横比を保って収めて置く(枠の中央にそろえる)。
  Future<ImageNote?> addImageNote(
      StudyPage page, Rect rect, Uint8List bytes) async {
    if (readOnly) return null;
    // ローカルには元の画質のまま保存する。クラウド同期の要否はこのプリントの設定に従う。
    final key = await _repo.saveImage(bytes, sync: doc.syncEnabled);
    final size = await imageSizeOf(bytes);
    var fitted = rect;
    if (size != null && size.width > 0 && size.height > 0) {
      final s = math.min(rect.width / size.width, rect.height / size.height);
      fitted = Rect.fromCenter(
          center: rect.center, width: size.width * s, height: size.height * s);
    }
    final note = ImageNote(id: newId(), rect: fitted, imageKey: key);
    page.imageNotes.add(note);
    _justAddedImage = note;
    _pushUndo(() => page.imageNotes.remove(note));
    _save();
    notifyListeners();
    return note;
  }

  Future<void> replaceImageNoteImage(ImageNote note, Uint8List bytes,
      {Rect? rect}) async {
    final oldKey = note.imageKey;
    final oldRect = note.rect;
    final newKey = await _repo.saveImage(bytes, sync: doc.syncEnabled);
    note.imageKey = newKey;
    if (rect != null) note.rect = rect;
    _pushUndo(() {
      note.imageKey = oldKey;
      note.rect = oldRect;
    });
    _save();
    notifyListeners();
  }

  Stroke _copyStroke(Stroke s, Offset delta) => Stroke(
        id: newId(),
        color: s.color,
        width: s.width,
        isMarker: s.isMarker,
        points: [for (final p in s.points) p + delta],
        pressures: s.pressures == null ? null : List.of(s.pressures!),
        shape: s.shape,
        kind: s.kind,
        ink: s.ink,
      );

  ImageNote _copyImage(ImageNote i, Offset delta) => ImageNote(
        id: newId(),
        rect: i.rect.shift(delta),
        imageKey: i.imageKey,
        rotation: i.rotation,
      );

  TextNote _copyText(TextNote t, Offset delta) => TextNote(
        id: newId(),
        rect: t.rect.shift(delta),
        text: t.text,
        color: t.color,
        fontSize: t.fontSize,
        rotation: t.rotation,
        bold: t.bold,
        italic: t.italic,
        underline: t.underline,
        strike: t.strike,
        fontFamily: t.fontFamily,
        align: t.align,
        boxStyle: t.boxStyle,
        boxColor: t.boxColor,
      );

  /// 選んだものを、アプリ内クリップボードへ深いコピー(新しいid)で入れる。
  /// 画像本体は同じ保存キーを参照するため、画質劣化や再保存なしで別ページ・別ノートにも貼れる。
  /// iPad・Macでは、選んだ範囲のPNGをシステムのクリップボードにも入れる(ほかのアプリへ貼れる)。
  void copySelection(StudyPage page, SelectionSet selection) {
    final bounds = selection.bounds();
    if (selection.isEmpty || bounds == null) return;
    final content = ClipboardContent(
      strokes: [
        for (final s in page.strokes)
          if (selection.strokes.contains(s)) _copyStroke(s, Offset.zero),
      ],
      images: [
        for (final i in page.imageNotes)
          if (selection.images.contains(i)) _copyImage(i, Offset.zero),
      ],
      texts: [
        for (final t in page.textNotes)
          if (selection.texts.contains(t)) _copyText(t, Offset.zero),
      ],
      bounds: bounds,
    );
    if (content.isEmpty) return;
    NoteClipboard.instance.store(content);
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.macOS)) {
      unawaited(_publishToSystemClipboard(content, page));
    }
    notifyListeners();
  }

  Future<void> _publishToSystemClipboard(
      ClipboardContent content, StudyPage page) async {
    try {
      final png = await renderSelectionPng(content, _repo,
          pageSize: Size(page.imageWidth, page.imageHeight));
      if (png != null) await ImportService.setClipboardImage(png);
    } catch (error) {
      debugPrint('System clipboard copy failed: $error');
    }
  }

  /// 選んだものを画像(PNG)にする。「画像として保存」で使う。
  Future<Uint8List?> renderSelectionImage(
      StudyPage page, SelectionSet selection) async {
    final bounds = selection.bounds();
    if (selection.isEmpty || bounds == null) return null;
    final content = ClipboardContent(
      strokes: [
        for (final s in page.strokes)
          if (selection.strokes.contains(s)) s,
      ],
      images: [
        for (final i in page.imageNotes)
          if (selection.images.contains(i)) i,
      ],
      texts: [
        for (final t in page.textNotes)
          if (selection.texts.contains(t)) t,
      ],
      bounds: bounds,
    );
    return renderSelectionPng(content, _repo,
        pageSize: Size(page.imageWidth, page.imageHeight));
  }

  /// 選んだ手書きを文字に読み取り、同じ場所のテキストボックスに置き換える(元に戻すは1回)。
  /// [recognize] は手書きの画像(白地)を渡して文字を返す関数(端末の文字認識。読めなければnull)。
  /// 読み取れなかったときは何も変えず null を返す。
  Future<TextNote?> convertSelectionToText(
    StudyPage page,
    SelectionSet selection,
    Future<String?> Function(Uint8List png) recognize,
  ) async {
    final strokes = [
      for (final s in page.strokes)
        if (selection.strokes.contains(s) && !s.isMarker) s,
    ];
    if (strokes.isEmpty) return null;
    final only = SelectionSet(strokes: strokes);
    final bounds = only.bounds();
    if (bounds == null) return null;
    final png = await renderSelectionImage(page, only);
    if (png == null) return null;
    final text = (await recognize(await pngOnWhite(png)))?.trim() ?? '';
    if (text.isEmpty) return null;

    final lines = text.split('\n').length;
    final base = textFontSize(page);
    final fontSize = (bounds.height / lines / 1.4).clamp(base * 0.6, base * 2.5);
    final rect = Rect.fromLTWH(
      bounds.left,
      bounds.top,
      math.max(bounds.width * 1.15, fontSize * 3),
      bounds.height,
    );
    final note = TextNote(
      id: newId(),
      rect: rect,
      text: text,
      color: strokes.first.color,
      fontSize: fontSize,
      editedAt: DateTime.now().millisecondsSinceEpoch,
    );
    final removed = <(int, Stroke)>[
      for (var i = 0; i < page.strokes.length; i++)
        if (strokes.contains(page.strokes[i])) (i, page.strokes[i]),
    ];
    _handwritingEdited(page);
    page.strokes.removeWhere(strokes.contains);
    page.textNotes.add(note);
    _pushUndo(() {
      page.textNotes.remove(note);
      for (final (index, stroke) in removed) {
        page.strokes.insert(index.clamp(0, page.strokes.length), stroke);
      }
    });
    _save(page);
    _notifyPageContent(page);
    return note;
  }

  /// 切り取り: コピーして消す。元に戻すは1回(消す前の並び順も戻る)。
  void cutSelection(StudyPage page, SelectionSet selection) {
    if (selection.isEmpty) return;
    copySelection(page, selection);
    deleteSelection(page, selection);
  }

  /// 画像1枚をアプリ内クリップボードへ(従来の呼び口)。
  void copyImageNote(ImageNote note) =>
      copySelection(currentPage, SelectionSet(images: [note]));

  /// アプリ内クリップボードの中身を [page] に貼る。貼ったものは新しい投げ縄の選択になる
  /// (投げ縄に切り替え、キャンバスが [takePendingSelection] で受け取る)。
  /// [center] を指定するとそこが中心(長押しメニュー・⌘V用)。省略すると元の位置から少しずらす。
  /// 同じ場所へ続けて貼ると少しずつずれる。元に戻すは1回。何も貼れなければ null。
  SelectionSet? pasteClipboard(StudyPage page,
      {Offset? center, bool select = true}) {
    if (readOnly) return null;
    final content = NoteClipboard.instance.content;
    if (content == null || content.isEmpty) return null;
    final settings = page.layerSettings;
    bool usable(PageLayer layer) =>
        settings.isVisible(layer) && !settings.isLocked(layer);
    final withStrokes = usable(PageLayer.handwriting);
    final withImages = usable(PageLayer.images);
    final withTexts = usable(PageLayer.text);
    if (!(withStrokes && content.strokes.isNotEmpty) &&
        !(withImages && content.images.isNotEmpty) &&
        !(withTexts && content.texts.isNotEmpty)) {
      return null;
    }
    final source = content.bounds;
    final board = freeboardBounds(page);
    // ボードより大きいものは、ボードに収まるよう縮める。
    final fit = math.min(
      1.0,
      math.min(
        source.width > 0 ? board.width * 0.9 / source.width : 1.0,
        source.height > 0 ? board.height * 0.9 / source.height : 1.0,
      ),
    );
    final step = NoteClipboard.instance.nextPasteStep(
        '${page.id}|${center?.dx.toStringAsFixed(1)}|${center?.dy.toStringAsFixed(1)}');
    final shiftUnit = page.imageWidth * 0.025;
    final shift = shiftUnit * (center == null ? step + 1 : step);
    final target = (center ?? source.center) + Offset(shift, shift);
    var placed = Rect.fromCenter(
        center: target, width: source.width * fit, height: source.height * fit);
    final nudge = Offset(
      placed.left < board.left
          ? board.left - placed.left
          : placed.right > board.right
              ? board.right - placed.right
              : 0,
      placed.top < board.top
          ? board.top - placed.top
          : placed.bottom > board.bottom
              ? board.bottom - placed.bottom
              : 0,
    );
    placed = placed.shift(nudge);
    Offset mapPoint(Offset p) => placed.center + (p - source.center) * fit;
    Rect mapRect(Rect r) => Rect.fromCenter(
        center: mapPoint(r.center),
        width: r.width * fit,
        height: r.height * fit);

    final strokes = <Stroke>[];
    final images = <ImageNote>[];
    final texts = <TextNote>[];
    if (withStrokes) {
      for (final s in content.strokes) {
        final c = _copyStroke(s, Offset.zero);
        for (var i = 0; i < c.points.length; i++) {
          c.points[i] = mapPoint(c.points[i]);
        }
        c.width *= fit;
        strokes.add(c);
      }
    }
    if (withImages) {
      for (final i in content.images) {
        final c = _copyImage(i, Offset.zero);
        c.rect = mapRect(i.rect);
        images.add(c);
      }
    }
    if (withTexts) {
      for (final t in content.texts) {
        final c = _copyText(t, Offset.zero);
        c.rect = mapRect(t.rect);
        c.fontSize = t.fontSize * fit;
        texts.add(c);
      }
    }
    if (strokes.isNotEmpty) _handwritingEdited(page);
    page.strokes.addAll(strokes);
    page.imageNotes.addAll(images);
    page.textNotes.addAll(texts);
    _pushUndo(() {
      page.strokes.removeWhere(strokes.contains);
      page.imageNotes.removeWhere(images.contains);
      page.textNotes.removeWhere(texts.contains);
    });
    final pasted = SelectionSet(strokes: strokes, images: images, texts: texts);
    if (select) {
      _pendingSelection = pasted;
      _pendingSelectionPage = page;
      if (tool != EditorTool.lasso) {
        _previousTool = tool;
        tool = EditorTool.lasso;
      }
    }
    _save();
    notifyListeners();
    return pasted;
  }

  /// 長押しメニューなどから、[center](ページの画像座標)を中心に貼る。
  SelectionSet? pasteAt(StudyPage page, Offset center) =>
      pasteClipboard(page, center: center);

  /// 画像だけを貼っていた従来の呼び口。ツールは変えない(貼った画像を返す)。
  ImageNote? pasteImageNote(StudyPage page) {
    final pasted = pasteClipboard(page, select: false);
    if (pasted == null || pasted.images.isEmpty) return null;
    return pasted.images.first;
  }

  /// [page] に貼り付けたばかりの選択を受け取る(一度だけ)。
  SelectionSet? takePendingSelection(StudyPage page) {
    final pending = _pendingSelection;
    if (pending == null || !identical(_pendingSelectionPage, page)) return null;
    _pendingSelection = null;
    _pendingSelectionPage = null;
    pending.retainOn(page);
    return pending.isEmpty ? null : pending;
  }

  /// 前面へ / 背面へ。手書き・画像・テキストそれぞれの並びの中で、選んだものを一番前(後ろ)へ送る
  /// (種類をまたいだ前後は無い)。元に戻すは1回。
  void reorderSelection(StudyPage page, SelectionSet selection,
      {required bool toFront}) {
    if (selection.isEmpty) return;
    final undo = <VoidCallback>[];
    void reorder<T extends Object>(List<T> list, Set<T> chosen) {
      final picked = [
        for (final x in list)
          if (chosen.contains(x)) x
      ];
      if (picked.isEmpty) return;
      final rest = [
        for (final x in list)
          if (!chosen.contains(x)) x
      ];
      final next = toFront ? [...rest, ...picked] : [...picked, ...rest];
      var same = true;
      for (var i = 0; same && i < next.length; i++) {
        same = identical(next[i], list[i]);
      }
      if (same) return;
      final old = List<T>.of(list);
      list
        ..clear()
        ..addAll(next);
      undo.add(() => list
        ..clear()
        ..addAll(old));
    }

    reorder(page.strokes, selection.strokes);
    reorder(page.imageNotes, selection.images);
    reorder(page.textNotes, selection.texts);
    if (undo.isEmpty) return;
    _pushUndo(() {
      for (final u in undo) {
        u();
      }
    });
    _save();
    notifyListeners();
  }

  void deleteImageNote(StudyPage page, ImageNote note) {
    final index = page.imageNotes.indexOf(note);
    if (index < 0) return;
    page.imageNotes.removeAt(index);
    _pushUndo(() =>
        page.imageNotes.insert(index.clamp(0, page.imageNotes.length), note));
    _save();
    notifyListeners();
  }

  /// 画像メモを[degrees]度回す(時計回り)。
  void rotateImageNote(ImageNote note, double degrees) {
    final old = note.rotation;
    note.rotation = (old + degrees) % 360;
    _pushUndo(() => note.rotation = old);
    final page = _pageHolding(note);
    _save(page);
    if (page == null) {
      notifyListeners();
    } else {
      _notifyPageContent(page);
    }
  }

  /// 回転のつまみで回し終えたときに確定する([oldRotation]は回し始めの角度)。
  void commitImageNoteRotation(ImageNote note, double oldRotation) {
    if (note.rotation == oldRotation) return;
    _pushUndo(() => note.rotation = oldRotation);
    final page = _pageHolding(note);
    _save(page);
    if (page == null) {
      notifyListeners();
    } else {
      _notifyPageContent(page);
    }
  }

  /// 画像メモの位置・サイズを確定する(ドラッグ/リサイズ操作の完了時に呼ぶ)。
  /// note.rectは呼び出し側(EditorCanvas)が既にドラッグ中に更新済みという前提で、
  /// ドラッグ開始時点の矩形[oldRect]をundo用に受け取る。
  void commitImageNoteRect(ImageNote note, Rect oldRect) {
    if (note.rect == oldRect) return;
    _pushUndo(() => note.rect = oldRect);
    final page = _pageHolding(note);
    _save(page);
    if (page == null) {
      notifyListeners();
    } else {
      _notifyPageContent(page);
    }
  }

  /// 取り消せる操作を記録する。新しい操作をしたら、やり直しの履歴は消える。
  void _pushUndo(VoidCallback revert) {
    _undoStack.add(revert);
    // どのページの編集か(縦つなぎ・ページ一覧からの操作で、いまのページと違うことがある)。
    // 取り消し/やり直しの写しは、このページも含めて取る。
    if (doc.pages.isNotEmpty) _undoPageIds[revert] = {currentPage.id};
    _redoStack.clear();
  }

  final Expando<Set<String>> _undoPageIds = Expando<Set<String>>('undoPages');

  /// [body] の中の変更を、「元に戻す」1回でまとめて戻せるようにする(AIの編集など)。
  void runAsOneUndo(void Function() body) {
    final start = _undoStack.length;
    body();
    _collapseUndo(start);
  }

  /// [runAsOneUndo] の、ページの追加など時間のかかる操作を含められる版。
  Future<void> runAsOneUndoAsync(Future<void> Function() body) async {
    final start = _undoStack.length;
    await body();
    _collapseUndo(start);
  }

  void _collapseUndo(int start) {
    if (_undoStack.length - start < 2) return;
    final reverts = _undoStack.sublist(start);
    _undoStack.removeRange(start, _undoStack.length);
    void undoAll() {
      for (final revert in reverts.reversed) {
        revert();
      }
    }

    final touched = <String>{
      for (final r in reverts) ...?_undoPageIds[r],
    };

    final redos = [for (final r in reverts) _redoOf[r]];
    if (redos.every((r) => r != null)) {
      _pushStructuralUndo(undoAll, () {
        for (final redo in redos) {
          redo!();
        }
      });
    } else {
      _pushUndo(undoAll);
    }
    final merged = _undoPageIds[undoAll];
    if (merged != null) merged.addAll(touched);
  }

  /// やり直し用: 取り消す直前の、編集中ページ(見開きなら2ページ)の内容。
  final List<_RedoEntry> _redoStack = [];

  /// ページの追加・回転・複製・移動・削除のような「ページの並び・中身ごとの入れ替え」は、
  /// ページのid単位の写し(_snapshotPages)では戻せない。取り消すクロージャごとに、
  /// やり直すクロージャも対にして持つ。
  final Expando<VoidCallback> _redoOf = Expando<VoidCallback>('redo');

  void _pushStructuralUndo(VoidCallback undo, VoidCallback redo) {
    _redoOf[undo] = redo;
    _pushUndo(undo);
  }

  bool get canRedo => !readOnly && _redoStack.isNotEmpty;

  List<StudyPage> get _editingPages {
    if (!spreadView) return [currentPage];
    final start = spreadStart;
    return [
      doc.pages[start],
      if (start + 1 < doc.pages.length) doc.pages[start + 1],
    ];
  }

  /// [ids]が空なら、いま編集中のページ。渡したときは、そのページだけ。
  Map<String, Map<String, dynamic>> _snapshotPages(
      [Set<String> ids = const {}]) {
    final pages = ids.isEmpty
        ? _editingPages
        : [
            for (final p in doc.pages)
              if (ids.contains(p.id)) p
          ];
    return {
      for (final page in pages)
        page.id: (jsonDecode(jsonEncode(page.toJson())) as Map)
            .cast<String, dynamic>(),
    };
  }

  void _restorePages(Map<String, Map<String, dynamic>> snapshot) {
    for (final entry in snapshot.entries) {
      final index = doc.pages.indexWhere((p) => p.id == entry.key);
      if (index < 0) continue;
      final page = doc.pages[index];
      final saved = StudyPage.fromJson(entry.value);
      page.strokes
        ..clear()
        ..addAll(saved.strokes);
      page.stickers
        ..clear()
        ..addAll(saved.stickers);
      page.textNotes
        ..clear()
        ..addAll(saved.textNotes);
      page.imageNotes
        ..clear()
        ..addAll(saved.imageNotes);
      page.questionMarkers
        ..clear()
        ..addAll(saved.questionMarkers);
      page.layerSettings.visible.addAll(saved.layerSettings.visible);
      page.layerSettings.locked.addAll(saved.layerSettings.locked);
      page.freeboardExpansion = saved.freeboardExpansion;
      page.infiniteBoard = saved.infiniteBoard;
      page.boardLeft = saved.boardLeft;
      page.boardTop = saved.boardTop;
      page.boardRight = saved.boardRight;
      page.boardBottom = saved.boardBottom;
      page.imageWidth = saved.imageWidth;
      page.imageHeight = saved.imageHeight;
      page.imageKey = saved.imageKey;
      page.originalImageKey = saved.originalImageKey;
      page.backgroundTemplateStyle = saved.backgroundTemplateStyle;
      page.backgroundSpacingMm = saved.backgroundSpacingMm;
      _handwritingEdited(page);
      _bumpContent();
    }
  }

  void undo() {
    if (readOnly) return;
    textEditCheckpoint?.call();
    if (_undoStack.isEmpty) return;
    _boundsEpoch++;
    final revert = _undoStack.removeLast();
    final redoAction = _redoOf[revert];
    if (redoAction != null) {
      // ページの並び・中身ごとの操作: やり直しも対のクロージャで行う。
      revert();
      _redoStack.add(_RedoEntry.action(redoAction, revert));
    } else {
      final recorded = _undoPageIds[revert];
      final before = _snapshotPages({
        ...?recorded,
        for (final p in _editingPages) p.id,
      });
      revert();
      _redoStack.add(_RedoEntry.snapshot(before));
    }
    _handwritingEdited(currentPage);
    _bumpContent();
    _save();
    notifyListeners();
  }

  /// 取り消した操作をやり直す。
  void redo() {
    if (readOnly) return;
    textEditCheckpoint?.call();
    if (_redoStack.isEmpty) return;
    _boundsEpoch++;
    final entry = _redoStack.removeLast();
    final action = entry.action;
    if (action != null) {
      action();
      _undoStack.add(entry.undo!);
      _handwritingEdited(currentPage);
      _bumpContent();
    } else {
      final after = _snapshotPages(entry.snapshot!.keys.toSet());
      _restorePages(entry.snapshot!);
      void redoUndo() => _restorePages(after);
      _undoPageIds[redoUndo] = entry.snapshot!.keys.toSet();
      _undoStack.add(redoUndo);
    }
    _save();
    notifyListeners();
  }

  // ---- ページ操作 ----

  /// 無限フリーボードのON/OFF。OFFにしても、広がった範囲と書き込みは残す。
  void setInfiniteBoard(StudyPage page, bool infinite) {
    if (page.infiniteBoard == infinite) return;
    page.infiniteBoard = infinite;
    if (infinite &&
        page.boardLeft == 0 &&
        page.boardTop == 0 &&
        page.boardRight == 0 &&
        page.boardBottom == 0) {
      // まわりに少し余白がある状態から始める。
      page.boardLeft = page.boardRight = page.imageWidth * 0.3;
      page.boardTop = page.boardBottom = page.imageWidth * 0.3;
    }
    _save();
    notifyListeners();
  }

  void setFreeboardExpansion(StudyPage page, double expansion) {
    final next = expansion.clamp(0.0, 1.0).toDouble();
    if (page.freeboardExpansion == next) return;
    final previous = page.freeboardExpansion;
    page.freeboardExpansion = next;
    _pushUndo(() => page.freeboardExpansion = previous);
    _save();
    notifyListeners();
  }

  void setLayerVisibility(StudyPage page, PageLayer layer, bool visible) {
    if (page.layerSettings.isVisible(layer) == visible) return;
    final previous = page.layerSettings.isVisible(layer);
    page.layerSettings.visible[layer] = visible;
    _pushUndo(() => page.layerSettings.visible[layer] = previous);
    _save();
    notifyListeners();
  }

  void setLayerLocked(StudyPage page, PageLayer layer, bool locked) {
    if (page.layerSettings.isLocked(layer) == locked) return;
    final previous = page.layerSettings.isLocked(layer);
    page.layerSettings.locked[layer] = locked;
    _pushUndo(() => page.layerSettings.locked[layer] = previous);
    _save();
    notifyListeners();
  }

  Future<void> replacePageBackground(
    StudyPage page,
    Uint8List bytes,
    NotebookPageTemplate template,
  ) async {
    if (readOnly) return;
    final oldKey = page.imageKey;
    final oldOriginal = page.originalImageKey;
    final oldStyle = page.backgroundTemplateStyle;
    final oldSpacing = page.backgroundSpacingMm;
    final newKey = await _repo.saveImage(bytes, sync: doc.syncEnabled);
    page.originalImageKey ??= oldKey;
    page.imageKey = newKey;
    page.backgroundTemplateStyle = template.style.name;
    page.backgroundSpacingMm = template.spacingMm;
    _pushUndo(() {
      page.imageKey = oldKey;
      page.originalImageKey = oldOriginal;
      page.backgroundTemplateStyle = oldStyle;
      page.backgroundSpacingMm = oldSpacing;
    });
    _save();
    notifyListeners();
  }

  void restoreOriginalBackground(StudyPage page) {
    if (readOnly) return;
    final original = page.originalImageKey;
    if (original == null) return;
    final oldKey = page.imageKey;
    final oldStyle = page.backgroundTemplateStyle;
    final oldSpacing = page.backgroundSpacingMm;
    page.imageKey = original;
    page.originalImageKey = null;
    page.backgroundTemplateStyle = null;
    _pushUndo(() {
      page.imageKey = oldKey;
      page.originalImageKey = original;
      page.backgroundTemplateStyle = oldStyle;
      page.backgroundSpacingMm = oldSpacing;
    });
    _save();
    notifyListeners();
  }

  /// 画像をページとして追加する。[afterCurrent]なら表示中のページの直後に入れる。
  /// [at] を渡すと、その位置(0から)に入れる。[undoable] なら「元に戻す」で消せる(AIの編集用)。
  Future<void> addPages(
    List<Uint8List> images, {
    bool afterCurrent = false,
    NotebookPageTemplate? template,
    int? at,
    bool undoable = false,
  }) async {
    if (readOnly) return;
    var insertAt = at != null
        ? at.clamp(0, doc.pages.length)
        : afterCurrent
            ? pageIndex + 1
            : doc.pages.length;
    final added = <StudyPage>[];
    final pdf = PdfImportInfo.takeFor(images);
    for (final bytes in images) {
      final img = await decodeUiImage(bytes);
      final key = await _repo.saveImage(bytes, sync: doc.syncEnabled);
      final page = StudyPage(
        id: newId(),
        imageKey: key,
        imageWidth: img.width.toDouble(),
        imageHeight: img.height.toDouble(),
      );
      if (template != null) {
        page.backgroundTemplateStyle = template.style.name;
        page.backgroundSpacingMm = template.spacingMm;
      }
      doc.pages.insert(insertAt++, page);
      added.add(page);
      img.dispose();
    }
    pageIndex = insertAt - 1;
    if (pdf != null && added.isNotEmpty) {
      pdf.applyTo(added);
      final entries = pdf.tocEntries(added);
      if (entries.isNotEmpty) {
        doc.toc.addAll(entries);
        _tocMeta((m) {
          final based = Map<String, dynamic>.of(
              (m['basedOn'] as Map?)?.cast<String, dynamic>() ?? const {});
          based.addAll((pdf.tocMeta(added)['basedOn'] as Map).cast());
          m['basedOn'] = based;
          m['at'] = DateTime.now().toIso8601String();
        });
      }
    }
    if (undoable && added.isNotEmpty) _pushPagesAddedUndo(added);
    _save();
    notifyListeners();
  }

  void _pushPagesAddedUndo(List<StudyPage> added) {
    final removed = <(int, StudyPage)>[];
    _pushStructuralUndo(() {
      removed.clear();
      for (final p in added) {
        final at = doc.pages.indexOf(p);
        if (at >= 0 && doc.pages.length > 1) {
          doc.pages.removeAt(at);
          removed.add((at, p));
        }
      }
      pageIndex = pageIndex.clamp(0, doc.pages.length - 1);
    }, () {
      // 取り除いた順の逆(位置の小さい順)に、元の位置へ戻す。
      for (final (at, p) in removed.reversed) {
        doc.pages.insert(at.clamp(0, doc.pages.length), p);
      }
      if (removed.isNotEmpty) {
        pageIndex = doc.pages.indexOf(removed.first.$2);
      }
    });
  }

  /// 出来上がったページを[at]の位置(0から)に入れ、「元に戻す」で消せるようにする。
  void insertPageAt(int at, StudyPage page) {
    if (readOnly) return;
    doc.pages.insert(at.clamp(0, doc.pages.length), page);
    pageIndex = doc.pages.indexOf(page);
    _pushPagesAddedUndo([page]);
    _save();
    notifyListeners();
  }

  /// 表示中のページを、書き込みや付箋ごと複製して直後に入れる。
  Future<StudyPage?> duplicateCurrentPage() => duplicatePageAt(pageIndex);

  /// [index]のページを、書き込みや付箋ごと複製して直後に入れる。
  /// [select]がfalseなら、いま見ているページはそのまま(ページ一覧からの複製用)。
  Future<StudyPage?> duplicatePageAt(int index, {bool select = true}) async {
    if (readOnly) return null;
    if (index < 0 || index >= doc.pages.length) return null;
    final source = doc.pages[index];
    final bytes = await _repo.ensureImageBytes(source.imageKey);
    if (bytes == null) return null;
    final key = await _repo.saveImage(bytes, sync: doc.syncEnabled);
    final json = _withNewIds(
        jsonDecode(jsonEncode(source.toJson())) as Map<String, dynamic>);
    json['img'] = key;
    final copy = StudyPage.fromJson(json);
    copy.originalImageKey = null;
    final currentId = currentPage.id;
    final at = doc.pages.indexOf(source) + 1;
    doc.pages.insert(at, copy);
    pageIndex = select ? at : doc.pages.indexWhere((p) => p.id == currentId);
    _pushStructuralUndo(() {
      final keep = currentPage.id;
      doc.pages.remove(copy);
      final kept = doc.pages.indexWhere((p) => p.id == keep);
      pageIndex = (kept < 0 ? at - 1 : kept).clamp(0, doc.pages.length - 1);
    }, () {
      if (doc.pages.contains(copy)) return;
      final keep = currentPage.id;
      doc.pages.insert(at.clamp(0, doc.pages.length), copy);
      pageIndex = select
          ? doc.pages.indexOf(copy)
          : doc.pages.indexWhere((p) => p.id == keep);
    });
    _save();
    notifyListeners();
    return copy;
  }

  static Map<String, dynamic> _withNewIds(Map<String, dynamic> json) {
    Object? walk(Object? value) {
      if (value is Map) {
        return {
          for (final entry in value.entries)
            entry.key as String:
                entry.key == 'id' ? newId() : walk(entry.value),
        };
      }
      if (value is List) return [for (final v in value) walk(v)];
      return value;
    }

    return (walk(json) as Map).cast<String, dynamic>();
  }

  /// 表示中のページを時計回りに90°回転する。書き込み・付箋なども一緒に回す。
  Future<void> rotateCurrentPage({required Uint8List rotatedImage}) =>
      rotatePageAt(pageIndex, rotatedImage: rotatedImage);

  /// [index]のページを時計回りに90°回転する(ページ一覧からの回転用)。
  Future<void> rotatePageAt(int index, {required Uint8List rotatedImage}) async {
    if (readOnly) return;
    if (index < 0 || index >= doc.pages.length) return;
    final source = doc.pages[index];
    final key = await _repo.saveImage(rotatedImage, sync: doc.syncEnabled);
    final json =
        jsonDecode(jsonEncode(source.toJson())) as Map<String, dynamic>;
    json['img'] = key;
    json['w'] = source.imageHeight;
    json['h'] = source.imageWidth;
    final rotated = StudyPage.fromJson(json);
    rotated.originalImageKey = null;
    rotated.backgroundTemplateStyle = null;
    final h = source.imageHeight;
    Offset turn(Offset p) => Offset(h - p.dy, p.dx);
    Rect turnRect(Rect r) =>
        Rect.fromLTWH(h - r.top - r.height, r.left, r.height, r.width);
    void turnPoints(List<Offset> points,
        [Offset origin = Offset.zero, Offset newOrigin = Offset.zero]) {
      for (var i = 0; i < points.length; i++) {
        points[i] = turn(points[i] + origin) - newOrigin;
      }
    }

    for (final stroke in rotated.strokes) {
      turnPoints(stroke.points);
    }
    for (final sticker in rotated.stickers) {
      final oldOrigin = sticker.rect.topLeft;
      sticker.rect = turnRect(sticker.rect);
      final newOrigin = sticker.rect.topLeft;
      final mask = sticker.maskPoints;
      if (mask != null) turnPoints(mask, oldOrigin, newOrigin);
      for (final hint in sticker.hints) {
        turnPoints(hint.points, oldOrigin, newOrigin);
      }
    }
    for (final note in rotated.textNotes) {
      // 画像と同じく、箱そのものも一緒に回す。
      note.rect = Rect.fromCenter(
          center: turn(note.rect.center),
          width: note.rect.width,
          height: note.rect.height);
      note.rotation = (note.rotation + 90) % 360;
    }
    for (final note in rotated.imageNotes) {
      // 画像そのものも一緒に回す(枠だけ回すと縦横が入れ替わって歪む)。
      note.rect = Rect.fromCenter(
          center: turn(note.rect.center),
          width: note.rect.width,
          height: note.rect.height);
      note.rotation = (note.rotation + 90) % 360;
    }
    for (final marker in rotated.questionMarkers) {
      marker.rect = turnRect(marker.rect);
    }
    final vocabulary = [
      for (final entry in doc.vocabulary)
        if (entry.pageId == source.id && entry.sourceRect != null)
          (entry, entry.sourceRect!),
    ];
    for (final (entry, rect) in vocabulary) {
      entry.sourceRect = turnRect(rect);
    }
    doc.pages[index] = rotated;
    final turnedRects = [for (final (entry, _) in vocabulary) entry.sourceRect];
    _pushStructuralUndo(() {
      final at = doc.pages.indexOf(rotated);
      if (at >= 0) doc.pages[at] = source;
      for (final (entry, rect) in vocabulary) {
        entry.sourceRect = rect;
      }
    }, () {
      final at = doc.pages.indexOf(source);
      if (at >= 0) doc.pages[at] = rotated;
      for (var i = 0; i < vocabulary.length; i++) {
        vocabulary[i].$1.sourceRect = turnedRects[i];
      }
    });
    _save();
    notifyListeners();
  }

  /// ページを[from]から[to]の位置へ移動する(ページ一覧での並べ替え用)。
  /// 表示中のページは移動後も同じページを指し続ける。
  /// [undoable] なら「元に戻す」で元の位置に戻せる(AIの編集用)。
  void movePage(int from, int to, {bool undoable = false}) {
    if (readOnly ||
        from == to ||
        from < 0 ||
        to < 0 ||
        from >= doc.pages.length ||
        to >= doc.pages.length) {
      return;
    }
    final currentId = currentPage.id;
    final page = doc.pages.removeAt(from);
    doc.pages.insert(to, page);
    pageIndex = doc.pages.indexWhere((p) => p.id == currentId);
    if (undoable) {
      _pushStructuralUndo(() {
        final keep = currentPage.id;
        if (!doc.pages.remove(page)) return;
        doc.pages.insert(from.clamp(0, doc.pages.length), page);
        pageIndex = doc.pages.indexWhere((p) => p.id == keep);
      }, () {
        final keep = currentPage.id;
        if (!doc.pages.remove(page)) return;
        doc.pages.insert(to.clamp(0, doc.pages.length), page);
        pageIndex = doc.pages.indexWhere((p) => p.id == keep);
      });
    }
    _save();
    notifyListeners();
  }

  /// [page] を削除し、「元に戻す」で戻せるようにする(AIの編集用。画像は残す)。
  /// 最後の1ページは消さない。消したら true。
  bool removePageUndoable(StudyPage page) {
    if (readOnly) return false;
    final index = doc.pages.indexOf(page);
    if (index < 0 || doc.pages.length <= 1) return false;
    final viewedId = currentPage.id;
    doc.pages.removeAt(index);
    // 見ているページより前を消したら、同じページを見続ける。見ているページを消したら
    // 次(最後なら前)のページ。
    void keepViewing() {
      final kept = doc.pages.indexWhere((p) => p.id == viewedId);
      pageIndex = (kept >= 0 ? kept : index).clamp(0, doc.pages.length - 1);
    }

    keepViewing();
    _pushStructuralUndo(() {
      doc.pages.insert(index.clamp(0, doc.pages.length), page);
      pageIndex = doc.pages.indexOf(page);
    }, () {
      final at = doc.pages.indexOf(page);
      if (at < 0 || doc.pages.length <= 1) return;
      final viewed = currentPage.id;
      doc.pages.removeAt(at);
      final kept = doc.pages.indexWhere((p) => p.id == viewed);
      pageIndex = (kept >= 0 ? kept : at).clamp(0, doc.pages.length - 1);
    });
    _save();
    notifyListeners();
    return true;
  }

  Future<void> deleteCurrentPage() async {
    if (readOnly || doc.pages.length <= 1) return;
    final page = doc.pages.removeAt(pageIndex);
    // 履歴バージョンから復元できるよう、そちらで使っている画像は残す。
    if (!await VersionHistory.usesImage(doc.id, page.imageKey)) {
      await _repo.deleteImage(page.imageKey);
    }
    pageIndex = pageIndex.clamp(0, doc.pages.length - 1);
    _undoStack.clear();
    _save();
    notifyListeners();
  }

  /// 履歴バージョンの内容で、ノート全体を置き換える。
  void restoreVersion(NoteVersion version) {
    _replaceContent(StudyDocument.fromJson(
        (jsonDecode(version.json) as Map).cast<String, dynamic>()));
    _save();
    notifyListeners();
  }

  /// ノートの中身を[saved]の内容に入れ替える(編集の履歴は消す)。
  void _replaceContent(StudyDocument saved) {
    doc.title = saved.title;
    doc.subject = saved.subject;
    doc.pageTurn = saved.pageTurn;
    doc.rightToLeft = saved.rightToLeft;
    void replace<T>(List<T> target, List<T> source) => target
      ..clear()
      ..addAll(source);
    replace(doc.pages, saved.pages);
    replace(doc.reviews, saved.reviews);
    replace(doc.aiQuizBatches, saved.aiQuizBatches);
    replace(doc.aiWrittenBatches, saved.aiWrittenBatches);
    replace(doc.studyGuides, saved.studyGuides);
    replace(doc.chatHistory, saved.chatHistory);
    replace(doc.vocabulary, saved.vocabulary);
    replace(doc.outline, saved.outline);
    replace(doc.toc, saved.toc);
    doc.tocMeta = saved.tocMeta;
    pageIndex = pageIndex.clamp(0, math.max(0, doc.pages.length - 1));
    _undoStack.clear();
    _redoStack.clear();
    _markerSuggestions.clear();
    _bumpContent();
  }

  // ---- 他の端末での変更 ----

  StreamSubscription<String>? _remoteSub;
  Timer? _remoteRetry;
  bool _remoteDirty = false;
  int _saveRunning = 0;
  final Map<int, DateTime> _pointers = {};

  /// ペンが触れている・保存の途中。裏の処理(文字集めなど)は、この間は進めない。
  bool get isInteracting =>
      _pointers.isNotEmpty || _savePending || _saveRunning > 0;

  DateTime? _lastContactAt;

  /// 手を離した直後の間(消しゴムやペンは、線と線のあいだに一瞬手が離れる)。
  static const quietAfterContact = Duration(milliseconds: 2500);

  /// 書いている・消している最中か。触れている間・保存中に加えて、離した直後の少しの間も含める。
  /// 裏の重い仕事(文字集め・OCR・履歴の自動保存など)は、この間は始めない・進めない
  /// (線と線のあいだの一瞬の隙間に入ると、次の線がカクつく)。
  bool get isActivelyEditing {
    if (isInteracting) return true;
    final last = _lastContactAt;
    return last != null && DateTime.now().difference(last) < quietAfterContact;
  }

  /// 画面(キャンバス)から、指・ペンが触れている/離れたことを知らせる。
  /// 触れている間は、他の端末の変更の反映を後回しにし、離れたらすぐ反映する。
  void pointerContact(int pointer, {required bool down}) {
    _lastContactAt = DateTime.now();
    if (down) {
      _pointers[pointer] = DateTime.now();
    } else if (_pointers.remove(pointer) != null && _pointers.isEmpty) {
      _tryApplyRemote();
    }
  }

  /// 開いているノートを他の端末で直したら、変わった部品だけを反映する。
  /// 書いている最中(ペンが触れている・保存の途中)は後回しにし、終わったらすぐ反映する。
  void _onRemoteChange(String id) {
    if (id != doc.id) return;
    _remoteDirty = true;
    _tryApplyRemote();
  }

  bool _disposed = false;

  void _tryApplyRemote() {
    if (!_remoteDirty || _disposed) return;
    // 画面が消えるなどで「離れた」が届かなかった触れ(30秒以上前)は数えない。
    final now = DateTime.now();
    _pointers.removeWhere(
        (_, at) => now.difference(at) > const Duration(seconds: 30));
    if (_pointers.isNotEmpty || _savePending || _saveRunning > 0) {
      _remoteRetry?.cancel();
      _remoteRetry = Timer(const Duration(milliseconds: 500), _tryApplyRemote);
      return;
    }
    _remoteRetry?.cancel();
    _remoteDirty = false;
    Map<String, dynamic>? fresh;
    try {
      fresh = _repo.localDocumentJson(doc.id);
    } catch (_) {
      fresh = null;
    }
    if (fresh == null) return;
    applyRemotePatch(fresh);
  }

  /// Hive の最新の内容[fresh]のうち、この画面が知っている内容(基準)から変わった部品だけを
  /// 画面に反映する。変わっていない部品は同じオブジェクトのまま(選択・編集中の状態が切れない)。
  /// 入力中のテキストボックスは触らない(確定後の保存で版が新しくなり、そちらが勝つ)。
  /// 反映したページだけ [pageContent] を鳴らす。
  void applyRemotePatch(Map<String, dynamic> fresh) {
    final basis = _basis ?? const <String, dynamic>{};
    final protectedId = _editingTextNoteId;
    final touched = <StudyPage>[];
    var structural = false; // ページの増減・並び、ノート全体の欄が変わった
    var destructive = false; // 差し替え・削除があった(取り消しの履歴を使えなくする)

    // ノート全体の欄。
    bool differs(String key) => !DocCrdt.deepEq(fresh[key], basis[key]);
    if (differs('title') && fresh['title'] is String) {
      doc.title = fresh['title'] as String;
      structural = true;
    }
    if (differs('subject')) {
      doc.subject = fresh['subject'] as String? ?? '';
      structural = true;
    }
    if (differs('group')) {
      doc.group = fresh['group'] as String? ?? '';
      structural = true;
    }
    if (differs('pageTurn')) {
      doc.pageTurn = PageTurnMode.fromName(fresh['pageTurn']);
      structural = true;
    }
    if (differs('rtl')) {
      doc.rightToLeft = fresh['rtl'] == true;
      structural = true;
    }
    if (differs('trashed')) {
      doc.trashedAt = fresh['trashed'] is String
          ? DateTime.tryParse(fresh['trashed'] as String)
          : null;
      structural = true;
    }
    if (differs('favorite')) {
      doc.favorite = fresh['favorite'] == true;
      structural = true;
    }
    if (differs('sync')) {
      doc.syncEnabled = fresh['sync'] as bool? ?? true;
    }
    final lists = StudyDocument.fromJson({...fresh, 'pages': const []});
    void replaceList<T>(String key, List<T> target, List<T> source) {
      if (!differs(key)) return;
      target
        ..clear()
        ..addAll(source);
      structural = true;
      destructive = true;
    }

    replaceList('reviews', doc.reviews, lists.reviews);
    replaceList('aiQuizzes', doc.aiQuizBatches, lists.aiQuizBatches);
    replaceList('aiWritten', doc.aiWrittenBatches, lists.aiWrittenBatches);
    replaceList('studyGuides', doc.studyGuides, lists.studyGuides);
    replaceList('chat', doc.chatHistory, lists.chatHistory);
    replaceList('vocabulary', doc.vocabulary, lists.vocabulary);
    replaceList('outline', doc.outline, lists.outline);
    replaceList('toc', doc.toc, lists.toc);
    if (differs('tocMeta')) {
      doc.tocMeta = lists.tocMeta;
      structural = true;
    }

    // ページ。
    final currentPageId =
        doc.pages.isEmpty ? null : currentPage.id;
    final basisPages = {
      for (final p in (basis['pages'] as List? ?? const []))
        if (p is Map) '${p['id']}': p,
    };
    final freshPages = [
      for (final p in (fresh['pages'] as List? ?? const []))
        if (p is Map) p,
    ];
    final modelById = {for (final p in doc.pages) p.id: p};
    final freshIds = {for (final p in freshPages) '${p['id']}'};
    final ordered = <StudyPage>[];
    for (final fp in freshPages) {
      final id = '${fp['id']}';
      final model = modelById[id];
      if (model == null) {
        if (basisPages.containsKey(id)) continue; // こちらで消した(まだ墓石にしていない)
        ordered.add(StudyPage.fromJson(fp.cast<String, dynamic>()));
        structural = true;
        continue;
      }
      ordered.add(model);
      final r = _patchPage(model, fp, basisPages[id], protectedId);
      if (r.changed) touched.add(model);
      if (r.destructive) destructive = true;
    }
    // この画面だけにあるページ(まだ保存していない)は、前のページの後ろに残す。
    // 相手が消した(基準にあって、最新に無い)ページは外す。
    for (var i = 0; i < doc.pages.length; i++) {
      final page = doc.pages[i];
      if (freshIds.contains(page.id)) continue;
      if (basisPages.containsKey(page.id)) {
        structural = true;
        destructive = true;
        continue;
      }
      final before = i == 0 ? -1 : ordered.indexOf(doc.pages[i - 1]);
      ordered.insert(before + 1, page);
    }
    var pagesChanged = ordered.length != doc.pages.length;
    for (var i = 0; !pagesChanged && i < ordered.length; i++) {
      pagesChanged = !identical(ordered[i], doc.pages[i]);
    }
    if (pagesChanged) {
      doc.pages
        ..clear()
        ..addAll(ordered);
      structural = true;
    }

    final updated = DateTime.tryParse('${fresh['updated']}');
    if (updated != null) doc.updatedAt = updated;
    _basis = fresh;
    if (destructive) {
      _undoStack.clear();
      _redoStack.clear();
      _markerSuggestions.clear();
    }
    if (!structural && touched.isEmpty) return;
    if (doc.pages.isNotEmpty) {
      final index = doc.pages.indexWhere((p) => p.id == currentPageId);
      pageIndex = index >= 0
          ? index
          : pageIndex.clamp(0, math.max(0, doc.pages.length - 1));
    }
    if (structural) {
      _bumpContent();
      notifyListeners();
      return;
    }
    for (final page in touched) {
      _bumpContent(page);
    }
    for (final page in touched) {
      _notifyPageContent(page);
    }
  }

  ({bool changed, bool destructive}) _patchPage(
    StudyPage page,
    Map fresh,
    Map? basis,
    String? protectedId,
  ) {
    var changed = false;
    var destructive = false;
    if (basis == null || !DocCrdt.samePageSettings(fresh, basis)) {
      final next = StudyPage.fromJson(fresh.cast<String, dynamic>());
      if (page.imageKey != next.imageKey ||
          page.freeboardExpansion != next.freeboardExpansion ||
          page.infiniteBoard != next.infiniteBoard ||
          page.boardLeft != next.boardLeft ||
          page.boardTop != next.boardTop ||
          page.boardRight != next.boardRight ||
          page.boardBottom != next.boardBottom ||
          page.extractedText != next.extractedText ||
          page.textLayoutKey != next.textLayoutKey ||
          page.handwrittenText != next.handwrittenText ||
          !DocCrdt.deepEq(page.headings, next.headings) ||
          !DocCrdt.deepEq(page.readMark?.toJson(), next.readMark?.toJson()) ||
          page.originalImageKey != next.originalImageKey ||
          page.backgroundTemplateStyle != next.backgroundTemplateStyle ||
          page.backgroundSpacingMm != next.backgroundSpacingMm ||
          !DocCrdt.deepEq(
              page.layerSettings.toJson(), next.layerSettings.toJson())) {
        page.imageKey = next.imageKey;
        page.freeboardExpansion = next.freeboardExpansion;
        page.infiniteBoard = next.infiniteBoard;
        page.boardLeft = next.boardLeft;
        page.boardTop = next.boardTop;
        page.boardRight = next.boardRight;
        page.boardBottom = next.boardBottom;
        page.extractedText = next.extractedText;
        page.textLayoutKey = next.textLayoutKey;
        page.handwrittenText = next.handwrittenText;
        page.headings = next.headings;
        page.readMark = next.readMark;
        page.originalImageKey = next.originalImageKey;
        page.backgroundTemplateStyle = next.backgroundTemplateStyle;
        page.backgroundSpacingMm = next.backgroundSpacingMm;
        page.layerSettings.visible
          ..clear()
          ..addAll(next.layerSettings.visible);
        page.layerSettings.locked
          ..clear()
          ..addAll(next.layerSettings.locked);
        changed = true;
      }
    }
    void patch<T>(
      List<T> model,
      Object? freshList,
      Object? basisList,
      String Function(T) idOf,
      Map<String, dynamic> Function(T) toJson,
      T Function(Map<String, dynamic>) parse, {
      String? protect,
    }) {
      final r = _patchList<T>(model, freshList, basisList, idOf, toJson, parse,
          protect: protect);
      changed = changed || r.changed;
      destructive = destructive || r.destructive;
    }

    patch<Stroke>(page.strokes, fresh['strokes'], basis?['strokes'],
        (e) => e.id, (e) => e.toJson(), Stroke.fromJson);
    patch<Sticker>(page.stickers, fresh['stickers'], basis?['stickers'],
        (e) => e.id, (e) => e.toJson(), Sticker.fromJson);
    patch<TextNote>(page.textNotes, fresh['textNotes'], basis?['textNotes'],
        (e) => e.id, (e) => e.toJson(), TextNote.fromJson,
        protect: protectedId);
    patch<ImageNote>(page.imageNotes, fresh['imageNotes'], basis?['imageNotes'],
        (e) => e.id, (e) => e.toJson(), ImageNote.fromJson);
    patch<QuestionMarker>(page.questionMarkers, fresh['questions'],
        basis?['questions'], (e) => e.id, (e) => e.toJson(),
        QuestionMarker.fromJson);
    return (changed: changed, destructive: destructive);
  }

  /// 部品の一覧を最新の内容に合わせる。変わっていない部品は同じオブジェクトのまま使う。
  ({bool changed, bool destructive}) _patchList<T>(
    List<T> model,
    Object? freshList,
    Object? basisList,
    String Function(T) idOf,
    Map<String, dynamic> Function(T) toJson,
    T Function(Map<String, dynamic>) parse, {
    String? protect,
  }) {
    final freshMaps = [
      for (final e in (freshList as List? ?? const []))
        if (e is Map) e,
    ];
    final basisById = {
      for (final e in (basisList as List? ?? const []))
        if (e is Map) '${e['id']}': e,
    };
    final modelById = {for (final e in model) idOf(e): e};
    final freshIds = {for (final e in freshMaps) '${e['id']}'};
    final result = <T>[];
    var destructive = false;
    for (final fm in freshMaps) {
      final id = '${fm['id']}';
      final mine = modelById[id];
      final known = basisById[id];
      if (mine != null) {
        if (id == protect ||
            (known != null && DocCrdt.sameElement(fm, known)) ||
            DocCrdt.sameElement(fm, toJson(mine))) {
          result.add(mine);
        } else {
          result.add(parse(fm.cast<String, dynamic>()));
          destructive = true;
        }
      } else if (known != null && DocCrdt.sameElement(fm, known)) {
        continue; // こちらで消した(まだ墓石にしていない)ものは戻さない。
      } else {
        result.add(parse(fm.cast<String, dynamic>()));
      }
    }
    // この画面だけにあるもの(まだ保存していない)と入力中の箱は、前の部品の後ろに残す。
    // 相手が消した(基準にあって、最新に無い)ものは外す。
    for (var i = 0; i < model.length; i++) {
      final id = idOf(model[i]);
      if (freshIds.contains(id)) continue;
      if (basisById.containsKey(id) && id != protect) {
        destructive = true;
        continue;
      }
      final before = i == 0 ? -1 : result.indexOf(model[i - 1]);
      result.insert(before + 1, model[i]);
    }
    var changed = result.length != model.length;
    for (var i = 0; !changed && i < result.length; i++) {
      changed = !identical(result[i], model[i]);
    }
    if (changed) {
      model
        ..clear()
        ..addAll(result);
    }
    return (changed: changed, destructive: destructive);
  }

  // ---- アウトライン(目次) ----

  OutlineEntry addOutline(StudyPage page, String title) {
    final entry = OutlineEntry(id: newId(), pageId: page.id, title: title);
    final pageOrder = {
      for (var i = 0; i < doc.pages.length; i++) doc.pages[i].id: i,
    };
    // ページ順に並ぶ位置へ入れる。
    final at = doc.outline.indexWhere(
        (o) => (pageOrder[o.pageId] ?? 1 << 30) > (pageOrder[page.id] ?? 0));
    doc.outline.insert(at < 0 ? doc.outline.length : at, entry);
    _save();
    notifyListeners();
    return entry;
  }

  /// しおり(アウトラインの項目)が付いているページか。
  bool isBookmarked(StudyPage page) =>
      doc.outline.any((o) => o.pageId == page.id);

  /// ページのしおりを付ける/外す。付けたら true。
  bool toggleBookmark(StudyPage page) {
    final existing = [
      for (final o in doc.outline)
        if (o.pageId == page.id) o
    ];
    if (existing.isNotEmpty) {
      doc.outline.removeWhere((o) => o.pageId == page.id);
      _save();
      notifyListeners();
      return false;
    }
    addOutline(page, 'ページ ${doc.pages.indexOf(page) + 1}');
    return true;
  }

  void renameOutline(OutlineEntry entry, String title) {
    if (title.trim().isEmpty) return;
    entry.title = title.trim();
    _save();
    notifyListeners();
  }

  void removeOutline(OutlineEntry entry) {
    doc.outline.remove(entry);
    _save();
    notifyListeners();
  }

  // ---- 自動の目次 ----

  /// いまの章(いまのページ以前で最後に始まった目次の項目)。
  TocEntry? get currentToc => TocNav.current(doc.toc, doc.pages, pageIndex);

  void _tocMeta(void Function(Map<String, dynamic> meta) edit) {
    final meta = Map<String, dynamic>.of(doc.tocMeta ?? const {});
    edit(meta);
    doc.tocMeta = meta;
  }

  /// 章の名前を変える。本人が直した章になる(作り直しでも上書きしない)。
  void renameToc(TocEntry entry, String title) {
    final t = title.trim();
    if (t.isEmpty) return;
    entry.title = t;
    entry.source = TocEntry.sourceUser;
    _save();
    notifyListeners();
  }

  /// 章を消す。AI・規則の章は「消した章」に記録して、作り直しでも戻さない。
  /// 戻すときは [restoreToc]。
  int removeToc(TocEntry entry) {
    final index = doc.toc.indexOf(entry);
    if (index < 0) return -1;
    doc.toc.removeAt(index);
    if (entry.source != TocEntry.sourceUser) {
      _tocMeta((m) => m['dismissed'] = TocService.addDismissed(m, entry.id));
    }
    _save();
    notifyListeners();
    return index;
  }

  void restoreToc(TocEntry entry, int index) {
    if (doc.toc.any((e) => e.id == entry.id)) return;
    doc.toc.insert(index.clamp(0, doc.toc.length), entry);
    final dismissed = doc.tocMeta?['dismissed'];
    if (dismissed is List && dismissed.contains(entry.id)) {
      _tocMeta((m) => m['dismissed'] = [
            for (final x in dismissed)
              if (x != entry.id) x,
          ]);
    }
    _save();
    notifyListeners();
  }

  /// ここ(いまのページ)から新しい章を始める。
  TocEntry splitTocHere(String title) {
    final here = currentToc;
    final entry = TocEntry(
      id: newId(),
      title: title.trim().isEmpty ? '新しい章' : title.trim(),
      pageId: currentPage.id,
      level: here?.level ?? 1,
      source: TocEntry.sourceUser,
    );
    // 同じページの項目のうしろに入れる(ページの並びは表示のときに整える)。
    doc.toc.add(entry);
    _save();
    notifyListeners();
    return entry;
  }

  /// この章と、すぐ下の章をまとめる(下の章を消す。範囲は下の章の分だけ広がる)。
  /// 戻すための、消した項目(なければ null)を返す。
  ({TocEntry entry, int index})? mergeTocWithNext(TocEntry entry) {
    final list = TocNav.sorted(doc.toc, doc.pages);
    final at = list.indexOf(entry);
    if (at < 0 || at + 1 >= list.length) return null;
    // 同じ水準の次の章(無ければすぐ下の項目)。
    TocEntry next = list[at + 1];
    for (var i = at + 1; i < list.length; i++) {
      if (list[i].level < entry.level) break;
      if (list[i].level == entry.level) {
        next = list[i];
        break;
      }
    }
    final index = removeToc(next);
    entry.source = TocEntry.sourceUser;
    _save();
    notifyListeners();
    return (entry: next, index: index);
  }

  // ---- 暗記結果の記録 ----

  void recordAnswer(StudyPage page, Sticker sticker, ReviewGrade grade) {
    final now = DateTime.now();
    applySrs(sticker, grade, now);
    doc.reviews.add(ReviewRecord(
      stickerId: sticker.id,
      pageId: page.id,
      label: sticker.label,
      at: now,
      correct: grade.recalled,
      grade: grade,
    ));
    _save();
    notifyListeners();
  }

  // ---- AI生成問題の保存・正誤記録 ----

  void addAiQuizBatch(AiQuizBatch batch) {
    doc.aiQuizBatches.insert(0, batch);
    _save();
    notifyListeners();
  }

  void deleteAiQuizBatch(AiQuizBatch batch) {
    doc.aiQuizBatches.remove(batch);
    _save();
    notifyListeners();
  }

  /// AIの類似問題を解いた結果を記録する。今後の問題生成でも
  /// 苦手分野として扱われる(付箋のwrongCountと同じ考え方)。
  void recordAiAnswer(AiQuizItem item, bool correct) {
    if (correct) {
      item.correctCount++;
    } else {
      item.wrongCount++;
    }
    item.lastWrong = !correct;
    item.lastReviewedAt = DateTime.now();
    _save();
    notifyListeners();
  }

  // ---- AI記述問題の保存・採点記録 ----

  void addAiWrittenBatch(AiWrittenBatch batch) {
    doc.aiWrittenBatches.insert(0, batch);
    _save();
    notifyListeners();
  }

  void deleteAiWrittenBatch(AiWrittenBatch batch) {
    doc.aiWrittenBatches.remove(batch);
    _save();
    notifyListeners();
  }

  /// AIの記述問題を添削してもらった結果を記録する。
  /// 点数がaiWrittenCorrectThreshold以上を正解として扱う(付箋のwrongCountと同じ考え方)。
  void recordWrittenAnswer(
    AiWrittenItem item, {
    required String userAnswer,
    required int score,
    required String feedback,
  }) {
    item.userAnswer = userAnswer;
    item.score = score;
    item.feedback = feedback;
    final correct = score >= aiWrittenCorrectThreshold;
    if (correct) {
      item.correctCount++;
    } else {
      item.wrongCount++;
    }
    item.lastWrong = !correct;
    item.lastReviewedAt = DateTime.now();
    _save();
    notifyListeners();
  }

  // ---- 学習ガイド・チャット ----

  void addStudyGuide(StudyGuide guide) {
    doc.studyGuides.insert(0, guide);
    _save();
    notifyListeners();
  }

  void deleteStudyGuide(StudyGuide guide) {
    doc.studyGuides.remove(guide);
    _save();
    notifyListeners();
  }

  void addChatMessage(ChatMessage message) {
    doc.chatHistory.add(message);
    _save();
    notifyListeners();
  }

  void clearChat() {
    doc.chatHistory.clear();
    _save();
    notifyListeners();
  }

  void addVocabulary(VocabularyEntry entry) {
    doc.vocabulary.insert(0, entry);
    _save();
    notifyListeners();
  }

  void updateVocabulary(
    VocabularyEntry entry, {
    String? word,
    String? meaning,
    String? reading,
    String? example,
    Rect? sourceRect,
  }) {
    if (word != null) entry.word = word;
    if (meaning != null) entry.meaning = meaning;
    if (reading != null) entry.reading = reading;
    if (example != null) entry.example = example;
    if (sourceRect != null) entry.sourceRect = sourceRect;
    _save();
    notifyListeners();
  }

  void deleteVocabulary(VocabularyEntry entry) {
    doc.vocabulary.remove(entry);
    _save();
    notifyListeners();
  }

  /// 最後の変更から保存までの待ち時間。
  static const saveDelay = Duration(milliseconds: 700);

  /// [changed] を渡すと、そのページだけの変更として描き直しの目印を進める
  /// (渡さなければノート全体)。
  void _save([StudyPage? changed, bool appendOnly = false]) {
    // 無限フリーボードは、書いたものが端に近づいたらその向きへ広げる。
    final page = currentPage;
    if (page.infiniteBoard) {
      final content = pageContentBounds(page);
      if (content != null) growBoardFor(page, content);
    }
    _bumpContent(changed, appendOnly);
    if (changed != null && !identical(changed, page) && page.infiniteBoard) {
      // 開いているページの広さを変えたかもしれないので、そちらの目印も進める。
      _bumpContent(page);
    }
    _savePending = true;
    _saveTimer?.cancel();
    // 書く・消す手が止まってからまとめて1回保存する。ノート全体を書き出すので、
    // 消しゴムでこすっている最中に何度も保存すると、そのたびに画面が止まる
    // (0.08秒ごとに保存していたときは、1回100ms以上止まっていた)。
    _saveTimer = Timer(saveDelay, _enqueueSave);
  }

  void _enqueueSave() {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (!_savePending) return;
    _savePending = false;
    _saveRunning++;
    _saveTail = _saveTail
        .then((_) => _repo.save(doc))
        .catchError(
          (Object error, StackTrace stackTrace) {
            // UI操作は継続させる。次の保存は切れたチェーンの後ろで再試行できる。
            debugPrint('Document save failed: $error\n$stackTrace');
          },
        )
        .whenComplete(() {
          _saveRunning--;
          // 保存の途中で届いていた他の端末の変更を、終わったらすぐ反映する。
          _tryApplyRemote();
        });
  }

  /// 画面離脱・バックグラウンド移行前に保留中の編集を永続化する。
  Future<void> flush() {
    _enqueueSave();
    return _saveTail;
  }

  @override
  void dispose() {
    _disposed = true;
    _remoteSub?.cancel();
    _remoteRetry?.cancel();
    _enqueueSave();
    // 最後の保存が済んだあとに外す(保存は順番待ちで後から走る)。
    _saveTail = _saveTail.whenComplete(() => _repo.unregisterSaveHook(doc));
    pageView.dispose();
    _shell.dispose();
    _canvasShell.dispose();
    for (final signal in _pageSignals.values) {
      signal.dispose();
    }
    super.dispose();
  }
}

/// やり直しの1件。ページ内の編集は取り消し直前の写し([snapshot])から戻し、
/// ページの並び・中身ごとの入れ替えは対のクロージャ([action]/[undo])で行う。
class _RedoEntry {
  _RedoEntry.snapshot(Map<String, Map<String, dynamic>> this.snapshot)
      : action = null,
        undo = null;
  _RedoEntry.action(VoidCallback this.action, VoidCallback this.undo)
      : snapshot = null;

  final Map<String, Map<String, dynamic>>? snapshot;
  final VoidCallback? action;
  final VoidCallback? undo;
}
