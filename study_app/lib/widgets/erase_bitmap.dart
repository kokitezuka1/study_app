import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../models/models.dart';
import 'page_painter.dart';

/// 消しゴムでなぞっている間だけ使う、線の層の画像。
///
/// 文字の多いページで、線を消すたびに全部の線を描き直すと遅れるので、
/// なぞり始めに全部の線を1枚の画像にしておき、消えた部分だけを直す
/// (その範囲を透明にして、そこに掛かる線だけを描き足す)。
/// 見た目は、全部の線を描き直したときと同じになる。
class EraseBitmap {
  EraseBitmap._(this.image, this.size, this.ratio, this.region);

  /// 線の層(透明な背景)。大きさは [region] の [ratio] 倍。
  final ui.Image image;

  /// 描画先の論理サイズ(ウィジェットの大きさ)。
  final Size size;

  /// 画像が受け持つ範囲(ウィジェットの座標)。ページ全体([size])か、見えている範囲だけ。
  /// 大きく拡大・表示したページでも、画像の大きさが画面の大きさで済む。
  final Rect region;

  /// 論理1あたりの画像のピクセル数。
  final double ratio;

  /// 画像の最大の辺(ピクセル)。これを超えないよう、倍率を下げる。
  static const maxSide = 4096.0;

  /// [wanted] 倍で作るとき、実際に使う倍率。
  static double ratioFor(Size size, double wanted) =>
      math.min(wanted, maxSide / math.max(size.width, size.height));

  /// 全部の線から作る。
  static EraseBitmap build({
    required List<Stroke> strokes,
    required Size size,
    required Size imageSize,
    required EdgeInsets insets,
    required double ratio,
    bool night = false,
    bool multiplyHighlights = true,
    Rect? region,
  }) {
    final area = region ?? Offset.zero & size;
    final image = _render(
      strokes: strokes,
      region: area,
      size: size,
      imageSize: imageSize,
      insets: insets,
      ratio: ratio,
      night: night,
      multiplyHighlights: multiplyHighlights,
    );
    return EraseBitmap._(image, size, ratio, area);
  }

  /// [damage](画像座標)の範囲だけを、いまの線([strokes])で描き直した画像を返す。
  /// 古い画像は破棄する。[boundsOf] は線の外接する四角(画像座標)。
  EraseBitmap patched({
    required List<Stroke> strokes,
    required Rect damage,
    required Rect Function(Stroke) boundsOf,
    required Size imageSize,
    required EdgeInsets insets,
    bool night = false,
    bool multiplyHighlights = true,
  }) {
    final pixels = Size((region.width * ratio).ceilToDouble(),
        (region.height * ratio).ceilToDouble());
    final unit = size.width / (imageSize.width + insets.horizontal);
    // 画像座標 → 画像のピクセル。縁の薄い部分が残らないよう、少し広げて整数に丸める。
    final px = Rect.fromLTRB(
      ((damage.left + insets.left) * unit - region.left) * ratio,
      ((damage.top + insets.top) * unit - region.top) * ratio,
      ((damage.right + insets.left) * unit - region.left) * ratio,
      ((damage.bottom + insets.top) * unit - region.top) * ratio,
    ).inflate(3);
    final clip = Rect.fromLTRB(
      px.left.floorToDouble(),
      px.top.floorToDouble(),
      px.right.ceilToDouble(),
      px.bottom.ceilToDouble(),
    ).intersect(Offset.zero & pixels);
    if (clip.isEmpty) return this;
    // 描き直す範囲に掛かる線だけ(図形は点の外へ広がることがあるので、いつも含める)。
    final area = Rect.fromLTRB(
      (clip.left / ratio + region.left) / unit - insets.left,
      (clip.top / ratio + region.top) / unit - insets.top,
      (clip.right / ratio + region.left) / unit - insets.left,
      (clip.bottom / ratio + region.top) / unit - insets.top,
    );
    final touching = [
      for (final s in strokes)
        if (s.shape != null || boundsOf(s).inflate(s.width).overlaps(area)) s,
    ];
    final next = _render(
      strokes: touching,
      region: region,
      size: size,
      imageSize: imageSize,
      insets: insets,
      ratio: ratio,
      night: night,
      multiplyHighlights: multiplyHighlights,
      base: image,
      clearPixels: clip,
    );
    image.dispose();
    return EraseBitmap._(next, size, ratio, region);
  }

  void dispose() => image.dispose();

  static ui.Image _render({
    required List<Stroke> strokes,
    required Rect region,
    required Size size,
    required Size imageSize,
    required EdgeInsets insets,
    required double ratio,
    required bool night,
    required bool multiplyHighlights,
    ui.Image? base,
    Rect? clearPixels,
  }) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    if (base != null) canvas.drawImage(base, Offset.zero, Paint());
    if (clearPixels != null) {
      canvas.save();
      canvas.clipRect(clearPixels);
      canvas.drawRect(clearPixels, Paint()..blendMode = BlendMode.clear);
    }
    canvas.scale(ratio);
    canvas.translate(-region.left, -region.top);
    PagePainter(
      strokes: strokes,
      drawImage: false,
      imageSize: imageSize,
      workspaceInsets: insets,
      night: night,
      multiplyHighlights: multiplyHighlights,
    ).paint(canvas, size);
    if (clearPixels != null) canvas.restore();
    final picture = recorder.endRecording();
    final image = picture.toImageSync(
        (region.width * ratio).ceil(), (region.height * ratio).ceil());
    picture.dispose();
    return image;
  }
}

/// 線の層を、[EraseBitmap] の画像で描く(画像が無いときは普通に線を描く)。
class EraseAwareStrokesPainter extends CustomPainter {
  EraseAwareStrokesPainter({
    required this.normal,
    required this.holder,
    super.repaint,
  });

  /// 普通の描き方(画像を使わないとき)。
  final PagePainter normal;
  final EraseBitmapHolder holder;

  @override
  void paint(Canvas canvas, Size size) {
    final bitmap = holder.bitmap;
    if (bitmap == null) {
      normal.paint(canvas, size);
      return;
    }
    canvas.drawImageRect(
      bitmap.image,
      Offset.zero &
          Size(bitmap.image.width.toDouble(), bitmap.image.height.toDouble()),
      bitmap.region,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  @override
  bool shouldRepaint(EraseAwareStrokesPainter old) =>
      normal.shouldRepaint(old.normal) || holder.bitmap != old.holder.bitmap;
}

/// いまの [EraseBitmap](なぞっていない間は null)。画像を差し替えても作り直さずに済むよう、
/// 描くほうは入れ物([EraseBitmapHolder])を通して見る。
class EraseBitmapHolder {
  EraseBitmap? bitmap;
}
