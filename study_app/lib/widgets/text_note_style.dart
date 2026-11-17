import 'package:flutter/material.dart';

import '../models/models.dart';

/// テキストボックスの見た目(エディタ・PDF・サムネイル・クイズで共通)。
/// 表示と編集で行の高さ・位置がずれないよう、文字のスタイルと余白はここで決める。
extension TextNoteStyle on TextNote {
  /// 箱の中の余白(画像座標。文字の大きさに比例)。
  double get padding => fontSize * 0.15;

  /// 枠線の太さ・角の丸み(画像座標)。
  double get boxBorderWidth => fontSize * 0.06;
  double get boxRadius => fontSize * 0.2;

  TextAlign get textAlign => switch (align) {
        1 => TextAlign.center,
        2 => TextAlign.right,
        _ => TextAlign.left,
      };

  /// 文字のスタイル。[scale] は画像座標1あたりの表示の大きさ。
  TextStyle style(double scale) => TextStyle(
        fontSize: fontSize * scale,
        color: Color(color),
        height: 1.25,
        fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
        fontStyle: italic ? FontStyle.italic : FontStyle.normal,
        fontFamily: fontFamily.isEmpty ? null : fontFamily,
        decoration: TextDecoration.combine([
          if (underline) TextDecoration.underline,
          if (strike) TextDecoration.lineThrough,
        ]),
        decorationColor: Color(color),
      );

  /// 打っているときと表示しているときで、行の高さ・位置がずれないようにそろえる。
  StrutStyle strut(double scale) => StrutStyle(
        fontSize: fontSize * scale,
        height: 1.25,
        forceStrutHeight: true,
      );

  /// 背景色(boxStyle 1)。
  BoxDecoration? fillDecoration(double scale) => boxStyle == 1
      ? BoxDecoration(
          color: Color(boxColor),
          borderRadius: BorderRadius.circular(boxRadius * scale),
        )
      : null;

  /// 枠線(boxStyle 2)。余白を変えないよう、文字の上に重ねて描く用。
  BoxDecoration? borderDecoration(double scale) => boxStyle == 2
      ? BoxDecoration(
          borderRadius: BorderRadius.circular(boxRadius * scale),
          border:
              Border.all(color: Color(boxColor), width: boxBorderWidth * scale),
        )
      : null;
}
