import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'kobun_grammar.dart';

/// 文法書のような表を画像にしたもの(ノートに貼る用)。
class KobunImage {
  const KobunImage(this.png, this.width, this.height);
  final Uint8List png;

  /// 画像の大きさ(ピクセル)。
  final int width;
  final int height;
  double get aspect => width / height;
}

/// [entry] の表を、白地の1枚の画像にする。文字は読みやすいよう2倍の細かさで描く。
Future<KobunImage> renderKobunEntry(KobunEntry entry,
    {double layoutWidth = 760, double scale = 2, String? fontFamily}) async {
  const ink = Color(0xFF1B2230);
  const faint = Color(0xFF8A93A3);
  const accent = Color(0xFF2F5FA8);
  const headFill = Color(0xFFE6EDF8);
  const titleFill = Color(0xFFF3F6FB);
  const line = Color(0xFFB9C3D3);
  const padX = 8.0;
  const padY = 6.0;
  const margin = 16.0;
  final inner = layoutWidth - margin * 2;

  TextPainter paint(String s,
      {double size = 13,
      FontWeight weight = FontWeight.w400,
      Color color = ink,
      double? maxWidth,
      TextAlign align = TextAlign.left}) {
    final p = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
          fontFamily: fontFamily,
          fontSize: size,
          fontWeight: weight,
          color: color,
          height: 1.35,
        ),
      ),
      textAlign: align,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: maxWidth ?? double.infinity);
    return p;
  }

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.scale(scale);

  // 先に高さを決めるため、描く内容を順に並べる。
  final ops = <void Function(Canvas)>[];
  var y = margin;

  // 見出し
  final titleP = paint(entry.title, size: 22, weight: FontWeight.w700);
  final tagP =
      paint(entry.category, size: 12, weight: FontWeight.w600, color: accent);
  final titleH = titleP.height + 16;
  final titleTop = y;
  ops.add((c) {
    c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(margin, titleTop, inner, titleH),
            const Radius.circular(6)),
        Paint()..color = titleFill);
    c.drawRect(
        Rect.fromLTWH(margin, titleTop, 4, titleH), Paint()..color = accent);
    titleP.paint(c, Offset(margin + 14, titleTop + 8));
    tagP.paint(
        c,
        Offset(margin + inner - tagP.width - 12,
            titleTop + (titleH - tagP.height) / 2));
  });
  y += titleH + 12;

  for (final table in entry.tables) {
    final capP =
        paint(table.caption, size: 12, weight: FontWeight.w600, color: accent);
    final capTop = y;
    ops.add((c) => capP.paint(c, Offset(margin + 2, capTop)));
    y += capP.height + 4;

    // 列の幅: 文字が1行に入る幅を基本に、全体が横幅にちょうど合うよう伸び縮みさせる。
    final cols = table.header.length;
    final natural = List<double>.filled(cols, 0);
    for (var c = 0; c < cols; c++) {
      var w = paint(table.header[c], weight: FontWeight.w700).width;
      for (final r in table.rows) {
        if (c < r.length) w = math.max(w, paint(r[c]).width);
      }
      natural[c] = math.min(w + padX * 2, inner * 0.45);
    }
    final sum = natural.fold<double>(0, (a, b) => a + b);
    final widths = [for (final w in natural) math.max(48.0, w * inner / sum)];
    final fix = inner / widths.fold<double>(0, (a, b) => a + b);
    for (var c = 0; c < cols; c++) {
      widths[c] *= fix;
    }

    final lefts = <double>[];
    var x = margin;
    for (final w in widths) {
      lefts.add(x);
      x += w;
    }

    final rowsData = <(List<TextPainter>, double, bool)>[];
    final headPs = [
      for (var c = 0; c < cols; c++)
        paint(table.header[c],
            weight: FontWeight.w700,
            maxWidth: widths[c] - padX * 2,
            align: TextAlign.center)
    ];
    rowsData.add((
      headPs,
      headPs.map((p) => p.height).reduce(math.max) + padY * 2,
      true
    ));
    for (final r in table.rows) {
      final ps = <TextPainter>[];
      for (var c = 0; c < cols; c++) {
        final s = c < r.length ? r[c] : '';
        final isFormCell = table.caption == '活用表' && c >= 2 && c <= 7;
        ps.add(paint(
          s,
          color: s == '○' ? faint : ink,
          weight: c == 0 && table.caption == '活用表'
              ? FontWeight.w700
              : FontWeight.w400,
          maxWidth: widths[c] - padX * 2,
          align: isFormCell ? TextAlign.center : TextAlign.left,
        ));
      }
      rowsData.add(
          (ps, ps.map((p) => p.height).reduce(math.max) + padY * 2, false));
    }

    final top = y;
    final totalH = rowsData.fold<double>(0, (a, r) => a + r.$2);
    ops.add((c) {
      var yy = top;
      for (final (ps, h, head) in rowsData) {
        if (head) {
          c.drawRect(
              Rect.fromLTWH(margin, yy, inner, h), Paint()..color = headFill);
        }
        for (var i = 0; i < cols; i++) {
          final p = ps[i];
          final dx = p.textAlign == TextAlign.center
              ? (widths[i] - p.width) / 2
              : padX;
          p.paint(c, Offset(lefts[i] + dx, yy + padY));
        }
        yy += h;
      }
      final stroke = Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8;
      c.drawRect(Rect.fromLTWH(margin, top, inner, totalH), stroke);
      var ly = top;
      for (final r in rowsData.take(rowsData.length - 1)) {
        ly += r.$2;
        c.drawLine(Offset(margin, ly), Offset(margin + inner, ly), stroke);
      }
      for (final lx in lefts.skip(1)) {
        c.drawLine(Offset(lx, top), Offset(lx, top + totalH), stroke);
      }
    });
    y += totalH + 12;
  }

  for (final n in entry.notes) {
    final p = paint('・$n', size: 12, maxWidth: inner - 4);
    final top = y;
    ops.add((c) => p.paint(c, Offset(margin + 2, top)));
    y += p.height + 4;
  }
  y += margin - 4;

  canvas.drawRect(Rect.fromLTWH(0, 0, layoutWidth, y),
      Paint()..color = const Color(0xFFFFFFFF));
  for (final op in ops) {
    op(canvas);
  }

  final w = (layoutWidth * scale).round();
  final h = (y * scale).round();
  final image = await recorder.endRecording().toImage(w, h);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return KobunImage(data!.buffer.asUint8List(), w, h);
  } finally {
    image.dispose();
  }
}
