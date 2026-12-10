import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/pdf_export_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';

class _Repository extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}

  @override
  Uint8List? imageBytes(String key) => null;

  @override
  Future<Uint8List?> ensureImageBytes(String key) async => null;

  /// 色が場所ごとに変わる画像(予測フィルタの取り違えが画素に出る)。
  @override
  Future<ui.Image> uiImage(String key) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 240, 320),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset.zero,
          const Offset(240, 320),
          [Colors.red, Colors.green, Colors.blue],
          [0, 0.5, 1],
        ),
    );
    canvas.drawRect(const Rect.fromLTWH(20, 30, 90, 14),
        Paint()..color = const Color(0xFF123456));
    return recorder.endRecording().toImage(240, 320);
  }
}

StudyDocument _doc(int pages) {
  final now = DateTime(2026, 12, 10);
  return StudyDocument(
    id: 'doc',
    title: 'ノート',
    subject: '',
    createdAt: now,
    updatedAt: now,
    pages: [
      for (var i = 0; i < pages; i++)
        StudyPage(id: 'p$i', imageKey: 'k', imageWidth: 240, imageHeight: 320),
    ],
  );
}

/// PDFの中の、ページごとの画像(RGB)を取り出す。
List<({int width, int height, Uint8List rgb})> _images(Uint8List pdf) {
  final text = String.fromCharCodes(pdf);
  final out = <({int width, int height, Uint8List rgb})>[];
  final re = RegExp(r'/Subtype /Image /Width (\d+) /Height (\d+)[^\n]*?'
      r'/Length (\d+) >>\nstream\n');
  for (final m in re.allMatches(text)) {
    final w = int.parse(m[1]!);
    final h = int.parse(m[2]!);
    final len = int.parse(m[3]!);
    final raw = ZLibDecoder().convert(pdf.sublist(m.end, m.end + len));
    final stride = w * 3;
    final rgb = Uint8List(stride * h);
    for (var y = 0; y < h; y++) {
      expect(raw[y * (stride + 1)], 2, reason: 'PNGのUpフィルタ');
      for (var k = 0; k < stride; k++) {
        final up = y == 0 ? 0 : rgb[(y - 1) * stride + k];
        rgb[y * stride + k] = (raw[y * (stride + 1) + 1 + k] + up) & 0xFF;
      }
    }
    out.add((width: w, height: h, rgb: rgb));
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('PDFの構造: ページ数・A4・相互参照の位置が正しい', (tester) async {
    final bytes = (await tester
        .runAsync(() => PdfExportService().buildPdf(_doc(3), _Repository())))!;
    final text = String.fromCharCodes(bytes);
    expect(text.startsWith('%PDF-'), isTrue);
    expect(RegExp(r'/Count 3').hasMatch(text), isTrue);
    expect(RegExp(r'/MediaBox \[0 0 595\.2756 841\.8898\]').allMatches(text),
        hasLength(3));
    final xref = int.parse(RegExp(r'startxref\n(\d+)').firstMatch(text)![1]!);
    expect(text.substring(xref, xref + 4), 'xref');
    final entries = RegExp(r'(\d{10}) 00000 n ').allMatches(text).toList();
    expect(entries, hasLength(1 + 1 + 3 * 3));
    for (final (i, e) in entries.indexed) {
      final offset = int.parse(e[1]!);
      expect(text.substring(offset).startsWith('${i + 1} 0 obj'), isTrue,
          reason: '${i + 1}番のオブジェクトの位置');
    }
  });

  testWidgets('画素はPNG書き出しと完全に同じ(劣化も欠けもない)', (tester) async {
    final service = PdfExportService();
    final repo = _Repository();
    final doc = _doc(2);
    await tester.runAsync(() async {
      final pdf = await service.buildPdf(doc, repo);
      final pngs = await service.buildPngs(doc, repo);
      final images = _images(pdf);
      expect(images, hasLength(2));
      for (final (i, img) in images.indexed) {
        final codec = await ui.instantiateImageCodec(pngs[i]);
        final decoded = (await codec.getNextFrame()).image;
        final rgba =
            (await decoded.toByteData(format: ui.ImageByteFormat.rawRgba))!
                .buffer
                .asUint8List();
        expect(img.width, decoded.width);
        expect(img.height, decoded.height);
        var diff = 0;
        for (var p = 0; p < img.width * img.height; p++) {
          for (var c = 0; c < 3; c++) {
            if (img.rgb[p * 3 + c] != rgba[p * 4 + c]) diff++;
          }
        }
        expect(diff, 0);
      }
    });
  });

  testWidgets('進み具合は0〜1で増え、最後は1になる', (tester) async {
    final seen = <double>[];
    await tester.runAsync(() => PdfExportService()
        .buildPdf(_doc(4), _Repository(), onProgress: seen.add));
    expect(seen, hasLength(4));
    expect(seen.last, 1.0);
    for (var i = 1; i < seen.length; i++) {
      expect(seen[i], greaterThan(seen[i - 1]));
    }
  });

  testWidgets('キャンセルすると途中でやめる', (tester) async {
    var pages = 0;
    final result = await tester.runAsync(() async {
      try {
        await PdfExportService().buildPdf(
          _doc(5),
          _Repository(),
          onProgress: (_) => pages++,
          isCancelled: () => pages >= 2,
        );
        return 'done';
      } on PdfExportCancelled {
        return 'cancelled';
      }
    });
    expect(result, 'cancelled');
    expect(pages, lessThan(5));
  });
}
