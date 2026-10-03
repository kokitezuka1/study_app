import 'package:flutter/widgets.dart';

import '../models/models.dart';

double freeboardMargin(StudyPage page) =>
    page.imageWidth * page.freeboardExpansion.clamp(0.0, 1.0).toDouble();

EdgeInsets freeboardInsets(StudyPage page) =>
    EdgeInsets.all(freeboardMargin(page));

/// ページ左上を(0, 0)としたまま表す、ページ外を含む編集可能範囲。
Rect freeboardBounds(StudyPage page) {
  final margin = freeboardMargin(page);
  return Rect.fromLTRB(
    -margin,
    -margin,
    page.imageWidth + margin,
    page.imageHeight + margin,
  );
}
