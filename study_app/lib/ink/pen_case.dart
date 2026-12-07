import 'ink_geometry.dart';
import 'pen_style.dart';

/// ペンケースに入れられる道具の種類(自由ノートのペンタイプに相当)。
enum PenType {
  flow('フローペン'),
  art('アートペン'),
  pen('ペン'),
  ball('ボールペン'),
  line('ラインペン'),
  pencil('鉛筆'),
  highlighter('蛍光ペン'),
  eraser('消しゴム'),
  lasso('なげなわツール'),
  laser('レーザーペン');

  const PenType(this.label);

  final String label;

  /// 線を書いて保存するペンか。
  bool get isInk => this != eraser && this != lasso && this != laser;

  /// 筆圧で太さが変わるペンか(感度の設定を出す)。
  bool get hasSensitivity =>
      this == flow || this == art || this == pen || this == pencil;

  /// 書き始め・終わりの細り(先端の設定を出す)。
  bool get hasTip =>
      this == flow || this == art || this == pen || this == pencil;

  /// 安定性(手ぶれ補正)の設定を出す。
  bool get hasStability => isInk;

  /// 線の種類(実線・点線・破線)の設定を出す(自由ノートと同じくボールペン系のみ)。
  bool get hasPattern => this == ball || this == line;

  bool get hasColor => isInk || this == laser;

  /// 追加メニューなどで選べる種類。フローペンは使わない(普通のペンに統一)。
  static List<PenType> get selectable => [
        for (final type in values)
          if (type != flow) type
      ];

  /// ペンの枠の種類として選べるもの(蛍光ペン・消しゴム等は、バーから外したので出さない)。
  static List<PenType> get selectableForPen => [art, pen, ball, line, pencil];

  bool get hasSize => this != lasso;

  PenKind get inkKind => switch (this) {
        flow || pen => PenKind.fountain,
        art => PenKind.brush,
        pencil => PenKind.pencil,
        highlighter => PenKind.highlighter,
        _ => PenKind.ball,
      };

  static PenType fromName(Object? name) =>
      values.firstWhere((t) => t.name == name, orElse: () => ball);
}

/// ペンケースの1本。種類ごとに色・太さ・書き味を個別に持つ。
class PenSlot {
  const PenSlot({
    required this.id,
    required this.type,
    required this.color,
    required this.size,
    required this.stability,
    required this.tip,
    required this.sensitivity,
    required this.opacity,
    this.pattern = InkPattern.solid,
    this.holdToShape = true,
    this.straightLine = false,
  });

  /// [type]の標準設定で作る。
  factory PenSlot.defaults(PenType type, {required String id, int? color}) {
    final (size, stability, tip, sensitivity, opacity, defaultColor) =
        switch (type) {
      PenType.flow => (1.6, 3, 0.6, 0.4, 1.0, 0xFF202124),
      PenType.art => (2.2, 3, 0.4, 0.8, 1.0, 0xFF202124),
      PenType.pen => (1.4, 3, 0.2, 0.25, 1.0, 0xFF202124),
      PenType.ball => (1.4, 3, 0.0, 0.0, 1.0, 0xFF202124),
      PenType.line => (1.2, 4, 0.0, 0.0, 1.0, 0xFF202124),
      PenType.pencil => (1.6, 2, 0.2, 0.5, 0.72, 0xFF5F6368),
      PenType.highlighter => (8.0, 5, 0.0, 0.0, 0.4, 0xFFFFEB3B),
      PenType.eraser => (7.0, 0, 0.0, 0.0, 1.0, 0xFFFFFFFF),
      PenType.lasso => (1.0, 0, 0.0, 0.0, 1.0, 0xFF1A73E8),
      PenType.laser => (3.0, 0, 0.0, 0.0, 1.0, 0xFFFF3B30),
    };
    return PenSlot(
      id: id,
      type: type,
      color: color ?? defaultColor,
      size: size,
      stability: stability,
      tip: tip,
      sensitivity: sensitivity,
      opacity: opacity,
    );
  }

  final String id;
  final PenType type;
  final int color;

  /// 太さ(0.2〜20)。ペンは線幅、消しゴムは半径の目安。
  final double size;

  /// 安定性(手ぶれ補正)0〜10。
  final int stability;

  /// 先端(書き始め・終わりの細り)0〜1。
  final double tip;

  /// 感度(筆圧で太くなる度合い)0〜1。
  final double sensitivity;

  /// 濃度(不透明度)0.1〜1。
  final double opacity;
  final InkPattern pattern;

  /// 描いて止めると図形に直す(ペンごと。Goodnotesの「描いて止める」)。
  final bool holdToShape;

  /// 蛍光ペンの「直線で引く」(Goodnotesの Draw in Straight Line)。
  final bool straightLine;

  static const minSize = 0.2;
  static const maxSize = 20.0;

  /// ページ画像の幅に対する線幅(画像座標)。
  double widthOn(double imageWidth) => imageWidth * size / 500;

  /// 描画エンジンへ渡す書き味。
  PenStyle get penStyle => PenStyle(
        kind: type.inkKind,
        sensitivity: type.hasSensitivity ? sensitivity : 0,
        sharpness: type.hasTip ? tip : 0,
        stabilization: stability / 10,
        pattern: type.hasPattern ? pattern : InkPattern.solid,
        opacity: opacity,
        holdToShape: holdToShape,
        straightLine: type == PenType.highlighter && straightLine,
      );

  PenSlot copyWith({
    PenType? type,
    int? color,
    double? size,
    int? stability,
    double? tip,
    double? sensitivity,
    double? opacity,
    InkPattern? pattern,
    bool? holdToShape,
    bool? straightLine,
  }) =>
      PenSlot(
        id: id,
        type: type ?? this.type,
        color: color ?? this.color,
        size: size ?? this.size,
        stability: stability ?? this.stability,
        tip: tip ?? this.tip,
        sensitivity: sensitivity ?? this.sensitivity,
        opacity: opacity ?? this.opacity,
        pattern: pattern ?? this.pattern,
        holdToShape: holdToShape ?? this.holdToShape,
        straightLine: straightLine ?? this.straightLine,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type.name,
        'color': color,
        'size': size,
        'stability': stability,
        'tip': tip,
        'sensitivity': sensitivity,
        'opacity': opacity,
        'pattern': pattern.name,
        'holdToShape': holdToShape,
        'straightLine': straightLine,
      };

  factory PenSlot.fromJson(Map<dynamic, dynamic> j) {
    final saved = PenType.fromName(j['type']);
    // 以前のフローペンは、色と太さだけ引き継いで普通のペンにする。
    if (saved == PenType.flow) {
      final pen = PenSlot.defaults(PenType.pen,
          id: j['id'] as String? ?? 'pen', color: j['color'] as int?);
      return pen.copyWith(
        size: ((j['size'] as num?)?.toDouble() ?? pen.size)
            .clamp(minSize, maxSize)
            .toDouble(),
      );
    }
    final type = saved;
    final d = PenSlot.defaults(type, id: j['id'] as String? ?? type.name);
    double unit(String key, double def) =>
        ((j[key] as num?)?.toDouble() ?? def).clamp(0.0, 1.0).toDouble();
    return PenSlot(
      id: d.id,
      type: type,
      color: j['color'] as int? ?? d.color,
      size: ((j['size'] as num?)?.toDouble() ?? d.size)
          .clamp(minSize, maxSize)
          .toDouble(),
      stability:
          ((j['stability'] as num?)?.round() ?? d.stability).clamp(0, 10),
      tip: unit('tip', d.tip),
      sensitivity: unit('sensitivity', d.sensitivity),
      opacity: ((j['opacity'] as num?)?.toDouble() ?? d.opacity)
          .clamp(0.1, 1.0)
          .toDouble(),
      pattern: inkPatternFromName(j['pattern']),
      holdToShape: j['holdToShape'] as bool? ?? true,
      straightLine: j['straightLine'] as bool? ?? false,
    );
  }
}

/// 初めて使うときのペンケース。
List<PenSlot> defaultPenCase() => [
      PenSlot.defaults(PenType.pen, id: 'pen'),
      PenSlot.defaults(PenType.ball, id: 'ball-red', color: 0xFFD93025),
      PenSlot.defaults(PenType.art, id: 'art-red', color: 0xFFD93025),
      PenSlot.defaults(PenType.ball, id: 'ball-blue', color: 0xFF1A73E8),
      PenSlot.defaults(PenType.highlighter, id: 'highlighter'),
      PenSlot.defaults(PenType.pencil, id: 'pencil'),
      PenSlot.defaults(PenType.eraser, id: 'eraser'),
      PenSlot.defaults(PenType.lasso, id: 'lasso'),
      PenSlot.defaults(PenType.laser, id: 'laser'),
    ];

/// ペン設定の色パレット(自由ノートの標準色に合わせた並び)。
const penCasePalette = [
  0xFF000000,
  0xFFE53935,
  0xFF2F7CF6,
  0xFFFFFFFF,
  0xFFA8CDF2,
  0xFFF4B8CF,
  0xFF8FB89A,
  0xFFC9C0F5,
  0xFFFFEB3B,
  0xFF5F6368,
];
