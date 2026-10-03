import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../data/import_service.dart';
import '../data/notebook_template.dart';

Future<NotebookPageTemplate?> showNotebookTemplateSheet(
  BuildContext context, {
  NotebookPageTemplate initial = const NotebookPageTemplate(
    style: NotebookPageStyle.blank,
  ),
}) {
  return showModalBottomSheet<NotebookPageTemplate>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _NotebookTemplateSheet(initial: initial),
  );
}

/// 取り込み元の選択シートを表示して画像を取得する。
/// キャンセル時は空リストを返す。
/// [onZipImport]を渡すと「共有されたプリント(zip)を読み込む」を表示し、
/// 選択時はシートを閉じてコールバックを呼ぶ(戻り値は空リスト)。
Future<List<Uint8List>> pickImages(BuildContext context, ImportService service,
    {VoidCallback? onZipImport,
    VoidCallback? onFreeboard,
    String sheetTitle = 'ページを追加'}) async {
  final choice = await showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.82,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 8),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  sheetTitle,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            if (onFreeboard != null)
              ListTile(
                leading: const Icon(Icons.all_out),
                title: const Text('フリーボード'),
                subtitle: const Text('書くほど上下左右に広がる、無限のボード'),
                onTap: () => Navigator.pop(sheetContext, 8),
              ),
            ListTile(
              leading: const Icon(Icons.note_add_outlined),
              title: const Text('白紙・罫線入りページを作成'),
              subtitle: const Text('白紙・横罫・縦罫・方眼・ドット方眼'),
              onTap: () => Navigator.pop(sheetContext, 4),
            ),
            if (service.scannerAvailable)
              ListTile(
                leading: const Icon(Icons.document_scanner_outlined),
                title: const Text('スキャナで取り込む'),
                subtitle: const Text('輪郭を自動検出して補正します。複数ページ連続スキャン可'),
                onTap: () => Navigator.pop(sheetContext, 5),
              ),
            if (service.cameraAvailable)
              ListTile(
                leading: const Icon(Icons.photo_camera),
                title: const Text('カメラで撮影'),
                onTap: () => Navigator.pop(sheetContext, 0),
              ),
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: const Text('写真・ファイルから選ぶ'),
              subtitle: const Text('複数選択できます'),
              onTap: () => Navigator.pop(sheetContext, 1),
            ),
            ListTile(
              leading: const Icon(Icons.auto_fix_high_rounded),
              title: const Text('写真をスキャン補正して取り込む'),
              subtitle: const Text('余白・傾き・影・コントラストを自動調整'),
              onTap: () => Navigator.pop(sheetContext, 7),
            ),
            ListTile(
              leading: const Icon(Icons.picture_as_pdf_outlined),
              title: const Text('PDFから読み込む'),
              subtitle: const Text('各ページを画像として取り込みます'),
              onTap: () => Navigator.pop(sheetContext, 3),
            ),
            if (onZipImport != null)
              ListTile(
                leading: const Icon(Icons.unarchive_outlined),
                title: const Text('共有されたプリント(zip)を読み込む'),
                subtitle: const Text('他の端末から送られたプリントを復元します'),
                onTap: () => Navigator.pop(sheetContext, 6),
              ),
            if (kDebugMode)
              ListTile(
                leading: const Icon(Icons.science),
                title: const Text('サンプルプリントで試す'),
                subtitle: const Text('動作確認用(デバッグ時のみ)'),
                onTap: () => Navigator.pop(sheetContext, 2),
              ),
          ],
        ),
      ),
    ),
  );

  try {
    switch (choice) {
      case 0:
        return await service.fromCamera();
      case 1:
        return await service.fromGallery();
      case 2:
        return await service.sampleImage();
      case 3:
        if (!context.mounted) return [];
        return await _importPdfWithProgress(context, service);
      case 4:
        if (!context.mounted) return [];
        final template = await showNotebookTemplateSheet(context);
        if (template == null) return [];
        return await service.notebookPage(template);
      case 5:
        return await service.fromScanner();
      case 6:
        onZipImport?.call();
        return [];
      case 8:
        onFreeboard?.call();
        return [];
      case 7:
        final images = await service.fromGallery();
        if (images.isEmpty || !context.mounted) return images;
        return await _correctScansWithProgress(context, service, images);
      default:
        return [];
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('取り込みに失敗しました: $e')),
      );
    }
    return [];
  }
}

Future<List<Uint8List>> _correctScansWithProgress(
  BuildContext context,
  ImportService service,
  List<Uint8List> images,
) async {
  final progress = ValueNotifier(0);
  final dialog = showDialog<void>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: ValueListenableBuilder<int>(
          valueListenable: progress,
          builder: (context, completed, _) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(width: 16),
              Flexible(
                child: Text(completed == 0
                    ? 'スキャンを自動補正しています…'
                    : '$completed / ${images.length} ページ補正しました'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  try {
    return await service.correctScans(
      images,
      onProgress: (completed) => progress.value = completed,
    );
  } finally {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    await dialog;
    progress.dispose();
  }
}

Future<List<Uint8List>> _importPdfWithProgress(
  BuildContext context,
  ImportService service,
) async {
  final progress = ValueNotifier(
    const PdfImportProgress(phase: PdfImportPhase.reading),
  );
  Future<void>? dialogFuture;
  var dialogVisible = false;

  void updateProgress(PdfImportProgress next) {
    progress.value = next;
    if (dialogVisible || !context.mounted) return;
    dialogVisible = true;
    dialogFuture = showDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: false,
      builder: (_) => _PdfImportProgressDialog(progress: progress),
    );
  }

  try {
    return await service.fromPdf(onProgress: updateProgress);
  } finally {
    if (dialogVisible && context.mounted) {
      Navigator.of(context, rootNavigator: true).pop();
      await dialogFuture;
    }
    progress.dispose();
  }
}

class _PdfImportProgressDialog extends StatelessWidget {
  const _PdfImportProgressDialog({required this.progress});

  final ValueListenable<PdfImportProgress> progress;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: AlertDialog(
        content: ValueListenableBuilder<PdfImportProgress>(
          valueListenable: progress,
          builder: (context, value, _) {
            final message = switch (value.phase) {
              PdfImportPhase.reading => 'PDFを読み込んでいます…',
              PdfImportPhase.rendering when value.completedPages == 0 =>
                'ページを高速変換しています…',
              PdfImportPhase.rendering => '${value.completedPages}ページ変換しました',
            };
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                const SizedBox(width: 16),
                Flexible(child: Text(message)),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _NotebookTemplateSheet extends StatefulWidget {
  const _NotebookTemplateSheet({required this.initial});

  final NotebookPageTemplate initial;

  @override
  State<_NotebookTemplateSheet> createState() => _NotebookTemplateSheetState();
}

class _NotebookTemplateSheetState extends State<_NotebookTemplateSheet> {
  late NotebookPageStyle _style;
  late double _spacingMm;

  @override
  void initState() {
    super.initState();
    _style = widget.initial.style;
    _spacingMm = widget.initial.spacingMm;
  }

  @override
  Widget build(BuildContext context) {
    final template = NotebookPageTemplate(
      style: _style,
      spacingMm: _spacingMm,
    );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'ノートページを作成',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            Text(
              '新しいノートにも、今開いているノートへのページ追加にも使えます。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final style in NotebookPageStyle.values)
                  ChoiceChip(
                    label: Text(style.label),
                    selected: _style == style,
                    onSelected: (_) => setState(() => _style = style),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Center(
              child: Container(
                width: 190,
                height: 250,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.14),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: CustomPaint(
                  painter: _NotebookTemplatePreviewPainter(template),
                ),
              ),
            ),
            if (template.usesSpacing) ...[
              const SizedBox(height: 18),
              Row(
                children: [
                  const Text('線の間隔'),
                  const Spacer(),
                  Text('${_spacingMm.round()} mm'),
                ],
              ),
              Slider(
                value: _spacingMm,
                min: 4,
                max: 20,
                divisions: 16,
                label: '${_spacingMm.round()} mm',
                onChanged: (value) => setState(() => _spacingMm = value),
              ),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('キャンセル'),
                ),
                const Spacer(),
                FilledButton.icon(
                  onPressed: () => Navigator.pop(context, template),
                  icon: const Icon(Icons.add),
                  label: const Text('1ページ追加'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _NotebookTemplatePreviewPainter extends CustomPainter {
  const _NotebookTemplatePreviewPainter(this.template);

  final NotebookPageTemplate template;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final spacing =
        size.width * template.spacingMm.clamp(4.0, 20.0).toDouble() / 210.0;
    final linePaint = Paint()
      ..color = const Color(0xFFD6DFEA)
      ..strokeWidth = 0.8;

    void horizontal() {
      for (var y = spacing; y < size.height; y += spacing) {
        canvas.drawLine(Offset(0, y), Offset(size.width, y), linePaint);
      }
    }

    void vertical() {
      for (var x = spacing; x < size.width; x += spacing) {
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), linePaint);
      }
    }

    switch (template.style) {
      case NotebookPageStyle.blank:
        break;
      case NotebookPageStyle.horizontalLines:
        horizontal();
      case NotebookPageStyle.verticalLines:
        vertical();
      case NotebookPageStyle.grid:
        horizontal();
        vertical();
      case NotebookPageStyle.dotGrid:
        final dotPaint = Paint()..color = const Color(0xFFB8C5D5);
        for (var y = spacing; y < size.height; y += spacing) {
          for (var x = spacing; x < size.width; x += spacing) {
            canvas.drawCircle(Offset(x, y), 0.9, dotPaint);
          }
        }
    }
  }

  @override
  bool shouldRepaint(_NotebookTemplatePreviewPainter oldDelegate) =>
      template.style != oldDelegate.template.style ||
      template.spacingMm != oldDelegate.template.spacingMm;
}
