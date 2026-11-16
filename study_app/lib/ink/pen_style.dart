import 'ink_geometry.dart';

/// ペンの種類(GoodNotesのペンスタイルに相当)。
enum PenKind {
  /// 筆圧で太さが変わらない、均一な線。
  ball,

  /// 筆圧で太さが変わり、書き始め・終わりが細くなる。
  fountain,

  /// 筆圧による太さ変化が大きい。
  brush,

  /// 少し薄い、鉛筆の質感。
  pencil,

  /// 半透明の蛍光ペン。
  highlighter,
}

PenKind penKindFromName(Object? name, PenKind fallback) {
  for (final kind in PenKind.values) {
    if (kind.name == name) return kind;
  }
  return fallback;
}

/// 1本のストロークに保存する描画パラメータ。
///
/// 描いた時点のペン設定を固定して保存するため、後から設定を変えても
/// 既存の線の見た目は変わらない。
class InkStrokeStyle {
  const InkStrokeStyle({
    required this.sensitivity,
    required this.pressureGain,
    required this.sharpness,
    required this.pattern,
    required this.opacity,
    required this.spacing,
  });

  final double sensitivity;
  final double pressureGain;
  final double sharpness;
  final InkPattern pattern;
  final double opacity;

  /// 中心線の点間隔(画像座標)。輪郭の円弧の細かさに使う。
  final double spacing;

  InkOutlineStyle outline(double width) => InkOutlineStyle(
        width: width,
        sensitivity: sensitivity,
        pressureGain: pressureGain,
        sharpness: sharpness,
        pattern: pattern,
        spacing: spacing,
      );

  Map<String, dynamic> toJson() => {
        'sen': _r3(sensitivity),
        'gain': _r3(pressureGain),
        'shp': _r3(sharpness),
        if (pattern != InkPattern.solid) 'pat': pattern.name,
        'op': _r3(opacity),
        'sp': _r3(spacing),
      };

  factory InkStrokeStyle.fromJson(Map<String, dynamic> j) => InkStrokeStyle(
        sensitivity: (j['sen'] as num?)?.toDouble() ?? 0,
        pressureGain: (j['gain'] as num?)?.toDouble() ?? 1,
        sharpness: (j['shp'] as num?)?.toDouble() ?? 0,
        pattern: inkPatternFromName(j['pat']),
        opacity: (j['op'] as num?)?.toDouble() ?? 1,
        spacing: (j['sp'] as num?)?.toDouble() ?? 1,
      );
}

double _r3(double v) => (v * 1000).round() / 1000;

/// ツールごとに保存するペン設定。値はすべて0...1。
class PenStyle {
  const PenStyle({
    required this.kind,
    required this.sensitivity,
    required this.sharpness,
    required this.stabilization,
    this.pattern = InkPattern.solid,
    this.opacity = 1,
    this.holdToShape = true,
    this.straightLine = false,
  });

  factory PenStyle.defaults(PenKind kind) => switch (kind) {
        PenKind.ball => const PenStyle(
            kind: PenKind.ball,
            sensitivity: 0,
            sharpness: 0,
            stabilization: 0.1,
          ),
        PenKind.fountain => const PenStyle(
            kind: PenKind.fountain,
            sensitivity: 0.6,
            sharpness: 0.5,
            stabilization: 0.2,
          ),
        PenKind.brush => const PenStyle(
            kind: PenKind.brush,
            sensitivity: 0.9,
            sharpness: 0.4,
            stabilization: 0.15,
          ),
        PenKind.pencil => const PenStyle(
            kind: PenKind.pencil,
            sensitivity: 0.5,
            sharpness: 0.2,
            stabilization: 0.1,
            opacity: 0.72,
          ),
        PenKind.highlighter => const PenStyle(
            kind: PenKind.highlighter,
            sensitivity: 0,
            sharpness: 0,
            stabilization: 0.3,
            opacity: 0.4,
          ),
      };

  final PenKind kind;

  /// 筆圧感度。0なら太さ一定。
  final double sensitivity;

  /// ペン先の鋭さ。書き始め・書き終わりの細くなり方。
  final double sharpness;

  /// 手ぶれ補正の強さ。大きいほど線が滑らかになる。
  final double stabilization;
  final InkPattern pattern;

  /// 不透明度。
  final double opacity;

  /// 描き終わりで止めると、直線・円・四角に補正する。
  final bool holdToShape;

  /// 蛍光ペンの「直線で引く」。描き終えた線を、始点と終点を結ぶ直線にする。
  final bool straightLine;

  /// ブラシペンは太さの変化幅を大きくする。
  double get pressureGain => kind == PenKind.brush ? 1.5 : 1.0;

  /// [spacing]は中心線の点間隔(画像座標)。
  InkStrokeStyle strokeStyle(double spacing) => InkStrokeStyle(
        sensitivity: sensitivity,
        pressureGain: pressureGain,
        sharpness: sharpness,
        pattern: pattern,
        opacity: opacity,
        spacing: spacing,
      );

  PenStyle copyWith({
    PenKind? kind,
    double? sensitivity,
    double? sharpness,
    double? stabilization,
    InkPattern? pattern,
    double? opacity,
    bool? holdToShape,
    bool? straightLine,
  }) =>
      PenStyle(
        kind: kind ?? this.kind,
        sensitivity: sensitivity ?? this.sensitivity,
        sharpness: sharpness ?? this.sharpness,
        stabilization: stabilization ?? this.stabilization,
        pattern: pattern ?? this.pattern,
        opacity: opacity ?? this.opacity,
        holdToShape: holdToShape ?? this.holdToShape,
        straightLine: straightLine ?? this.straightLine,
      );

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        'sensitivity': sensitivity,
        'sharpness': sharpness,
        'stabilization': stabilization,
        'pattern': pattern.name,
        'opacity': opacity,
        'holdToShape': holdToShape,
        'straightLine': straightLine,
      };

  factory PenStyle.fromJson(Map<dynamic, dynamic> j, PenKind fallback) {
    final kind = penKindFromName(j['kind'], fallback);
    final d = PenStyle.defaults(kind);
    double value(String key, double def) =>
        ((j[key] as num?)?.toDouble() ?? def).clamp(0.0, 1.0).toDouble();
    return PenStyle(
      kind: kind,
      sensitivity: value('sensitivity', d.sensitivity),
      sharpness: value('sharpness', d.sharpness),
      stabilization: value('stabilization', d.stabilization),
      pattern: inkPatternFromName(j['pattern']),
      opacity: value('opacity', d.opacity),
      holdToShape: j['holdToShape'] as bool? ?? d.holdToShape,
      straightLine: j['straightLine'] as bool? ?? d.straightLine,
    );
  }
}
