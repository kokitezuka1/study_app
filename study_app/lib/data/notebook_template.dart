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
