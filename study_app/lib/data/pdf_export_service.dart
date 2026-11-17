import 'dart:math' as math;
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../models/models.dart';
import '../widgets/page_painter.dart';
import '../widgets/text_note_style.dart';
import 'freeboard_layout.dart';
import 'share_helper.dart';
import 'repository.dart';

/// ノートをPDFにして共有シートに渡す(ライブラリの長押しメニュー用)。
/// 失敗したときは [onError] に理由を渡す。
Future<void> shareDocumentPdf(
  StudyDocument doc,
  StudyRepository repo, {
  void Function(Object error)? onError,
  Rect? origin,
}) async {
  if (doc.pages.isEmpty) return;
  try {
    final bytes = await PdfExportService().buildPdf(doc, repo);
    final dir = await getTemporaryDirectory();
    final safeTitle = doc.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final file = File('${dir.path}/$safeTitle.pdf');
    await file.writeAsBytes(bytes);
    await shareFilesWithOrigin(
      files: [XFile(file.path, mimeType: 'application/pdf')],
      subject: doc.title,
      origin: origin,
    );
  } catch (e) {
    onError?.call(e);
  }
}

/// 複数のノートをPDFにして、まとめて共有シートに渡す(複数選択の「書き出し」用)。
Future<void> shareDocumentsPdf(
  List<StudyDocument> docs,
  StudyRepository repo, {
  BuildContext? context,
  Rect? origin,
  void Function(int done)? onProgress,
  void Function(Object error)? onError,
}) async {
  // 出す位置は、待つ前(画面がまだあるうち)に決めておく。
  final shareOrigin = shareOriginFor(context: context, origin: origin);
  try {
    final dir = await getTemporaryDirectory();
    final files = <XFile>[];
    final used = <String>{};
    for (final doc in docs) {
      if (doc.pages.isEmpty) continue;
      final bytes = await PdfExportService().buildPdf(doc, repo);
      var name = doc.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      for (var n = 2; !used.add(name); n++) {
        name = '${doc.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')} $n';
      }
      final file = File('${dir.path}/$name.pdf');
      await file.writeAsBytes(bytes);
      files.add(XFile(file.path, mimeType: 'application/pdf'));
      onProgress?.call(files.length);
    }
    if (files.isEmpty) return;
    await shareFilesWithOrigin(files: files, origin: shareOrigin);
  } catch (e) {
    onError?.call(e);
  }
}

/// 各ページを画像+手書き+付箋+テキスト/画像メモ込みでラスタライズし、
/// 1ページ1画像のPDFとして書き出す(印刷・共有用)。
class PdfExportService {
  /// 書き出すページ(0始まりの番号)。[pages] がnullなら全ページ。
  List<StudyPage> _select(StudyDocument doc, List<int>? pages) => pages == null
      ? doc.pages
      : [
          for (final i in pages)
            if (i >= 0 && i < doc.pages.length) doc.pages[i]
        ];

  /// 各ページを画像(PNG)にする。書き込み・背景を含めるかを選べる。
  Future<List<Uint8List>> buildPngs(
    StudyDocument doc,
    StudyRepository repo, {
    List<int>? pages,
    bool includeAnnotations = true,
    bool includeBackground = true,
  }) async =>
      [
        for (final page in _select(doc, pages))
          await _renderPagePng(page, repo,
              includeAnnotations: includeAnnotations,
              includeBackground: includeBackground),
      ];

  Future<Uint8List> buildPdf(
    StudyDocument doc,
    StudyRepository repo, {
    List<int>? pages,
    bool includeAnnotations = true,
    bool includeBackground = true,
  }) async {
    final pdf = pw.Document();
    for (final page in _select(doc, pages)) {
      final png = await _renderPagePng(page, repo,
          includeAnnotations: includeAnnotations,
          includeBackground: includeBackground);
      final image = pw.MemoryImage(png);
      pdf.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: pw.EdgeInsets.zero,
          build: (context) =>
              pw.Center(child: pw.Image(image, fit: pw.BoxFit.contain)),
        ),
      );
    }
    return pdf.save();
  }

  Future<Uint8List> _renderPagePng(
    StudyPage page,
    StudyRepository repo, {
    bool includeAnnotations = true,
    bool includeBackground = true,
  }) async {
    final baseImage = await repo.uiImage(page.imageKey);
    final insets = freeboardInsets(page);
    final width = page.imageWidth + insets.horizontal;
    final height = page.imageHeight + insets.vertical;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);

    // 重ね順(下から): 背景 → 取り込み画像 → 手書き → テキスト → 付箋。
    // Goodnotesと同じく、画像の上から書いた線は画像の上に見える。
    PagePainter(
      image: baseImage,
      strokes: const [],
      workspaceInsets: insets,
      boardColor: Colors.white,
      pageImageVisible: includeBackground &&
          page.layerSettings.isVisible(PageLayer.background),
    ).paint(canvas, Size(width, height));
    baseImage.dispose();

    // メモ類もストロークと同じく、ページ原点から余白分だけ平行移動する。
    canvas.save();
    canvas.translate(insets.left, insets.top);

    if (page.layerSettings.isVisible(PageLayer.images)) {
      for (final n in page.imageNotes) {
        final bytes = await repo.ensureImageBytes(n.imageKey);
        if (bytes == null) continue;
        final img = await decodeUiImage(bytes);
        final src =
            Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
        canvas.save();
        if (n.rotation != 0) {
          final c = n.rect.center;
          canvas.translate(c.dx, c.dy);
          canvas.rotate(n.rotation * math.pi / 180);
          canvas.translate(-c.dx, -c.dy);
        }
        canvas.drawImageRect(
            img, src, n.rect, Paint()..filterQuality = FilterQuality.medium);
        canvas.restore();
        img.dispose();
      }
    }
    canvas.restore();

    if (includeAnnotations &&
        page.layerSettings.isVisible(PageLayer.handwriting)) {
      PagePainter(
        imageSize: Size(page.imageWidth, page.imageHeight),
        strokes: page.strokes,
        drawImage: false,
        workspaceInsets: insets,
      ).paint(canvas, Size(width, height));
    }

    canvas.save();
    canvas.translate(insets.left, insets.top);

    if (includeAnnotations && page.layerSettings.isVisible(PageLayer.text)) {
      for (final t in page.textNotes) {
        if (t.text.isNotEmpty) _drawTextNote(canvas, t);
      }
    }

    if (includeAnnotations &&
        page.layerSettings.isVisible(PageLayer.studyMarks)) {
      for (var i = 0; i < page.stickers.length; i++) {
        _drawSticker(canvas, page.stickers[i], i + 1);
      }
    }
    canvas.restore();

    final picture = recorder.endRecording();
    final rendered = await picture.toImage(width.round(), height.round());
    final byteData = await rendered.toByteData(format: ui.ImageByteFormat.png);
    picture.dispose();
    rendered.dispose();
    return byteData!.buffer.asUint8List();
  }

  void _drawTextNote(Canvas canvas, TextNote t) {
    canvas.save();
    if (t.rotation != 0) {
      final c = t.rect.center;
      canvas.translate(c.dx, c.dy);
      canvas.rotate(t.rotation * math.pi / 180);
      canvas.translate(-c.dx, -c.dy);
    }
    final fill = t.fillDecoration(1);
    if (fill != null) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(t.rect, Radius.circular(t.boxRadius)),
        Paint()..color = Color(t.boxColor),
      );
    }
    // 画面と同じ余白・行の高さ・揃えで描く。
    final pad = t.padding;
    final inner = math.max(1.0, t.rect.width - pad * 2);
    final painter = TextPainter(
      text: TextSpan(text: t.text, style: t.style(1)),
      strutStyle: t.strut(1),
      textAlign: t.textAlign,
      textDirection: TextDirection.ltr,
    )..layout(minWidth: inner, maxWidth: inner);
    painter.paint(canvas, t.rect.topLeft + Offset(pad, pad));
    painter.dispose();
    if (t.boxStyle == 2) {
      final w = t.boxBorderWidth;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            t.rect.deflate(w / 2), Radius.circular(t.boxRadius)),
        Paint()
          ..color = Color(t.boxColor)
          ..style = PaintingStyle.stroke
          ..strokeWidth = w,
      );
    }
    canvas.restore();
  }

  void _drawSticker(Canvas canvas, Sticker s, int number) {
    final color = Color(s.color);
    final rrect = RRect.fromRectAndRadius(s.rect, const Radius.circular(4));
    canvas.drawRRect(rrect, Paint()..color = color.withValues(alpha: 0.28));
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = color.withValues(alpha: 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    final painter = TextPainter(
      text: TextSpan(
        text: '$number',
        style: TextStyle(
          color: const Color(0xCC000000),
          fontSize: (s.rect.height * 0.5).clamp(10, 28),
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: s.rect.width - 8);
    painter.paint(
      canvas,
      Offset(
          s.rect.left + 4, s.rect.top + (s.rect.height - painter.height) / 2),
    );
  }
}
