import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../models/models.dart';
import '../widgets/activity_bar.dart';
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
    // 書き出し中は、画面の上に進み具合とキャンセルを出す(画面はふさがない)。
    final file =
        await ActivityCenter.instance.run('PDFを書き出しています', (task) async {
      task.enableCancel();
      task.update(progress: 0);
      final bytes = await PdfExportService().buildPdf(
        doc,
        repo,
        onProgress: (f) => task.update(progress: f),
        isCancelled: () => task.cancelled,
      );
      final dir = await getTemporaryDirectory();
      final safeTitle = doc.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      final file = File('${dir.path}/$safeTitle.pdf');
      await file.writeAsBytes(bytes);
      return file;
    });
    await shareFilesWithOrigin(
      files: [XFile(file.path, mimeType: 'application/pdf')],
      subject: doc.title,
      origin: origin,
    );
  } on PdfExportCancelled {
    // 本人がやめた。何も出さない。
  } catch (e) {
    onError?.call(e);
  }
}

/// 複数のノートをPDFにして、まとめて共有シートに渡す(複数選択の「書き出し」用)。
/// [onProgress] には全ページに対する進み具合(0〜1)を渡す。
/// [isCancelled] が true を返したら、途中でやめて何も共有しない。
Future<void> shareDocumentsPdf(
  List<StudyDocument> docs,
  StudyRepository repo, {
  BuildContext? context,
  Rect? origin,
  void Function(double fraction)? onProgress,
  bool Function()? isCancelled,
  void Function(Object error)? onError,
}) async {
  // 出す位置は、待つ前(画面がまだあるうち)に決めておく。
  final shareOrigin = shareOriginFor(context: context, origin: origin);
  try {
    final dir = await getTemporaryDirectory();
    final files = <XFile>[];
    final used = <String>{};
    final total = docs.fold<int>(0, (n, d) => n + d.pages.length);
    var before = 0;
    for (final doc in docs) {
      if (doc.pages.isEmpty) continue;
      final base = before;
      final bytes = await PdfExportService().buildPdf(
        doc,
        repo,
        onProgress: (f) => onProgress
            ?.call((base + f * doc.pages.length) / math.max(1, total)),
        isCancelled: isCancelled,
      );
      before += doc.pages.length;
      var name = doc.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      for (var n = 2; !used.add(name); n++) {
        name = '${doc.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')} $n';
      }
      final file = File('${dir.path}/$name.pdf');
      await file.writeAsBytes(bytes);
      files.add(XFile(file.path, mimeType: 'application/pdf'));
    }
    if (files.isEmpty) return;
    await shareFilesWithOrigin(files: files, origin: shareOrigin);
  } on PdfExportCancelled {
    // 本人がやめた。何も出さない。
  } catch (e) {
    onError?.call(e);
  }
}

/// 書き出しを本人がキャンセルしたときに投げる。
class PdfExportCancelled implements Exception {
  const PdfExportCancelled();
  @override
  String toString() => 'PdfExportCancelled';
}

/// 各ページを画像+手書き+付箋+テキスト/画像メモ込みでラスタライズし、
/// 1ページ1画像のPDF(A4・中央)として書き出す(印刷・共有用)。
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
    void Function(double fraction)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final selected = _select(doc, pages);
    final out = <Uint8List>[];
    for (final page in selected) {
      if (isCancelled?.call() ?? false) throw const PdfExportCancelled();
      final image = await _renderPageImage(page, repo,
          includeAnnotations: includeAnnotations,
          includeBackground: includeBackground);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      out.add(data!.buffer.asUint8List());
      onProgress?.call(out.length / selected.length);
    }
    return out;
  }

  /// PDFにする。各ページは、画面と同じ見た目で一度だけ画像にし、
  /// 画素はそのまま(劣化なし)圧縮して埋め込む。圧縮は別のisolateで行い、
  /// 次のページを描いている間に前のページを圧縮するので、画面は固まらない。
  Future<Uint8List> buildPdf(
    StudyDocument doc,
    StudyRepository repo, {
    List<int>? pages,
    bool includeAnnotations = true,
    bool includeBackground = true,
    void Function(double fraction)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final selected = _select(doc, pages);
    final total = selected.length;
    final done = <_PdfPageImage>[];
    Future<_PdfPageImage>? inFlight;

    Future<void> settle() async {
      final f = inFlight;
      if (f == null) return;
      inFlight = null;
      done.add(await f);
      onProgress?.call(done.length / total);
    }

    for (final page in selected) {
      if (isCancelled?.call() ?? false) throw const PdfExportCancelled();
      final image = await _renderPageImage(page, repo,
          includeAnnotations: includeAnnotations,
          includeBackground: includeBackground);
      final w = image.width;
      final h = image.height;
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      // 前のページの圧縮が終わるのを待ってから次の圧縮を始める(メモリを増やさない)。
      await settle();
      inFlight = _compressPage(data!, w, h);
    }
    await settle();
    if (isCancelled?.call() ?? false) throw const PdfExportCancelled();
    return _assemblePdf(done);
  }

  Future<ui.Image> _renderPageImage(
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
    picture.dispose();
    return rendered;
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

/// 圧縮済みの1ページ分の画像(RGB・PNGのUp予測つき・zlib)。
class _PdfPageImage {
  const _PdfPageImage(this.width, this.height, this.data);
  final int width;
  final int height;
  final Uint8List data;
}

/// 描いたページの画素(RGBA・乗算済みアルファ)を、別のisolateで圧縮する。
/// 白地に重ねてRGBにし(ページの下は白紙なので見た目は同じ)、
/// 行ごとの差分(PNGのUp)を取ってからzlibにかける。画素は失われない。
Future<_PdfPageImage> _compressPage(ByteData rgba, int w, int h) {
  final transfer = TransferableTypedData.fromList([
    rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes),
  ]);
  return Isolate.run(() {
    final src = transfer.materialize().asUint8List();
    final stride = w * 3;
    final rowLen = stride + 1;
    final out = Uint8List(rowLen * h);
    for (var y = 0; y < h; y++) {
      var i = y * w * 4;
      var o = y * rowLen;
      out[o++] = 2; // フィルタ種別: Up
      for (var x = 0; x < w; x++, i += 4) {
        final a = src[i + 3];
        if (a == 255) {
          out[o++] = src[i];
          out[o++] = src[i + 1];
          out[o++] = src[i + 2];
        } else {
          final k = 255 - a;
          out[o++] = math.min(255, src[i] + k);
          out[o++] = math.min(255, src[i + 1] + k);
          out[o++] = math.min(255, src[i + 2] + k);
        }
      }
    }
    // 下の行から、ひとつ上の行との差にする(元の値が残る順)。
    for (var y = h - 1; y > 0; y--) {
      final o = y * rowLen;
      final up = o - rowLen;
      for (var k = 1; k <= stride; k++) {
        out[o + k] = (out[o + k] - out[up + k]) & 0xFF;
      }
    }
    final packed = ZLibEncoder(level: 4).convert(out);
    return _PdfPageImage(w, h, Uint8List.fromList(packed));
  });
}

/// A4の各ページに、画像を縮尺を保って中央に置いたPDFを組み立てる。
Uint8List _assemblePdf(List<_PdfPageImage> images) {
  const pageW = 595.2756; // A4 (pt)
  const pageH = 841.8898;
  final out = BytesBuilder(copy: false);
  final offsets = <int>[];
  var length = 0;
  void write(List<int> bytes) {
    out.add(bytes);
    length += bytes.length;
  }

  void writeText(String text) => write(text.codeUnits);
  void beginObject(int id) {
    while (offsets.length <= id) {
      offsets.add(0);
    }
    offsets[id] = length;
    writeText('$id 0 obj\n');
  }

  writeText('%PDF-1.5\n');
  write(const [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]);
  // 1: カタログ, 2: ページ一覧, ページ i: 3+3i(ページ), 4+3i(内容), 5+3i(画像)
  beginObject(1);
  writeText('<< /Type /Catalog /Pages 2 0 R >>\nendobj\n');
  beginObject(2);
  writeText('<< /Type /Pages /Count ${images.length} /Kids [');
  for (var i = 0; i < images.length; i++) {
    writeText('${3 + 3 * i} 0 R ');
  }
  writeText('] >>\nendobj\n');
  String n(double v) => v.toStringAsFixed(4);
  for (var i = 0; i < images.length; i++) {
    final img = images[i];
    final scale = math.min(pageW / img.width, pageH / img.height);
    final dw = img.width * scale;
    final dh = img.height * scale;
    final dx = (pageW - dw) / 2;
    final dy = (pageH - dh) / 2;
    final content = 'q ${n(dw)} 0 0 ${n(dh)} ${n(dx)} ${n(dy)} cm /Im0 Do Q\n';
    beginObject(3 + 3 * i);
    writeText(
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${n(pageW)} ${n(pageH)}] '
        '/Resources << /XObject << /Im0 ${5 + 3 * i} 0 R >> >> '
        '/Contents ${4 + 3 * i} 0 R >>\nendobj\n');
    beginObject(4 + 3 * i);
    writeText('<< /Length ${content.length} >>\nstream\n$content'
        'endstream\nendobj\n');
    beginObject(5 + 3 * i);
    writeText('<< /Type /XObject /Subtype /Image /Width ${img.width} '
        '/Height ${img.height} /ColorSpace /DeviceRGB /BitsPerComponent 8 '
        '/Filter /FlateDecode /DecodeParms << /Predictor 15 /Colors 3 '
        '/BitsPerComponent 8 /Columns ${img.width} >> '
        '/Length ${img.data.length} >>\nstream\n');
    write(img.data);
    writeText('\nendstream\nendobj\n');
  }
  final xref = length;
  final count = offsets.length;
  writeText('xref\n0 $count\n0000000000 65535 f \n');
  for (var id = 1; id < count; id++) {
    writeText('${offsets[id].toString().padLeft(10, '0')} 00000 n \n');
  }
  writeText(
      'trailer\n<< /Size $count /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n');
  return out.takeBytes();
}
