import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cunning_document_scanner/cunning_document_scanner.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:printing/printing.dart';

import '../models/models.dart';
import 'notebook_template.dart';
import 'scan_correction_service.dart';
import 'toc_rules.dart';

enum PdfImportPhase { reading, rendering }

@immutable
class PdfImportProgress {
  const PdfImportProgress(
      {required this.phase, this.completedPages = 0, this.totalPages = 0});

  final PdfImportPhase phase;
  final int completedPages;

  /// 全部のページ数(分からなければ0)。
  final int totalPages;
}

/// PDFの取り込みで一緒に読んだ、文字の層としおり(アウトライン)。目次づくりに使う。
/// 画像のページ一覧([ImportService.fromPdfBytes] の戻り値)と同じ順・同じページ数。
class PdfImportInfo {
  PdfImportInfo({
    required this.images,
    required this.texts,
    required this.headings,
    required this.outline,
  });

  /// 取り込んだ画像の一覧(どの取り込みの情報かを見分けるため、同じものを持つ)。
  final List<Uint8List> images;

  /// ページごとの文字の層(無ければ空)。
  final List<String> texts;

  /// ページごとの、大きい文字の行(文字の層の字の大きさから)。
  final List<List<String>> headings;

  /// PDFのしおり。page は 0 から。
  final List<({String title, int level, int page})> outline;

  /// 直近のPDF取り込みの情報。
  static PdfImportInfo? _last;

  /// [images] がそのPDFの取り込み結果なら、その情報を一度だけ渡す。
  static PdfImportInfo? takeFor(List<Uint8List> images) {
    final info = _last;
    if (info == null || images.isEmpty || info.images.length != images.length) {
      return null;
    }
    if (!identical(info.images.first, images.first)) return null;
    _last = null;
    return info;
  }

  /// 取り込んだページ [pages] に、文字の層(あるページだけ)と見出しの候補を入れる。
  /// 文字の層が空のページ(スキャン)は、あとで文字認識に回す。
  void applyTo(List<StudyPage> pages, {int offset = 0}) {
    for (var i = 0; i < texts.length && i + offset < pages.length; i++) {
      final text = texts[i].trim();
      if (text.isEmpty) continue;
      final page = pages[i + offset];
      page.extractedText = text;
      final big = i < headings.length ? headings[i] : const <String>[];
      final fromText = [for (final c in TocRules.fromText(text)) c.text];
      final merged = <String>[];
      final seen = <String>{};
      for (final h in [...big, ...fromText]) {
        if (merged.length < TocRules.maxPerPage && seen.add(TocRules.normalize(h))) {
          merged.add(h);
        }
      }
      page.headings = merged;
    }
  }

  /// しおりを目次の項目にする(PDFのしおりは、そのまま章として使う。水準は章と節の2段まで)。
  List<TocEntry> tocEntries(List<StudyPage> pages, {int offset = 0}) {
    final out = <TocEntry>[];
    for (var i = 0; i < outline.length; i++) {
      final o = outline[i];
      final index = o.page + offset;
      if (o.page < 0 || index >= pages.length) continue;
      out.add(TocEntry(
        id: 'pdf-${pages[index].id}-$i',
        title: o.title.length > 60 ? o.title.substring(0, 60) : o.title,
        level: o.level >= 2 ? 2 : 1,
        pageId: pages[index].id,
        source: TocEntry.sourcePdf,
      ));
    }
    return out;
  }

  /// しおりから作った目次の「作り方の記録」(しおりで足りるので、AIでの自動作成は走らせない)。
  Map<String, dynamic> tocMeta(List<StudyPage> pages, {int offset = 0}) => {
        'basedOn': {
          for (var i = 0; i < texts.length && i + offset < pages.length; i++)
            pages[i + offset].id: 'pdf',
        },
        'at': DateTime.now().toIso8601String(),
      };
}

/// プリント画像の取り込み。カメラ / 写真・ファイル選択 / PDFに対応。
/// 保存サイズを抑えるため長辺2200pxに縮小して取り込む。
class ImportService {
  final ImagePicker _picker = ImagePicker();

  static const _clipboard = MethodChannel('study_app/clipboard_image');

  /// ほかのアプリでコピーした画像があるか(中身は読まないので、貼り付けの確認は出ない)。
  static Future<bool> hasClipboardImage() async {
    try {
      return await _clipboard.invokeMethod<bool>('hasImage') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// ほかのアプリでコピーした画像(なければ null)。
  static Future<Uint8List?> clipboardImage() async {
    try {
      return await _clipboard.invokeMethod<Uint8List>('image');
    } catch (_) {
      return null;
    }
  }

  /// 選んだ範囲の画像(PNG)をシステムのクリップボードへ入れる(ほかのアプリへ貼れる)。
  static Future<void> setClipboardImage(Uint8List png) async {
    try {
      await _clipboard.invokeMethod<void>('setImage', png);
    } catch (_) {}
  }

  static const double _maxSide = 2200;
  static const int _quality = 88;

  /// PDFページを画像にするときの長辺(px)。iPadの画面(約2700px)で拡大しても
  /// 文字がにじまないよう、A4ならおよそ300dpiになる大きさにする。
  static const double _pdfLongSide = 3600;
  static const double _pdfMinDpi = 36;
  static const double _pdfMaxDpi = 400;

  /// これより大きいPNG(写真やスキャンのページ)は、高画質JPEGにして容量を抑える。
  static const int _pdfPngLimit = 5 * 1024 * 1024;
  final ScanCorrectionService _scanCorrection = const ScanCorrectionService();

  bool get cameraAvailable =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  /// 書類スキャナ(iOS=VisionKit / Android=ML Kit)が使えるか。
  bool get scannerAvailable => cameraAvailable;

  /// 書類スキャナで撮影する。輪郭の自動検出・台形補正・影除去は
  /// OS側のスキャナUIが行い、複数ページ連続スキャンできる。
  /// 圧縮は取り込み後のcompressForSyncに任せる。
  Future<List<Uint8List>> fromScanner() async {
    final paths = await CunningDocumentScanner.getPictures() ?? [];
    return [for (final p in paths) await File(p).readAsBytes()];
  }

  Future<List<Uint8List>> fromCamera() async {
    final x = await _picker.pickImage(
      source: ImageSource.camera,
      maxWidth: _maxSide,
      maxHeight: _maxSide,
      imageQuality: _quality,
    );
    if (x == null) return [];
    return [await x.readAsBytes()];
  }

  Future<List<Uint8List>> fromGallery() async {
    final xs = await _picker.pickMultiImage(
      maxWidth: _maxSide,
      maxHeight: _maxSide,
      imageQuality: _quality,
    );
    final result = <Uint8List>[];
    for (final x in xs) {
      result.add(await x.readAsBytes());
    }
    return result;
  }

  /// 「ファイルから」画像ファイルを何枚でも選ぶ(写真・図の挿入用)。
  Future<List<Uint8List>> fromImageFiles() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.image,
      allowMultiple: true,
      withData: kIsWeb,
    );
    if (picked == null) return [];
    final result = <Uint8List>[];
    for (final file in picked.files) {
      var bytes = file.bytes;
      if (bytes == null && !kIsWeb && file.path != null) {
        bytes = await File(file.path!).readAsBytes();
      }
      if (bytes != null) result.add(bytes);
    }
    return result;
  }

  /// 選択した写真に対し、紙の外側トリミング・微小な傾き・
  /// 明るさとコントラストを自動補正する。
  Future<List<Uint8List>> correctScans(
    List<Uint8List> images, {
    ValueChanged<int>? onProgress,
  }) =>
      _scanCorrection.correctAll(images, onProgress: onProgress);

  /// PDFファイルを選び、各ページを画像化してページ一覧として取り込む。
  Future<List<Uint8List>> fromPdf({
    ValueChanged<PdfImportProgress>? onProgress,
  }) async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      // 実機では一度メモリへ複製せず、選択後にpathから非同期で読む。
      // 大きいPDFほどファイルピッカーが閉じるまでの待ち時間を短縮できる。
      withData: kIsWeb,
    );
    if (picked == null || picked.files.isEmpty) return [];

    final file = picked.files.single;
    onProgress?.call(
      const PdfImportProgress(phase: PdfImportPhase.reading),
    );
    // iCloud等のクラウドプロバイダ経由だと withData:true でも bytes が
    // null で返ることがあるため、その場合は path から読み直す。
    var bytes = file.bytes;
    if (bytes == null && !kIsWeb && file.path != null) {
      bytes = await File(file.path!).readAsBytes();
    }
    if (bytes == null) {
      throw Exception('選択したPDFを読み込めませんでした');
    }

    return fromPdfBytes(bytes, onProgress: onProgress);
  }

  /// ファイルピッカーを開かず、PDFのバイト列を各ページ画像へ変換する。
  /// Share Extensionなど、OS側が既に取得したPDFの共通取り込み経路。
  Future<List<Uint8List>> fromPdfBytes(
    Uint8List bytes, {
    ValueChanged<PdfImportProgress>? onProgress,
  }) async {
    final images = await _renderPdf(bytes, onProgress);
    // 目次づくり用に、文字の層としおりも読む(失敗しても取り込みは続ける)。
    PdfImportInfo._last = await _readPdfInfo(bytes, images);
    return images;
  }

  Future<PdfImportInfo?> _readPdfInfo(
      Uint8List bytes, List<Uint8List> images) async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.iOS &&
            defaultTargetPlatform != TargetPlatform.macOS)) {
      return null;
    }
    try {
      final raw = await _pdfChannel
          .invokeMapMethod<Object?, Object?>('info', {'bytes': bytes});
      if (raw == null) return null;
      final pages = (raw['pages'] as List?) ?? const [];
      final texts = <String>[];
      final headings = <List<String>>[];
      for (final p in pages) {
        final m = p is Map ? p : const {};
        texts.add('${m['text'] ?? ''}');
        headings.add([for (final h in (m['headings'] as List? ?? const [])) '$h']);
      }
      final outline = <({String title, int level, int page})>[];
      for (final o in (raw['outline'] as List? ?? const [])) {
        if (o is! Map) continue;
        final title = '${o['title'] ?? ''}'.trim();
        final page = (o['page'] as num?)?.toInt();
        if (title.isEmpty || page == null) continue;
        outline.add((
          title: title,
          level: (o['level'] as num?)?.toInt() ?? 1,
          page: page,
        ));
      }
      return PdfImportInfo(
        images: images,
        texts: texts,
        headings: headings,
        outline: outline,
      );
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('PDF info failed: $error');
      return null;
    }
  }

  Future<List<Uint8List>> _renderPdf(
    Uint8List bytes,
    ValueChanged<PdfImportProgress>? onProgress,
  ) async {
    if (bytes.isEmpty) throw const FormatException('PDFが空です');

    onProgress?.call(
      const PdfImportProgress(phase: PdfImportPhase.rendering),
    );
    // iPhone・iPad・Mac は、端末の描画で何ページかずつ同時に画像にする(速い)。
    final native = await _fromPdfNative(bytes, onProgress);
    if (native != null) return native;
    // まず小さく画像化して各ページの大きさ(インチ)を調べ、ページごとに
    // 長辺が約3600pxになる解像度を決める(ポスターのような大判でも重くしない)。
    const probeDpi = 9.0;
    final longInches = <double>[
      await for (final probe in Printing.raster(bytes, dpi: probeDpi))
        math.max(probe.width, probe.height) / probeDpi,
    ];
    if (longInches.isEmpty) throw const FormatException('PDFにページがありません');

    // ページのデコード・PNG化を次ページのラスタライズと重ねて実行する
    // (直列処理をやめてパイプライン化)。同時実行数は上限を設けて、
    // ページ数の多いPDFでもメモリを使いすぎないようにする。
    const maxInFlight = 2;
    final tasks = <Future<Uint8List>>[];
    var completed = 0;
    for (var index = 0; index < longInches.length; index++) {
      final dpi = pdfRasterDpi(longInches[index]);
      final page = await Printing.raster(bytes, pages: [index], dpi: dpi).first;
      tasks.add(_encodePdfPage(page).then((encoded) {
        completed++;
        onProgress?.call(
          PdfImportProgress(
            phase: PdfImportPhase.rendering,
            completedPages: completed,
            totalPages: longInches.length,
          ),
        );
        return encoded;
      }));
      if (tasks.length >= maxInFlight) {
        await tasks[tasks.length - maxInFlight];
      }
    }
    return Future.wait(tasks);
  }

  static const _pdfChannel = MethodChannel('study_app/pdf');

  /// 端末の描画(ios/Runner/PdfPageRenderer.swift)でページを画像にする。
  /// 使えない環境(Web・テスト・古いアプリ)ではnullを返し、従来の方法にする。
  Future<List<Uint8List>?> _fromPdfNative(
    Uint8List bytes,
    ValueChanged<PdfImportProgress>? onProgress,
  ) async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.iOS &&
            defaultTargetPlatform != TargetPlatform.macOS)) {
      return null;
    }
    final Map<Object?, Object?>? opened;
    try {
      opened = await _pdfChannel
          .invokeMapMethod<Object?, Object?>('open', {'bytes': bytes});
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      if (error.code == 'locked_pdf') {
        throw const FormatException('鍵のかかったPDFは読み込めません');
      }
      debugPrint('Native PDF open failed: $error');
      return null;
    }
    final token = opened?['token'] as String?;
    final count = (opened?['pages'] as num?)?.toInt() ?? 0;
    if (token == null) return null;
    if (count == 0) throw const FormatException('PDFにページがありません');
    try {
      final pages = List<Uint8List?>.filled(count, null);
      var next = 0;
      var completed = 0;
      // 同時に描くページ数(CPUのコアを使う。1ページ40MBほど使うので4まで)。
      final workers = (Platform.numberOfProcessors - 1).clamp(2, 4);
      Future<void> worker() async {
        while (next < count) {
          final index = next++;
          final data = await _pdfChannel.invokeMethod<Uint8List>('renderPage', {
            'token': token,
            'index': index,
            'longSide': _pdfLongSide,
            'minDpi': _pdfMinDpi,
            'maxDpi': _pdfMaxDpi,
            'pngLimit': _pdfPngLimit,
          });
          if (data == null) throw StateError('PDFページを画像化できませんでした');
          pages[index] = data;
          completed++;
          onProgress?.call(PdfImportProgress(
            phase: PdfImportPhase.rendering,
            completedPages: completed,
            totalPages: count,
          ));
        }
      }

      await Future.wait([for (var i = 0; i < workers; i++) worker()]);
      return [for (final page in pages) page!];
    } on MissingPluginException {
      return null;
    } finally {
      unawaited(_pdfChannel.invokeMethod<void>(
          'close', {'token': token}).catchError((Object _) {}));
    }
  }

  /// 長辺がlongInchesインチのページを画像にするときの解像度。
  @visibleForTesting
  static double pdfRasterDpi(double longInches) {
    if (longInches <= 0) return _pdfMinDpi;
    return (_pdfLongSide / longInches).clamp(_pdfMinDpi, _pdfMaxDpi);
  }

  /// URLやテキスト共有を、画像ページとして保存できる白背景のページへ変換する。
  /// 長文は約1000文字ごとに複数ページへ分割し、共有内容を切り捨てない。
  Future<List<Uint8List>> textPages(
    String text, {
    String title = '共有されたテキスト',
  }) async {
    final normalized = text.replaceAll('\r\n', '\n').trim();
    if (normalized.isEmpty) throw const FormatException('テキストが空です');
    // \f はページの区切り(英文和訳の問題ノートなど、1題1ページにしたいとき)。
    final chunks = [
      for (final section in normalized.split('\f'))
        if (section.trim().isNotEmpty) ..._splitTextIntoPages(section.trim()),
    ];
    final pageCount = chunks.length;
    final pages = <Uint8List>[];
    for (var pageIndex = 0; pageIndex < pageCount; pageIndex++) {
      pages.add(await _textPageBytes(
        chunks[pageIndex],
        title: title,
        pageNumber: pageIndex + 1,
        pageCount: pageCount,
      ));
    }
    return pages;
  }

  /// 改行が多いテキストでも末尾をellipsisで失わないよう、
  /// 実際のTextPainterの行数を使って1ページずつ分割する。
  List<String> _splitTextIntoPages(String text) {
    final codePoints = text.runes.toList(growable: false);
    final chunks = <String>[];
    var start = 0;
    while (start < codePoints.length) {
      // 一度にレイアウトする文字数を抑え、極端に長い共有でも
      // UI isolateを長時間塞がない。
      final upper = (start + 1200).clamp(0, codePoints.length);
      var low = start + 1;
      var high = upper;
      var best = low;
      while (low <= high) {
        final middle = (low + high) >> 1;
        final candidate = String.fromCharCodes(
          codePoints.sublist(start, middle),
        );
        if (_fitsSharedTextPage(candidate)) {
          best = middle;
          low = middle + 1;
        } else {
          high = middle - 1;
        }
      }
      chunks.add(String.fromCharCodes(codePoints.sublist(start, best)));
      start = best;
    }
    return chunks;
  }

  bool _fitsSharedTextPage(String text) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: _sharedTextStyle),
      maxLines: 27,
      ellipsis: '…',
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 1360);
    return !painter.didExceedMaxLines;
  }

  static const _sharedTextStyle = TextStyle(
    color: ui.Color(0xFF2C2C2E),
    fontSize: 42,
    height: 1.48,
  );

  Future<Uint8List> _textPageBytes(
    String text, {
    required String title,
    required int pageNumber,
    required int pageCount,
  }) async {
    const width = 1600.0;
    const height = 2100.0;
    const horizontalPadding = 120.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder)
      ..drawRect(
        const ui.Rect.fromLTWH(0, 0, width, height),
        ui.Paint()..color = const ui.Color(0xFFFFFFFF),
      );

    final titlePainter = TextPainter(
      text: TextSpan(
        text: title,
        style: const TextStyle(
          color: ui.Color(0xFF1C1C1E),
          fontSize: 66,
          fontWeight: FontWeight.w700,
          height: 1.15,
        ),
      ),
      maxLines: 2,
      ellipsis: '…',
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: width - horizontalPadding * 2);
    titlePainter.paint(canvas, const ui.Offset(horizontalPadding, 110));

    final bodyTop = 150 + titlePainter.height;
    final bodyPainter = TextPainter(
      text: TextSpan(
        text: text,
        style: _sharedTextStyle,
      ),
      maxLines: 27,
      ellipsis: '…',
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: width - horizontalPadding * 2);
    bodyPainter.paint(canvas, ui.Offset(horizontalPadding, bodyTop));

    if (pageCount > 1) {
      final numberPainter = TextPainter(
        text: TextSpan(
          text: '$pageNumber / $pageCount',
          style: const TextStyle(
            color: ui.Color(0xFF8E8E93),
            fontSize: 30,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      numberPainter.paint(
        canvas,
        ui.Offset(width - horizontalPadding - numberPainter.width, 2020),
      );
    }

    final picture = recorder.endRecording();
    final rendered = await picture.toImage(width.toInt(), height.toInt());
    picture.dispose();
    try {
      final data = await rendered.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw StateError('テキストページを生成できませんでした');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      rendered.dispose();
    }
  }

  /// raster済みページを画像にする。文字がにじまないようPNGにするが、
  /// 写真やスキャンで大きくなりすぎるページだけ高画質JPEGにする。
  Future<Uint8List> _encodePdfPage(PdfRaster page) async {
    final rendered = await page.toImage();
    try {
      final data = await rendered.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw StateError('PDFページを画像化できませんでした');
      final png =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      if (png.length <= _pdfPngLimit) return png;
      return await compute(_pngToJpeg, png);
    } finally {
      rendered.dispose();
    }
  }

  /// 白紙・罫線・方眼などのノートページを生成する。
  Future<List<Uint8List>> notebookPage(NotebookPageTemplate template) async {
    return [await notebookPageBytes(template)];
  }

  /// 既存ページの背景差し替えにも使えるよう、任意サイズで1枚生成する。
  Future<Uint8List> notebookPageBytes(
    NotebookPageTemplate template, {
    double width = 1600,
    double height = 2100,
    NotebookPaper paper = NotebookPaper.white,
  }) async {
    final w = width.round().clamp(320, 4096).toDouble();
    final h = height.round().clamp(320, 4096).toDouble();
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);

    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, w, h),
      ui.Paint()..color = ui.Color(paper.background),
    );

    final spacing =
        template.spacingMm.clamp(4.0, 20.0).toDouble() * (w / 210.0);
    final linePaint = ui.Paint()
      ..color = ui.Color(paper.line)
      ..strokeWidth = 1.5;
    final dotPaint = ui.Paint()..color = ui.Color(paper.dot);

    void drawHorizontalLines() {
      for (var y = spacing; y < h; y += spacing) {
        canvas.drawLine(
            ui.Offset.zero.translate(0, y), ui.Offset(w, y), linePaint);
      }
    }

    void drawVerticalLines() {
      for (var x = spacing; x < w; x += spacing) {
        canvas.drawLine(ui.Offset(x, 0), ui.Offset(x, h), linePaint);
      }
    }

    switch (template.style) {
      case NotebookPageStyle.blank:
        break;
      case NotebookPageStyle.horizontalLines:
        drawHorizontalLines();
      case NotebookPageStyle.verticalLines:
        drawVerticalLines();
      case NotebookPageStyle.grid:
        drawHorizontalLines();
        drawVerticalLines();
      case NotebookPageStyle.dotGrid:
        for (var y = spacing; y < h; y += spacing) {
          for (var x = spacing; x < w; x += spacing) {
            canvas.drawCircle(ui.Offset(x, y), 2.2, dotPaint);
          }
        }
    }

    final picture = recorder.endRecording();
    final rendered = await picture.toImage(w.toInt(), h.toInt());
    picture.dispose();
    final data = await rendered.toByteData(format: ui.ImageByteFormat.png);
    rendered.dispose();
    if (data == null) throw StateError('ノートページを生成できませんでした');
    return data.buffer.asUint8List();
  }

  Future<List<Uint8List>> blankPage() => notebookPage(
        const NotebookPageTemplate(style: NotebookPageStyle.blank),
      );

  /// 動作確認用のサンプルプリントを生成する(デバッグビルドのみ表示)。
  Future<List<Uint8List>> sampleImage() async {
    const w = 1600.0;
    const h = 2100.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);

    canvas.drawRect(const ui.Rect.fromLTWH(0, 0, w, h),
        ui.Paint()..color = const ui.Color(0xFFFFFFFF));

    void drawText(String text, double x, double y,
        {double size = 52,
        ui.Color color = const ui.Color(0xFF202124),
        bool bold = false}) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: color,
            fontSize: size,
            fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(x, y));
    }

    drawText('英単語テスト  No.1', 110, 100, size: 68, bold: true);
    drawText('次の英単語の意味を答えなさい。', 110, 210,
        size: 40, color: const ui.Color(0xFF5F6368));

    const words = [
      ['apple', 'りんご'],
      ['journey', '旅'],
      ['brave', '勇敢な'],
      ['increase', '増える'],
      ['decision', '決定'],
      ['environment', '環境'],
      ['patient', '我慢強い'],
      ['improve', '改善する'],
      ['knowledge', '知識'],
      ['average', '平均'],
      ['opportunity', '機会'],
      ['describe', '説明する'],
    ];

    final linePaint = ui.Paint()
      ..color = const ui.Color(0xFFDADCE0)
      ..strokeWidth = 2;

    for (var i = 0; i < words.length; i++) {
      final y = 360.0 + i * 140;
      drawText('${i + 1}.  ${words[i][0]}', 130, y);
      drawText(words[i][1], 850, y);
      canvas.drawLine(
          ui.Offset(110, y + 100), ui.Offset(w - 110, y + 100), linePaint);
    }

    final picture = recorder.endRecording();
    final img = await picture.toImage(w.toInt(), h.toInt());
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    if (data == null) return [];
    return [data.buffer.asUint8List()];
  }
}

Uint8List _pngToJpeg(Uint8List png) {
  final decoded = img.decodePng(png);
  if (decoded == null) return png;
  return img.encodeJpg(decoded, quality: 93);
}
