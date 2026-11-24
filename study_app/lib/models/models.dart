import 'dart:math' as math;
import 'dart:ui';

import '../data/fsrs.dart';
import '../ink/pen_style.dart';

final math.Random _rand = math.Random();

String newId() => '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
    '${_rand.nextInt(0x7FFFF).toRadixString(36)}';

double _boardSide(Object? board, int i) =>
    board is List && board.length > i && board[i] is num
        ? (board[i] as num).toDouble()
        : 0;

double _r2(num v) => (v * 100).round() / 100;

/// 記述問題の採点で、この点数(0-100)以上を正解扱いにする。
const aiWrittenCorrectThreshold = 70;

enum StrokeShape {
  line,
  rectangle,
  ellipse,
  arrow,
  triangle,
  axes,

  /// 頂点の列(閉じた多角形)。回転した四角・楕円・三角〜六角形など。
  polygon,

  /// 点の列をなぞる開いた曲線(円弧など)。
  curve,
}

StrokeShape? _strokeShapeFromJson(Object? value) {
  if (value is! String) return null;
  for (final shape in StrokeShape.values) {
    if (shape.name == value) return shape;
  }
  return null;
}

/// 手書きストローク。座標・太さはすべて元画像のピクセル座標系。
class Stroke {
  Stroke({
    required this.id,
    required this.color,
    required this.width,
    required this.isMarker,
    required List<Offset> points,
    List<double>? pressures,
    this.shape,
    this.kind,
    this.ink,
  })  : points = List.of(points),
        pressures = pressures == null ? null : List.of(pressures);

  final String id;
  int color;
  double width;
  final bool isMarker;
  final List<Offset> points;

  /// 各点の筆圧(0...1)。[ink]があるストロークでは線幅の計算に使う。
  /// [ink]のない古いストロークでは使用せず、[width]の固定幅で表示する。
  final List<double>? pressures;

  /// null=通常の手書き、値あり=直線や円などの補正済み図形。
  final StrokeShape? shape;

  /// ペンの種類。null=通常のペン(既存データ)、'pencil'=鉛筆、'fountain'=万年筆。
  /// マーカーは従来どおり[isMarker]で表す。
  final String? kind;

  /// 筆圧で太さが変わるインク描画のパラメータ。nullなら従来の固定幅の線。
  final InkStrokeStyle? ink;

  bool get isPencil => kind == 'pencil';
  bool get isFountain => kind == 'fountain';

  /// 中心線+筆圧から輪郭を作って描くストロークか。
  bool get usesInkOutline =>
      ink != null &&
      shape == null &&
      pressures != null &&
      pressures!.length == points.length;

  Map<String, dynamic> toJson() => {
        'id': id,
        'color': color,
        'width': _r2(width),
        'marker': isMarker,
        'pts': [
          for (final p in points) ...[_r2(p.dx), _r2(p.dy)],
        ],
        if (pressures != null) 'prs': [for (final p in pressures!) _r2(p)],
        if (shape != null) 'shape': shape!.name,
        if (kind != null) 'k': kind,
        if (ink != null) 'ink': ink!.toJson(),
      };

  factory Stroke.fromJson(Map<String, dynamic> j) {
    final raw = (j['pts'] as List).cast<num>();
    final prs = (j['prs'] as List?)?.cast<num>();
    return Stroke(
      id: j['id'] as String,
      color: j['color'] as int,
      width: (j['width'] as num).toDouble(),
      isMarker: j['marker'] as bool? ?? false,
      points: [
        for (var i = 0; i + 1 < raw.length; i += 2)
          Offset(raw[i].toDouble(), raw[i + 1].toDouble()),
      ],
      pressures: prs == null ? null : [for (final p in prs) p.toDouble()],
      shape: _strokeShapeFromJson(j['shape']),
      kind: j['k'] as String?,
      ink: j['ink'] is Map
          ? InkStrokeStyle.fromJson((j['ink'] as Map).cast<String, dynamic>())
          : null,
    );
  }
}

enum PageLayer { background, handwriting, images, text, studyMarks }

class PageLayerSettings {
  PageLayerSettings({
    Map<PageLayer, bool>? visible,
    Map<PageLayer, bool>? locked,
  })  : visible = {
          for (final layer in PageLayer.values) layer: visible?[layer] ?? true,
        },
        locked = {
          for (final layer in PageLayer.values)
            layer: locked?[layer] ?? (layer == PageLayer.background),
        };

  final Map<PageLayer, bool> visible;
  final Map<PageLayer, bool> locked;

  bool isVisible(PageLayer layer) => visible[layer] ?? true;
  bool isLocked(PageLayer layer) => locked[layer] ?? false;

  Map<String, dynamic> toJson() => {
        'visible': {
          for (final entry in visible.entries) entry.key.name: entry.value,
        },
        'locked': {
          for (final entry in locked.entries) entry.key.name: entry.value,
        },
      };

  factory PageLayerSettings.fromJson(Map<String, dynamic>? json) {
    if (json == null) return PageLayerSettings();
    final visibleJson = (json['visible'] as Map?)?.cast<String, dynamic>();
    final lockedJson = (json['locked'] as Map?)?.cast<String, dynamic>();
    return PageLayerSettings(
      visible: {
        for (final layer in PageLayer.values)
          layer: visibleJson?[layer.name] as bool? ?? true,
      },
      locked: {
        for (final layer in PageLayer.values)
          layer: lockedJson?[layer.name] as bool? ??
              (layer == PageLayer.background),
      },
    );
  }
}

/// 前の鮮やかな付箋の色を、今のビンテージ調の色に置き換える(それ以外はそのまま)。
int vintageStickerColor(int color) => switch (color) {
      0xFFFFC107 => 0xFFD4A84B,
      0xFFFF8A65 => 0xFFC4704F,
      0xFF4FC3F7 => 0xFF6E8FA6,
      0xFF9CCC65 => 0xFF8E9B6A,
      0xFFF48FB1 => 0xFFC98B8B,
      _ => color,
    };

/// 暗記用の付箋。位置は元画像のピクセル座標系。
///
/// 四角形の付箋と、暗記マーカーで自由な形になぞった付箋がある。
/// なぞった形([maskPoints])とヒント([hints])は[rect]の左上を原点とする
/// 相対座標で持つため、付箋を移動すると形もヒントも一緒に動く。
class Sticker {
  Sticker({
    required this.id,
    required this.rect,
    required this.color,
    this.label = '',
    this.correctCount = 0,
    this.wrongCount = 0,
    this.lastWrong = false,
    this.lastReviewedAt,
    this.srsStage = 0,
    this.nextReviewAt,
    this.maskPoints,
    this.maskWidth,
    List<Stroke>? hints,
    this.memory,
    this.cardState = CardState.newCard,
    this.reps = 0,
    this.lapses = 0,
  }) : hints = hints ?? [];

  final String id;
  Rect rect;
  int color;
  String label;
  int correctCount;
  int wrongCount;
  bool lastWrong;
  DateTime? lastReviewedAt;

  /// 間隔反復(忘却曲線)の段階。連続正解で進み、不正解でリセットされる。
  int srsStage;

  /// 次に復習すべき日時。null=まだ一度も出題されていない新しいカード。
  DateTime? nextReviewAt;

  /// 暗記マーカーでなぞった中心線(rect左上からの相対座標)。nullなら四角形の付箋。
  final List<Offset>? maskPoints;

  /// なぞった線の太さ(画像座標)。
  final double? maskWidth;

  /// 隠した状態の付箋の上に書いたヒント(rect左上からの相対座標)。
  final List<Stroke> hints;

  /// FSRSの記憶状態。nullなら一度も復習していない。
  FsrsMemory? memory;
  CardState cardState;

  /// 復習した回数と、覚えていたのに忘れた回数。
  int reps;
  int lapses;

  bool get isMarker => maskPoints != null && maskWidth != null;

  /// 画像座標の点[p]が、付箋(なぞった形または四角形)の上にあるか。
  bool hitTest(Offset p, {double tolerance = 0}) {
    if (!rect.inflate(tolerance).contains(p)) return false;
    final points = maskPoints;
    final width = maskWidth;
    if (points == null || width == null) return true;
    final local = p - rect.topLeft;
    final limit = width / 2 + tolerance;
    final limit2 = limit * limit;
    if (points.length == 1) {
      return (points.first - local).distanceSquared <= limit2;
    }
    for (var i = 0; i + 1 < points.length; i++) {
      if (_segmentDistanceSquared(local, points[i], points[i + 1]) <= limit2) {
        return true;
      }
    }
    return false;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'rect': [
          _r2(rect.left),
          _r2(rect.top),
          _r2(rect.width),
          _r2(rect.height)
        ],
        'color': color,
        'label': label,
        'ok': correctCount,
        'ng': wrongCount,
        'lw': lastWrong,
        'at': lastReviewedAt?.toIso8601String(),
        'ss': srsStage,
        'due': nextReviewAt?.toIso8601String(),
        if (maskPoints != null)
          'mask': [
            for (final p in maskPoints!) ...[_r2(p.dx), _r2(p.dy)],
          ],
        if (maskWidth != null) 'mw': _r2(maskWidth!),
        if (hints.isNotEmpty) 'hints': [for (final h in hints) h.toJson()],
        if (memory != null) 'fs': _r4(memory!.stability),
        if (memory != null) 'fd': _r4(memory!.difficulty),
        'cs': cardState.name,
        'reps': reps,
        'lapses': lapses,
      };

  factory Sticker.fromJson(Map<String, dynamic> j) {
    final r = (j['rect'] as List).cast<num>();
    return Sticker(
      id: j['id'] as String,
      rect: Rect.fromLTWH(
          r[0].toDouble(), r[1].toDouble(), r[2].toDouble(), r[3].toDouble()),
      color: vintageStickerColor(j['color'] as int),
      label: j['label'] as String? ?? '',
      correctCount: j['ok'] as int? ?? 0,
      wrongCount: j['ng'] as int? ?? 0,
      lastWrong: j['lw'] as bool? ?? false,
      lastReviewedAt:
          j['at'] == null ? null : DateTime.tryParse(j['at'] as String),
      srsStage: j['ss'] as int? ?? 0,
      nextReviewAt:
          j['due'] == null ? null : DateTime.tryParse(j['due'] as String),
      maskPoints: switch (j['mask']) {
        final List raw => [
            for (var i = 0; i + 1 < raw.length; i += 2)
              Offset(
                  (raw[i] as num).toDouble(), (raw[i + 1] as num).toDouble()),
          ],
        _ => null,
      },
      maskWidth: (j['mw'] as num?)?.toDouble(),
      hints: [
        for (final h in (j['hints'] as List? ?? const []))
          Stroke.fromJson((h as Map).cast<String, dynamic>()),
      ],
      memory: j['fs'] is num && j['fd'] is num
          ? FsrsMemory(
              stability: (j['fs'] as num).toDouble(),
              difficulty: (j['fd'] as num).toDouble(),
            )
          : null,
      cardState: CardState.values.firstWhere(
        (state) => state.name == j['cs'],
        orElse: () => CardState.newCard,
      ),
      reps: j['reps'] as int? ?? 0,
      lapses: j['lapses'] as int? ?? 0,
    );
  }
}

double _r4(num v) => (v * 10000).round() / 10000;

double _segmentDistanceSquared(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final len2 = ab.distanceSquared;
  if (len2 == 0) return (p - a).distanceSquared;
  final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
  return (p - (a + ab * t.toDouble())).distanceSquared;
}

/// 自由配置のテキストメモ。位置・サイズ・文字サイズはすべて元画像のピクセル座標系。
class TextNote {
  TextNote({
    required this.id,
    required this.rect,
    required this.text,
    required this.color,
    required this.fontSize,
    this.rotation = 0,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.strike = false,
    this.fontFamily = '',
    this.align = 0,
    this.boxStyle = 0,
    this.boxColor = 0xFFFFF59D,
    this.editedAt = 0,
  });

  final String id;

  /// 取り消し線。
  bool strike;

  /// フォント(空なら標準)。iOS・macOSに入っているフォント名。
  String fontFamily;

  /// 文字を最後に直した時刻(エポックミリ秒)。0なら記録なし(古いデータ)。
  /// 2台で同じ箱を直したとき、新しい方の文字を残すために使う。
  int editedAt;

  /// 回転する前の枠(画像座標)。回転は枠の中心まわり。
  Rect rect;
  String text;
  int color;
  double fontSize;

  /// 回転(度、時計回り)。
  double rotation;
  bool bold;
  bool italic;
  bool underline;

  /// 0 左 / 1 中 / 2 右。
  int align;

  /// 0 なし / 1 背景色 / 2 枠線。
  int boxStyle;
  int boxColor;

  /// 画像座標の点[p]が、回転した箱の上にあるか。
  bool contains(Offset p) => rect.contains(toLocal(p));

  /// 回転した箱の上の点を、回転する前の枠の座標へ戻す(ImageNote と同じ式)。
  Offset toLocal(Offset p) => ImageNote.rotateAround(p, rect.center, -rotation);

  /// 回転する前の枠の座標の点を、ページ上の位置へ。
  Offset toPage(Offset local) =>
      ImageNote.rotateAround(local, rect.center, rotation);

  Map<String, dynamic> toJson() => {
        'id': id,
        'rect': [
          _r2(rect.left),
          _r2(rect.top),
          _r2(rect.width),
          _r2(rect.height),
        ],
        'text': text,
        'color': color,
        'fs': _r2(fontSize),
        if (rotation != 0) 'rot': _r2(rotation),
        if (bold) 'b': 1,
        if (italic) 'i': 1,
        if (underline) 'u': 1,
        if (strike) 'st': 1,
        if (fontFamily.isNotEmpty) 'ff': fontFamily,
        if (align != 0) 'al': align,
        if (boxStyle != 0) 'bs': boxStyle,
        if (boxStyle != 0 || boxColor != 0xFFFFF59D) 'bc': boxColor,
        if (editedAt != 0) 'ed': editedAt,
      };

  factory TextNote.fromJson(Map<String, dynamic> j) {
    final r = (j['rect'] as List).cast<num>();
    return TextNote(
      id: j['id'] as String,
      rect: Rect.fromLTWH(
          r[0].toDouble(), r[1].toDouble(), r[2].toDouble(), r[3].toDouble()),
      text: j['text'] as String? ?? '',
      color: j['color'] as int? ?? 0xFF202124,
      fontSize: (j['fs'] as num?)?.toDouble() ?? 24,
      rotation: (j['rot'] as num?)?.toDouble() ?? 0,
      bold: _asBool(j['b']),
      italic: _asBool(j['i']),
      underline: _asBool(j['u']),
      strike: _asBool(j['st']),
      fontFamily: j['ff'] as String? ?? '',
      align: (j['al'] as num?)?.toInt() ?? 0,
      boxStyle: (j['bs'] as num?)?.toInt() ?? 0,
      boxColor: (j['bc'] as num?)?.toInt() ?? 0xFFFFF59D,
      editedAt: (j['ed'] as num?)?.toInt() ?? 0,
    );
  }

  static bool _asBool(Object? v) => v == true || v == 1;
}

/// 自由配置の画像メモ。位置・サイズはすべて元画像のピクセル座標系。
class ImageNote {
  ImageNote({
    required this.id,
    required this.rect,
    required this.imageKey,
    this.rotation = 0,
  });

  final String id;

  /// 回転する前の枠(画像座標)。回転は枠の中心まわり。
  Rect rect;
  String imageKey;

  /// 回転(度、時計回り)。
  double rotation;

  /// 画像座標の点[p]が、回転した画像の上にあるか。
  bool contains(Offset p) => rect.contains(toLocal(p));

  /// 回転した画像の上の点を、回転する前の枠の座標へ戻す。
  Offset toLocal(Offset p) => rotateAround(p, rect.center, -rotation);

  /// 回転する前の枠の座標の点を、ページ上の位置へ。
  Offset toPage(Offset local) => rotateAround(local, rect.center, rotation);

  static Offset rotateAround(Offset p, Offset c, double degrees) {
    if (degrees == 0) return p;
    final a = degrees * math.pi / 180;
    final d = p - c;
    return c +
        Offset(d.dx * math.cos(a) - d.dy * math.sin(a),
            d.dx * math.sin(a) + d.dy * math.cos(a));
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'rect': [
          _r2(rect.left),
          _r2(rect.top),
          _r2(rect.width),
          _r2(rect.height),
        ],
        'imageKey': imageKey,
        if (rotation != 0) 'rotation': _r2(rotation),
      };

  factory ImageNote.fromJson(Map<String, dynamic> j) {
    final r = (j['rect'] as List).cast<num>();
    return ImageNote(
      id: j['id'] as String,
      rect: Rect.fromLTWH(
          r[0].toDouble(), r[1].toDouble(), r[2].toDouble(), r[3].toDouble()),
      imageKey: j['imageKey'] as String,
      rotation: (j['rotation'] as num?)?.toDouble() ?? 0,
    );
  }
}

/// 後で確認するためにプリント上へ置く質問マーカー。
class QuestionMarker {
  QuestionMarker({
    required this.id,
    required this.rect,
    this.question = '',
    this.resolved = false,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  final String id;
  Rect rect;
  String question;
  bool resolved;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {
        'id': id,
        'rect': [
          _r2(rect.left),
          _r2(rect.top),
          _r2(rect.width),
          _r2(rect.height),
        ],
        'q': question,
        'resolved': resolved,
        'created': createdAt.toIso8601String(),
      };

  factory QuestionMarker.fromJson(Map<String, dynamic> j) {
    final r = (j['rect'] as List).cast<num>();
    return QuestionMarker(
      id: j['id'] as String,
      rect: Rect.fromLTWH(
          r[0].toDouble(), r[1].toDouble(), r[2].toDouble(), r[3].toDouble()),
      question: j['q'] as String? ?? '',
      resolved: j['resolved'] as bool? ?? false,
      createdAt: DateTime.tryParse(j['created'] as String? ?? ''),
    );
  }
}

/// ページの文字集めの記録(`rd`)。
/// - [img]: 印刷の文字を読み終えたときの画像(imageKey)。画像が変わったら読み直す。
/// - [hw]: 手書きを認識したときの、手書きの指紋。指紋が変わったら読み直す。
/// - [printedFails]/[printedFailKey]: 印刷の文字を読めなかった回数と、そのときの画像。
/// - [handFails]/[handFailKey]: 手書きを認識できなかった回数と、そのときの指紋。
/// 失敗が [maxFails] 回に達したら、中身が変わるか「作り直す」までは試さない。
class PageReadMark {
  PageReadMark({
    this.img,
    this.hw,
    this.printedFails = 0,
    this.printedFailKey,
    this.handFails = 0,
    this.handFailKey,
  });

  static const maxFails = 3;

  String? img;
  String? hw;
  int printedFails;
  String? printedFailKey;
  int handFails;
  String? handFailKey;

  bool get isEmpty =>
      img == null &&
      hw == null &&
      printedFails == 0 &&
      handFails == 0;

  PageReadMark copy() => PageReadMark(
        img: img,
        hw: hw,
        printedFails: printedFails,
        printedFailKey: printedFailKey,
        handFails: handFails,
        handFailKey: handFailKey,
      );

  /// この画像で、印刷の文字を読むのをあきらめたか。
  bool printedGaveUp(String imageKey) =>
      printedFails >= maxFails && printedFailKey == imageKey;

  /// この手書きの指紋で、認識をあきらめたか。
  bool handGaveUp(String fingerprint) =>
      handFails >= maxFails && handFailKey == fingerprint;

  Map<String, dynamic> toJson() => {
        if (img != null) 'img': img,
        if (hw != null) 'hw': hw,
        if (printedFails > 0) 'pf': printedFails,
        if (printedFails > 0 && printedFailKey != null) 'pk': printedFailKey,
        if (handFails > 0) 'hf': handFails,
        if (handFails > 0 && handFailKey != null) 'hk': handFailKey,
      };

  factory PageReadMark.fromJson(Map<String, dynamic> j) => PageReadMark(
        img: j['img'] as String?,
        hw: j['hw'] as String?,
        printedFails: (j['pf'] as num?)?.toInt() ?? 0,
        printedFailKey: j['pk'] as String?,
        handFails: (j['hf'] as num?)?.toInt() ?? 0,
        handFailKey: j['hk'] as String?,
      );
}

class StudyPage {
  StudyPage({
    required this.id,
    required this.imageKey,
    required this.imageWidth,
    required this.imageHeight,
    List<Stroke>? strokes,
    List<Sticker>? stickers,
    List<TextNote>? textNotes,
    List<ImageNote>? imageNotes,
    List<QuestionMarker>? questionMarkers,
    this.extractedText,
    this.textLayoutKey,
    this.handwrittenText,
    this.headings,
    this.readMark,
    this.freeboardExpansion = 0,
    this.infiniteBoard = false,
    this.boardLeft = 0,
    this.boardTop = 0,
    this.boardRight = 0,
    this.boardBottom = 0,
    PageLayerSettings? layerSettings,
    this.originalImageKey,
    this.backgroundTemplateStyle,
    this.backgroundSpacingMm = 8,
  })  : strokes = strokes ?? [],
        stickers = stickers ?? [],
        textNotes = textNotes ?? [],
        imageNotes = imageNotes ?? [],
        questionMarkers = questionMarkers ?? [],
        layerSettings = layerSettings ?? PageLayerSettings();

  final String id;
  String imageKey;
  // 回転の取り消し・やり直しで入れ替えるので、finalにしない。
  double imageWidth;
  double imageHeight;
  final List<Stroke> strokes;
  final List<Sticker> stickers;
  final List<TextNote> textNotes;
  final List<ImageNote> imageNotes;
  final List<QuestionMarker> questionMarkers;
  final PageLayerSettings layerSettings;

  /// ページ幅に対して上下左右へ追加する編集領域の割合。
  /// 0=拡張なし、0.2=各辺へページ幅の20%を追加。
  double freeboardExpansion;

  /// 無限フリーボード: 書いたところに合わせて、上下左右へいくらでも広がる。
  bool infiniteBoard;

  /// 無限フリーボードで、ページの外へ広がった分(画像座標、左・上・右・下)。
  double boardLeft;
  double boardTop;
  double boardRight;
  double boardBottom;

  /// AI(Claude)で抽出したページの全文テキスト。全文検索に使う。
  /// null=未取り込み。
  String? extractedText;

  /// 自動の文字起こしで保存した「文字の配置」(blob)のキー(`txl-<imageKey>`)。
  /// 今の [imageKey] から作ったキーと違えば、画像が変わったので使わない。null=まだ。
  String? textLayoutKey;

  /// 手書きレイヤーだけを文字認識した検索用テキスト。
  String? handwrittenText;

  /// 目次用: 端末の文字認識(印刷)で拾った、このページの見出しの候補(最大3つ)。
  /// null=まだ調べていない。空=見出しらしい行がなかった。
  List<String>? headings;

  /// 文字集め(印刷の文字・手書きの認識)を、いつ・何に対して済ませたかの記録。
  /// ページの設定として他の端末へ同期する(同じページを端末ごとに読み直さないため)。
  PageReadMark? readMark;

  /// 背景テンプレートへ変更する前の画像。いつでも元ページへ戻せる。
  String? originalImageKey;
  String? backgroundTemplateStyle;
  double backgroundSpacingMm;

  Map<String, dynamic> toJson() => {
        'id': id,
        'img': imageKey,
        'w': imageWidth,
        'h': imageHeight,
        'boardExpansion': _r2(freeboardExpansion),
        if (infiniteBoard) 'inf': true,
        if (boardLeft > 0 || boardTop > 0 || boardRight > 0 || boardBottom > 0)
          'board': [
            _r2(boardLeft),
            _r2(boardTop),
            _r2(boardRight),
            _r2(boardBottom),
          ],
        if (extractedText != null) 'txt': extractedText,
        if (textLayoutKey != null) 'tlk': textLayoutKey,
        if (handwrittenText != null) 'handwrittenText': handwrittenText,
        if (headings != null) 'hd': headings,
        if (readMark != null && !readMark!.isEmpty) 'rd': readMark!.toJson(),
        'layers': layerSettings.toJson(),
        if (originalImageKey != null) 'originalImageKey': originalImageKey,
        if (backgroundTemplateStyle != null)
          'backgroundTemplate': backgroundTemplateStyle,
        'backgroundSpacingMm': _r2(backgroundSpacingMm),
        'strokes': [for (final s in strokes) s.toJson()],
        'stickers': [for (final s in stickers) s.toJson()],
        'textNotes': [for (final t in textNotes) t.toJson()],
        'imageNotes': [for (final i in imageNotes) i.toJson()],
        'questions': [for (final q in questionMarkers) q.toJson()],
      };

  factory StudyPage.fromJson(Map<String, dynamic> j) => StudyPage(
        id: j['id'] as String,
        imageKey: j['img'] as String,
        imageWidth: (j['w'] as num).toDouble(),
        imageHeight: (j['h'] as num).toDouble(),
        // 可変設定導入前は18%固定だったため、キーのない旧データは18%で復元する。
        freeboardExpansion: (j['boardExpansion'] as num?)?.toDouble() ?? 0.18,
        infiniteBoard: j['inf'] == true,
        boardLeft: _boardSide(j['board'], 0),
        boardTop: _boardSide(j['board'], 1),
        boardRight: _boardSide(j['board'], 2),
        boardBottom: _boardSide(j['board'], 3),
        extractedText: j['txt'] as String?,
        textLayoutKey: j['tlk'] as String?,
        handwrittenText: j['handwrittenText'] as String?,
        headings: j['hd'] is List
            ? [for (final h in j['hd'] as List) '$h']
            : null,
        readMark: j['rd'] is Map
            ? PageReadMark.fromJson((j['rd'] as Map).cast<String, dynamic>())
            : null,
        layerSettings: PageLayerSettings.fromJson(
          (j['layers'] as Map?)?.cast<String, dynamic>(),
        ),
        originalImageKey: j['originalImageKey'] as String?,
        backgroundTemplateStyle: j['backgroundTemplate'] as String?,
        backgroundSpacingMm:
            (j['backgroundSpacingMm'] as num?)?.toDouble() ?? 8,
        strokes: [
          for (final s in (j['strokes'] as List? ?? []))
            Stroke.fromJson((s as Map).cast<String, dynamic>()),
        ],
        stickers: [
          for (final s in (j['stickers'] as List? ?? []))
            Sticker.fromJson((s as Map).cast<String, dynamic>()),
        ],
        textNotes: [
          for (final t in (j['textNotes'] as List? ?? []))
            TextNote.fromJson((t as Map).cast<String, dynamic>()),
        ],
        imageNotes: [
          for (final i in (j['imageNotes'] as List? ?? []))
            ImageNote.fromJson((i as Map).cast<String, dynamic>()),
        ],
        questionMarkers: [
          for (final q in (j['questions'] as List? ?? []))
            QuestionMarker.fromJson((q as Map).cast<String, dynamic>()),
        ],
      );
}

/// 暗記の正誤ログ。将来のAI連携(苦手分析)の元データになる。
class ReviewRecord {
  ReviewRecord({
    required this.stickerId,
    required this.pageId,
    required this.label,
    required this.at,
    required this.correct,
    this.grade,
  });

  final String stickerId;
  final String pageId;
  final String label;
  final DateTime at;
  final bool correct;

  /// 4段階の自己判定(FSRS導入後の記録のみ)。
  final ReviewGrade? grade;

  Map<String, dynamic> toJson() => {
        'sid': stickerId,
        'pid': pageId,
        'label': label,
        'at': at.toIso8601String(),
        'ok': correct,
        if (grade != null) 'g': grade!.value,
      };

  factory ReviewRecord.fromJson(Map<String, dynamic> j) => ReviewRecord(
        stickerId: j['sid'] as String,
        pageId: j['pid'] as String,
        label: j['label'] as String? ?? '',
        at: DateTime.parse(j['at'] as String),
        correct: j['ok'] as bool,
        grade: j['g'] is int ? ReviewGrade.fromValue(j['g'] as int) : null,
      );
}

/// AI(Claude)が生成した4択問題1問分。保存され、解答した正誤も蓄積して
/// 次回以降のAI問題生成の材料(苦手分野)としても使われる。
class AiQuizItem {
  AiQuizItem({
    required this.id,
    required this.question,
    required this.choices,
    required this.correctIndex,
    required this.explanation,
    required this.createdAt,
    this.correctCount = 0,
    this.wrongCount = 0,
    this.lastWrong = false,
    this.lastReviewedAt,
  });

  final String id;
  final String question;
  final List<String> choices;
  final int correctIndex;
  final String explanation;
  final DateTime createdAt;
  int correctCount;
  int wrongCount;
  bool lastWrong;
  DateTime? lastReviewedAt;

  /// AIの生JSON応答(question/choices/correctIndex/explanationのみ)から
  /// 新規保存用のインスタンスを作る。
  factory AiQuizItem.fromAiJson(Map<String, dynamic> j) {
    final choices = (j['choices'] as List).map((e) => e.toString()).toList();
    var correctIndex = (j['correctIndex'] as num?)?.toInt() ?? 0;
    if (correctIndex < 0 || correctIndex >= choices.length) correctIndex = 0;
    return AiQuizItem(
      id: newId(),
      question: j['question'] as String? ?? '',
      choices: choices,
      correctIndex: correctIndex,
      explanation: j['explanation'] as String? ?? '',
      createdAt: DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'q': question,
        'choices': choices,
        'ci': correctIndex,
        'exp': explanation,
        'created': createdAt.toIso8601String(),
        'ok': correctCount,
        'ng': wrongCount,
        'lw': lastWrong,
        'at': lastReviewedAt?.toIso8601String(),
      };

  factory AiQuizItem.fromJson(Map<String, dynamic> j) => AiQuizItem(
        id: j['id'] as String,
        question: j['q'] as String? ?? '',
        choices:
            (j['choices'] as List? ?? []).map((e) => e.toString()).toList(),
        correctIndex: (j['ci'] as num?)?.toInt() ?? 0,
        explanation: j['exp'] as String? ?? '',
        createdAt:
            DateTime.tryParse(j['created'] as String? ?? '') ?? DateTime.now(),
        correctCount: j['ok'] as int? ?? 0,
        wrongCount: j['ng'] as int? ?? 0,
        lastWrong: j['lw'] as bool? ?? false,
        lastReviewedAt:
            j['at'] == null ? null : DateTime.tryParse(j['at'] as String),
      );
}

/// AIに1回の生成でまとめて作らせた問題セット。
class AiQuizBatch {
  AiQuizBatch({
    required this.id,
    required this.createdAt,
    required this.items,
  });

  final String id;
  final DateTime createdAt;
  final List<AiQuizItem> items;

  Map<String, dynamic> toJson() => {
        'id': id,
        'created': createdAt.toIso8601String(),
        'items': [for (final it in items) it.toJson()],
      };

  factory AiQuizBatch.fromJson(Map<String, dynamic> j) => AiQuizBatch(
        id: j['id'] as String,
        createdAt: DateTime.parse(j['created'] as String),
        items: [
          for (final it in (j['items'] as List? ?? []))
            AiQuizItem.fromJson((it as Map).cast<String, dynamic>()),
        ],
      );
}

/// 特定のグループ(複数プリントをまたぐ)を対象にAIがまとめて作った問題セット。
/// AiQuizBatchと違い、単一のStudyDocumentに属さないので独立して永続化する。
class GroupQuizBatch {
  GroupQuizBatch({
    required this.id,
    required this.group,
    required this.createdAt,
    required this.items,
  });

  final String id;
  final String group;
  final DateTime createdAt;
  final List<AiQuizItem> items;

  Map<String, dynamic> toJson() => {
        'id': id,
        'group': group,
        'created': createdAt.toIso8601String(),
        'items': [for (final it in items) it.toJson()],
      };

  factory GroupQuizBatch.fromJson(Map<String, dynamic> j) => GroupQuizBatch(
        id: j['id'] as String,
        group: j['group'] as String? ?? '',
        createdAt: DateTime.parse(j['created'] as String),
        items: [
          for (final it in (j['items'] as List? ?? []))
            AiQuizItem.fromJson((it as Map).cast<String, dynamic>()),
        ],
      );
}

/// AIが生成した記述式(自由記述)の問題1問分。
/// 選択肢の代わりに模範解答と採点ポイントを持ち、直近の解答・点数・
/// 添削コメントを保持する(履歴は持たず、常に最新の1回分のみ上書きする)。
class AiWrittenItem {
  AiWrittenItem({
    required this.id,
    required this.question,
    required this.modelAnswer,
    this.rubric = const [],
    required this.createdAt,
    this.userAnswer,
    this.score,
    this.feedback,
    this.correctCount = 0,
    this.wrongCount = 0,
    this.lastWrong = false,
    this.lastReviewedAt,
  });

  final String id;
  final String question;
  final String modelAnswer;
  final List<String> rubric;
  final DateTime createdAt;
  String? userAnswer;
  int? score;
  String? feedback;
  int correctCount;
  int wrongCount;
  bool lastWrong;
  DateTime? lastReviewedAt;

  /// AIの生JSON応答(question/modelAnswer/rubricのみ)から
  /// 新規保存用のインスタンスを作る。
  factory AiWrittenItem.fromAiJson(Map<String, dynamic> j) => AiWrittenItem(
        id: newId(),
        question: j['question'] as String? ?? '',
        modelAnswer: j['modelAnswer'] as String? ?? '',
        rubric: (j['rubric'] as List? ?? []).map((e) => e.toString()).toList(),
        createdAt: DateTime.now(),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'q': question,
        'ma': modelAnswer,
        'rub': rubric,
        'created': createdAt.toIso8601String(),
        'ua': userAnswer,
        'sc': score,
        'fb': feedback,
        'ok': correctCount,
        'ng': wrongCount,
        'lw': lastWrong,
        'at': lastReviewedAt?.toIso8601String(),
      };

  factory AiWrittenItem.fromJson(Map<String, dynamic> j) => AiWrittenItem(
        id: j['id'] as String,
        question: j['q'] as String? ?? '',
        modelAnswer: j['ma'] as String? ?? '',
        rubric: (j['rub'] as List? ?? []).map((e) => e.toString()).toList(),
        createdAt:
            DateTime.tryParse(j['created'] as String? ?? '') ?? DateTime.now(),
        userAnswer: j['ua'] as String?,
        score: j['sc'] as int?,
        feedback: j['fb'] as String?,
        correctCount: j['ok'] as int? ?? 0,
        wrongCount: j['ng'] as int? ?? 0,
        lastWrong: j['lw'] as bool? ?? false,
        lastReviewedAt:
            j['at'] == null ? null : DateTime.tryParse(j['at'] as String),
      );
}

/// AIに1回の生成でまとめて作らせた記述問題セット。
class AiWrittenBatch {
  AiWrittenBatch({
    required this.id,
    required this.createdAt,
    required this.items,
  });

  final String id;
  final DateTime createdAt;
  final List<AiWrittenItem> items;

  Map<String, dynamic> toJson() => {
        'id': id,
        'created': createdAt.toIso8601String(),
        'items': [for (final it in items) it.toJson()],
      };

  factory AiWrittenBatch.fromJson(Map<String, dynamic> j) => AiWrittenBatch(
        id: j['id'] as String,
        createdAt: DateTime.parse(j['created'] as String),
        items: [
          for (final it in (j['items'] as List? ?? []))
            AiWrittenItem.fromJson((it as Map).cast<String, dynamic>()),
        ],
      );
}

/// AIが生成した学習ガイド(Markdown形式の要点まとめ・FAQ)1回分。
enum StudyGuideScope { page, document }

class StudyGuide {
  StudyGuide({
    required this.id,
    required this.content,
    required this.createdAt,
    this.scope = StudyGuideScope.document,
    this.pageIndex,
  });

  final String id;
  final String content;
  final DateTime createdAt;
  final StudyGuideScope scope;

  /// [scope]がpageの場合の0始まりページ番号。
  final int? pageIndex;

  String get scopeLabel => scope == StudyGuideScope.document
      ? '全ページ'
      : '${(pageIndex ?? 0) + 1}ページ目';

  Map<String, dynamic> toJson() => {
        'id': id,
        'content': content,
        'created': createdAt.toIso8601String(),
        'scope': scope.name,
        if (pageIndex != null) 'pageIndex': pageIndex,
      };

  factory StudyGuide.fromJson(Map<String, dynamic> j) => StudyGuide(
        id: j['id'] as String,
        content: j['content'] as String? ?? '',
        createdAt:
            DateTime.tryParse(j['created'] as String? ?? '') ?? DateTime.now(),
        scope: j['scope'] == StudyGuideScope.page.name
            ? StudyGuideScope.page
            : StudyGuideScope.document,
        pageIndex: j['pageIndex'] as int?,
      );
}

/// ドキュメントについてのAIチャットの1メッセージ。
/// 画像は持たない(送信のたびに現在のページ画像を付け直すため永続化しない)。
class ChatMessage {
  ChatMessage(
      {required this.role, required this.text, required this.createdAt});

  /// 'user' または 'model'
  final String role;
  final String text;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {
        'role': role,
        'text': text,
        'created': createdAt.toIso8601String(),
      };

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        role: j['role'] as String? ?? 'user',
        text: j['text'] as String? ?? '',
        createdAt:
            DateTime.tryParse(j['created'] as String? ?? '') ?? DateTime.now(),
      );
}

/// Live Textなどで調べた語句を保存する単語帳項目。
class VocabularyEntry {
  VocabularyEntry({
    required this.id,
    required this.word,
    required this.createdAt,
    this.meaning = '',
    this.reading = '',
    this.example = '',
    this.pageId,
    this.sourceRect,
  });

  final String id;
  String word;
  String meaning;
  String reading;
  String example;
  final String? pageId;
  Rect? sourceRect;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {
        'id': id,
        'word': word,
        'meaning': meaning,
        'reading': reading,
        'example': example,
        'pageId': pageId,
        if (sourceRect != null)
          'sourceRect': [
            _r2(sourceRect!.left),
            _r2(sourceRect!.top),
            _r2(sourceRect!.width),
            _r2(sourceRect!.height),
          ],
        'created': createdAt.toIso8601String(),
      };

  factory VocabularyEntry.fromJson(Map<String, dynamic> j) {
    final rawRect = (j['sourceRect'] as List?)?.cast<num>();
    return VocabularyEntry(
      id: j['id'] as String,
      word: j['word'] as String? ?? '',
      meaning: j['meaning'] as String? ?? '',
      reading: j['reading'] as String? ?? '',
      example: j['example'] as String? ?? '',
      pageId: j['pageId'] as String?,
      sourceRect: rawRect != null && rawRect.length >= 4
          ? Rect.fromLTWH(
              rawRect[0].toDouble(),
              rawRect[1].toDouble(),
              rawRect[2].toDouble(),
              rawRect[3].toDouble(),
            )
          : null,
      createdAt:
          DateTime.tryParse(j['created'] as String? ?? '') ?? DateTime.now(),
    );
  }
}

/// ページのめくり方(自由ノートの「ページめくりの方法」)。
enum PageTurnMode {
  horizontal('水平'),
  vertical('垂直'),
  twoPage('2ページ');

  const PageTurnMode(this.label);

  final String label;

  static PageTurnMode? fromName(Object? name) {
    for (final mode in values) {
      if (mode.name == name) return mode;
    }
    return null;
  }
}

class StudyDocument {
  StudyDocument({
    required this.id,
    required this.title,
    required this.subject,
    required this.createdAt,
    required this.updatedAt,
    this.group = '',
    this.syncEnabled = true,
    this.pageTurn,
    this.trashedAt,
    this.favorite = false,
    this.rightToLeft = false,
    List<StudyPage>? pages,
    List<ReviewRecord>? reviews,
    List<AiQuizBatch>? aiQuizBatches,
    List<AiWrittenBatch>? aiWrittenBatches,
    List<StudyGuide>? studyGuides,
    List<ChatMessage>? chatHistory,
    List<VocabularyEntry>? vocabulary,
    List<OutlineEntry>? outline,
    List<TocEntry>? toc,
    this.tocMeta,
  })  : pages = pages ?? [],
        outline = outline ?? [],
        toc = toc ?? [],
        reviews = reviews ?? [],
        aiQuizBatches = aiQuizBatches ?? [],
        aiWrittenBatches = aiWrittenBatches ?? [],
        studyGuides = studyGuides ?? [],
        chatHistory = chatHistory ?? [],
        vocabulary = vocabulary ?? [];

  final String id;
  String title;
  String subject;
  String group;

  /// クラウド同期のON/OFF。falseの場合、この端末にのみ保存され
  /// Firestore/Storageには一切送らない(プライバシー用途)。
  bool syncEnabled;

  /// このノートのページのめくり方。nullならデフォルト設定に従う。
  PageTurnMode? pageTurn;

  /// ゴミ箱に入れた時刻(nullならゴミ箱ではない)。30日たつと完全に消す。
  DateTime? trashedAt;

  bool get trashed => trashedAt != null;

  /// お気に入り(ライブラリの「お気に入り」に出す)。ノートの情報と一緒に同期する。
  bool favorite;

  /// 右とじ(右から左へめくる)。国語の教科書など縦書きの本。見開きでは若いページが右に来る。
  bool rightToLeft;
  final DateTime createdAt;
  DateTime updatedAt;
  final List<StudyPage> pages;
  final List<ReviewRecord> reviews;
  final List<AiQuizBatch> aiQuizBatches;
  final List<AiWrittenBatch> aiWrittenBatches;
  final List<StudyGuide> studyGuides;
  final List<ChatMessage> chatHistory;
  final List<VocabularyEntry> vocabulary;

  /// アウトライン(目次)。ページへのしおりを並べたもの。
  final List<OutlineEntry> outline;

  /// 自動の目次(章の一覧)。AI・規則・PDFのしおり・本人が直したものが混ざる。
  final List<TocEntry> toc;

  /// 目次の作り方の記録: `{basedOn: {pageId: 文字の指紋}, at: 時刻}`。
  /// 指紋が載っているページは、目次に取り込み済み(増えたページだけを足すため)。
  Map<String, dynamic>? tocMeta;

  /// 目次に取り込み済みのページと、そのときの文字の指紋。
  Map<String, String> get tocBasedOn {
    final raw = tocMeta?['basedOn'];
    return raw is Map ? {for (final e in raw.entries) '${e.key}': '${e.value}'} : {};
  }

  int get stickerCount => pages.fold(0, (sum, p) => sum + p.stickers.length);

  int get weakCount => pages.fold(
      0, (sum, p) => sum + p.stickers.where((s) => s.lastWrong).length);

  int get unresolvedQuestionCount => pages.fold(
      0, (sum, p) => sum + p.questionMarkers.where((q) => !q.resolved).length);

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'subject': subject,
        'group': group,
        'sync': syncEnabled,
        if (pageTurn != null) 'pageTurn': pageTurn!.name,
        if (trashedAt != null) 'trashed': trashedAt!.toIso8601String(),
        if (favorite) 'favorite': true,
        if (rightToLeft) 'rtl': true,
        'created': createdAt.toIso8601String(),
        'updated': updatedAt.toIso8601String(),
        'pages': [for (final p in pages) p.toJson()],
        'reviews': [for (final r in reviews) r.toJson()],
        'aiQuizzes': [for (final b in aiQuizBatches) b.toJson()],
        'aiWritten': [for (final b in aiWrittenBatches) b.toJson()],
        'studyGuides': [for (final g in studyGuides) g.toJson()],
        'chat': [for (final m in chatHistory) m.toJson()],
        'vocabulary': [for (final v in vocabulary) v.toJson()],
        if (outline.isNotEmpty)
          'outline': [for (final o in outline) o.toJson()],
        if (toc.isNotEmpty) 'toc': [for (final t in toc) t.toJson()],
        if (tocMeta != null) 'tocMeta': tocMeta,
      };

  factory StudyDocument.fromJson(Map<String, dynamic> j) => StudyDocument(
        id: j['id'] as String,
        title: j['title'] as String,
        subject: j['subject'] as String? ?? '',
        group: j['group'] as String? ?? '',
        syncEnabled: j['sync'] as bool? ?? true,
        pageTurn: PageTurnMode.fromName(j['pageTurn']),
        trashedAt: j['trashed'] is String
            ? DateTime.tryParse(j['trashed'] as String)
            : null,
        favorite: j['favorite'] == true,
        rightToLeft: j['rtl'] == true,
        createdAt: DateTime.parse(j['created'] as String),
        updatedAt: DateTime.parse(j['updated'] as String),
        pages: [
          for (final p in (j['pages'] as List? ?? []))
            StudyPage.fromJson((p as Map).cast<String, dynamic>()),
        ],
        reviews: [
          for (final r in (j['reviews'] as List? ?? []))
            ReviewRecord.fromJson((r as Map).cast<String, dynamic>()),
        ],
        aiQuizBatches: [
          for (final b in (j['aiQuizzes'] as List? ?? []))
            AiQuizBatch.fromJson((b as Map).cast<String, dynamic>()),
        ],
        aiWrittenBatches: [
          for (final b in (j['aiWritten'] as List? ?? []))
            AiWrittenBatch.fromJson((b as Map).cast<String, dynamic>()),
        ],
        studyGuides: [
          for (final g in (j['studyGuides'] as List? ?? []))
            StudyGuide.fromJson((g as Map).cast<String, dynamic>()),
        ],
        chatHistory: [
          for (final m in (j['chat'] as List? ?? []))
            ChatMessage.fromJson((m as Map).cast<String, dynamic>()),
        ],
        vocabulary: [
          for (final v in (j['vocabulary'] as List? ?? []))
            VocabularyEntry.fromJson((v as Map).cast<String, dynamic>()),
        ],
        outline: [
          for (final o in (j['outline'] as List? ?? []))
            if (o is Map) OutlineEntry.fromJson(o.cast<String, dynamic>()),
        ],
        toc: [
          for (final t in (j['toc'] as List? ?? []))
            if (t is Map) TocEntry.fromJson(t.cast<String, dynamic>()),
        ],
        tocMeta: j['tocMeta'] is Map
            ? (j['tocMeta'] as Map).cast<String, dynamic>()
            : null,
      );
}

/// 自動の目次の1項目(章・節)。
class TocEntry {
  TocEntry({
    required this.id,
    required this.title,
    required this.pageId,
    this.level = 1,
    this.summary = '',
    this.source = TocEntry.sourceAi,
  });

  static const sourceAi = 'ai';
  static const sourceRule = 'rule';
  static const sourcePdf = 'pdf';
  static const sourceUser = 'user';

  final String id;
  String title;

  /// 1=章、2=節(字下げして出す)。
  int level;
  String pageId;
  String summary;

  /// ai / rule / pdf / user。user(本人が直した・足した)は、作り直しでも上書きしない。
  String source;

  bool get isUser => source == sourceUser;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'lv': level,
        'page': pageId,
        if (summary.isNotEmpty) 'sum': summary,
        'src': source,
      };

  factory TocEntry.fromJson(Map<String, dynamic> j) => TocEntry(
        id: j['id'] as String? ?? '',
        title: j['title'] as String? ?? '',
        level: ((j['lv'] as num?)?.toInt() ?? 1).clamp(1, 2),
        pageId: j['page'] as String? ?? '',
        summary: j['sum'] as String? ?? '',
        source: j['src'] as String? ?? sourceAi,
      );
}

/// アウトライン(目次)の1項目。ページを見出し付きで登録する。
class OutlineEntry {
  OutlineEntry({required this.id, required this.pageId, required this.title});

  final String id;
  final String pageId;
  String title;

  Map<String, dynamic> toJson() => {'id': id, 'page': pageId, 'title': title};

  factory OutlineEntry.fromJson(Map<String, dynamic> j) => OutlineEntry(
        id: j['id'] as String? ?? '',
        pageId: j['page'] as String? ?? '',
        title: j['title'] as String? ?? '',
      );
}
