enum NotebookPageStyle {
  blank,
  horizontalLines,
  verticalLines,
  grid,
  dotGrid,
}

class NotebookPageTemplate {
  const NotebookPageTemplate({
    required this.style,
    this.spacingMm = 8,
  });

  final NotebookPageStyle style;

  /// 線または点の間隔。A4相当の実寸イメージで4〜20mm。
  final double spacingMm;

  bool get usesSpacing => style != NotebookPageStyle.blank;
}

NotebookPageStyle? notebookPageStyleFromName(String? name) {
  if (name == null) return null;
  for (final style in NotebookPageStyle.values) {
    if (style.name == name) return style;
  }
  return null;
}

extension NotebookPageStyleLabel on NotebookPageStyle {
  String get label => switch (this) {
        NotebookPageStyle.blank => '白紙',
        NotebookPageStyle.horizontalLines => '横罫',
        NotebookPageStyle.verticalLines => '縦罫',
        NotebookPageStyle.grid => '方眼（メッシュ）',
        NotebookPageStyle.dotGrid => 'ドット方眼',
      };
}

/// 新しいページの紙の色。
enum NotebookPaper {
  white('白', 0xFFFFFFFF, 0xFFD6DFEA, 0xFFB8C5D5),
  yellow('黄', 0xFFFBF4D2, 0xFFE3D9A8, 0xFFCFC48C),
  dark('黒', 0xFF1C1C1E, 0xFF3A3A3F, 0xFF55555B);

  const NotebookPaper(this.label, this.background, this.line, this.dot);

  final String label;
  final int background;
  final int line;
  final int dot;
}

/// 用紙の大きさ(縦向きの実寸mm)。
enum NotebookPaperSize {
  same('今のページと同じ', 0, 0),
  a4('A4', 210, 297),
  a5('A5', 148, 210),
  b5('B5', 176, 250),
  letter('レター', 215.9, 279.4);

  const NotebookPaperSize(this.label, this.widthMm, this.heightMm);

  final String label;
  final double widthMm;
  final double heightMm;

  /// 横幅を1600にそろえたときの(幅, 高さ)。[landscape]なら縦横を入れ替える。
  /// [same]のときはnull(呼ぶ側が今のページの大きさを使う)。
  (double, double)? pixels({bool landscape = false}) {
    if (this == same) return null;
    const base = 1600.0;
    final w = widthMm >= 210 ? base : base * widthMm / 210;
    final scale = w / widthMm;
    final size = (w, heightMm * scale);
    return landscape ? (size.$2, size.$1) : size;
  }
}

/// ページを足す場所。
enum AddPagePosition {
  before('前'),
  after('後'),
  last('最後');

  const AddPagePosition(this.label);

  final String label;
}

/// 「ページを追加」で選んだ置き方(次回も同じ設定で開く)。
class AddPageOptions {
  AddPageOptions({
    this.position = AddPagePosition.after,
    this.paper = NotebookPaper.white,
    this.size = NotebookPaperSize.same,
    this.landscape = false,
  });

  static AddPageOptions last = AddPageOptions();

  AddPagePosition position;
  NotebookPaper paper;
  NotebookPaperSize size;
  bool landscape;
}
