import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../ink/ink_geometry.dart';
import '../models/models.dart';

/// プリント画像+手書きストロークを描画する。
/// キャンバスサイズ=画面上の表示サイズ、ストローク座標=画像ピクセル座標。
/// [lassoPoints]/[selected]/[selectionRect]は投げ縄選択の編集時のみ使う
/// (暗記モード・PDF書き出しでは渡さない)。
class PagePainter extends CustomPainter {
  PagePainter({
    this.image,
    this.imageSize,
    required this.strokes,
    this.drawImage = true,
    this.revision = 0,
    this.activeStroke,
    this.lassoPoints,
    this.selected,
    this.selectionRect,
    this.selectionTransform,
    this.selectionTransformBuilder,
    this.workspaceInsets = EdgeInsets.zero,
    this.boardColor,
    this.pageImageVisible = true,
    this.multiplyHighlights = true,
    this.seamlessBoard = false,
    this.night = false,
    super.repaint,
  })  : _strokeCount = strokes.length,
        assert(
          image != null || (!drawImage && imageSize != null),
          '画像を描画しない場合は論理画像サイズが必要です',
        );

  /// 作ったときの線の本数。画面は同じ線のリストをそのまま足していくので、
  /// [strokes] どうしの比較では「1本足した」が分からない。本数を控えて比べる。
  final int _strokeCount;

  /// 背景に描画するデコード済み画像。[drawImage]がfalseなら省略できる。
  final ui.Image? image;

  /// 座標系に使う元画像の論理サイズ。
  /// 縮小サムネイルや画像なしの手書きプレビューで使う。
  final Size? imageSize;
  final List<Stroke> strokes;
  final bool drawImage;

  /// [strokes]の要素が同じインスタンスのまま変更された場合にも再描画する世代番号。
  final int revision;
  final Stroke? activeStroke;

  /// 投げ縄ドラッグ中の軌跡(画像ピクセル座標)。
  final List<Offset>? lassoPoints;

  /// 投げ縄で選択中のストローク(ハイライト表示する)。
  final Set<Stroke>? selected;

  /// 選択範囲のバウンディングボックス(画像ピクセル座標)。
  final Rect? selectionRect;

  /// 選択ストロークのドラッグ中(移動・拡大縮小・回転)の変換。データは動かさず
  /// 描画だけ変え、指を離した時点でまとめて座標を確定する。
  final Matrix4? selectionTransform;

  /// [selectionTransform] を、描くたびに求める版(ドラッグ中は画面を作り直さず、
  /// [repaint] だけで描き直すため、変換は描く瞬間の値を使う)。あればこちらを優先する。
  final Matrix4? Function()? selectionTransformBuilder;

  /// 今描いている間だけの、選択中の線の変換。
  Matrix4? _transformNow;

  /// ページ画像の周囲に追加する編集領域(画像ピクセル単位)。
  /// ストローク座標の原点は従来どおりページ画像の左上に保つ。
  final EdgeInsets workspaceInsets;

  /// 拡張領域の背景色。nullの場合は背景を塗らない。
  final Color? boardColor;
  final bool pageImageVisible;

  /// 蛍光ペンを乗算で重ねて下の文字を透かす(ハイライトブレンド「自動」)。
  /// falseなら普通に重ねる(「通常」)。
  final bool multiplyHighlights;

  /// 無限フリーボード: ページの縁や影を描かず、ボード全体を1枚の紙として
  /// ドット方眼を敷く。
  final bool seamlessBoard;

  /// ダークモードのナイト表示: ページと書き込みの明るさを反転して描く(色相は保つ)。
  /// 画面全体にColorFilterを掛けると、描き直すたびに画面大の下書きが要って
  /// 書き込みが遅くなるので、色ごとに計算して描く。
  final bool night;

  Color _c(Color color) => night ? nightColor(color) : color;

  Paint get _imagePaint {
    final paint = Paint()..filterQuality = FilterQuality.medium;
    if (night) paint.colorFilter = const ColorFilter.matrix(nightColorMatrix);
    return paint;
  }

  // 反転した紙では、乗算の代わりにスクリーンで重ねると同じ見た目になる。
  BlendMode get _highlightBlend => !multiplyHighlights
      ? BlendMode.srcOver
      : night
          ? BlendMode.screen
          : BlendMode.multiply;

  /// 画像座標のストロークを、拡大縮小せずにそのまま描く(付箋のヒントなど)。
  /// 呼び出し側でcanvasを画像座標に合わせておく。
  static void paintStrokesInImageSpace(
    Canvas canvas,
    List<Stroke> strokes, {
    required Size imageSize,
  }) {
    final painter = PagePainter(
      strokes: strokes,
      drawImage: false,
      imageSize: imageSize,
    );
    for (final s in strokes) {
      if (s.isMarker) painter._drawStroke(canvas, s);
    }
    for (final s in strokes) {
      if (!s.isMarker) painter._drawStroke(canvas, s);
    }
  }

  double get _imageWidth => imageSize?.width ?? image!.width.toDouble();
  double get _imageHeight => imageSize?.height ?? image!.height.toDouble();

  @override
  void paint(Canvas canvas, Size size) {
    final hasWorkspace = workspaceInsets != EdgeInsets.zero;
    final workspaceWidth =
        _imageWidth + workspaceInsets.left + workspaceInsets.right;
    final scale = size.width / workspaceWidth;

    if (drawImage) {
      final renderedImage = image!;
      final background = boardColor;
      if (background != null) {
        canvas.drawRect(Offset.zero & size, Paint()..color = _c(background));
      }
      final src = Rect.fromLTWH(
        0,
        0,
        renderedImage.width.toDouble(),
        renderedImage.height.toDouble(),
      );
      final destination = hasWorkspace
          ? Rect.fromLTWH(
              workspaceInsets.left * scale,
              workspaceInsets.top * scale,
              _imageWidth * scale,
              _imageHeight * scale,
            )
          : Offset.zero & size;
      if (seamlessBoard) {
        canvas.drawRect(Offset.zero & size, Paint()..color = _c(Colors.white));
        if (pageImageVisible) {
          canvas.drawImageRect(renderedImage, src, destination, _imagePaint);
        }
        _paintDotGrid(canvas, size, scale);
      } else if (hasWorkspace) {
        final shadowPath = Path()
          ..addRRect(
              RRect.fromRectAndRadius(destination, const Radius.circular(2)));
        canvas.drawShadow(
          shadowPath,
          _c(Colors.black.withValues(alpha: 0.28)),
          10,
          false,
        );
      }
      if (seamlessBoard) {
        // 上で描いた。
      } else if (pageImageVisible) {
        canvas.drawImageRect(
          renderedImage,
          src,
          destination,
          _imagePaint,
        );
      } else {
        canvas.drawRect(destination, Paint()..color = _c(Colors.white));
      }
    }

    canvas.save();
    canvas.scale(scale);
    canvas.translate(workspaceInsets.left, workspaceInsets.top);
    final picked = selected;
    if (picked != null && picked.isNotEmpty && strokes.isNotEmpty) {
      // 選んでいる線がある間も、選んでいない線は記録した絵を使い回す。
      // 選んだ線だけを(ドラッグ中の変換つきで)その上に毎回描く。
      _transformNow = selectionTransformBuilder?.call() ?? selectionTransform;
      final rest = _unselectedPicture(picked);
      if (rest != null) canvas.drawPicture(rest);
      for (final s in strokes) {
        if (s.isMarker && picked.contains(s)) _drawStroke(canvas, s);
      }
      for (final s in strokes) {
        if (!s.isMarker && picked.contains(s)) _drawStroke(canvas, s);
      }
    } else {
      _transformNow = null;
      final cached = _committedPicture();
      if (cached != null) {
        canvas.drawPicture(cached);
      } else {
        // マーカーを先に、ペンを上に描く
        for (final s in strokes) {
          if (s.isMarker) _drawStroke(canvas, s);
        }
        for (final s in strokes) {
          if (!s.isMarker) _drawStroke(canvas, s);
        }
      }
    }
    final active = activeStroke;
    if (active != null) _drawActiveStroke(canvas, active);

    final lasso = lassoPoints;
    if (lasso != null && lasso.length > 1) _drawLasso(canvas, lasso);
    final selRect = selectionRect;
    if (selRect != null) _drawSelectionRect(canvas, selRect);
    canvas.restore();
  }

  /// 確定済みの線(選択中のものが無いとき)を、画像座標のまま1枚の絵に記録して使い回す。
  /// ページを拡大・移動したり、ほかの層が描き直されたりしても、線の経路を作り直さない。
  /// 線の数・中身・色などが変わったとき(世代番号か[_strokesSignature]が変わったとき)に作り直す。
  ui.Picture? _committedPicture() {
    if (strokes.isEmpty || (selected != null && selected!.isNotEmpty)) {
      return null;
    }
    final entry = _pictureCache[strokes];
    final scan = _scanStrokes(strokes, prefixCount: entry?.count ?? 0);
    final signature = scan.full;
    final key = (revision, night, multiplyHighlights, signature, _imageWidth);
    if (entry != null && entry.key == key) return entry.picture;
    // 末尾に1本足しただけなら、前の絵に新しい線だけを重ねる(ページ全体を描き直さない)。
    // 蛍光ペンはペンの下に描くので、足したのがペンのときだけ(重なる順が変わらない)。
    // 重ねた絵が深くなりすぎないよう、一定回数ごとに全体を記録し直す。
    if (entry != null &&
        entry.chain < _maxPictureChain &&
        entry.baseKey == (revision, night, multiplyHighlights, _imageWidth) &&
        strokes.length == entry.count + 1 &&
        scan.prefix == entry.fold &&
        !strokes.last.isMarker) {
      final recorder = ui.PictureRecorder();
      final c = Canvas(recorder);
      c.drawPicture(entry.picture);
      _plainPainter()._drawStroke(c, strokes.last);
      final picture = recorder.endRecording();
      entry.picture.dispose();
      pagePainterPictureAppends++;
      _pictureCache[strokes] = _CachedPicture(key, picture,
          baseKey: (revision, night, multiplyHighlights, _imageWidth),
          count: strokes.length,
          fold: scan.fold,
          chain: entry.chain + 1);
      return picture;
    }
    entry?.picture.dispose();
    final picture = _recordStrokes(strokes, null);
    _pictureCache[strokes] = _CachedPicture(key, picture,
        baseKey: (revision, night, multiplyHighlights, _imageWidth),
        count: strokes.length,
        fold: scan.fold);
    return picture;
  }

  /// 選んでいる線 [picked] を除いた線の絵(選んだ線を動かしている間も、残りは記録を使い回す)。
  /// 選んでいない線が1本もなければ null。
  ui.Picture? _unselectedPicture(Set<Stroke> picked) {
    if (!strokes.any((s) => !picked.contains(s))) return null;
    final signature = _strokesSignature(strokes, exclude: picked);
    final key = (revision, night, multiplyHighlights, signature, _imageWidth);
    final entry = _unselectedPictureCache[strokes];
    if (entry != null && entry.key == key) return entry.picture;
    entry?.picture.dispose();
    final picture = _recordStrokes(strokes, picked);
    _unselectedPictureCache[strokes] = _CachedPicture(key, picture);
    return picture;
  }

  /// 記録用の描き手。選択の変換もハイライトも入れない(選んでいない線だけを描く)。
  PagePainter _plainPainter() => PagePainter(
        strokes: const [],
        drawImage: false,
        imageSize: Size(_imageWidth, _imageHeight),
        night: night,
        multiplyHighlights: multiplyHighlights,
      );

  ui.Picture _recordStrokes(List<Stroke> list, Set<Stroke>? exclude) {
    final recorder = ui.PictureRecorder();
    final c = Canvas(recorder);
    final plain = _plainPainter();
    for (final s in list) {
      if (s.isMarker && !(exclude?.contains(s) ?? false)) {
        plain._drawStroke(c, s);
      }
    }
    for (final s in list) {
      if (!s.isMarker && !(exclude?.contains(s) ?? false)) {
        plain._drawStroke(c, s);
      }
    }
    return recorder.endRecording();
  }

  void _drawStroke(Canvas canvas, Stroke s) {
    if (s.points.isEmpty) return;
    final isSelected = selected?.contains(s) ?? false;
    final transform = _transformNow ?? selectionTransform;
    if (isSelected && transform != null) {
      canvas.save();
      canvas.transform(transform.storage);
      _drawStrokeBody(canvas, s, isSelected);
      canvas.restore();
    } else {
      _drawStrokeBody(canvas, s, isSelected);
    }
  }

  /// 描画中の線。インク描画のペンは確定後と同じ輪郭で描く。
  void _drawActiveStroke(Canvas canvas, Stroke stroke) {
    if (stroke.points.isEmpty) return;
    if (stroke.usesInkOutline) {
      _drawInk(canvas, stroke, finished: false);
      return;
    }
    if (stroke.shape != null && stroke.points.length >= 2) {
      // 描いて止めたあと、ペンの動きで大きさ・向きを調整している図形。
      _drawShape(
        canvas,
        stroke,
        stroke.isMarker
            ? Color(stroke.color).withValues(alpha: 0.40)
            : Color(stroke.color),
        stroke.width,
      );
      return;
    }
    final width = stroke.width;
    final color = stroke.isMarker
        ? Color(stroke.color).withValues(alpha: 0.40)
        : stroke.isPencil
            ? Color(stroke.color).withValues(alpha: 0.72)
            : Color(stroke.color);
    final paint = Paint()
      ..color = _c(color)
      ..style = PaintingStyle.stroke
      ..strokeCap = stroke.isMarker ? StrokeCap.square : StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = width;
    if (stroke.isMarker) paint.blendMode = _highlightBlend;
    if (stroke.points.length == 1) {
      canvas.drawCircle(
          stroke.points.first, width / 2, Paint()..color = _c(color));
    } else {
      canvas.drawPath(_smoothPath(stroke.points), paint);
    }
  }

  void _drawStrokeBody(Canvas canvas, Stroke s, bool isSelected) {
    // 鉛筆は黒鉛のように少し薄く(重ね書きで濃くなる)、
    // マーカーは従来どおり半透明。
    final color = s.isMarker
        ? Color(s.color).withValues(alpha: 0.40)
        : s.isPencil
            ? Color(s.color).withValues(alpha: 0.72)
            : Color(s.color);

    if (s.shape != null && s.points.length >= 2) {
      if (isSelected) {
        _drawShape(
          canvas,
          s,
          const Color(0xFF54A9F8).withValues(alpha: 0.45),
          s.width * 1.6 + _imageWidth * 0.004,
        );
      }
      _drawShape(canvas, s, color, s.width);
      return;
    }

    if (isSelected) {
      _drawHighlight(canvas, s);
    }

    if (s.usesInkOutline) {
      _drawInk(canvas, s, finished: true);
      return;
    }

    if (s.points.length == 1) {
      canvas.drawCircle(
          s.points.first, s.width / 2, Paint()..color = _c(color));
      return;
    }

    final paint = Paint()
      ..color = _c(color)
      ..style = PaintingStyle.stroke
      ..strokeCap = s.isMarker ? StrokeCap.square : StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = s.width;
    if (s.isMarker) {
      paint.blendMode = _highlightBlend;
    }
    canvas.drawPath(_smoothPathFor(s), paint);
  }

  /// 中心線+筆圧から作った輪郭を塗る(ネイティブのライブ描画と同じ形)。
  void _drawInk(Canvas canvas, Stroke s, {required bool finished}) {
    final ink = s.ink!;
    final paint = Paint()
      ..color = _c(Color(s.color).withValues(alpha: Color(s.color).a * ink.opacity))
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    if (s.isMarker) paint.blendMode = _highlightBlend;
    canvas.drawPath(
      finished ? _inkPathCache.pathFor(s) : _buildInkPath(s, finished: false),
      paint,
    );
  }

  void _drawShape(
    Canvas canvas,
    Stroke stroke,
    Color color,
    double width,
  ) {
    final first = stroke.points.first;
    final last = stroke.points.last;
    final rect = Rect.fromPoints(first, last);
    final paint = Paint()
      ..color = _c(color)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = width;
    switch (stroke.shape!) {
      case StrokeShape.line:
        canvas.drawLine(first, last, paint);
      case StrokeShape.rectangle:
        canvas.drawRect(rect, paint);
      case StrokeShape.ellipse:
        canvas.drawOval(rect, paint);
      case StrokeShape.arrow:
        _drawArrow(canvas, first, last, paint);
      case StrokeShape.triangle:
        final path = Path()
          ..moveTo(rect.left, rect.bottom)
          ..lineTo(rect.right, rect.bottom)
          ..lineTo(rect.left, rect.top)
          ..close();
        canvas.drawPath(path, paint);
      case StrokeShape.polygon || StrokeShape.curve:
        final path = Path()
          ..moveTo(stroke.points.first.dx, stroke.points.first.dy);
        for (final p in stroke.points.skip(1)) {
          path.lineTo(p.dx, p.dy);
        }
        if (stroke.shape == StrokeShape.polygon) path.close();
        canvas.drawPath(path, paint);
      case StrokeShape.axes:
        final center = rect.center;
        _drawArrow(canvas, Offset(rect.left, center.dy),
            Offset(rect.right, center.dy), paint);
        _drawArrow(canvas, Offset(center.dx, rect.bottom),
            Offset(center.dx, rect.top), paint);
    }
  }

  void _drawArrow(Canvas canvas, Offset from, Offset to, Paint paint) {
    canvas.drawLine(from, to, paint);
    final delta = to - from;
    final length = delta.distance;
    if (length <= 0) return;
    final direction = delta / length;
    final normal = Offset(-direction.dy, direction.dx);
    final maxHead = _imageWidth * 0.045;
    final minHead =
        paint.strokeWidth * 3 < maxHead ? paint.strokeWidth * 3 : maxHead;
    final head = (length * 0.14).clamp(minHead, maxHead).toDouble();
    canvas.drawLine(to, to - direction * head + normal * head * 0.48, paint);
    canvas.drawLine(to, to - direction * head - normal * head * 0.48, paint);
  }

  /// 確定済みの固定幅の線のパス(点の数・端点が同じなら使い回す)。
  Path _smoothPathFor(Stroke s) {
    final key = (
      s.points.length,
      s.points.first,
      s.points[s.points.length ~/ 2],
      s.points.last
    );
    final cached = _smoothPathCache[s];
    if (cached != null && cached.$1 == key) return cached.$2;
    final path = _smoothPath(s.points);
    _smoothPathCache[s] = (key, path);
    return path;
  }

  /// 中間点を通る2次ベジェの滑らかなパス(固定幅ストローク用)。
  Path _smoothPath(List<Offset> points) {
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (var i = 1; i < points.length; i++) {
      final prev = points[i - 1];
      final curr = points[i];
      final mid = Offset((prev.dx + curr.dx) / 2, (prev.dy + curr.dy) / 2);
      path.quadraticBezierTo(prev.dx, prev.dy, mid.dx, mid.dy);
    }
    path.lineTo(points.last.dx, points.last.dy);
    return path;
  }

  /// 選択中ストロークの背後に描くハイライト(淡い青のglow)。
  ///
  /// 点の密な線を太いペンで「なぞる」描き方は、iPadの描画エンジン(Impeller)で
  /// 頂点数が膨れて描画に失敗し、ページが黒くなることがある。通常のインクと同じく
  /// 輪郭の多角形を作って塗る。
  void _drawHighlight(Canvas canvas, Stroke s) {
    final color = const Color(0xFF54A9F8).withValues(alpha: 0.45);
    final width = s.width * 1.6 + _imageWidth * 0.004;
    if (s.points.length == 1) {
      canvas.drawCircle(s.points.first, width / 2, Paint()..color = _c(color));
      return;
    }
    final key = (
      s.points.length,
      s.points.first,
      s.points[s.points.length ~/ 2],
      s.points.last,
      width,
    );
    var path = _highlightPathCache[s];
    if (path == null || path.$1 != key) {
      // 輪郭の計算は重いので、選んだ線の形が変わらない間(ドラッグ中など)は使い回す。
      var length = 0.0;
      for (var i = 1; i < s.points.length; i++) {
        length += (s.points[i] - s.points[i - 1]).distance;
      }
      final spacing = s.ink?.spacing ?? math.max(length / s.points.length, 0.5);
      final polygons = inkOutline(
        [for (final p in s.points) InkSample(p.dx, p.dy, 0.5)],
        InkOutlineStyle(
          width: width,
          sensitivity: 0,
          pressureGain: 1,
          sharpness: 0,
          pattern: InkPattern.solid,
          spacing: spacing,
        ),
        finished: true,
      );
      path = (key, inkPolygonsToPath(polygons));
      _highlightPathCache[s] = path;
    }
    canvas.drawPath(path.$2, Paint()..color = _c(color));
  }

  /// 投げ縄ドラッグ中の破線プレビュー。
  void _drawLasso(Canvas canvas, List<Offset> points) {
    final dash = _imageWidth * 0.008;
    final paint = Paint()
      ..color = _c(const Color(0xFF1A73E8))
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = _imageWidth * 0.0018;
    _drawDashedPolyline(canvas, points, dash, paint, close: false);
  }

  void _drawSelectionRect(Canvas canvas, Rect rect) {
    final dash = _imageWidth * 0.008;
    final paint = Paint()
      ..color = _c(const Color(0xFF1A73E8))
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = _imageWidth * 0.0018;
    final corners = [
      rect.topLeft,
      rect.topRight,
      rect.bottomRight,
      rect.bottomLeft,
    ];
    _drawDashedPolyline(canvas, corners, dash, paint, close: true);
  }

  /// 折れ線を破線で描く(dash長=gap長)。
  void _drawDashedPolyline(
      Canvas canvas, List<Offset> points, double dash, Paint paint,
      {required bool close}) {
    if (points.length < 2) return;
    var drawn = 0.0;
    var penDown = true;
    final all = close ? [...points, points.first] : points;
    for (var i = 1; i < all.length; i++) {
      var from = all[i - 1];
      final to = all[i];
      var remaining = (to - from).distance;
      if (remaining < 1e-6) continue;
      final dir = (to - from) / remaining;
      while (remaining > 0) {
        final step = (dash - drawn).clamp(0.0, remaining);
        final next = from + dir * step;
        if (penDown) canvas.drawLine(from, next, paint);
        from = next;
        remaining -= step;
        drawn += step;
        if (drawn >= dash) {
          drawn = 0;
          penDown = !penDown;
        }
      }
    }
  }

  /// ボード全体にドット方眼を敷く。ページの左上(画像座標の0,0)に揃えるので、
  /// ボードが広がってもドットの位置は変わらない。
  void _paintDotGrid(Canvas canvas, Size size, double scale) {
    final spacing = _imageWidth / 36 * scale;
    if (spacing < 4) return;
    final originX = workspaceInsets.left * scale;
    final originY = workspaceInsets.top * scale;
    final startX = originX - (originX / spacing).floor() * spacing;
    final startY = originY - (originY / spacing).floor() * spacing;
    final points = <Offset>[];
    for (var y = startY; y <= size.height; y += spacing) {
      for (var x = startX; x <= size.width; x += spacing) {
        points.add(Offset(x, y));
      }
    }
    canvas.drawPoints(
      ui.PointMode.points,
      points,
      Paint()
        ..color = _c(const Color(0x33000000))
        ..strokeWidth = (spacing * 0.08).clamp(1.2, 3.0)
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(PagePainter oldDelegate) {
    if (drawImage != oldDelegate.drawImage ||
        seamlessBoard != oldDelegate.seamlessBoard ||
        image != oldDelegate.image ||
        imageSize != oldDelegate.imageSize ||
        workspaceInsets != oldDelegate.workspaceInsets ||
        boardColor != oldDelegate.boardColor ||
        pageImageVisible != oldDelegate.pageImageVisible ||
        multiplyHighlights != oldDelegate.multiplyHighlights ||
        night != oldDelegate.night) {
      return true;
    }
    if (revision != oldDelegate.revision ||
        strokes != oldDelegate.strokes ||
        _strokeCount != oldDelegate._strokeCount ||
        activeStroke != null ||
        oldDelegate.activeStroke != null ||
        lassoPoints != null ||
        oldDelegate.lassoPoints != null) {
      return true;
    }
    // 選択中の線は、確定のたびに中身(点・太さ)が変わるので毎回描き直す。
    return selected != null ||
        oldDelegate.selected != null ||
        selectionRect != oldDelegate.selectionRect ||
        selectionTransform != oldDelegate.selectionTransform;
  }
}

/// invert(1) と hue-rotate(180deg) を合わせた行列(ナイト表示)。
const nightColorMatrix = <double>[
  0.574, -1.430, -0.144, 0, 255, //
  -0.426, -0.430, -0.144, 0, 255, //
  -0.426, -1.430, 0.856, 0, 255, //
  0, 0, 0, 1, 0, //
];

/// [nightColorMatrix] を1色に掛ける。
Color nightColor(Color c) {
  final r = c.r * 255, g = c.g * 255, b = c.b * 255;
  const m = nightColorMatrix;
  int ch(int row) => (m[row * 5] * r +
          m[row * 5 + 1] * g +
          m[row * 5 + 2] * b +
          m[row * 5 + 4])
      .round()
      .clamp(0, 255);
  return Color.fromARGB((c.a * 255).round(), ch(0), ch(1), ch(2));
}

Path _buildInkPath(Stroke s, {required bool finished}) {
  final pressures = s.pressures!;
  final samples = [
    for (var i = 0; i < s.points.length; i++)
      InkSample(s.points[i].dx, s.points[i].dy, pressures[i]),
  ];
  return inkPolygonsToPath(
    inkOutline(samples, s.ink!.outline(s.width), finished: finished),
  );
}

/// 確定済みストロークの輪郭キャッシュ。
///
/// 投げ縄の移動・変形は点をその場で書き換えるため、形が変わったことを
/// 点数・端点・太さの組で検出して作り直す。
class _InkPathCache {
  final Expando<_CachedInkPath> _cache = Expando('inkPath');

  Path pathFor(Stroke s) {
    final key = _CachedInkPath.keyOf(s);
    final cached = _cache[s];
    if (cached != null && cached.key == key) return cached.path;
    final path = _buildInkPath(s, finished: true);
    _cache[s] = _CachedInkPath(key, path);
    return path;
  }
}

class _CachedInkPath {
  _CachedInkPath(this.key, this.path);

  final (int, Offset, Offset, Offset, double) key;
  final Path path;

  static (int, Offset, Offset, Offset, double) keyOf(Stroke s) => (
        s.points.length,
        s.points.first,
        s.points[s.points.length ~/ 2],
        s.points.last,
        s.width,
      );
}

final _inkPathCache = _InkPathCache();

/// 確定済みの線の絵のキャッシュ(線のリストごと)。
int pagePainterPictureBuilds = 0;

/// 前の絵に線を足して作った回数(テスト用)。
int pagePainterPictureAppends = 0;

/// 線を足して重ねる絵の、重ねる回数の上限。
const _maxPictureChain = 24;

class _CachedPicture {
  _CachedPicture(this.key, this.picture,
      {this.baseKey, this.count = 0, this.fold = 0, this.chain = 0}) {
    pagePainterPictureBuilds++;
  }

  final Object key;
  final ui.Picture picture;

  /// 線を足して作る絵の判定用: 線を足す前提条件(世代・表示設定・幅)、線の数、
  /// その線までの内容の値、これまでに重ねた回数。
  final Object? baseKey;
  final int count;
  final int fold;
  final int chain;
}

final Expando<_CachedPicture> _pictureCache = Expando('strokePicture');

/// 選んでいる線を除いた線の絵のキャッシュ(線のリストごと)。
final Expando<_CachedPicture> _unselectedPictureCache =
    Expando('unselectedStrokePicture');

/// 線のリストの中身を安く見分けるための値(線の同一性・点の数・端点・太さ・色・形)。
int _strokesSignature(List<Stroke> strokes, {Set<Stroke>? exclude}) =>
    _scanStrokes(strokes, exclude: exclude).full;

/// 線の中身の値。[fold]は全部の線を畳み込んだ値、[prefix]は先頭[prefixCount]本まで、
/// [full]は本数も混ぜた最終値。
({int fold, int prefix, int full}) _scanStrokes(List<Stroke> strokes,
    {Set<Stroke>? exclude, int prefixCount = 0}) {
  var h = 0;
  var prefix = 0;
  if (prefixCount == 0) prefix = h;
  var i = 0;
  for (final s in strokes) {
    if (i == prefixCount) prefix = h;
    i++;
    if (exclude != null && exclude.contains(s)) continue;
    final pts = s.points;
    h = Object.hash(
      h,
      identityHashCode(s),
      pts.length,
      pts.isEmpty ? null : pts.first,
      pts.isEmpty ? null : pts.last,
      s.width,
      s.color,
      s.shape,
    );
  }
  if (prefixCount >= strokes.length) prefix = h;
  return (fold: h, prefix: prefix, full: Object.hash(h, strokes.length));
}

final Expando<((int, Offset, Offset, Offset), Path)> _smoothPathCache =
    Expando('smoothPath');

final Expando<((int, Offset, Offset, Offset, double), Path)>
    _highlightPathCache = Expando('highlightPath');
