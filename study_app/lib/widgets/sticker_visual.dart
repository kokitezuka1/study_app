import 'package:flutter/material.dart';

import '../models/models.dart';
import 'page_painter.dart';

/// 付箋の見た目。
enum StickerLook {
  /// 中身を隠す(不透明)。
  hidden,

  /// めくって中身を見せる(蛍光ペンのような半透明)。
  revealed,

  /// 回答済み・対象外など、薄く見せる。
  faint,
}

/// 暗記マーカーでなぞった付箋の形と、その上のヒントを描く。
///
/// 付箋の[Sticker.rect]と同じ位置・大きさに置き、[scale]は画像1単位あたりの
/// 論理ピクセル。四角形の付箋では形は描かず、ヒントだけを描く。
class StickerMaskPainter extends CustomPainter {
  StickerMaskPainter({
    required this.sticker,
    required this.scale,
    required this.look,
    required this.imageSize,
    this.glowColor,
    this.paintMask = true,
  });

  final Sticker sticker;
  final double scale;
  final StickerLook look;
  final Size imageSize;

  /// 選択中・出題中の付箋を目立たせる縁取りの色。
  final Color? glowColor;

  /// falseなら形は描かずヒントだけ描く(四角形の付箋の上に重ねる場合)。
  final bool paintMask;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(scale);
    final points = sticker.maskPoints;
    final width = sticker.maskWidth;
    if (paintMask && points != null && width != null && points.isNotEmpty) {
      final path = Path()..moveTo(points.first.dx, points.first.dy);
      for (final p in points.skip(1)) {
        path.lineTo(p.dx, p.dy);
      }
      if (points.length == 1) path.lineTo(points.first.dx, points.first.dy);
      Paint line(Color color, double w) => Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = w;
      final glow = glowColor;
      if (glow != null) {
        canvas.drawPath(path, line(glow, width + 6 / scale));
      }
      final base = Color(sticker.color);
      final color = switch (look) {
        StickerLook.hidden => base,
        StickerLook.revealed => base.withValues(alpha: 0.38),
        StickerLook.faint => base.withValues(alpha: 0.16),
      };
      final paint = line(color, width);
      // 半透明の蛍光ペンは文字に重ねて乗算すると、元の文字がくっきり見える。
      if (look != StickerLook.hidden) paint.blendMode = BlendMode.multiply;
      canvas.drawPath(path, paint);
    }
    if (sticker.hints.isNotEmpty) {
      PagePainter.paintStrokesInImageSpace(
        canvas,
        sticker.hints,
        imageSize: imageSize,
      );
    }
    canvas.restore();
  }

  // ヒントの追加や付箋の移動は同じインスタンスのまま起こるため、常に描き直す。
  @override
  bool shouldRepaint(StickerMaskPainter old) => true;
}
