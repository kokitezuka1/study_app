part of 'secretary_actions.dart';

/// PDFを画像にしたページの一覧と、一緒に読んだ文字の層・しおり。
class PdfPages {
  PdfPages(this.images, this.info);
  final List<Uint8List> images;
  final PdfImportInfo? info;
}

/// アプリの「PDFを取り込む」と同じ描画・文字の層・しおりの読み取り。
Future<PdfPages> _renderPdf(Uint8List bytes) async {
  final custom = SecretaryActions.pdfRenderer;
  if (custom != null) return custom(bytes);
  final images = await ImportService().fromPdfBytes(bytes);
  return PdfPages(images, PdfImportInfo.takeFor(images));
}

/// サーバーのファイル置き場から PDF を取る(無い・空なら [ActionError])。
Future<Uint8List> _downloadPdf(ActionContext c, String blob) async {
  Uint8List? bytes;
  try {
    bytes = await c.backend.downloadBlob(blob);
  } on ActionError {
    rethrow;
  } catch (e) {
    throw ActionError('PDF「$blob」をサーバーから取れませんでした: $e');
  }
  if (bytes == null || bytes.isEmpty) {
    throw ActionError('PDF「$blob」がサーバーのファイル置き場(blobs)に見つかりません');
  }
  return bytes;
}

/// 画像を1枚ずつ保存してページにする(数百ページでもメモリが増え続けないよう、保存し終えた画像は手放す)。
/// 失敗したら、そこまでに保存した画像を消して [ActionError]。
Future<List<StudyPage>> _savePdfPages(
    ActionContext c, List<Uint8List> images, bool sync) async {
  final pages = <StudyPage>[];
  final keys = <String>[];
  try {
    for (var i = 0; i < images.length; i++) {
      final bytes = images[i];
      var size = await imageSizeOf(bytes);
      if (size == null) {
        final img = await decodeUiImage(bytes);
        size = Size(img.width.toDouble(), img.height.toDouble());
        img.dispose();
      }
      final id = _pdfPageId(c.cmdId, i + 1);
      final key = '$id-img';
      await c.repo.saveImageWithKey(key, bytes, sync: sync);
      keys.add(key);
      pages.add(StudyPage(
          id: id,
          imageKey: key,
          imageWidth: size.width,
          imageHeight: size.height));
      try {
        images[i] = Uint8List(0);
      } catch (_) {}
    }
  } catch (e) {
    for (final k in keys) {
      try {
        await c.repo.deleteImage(k);
      } catch (_) {}
    }
    throw ActionError('PDFのページを保存できませんでした: $e');
  }
  return pages;
}

String _pdfPageId(String cmdId, int n) => '$cmdId-p$n';

/// 命令 [cmdId] が取り込んだページの id か。
bool _isPdfPageOf(String cmdId, String pageId) =>
    RegExp('^${RegExp.escape('$cmdId-p')}\\d+\$').hasMatch(pageId);

List<SecretaryAppAction> _pdfActions(
  SecretaryAppAction Function(String, String, Map<String, Map<String, dynamic>>,
          ActionHandler)
      note,
) {
  const blobArg = 'サーバーの blobs に置いた PDF のキー(blob key。例: secretary/<名前>.pdf)';
  return [
    note('pdf_import',
        'サーバーに置いた PDF から、ノートを新しく作る(アプリの「PDFを取り込む」と同じ。文字の層・しおりの目次つき。数百ページは数分かかる)', {
      'blob': _spec('string', blobArg, required: true),
      'title': _spec('string', 'ノートの題', required: true),
      'folder': _spec('string', 'フォルダの道筋(英語/単語 のように。無ければ作る。省略は未分類)'),
      'subject': _spec('string', '教科'),
    }, (c, a) async {
      final blob = _s(a, 'blob')!.trim();
      final title = _s(a, 'title')!.trim();
      if (blob.isEmpty) throw ActionError('blob が空です');
      if (title.isEmpty) throw ActionError('題が空です');
      final folder = _cleanFolder(_s(a, 'folder'));
      final subject = (_s(a, 'subject') ?? '').trim();
      final id = c.newId();
      if (c.repo.documentById(id) != null) {
        // やり直し: もう取り込んである。
        return ActionPlan(
          keepSnapshot: true,
          run: () async => ActionOutcome('「$title」はすでに取り込んであります',
              data: {'id': id}),
        );
      }
      final bytes = await _downloadPdf(c, blob);
      // まだ無いフォルダのうち、いちばん上のもの(戻すときに、ここから下を消す)。
      final known = FolderStore.instance.allFolders(_docsIn(c, ''));
      String? topNew;
      final parts = folder.isEmpty ? const <String>[] : folder.split(FolderStore.separator);
      for (var n = 1; n <= parts.length; n++) {
        final path = parts.take(n).join(FolderStore.separator);
        if (!known.contains(path)) {
          topNew = path;
          break;
        }
      }
      return ActionPlan(
        capture: [
          {'t': 'doc', 'id': id},
          if (topNew != null) {'t': 'folderTree', 'path': topNew},
        ],
        run: () async {
          final rendered = await _renderPdf(bytes);
          if (rendered.images.isEmpty) {
            throw ActionError('PDFにページがありません(読めないPDFかもしれません)');
          }
          final pages = await _savePdfPages(c, rendered.images, true);
          final info = rendered.info;
          info?.applyTo(pages);
          final toc = info?.tocEntries(pages) ?? const <TocEntry>[];
          if (topNew != null) {
            var parent = '';
            for (final name in parts) {
              parent = FolderStore.instance.create(parent, name);
            }
          }
          final doc = StudyDocument(
            id: id,
            title: title,
            subject: subject,
            group: folder,
            createdAt: c.now,
            updatedAt: c.now,
            pages: pages,
            toc: toc.toList(),
            tocMeta: toc.isEmpty ? null : info!.tocMeta(pages),
          );
          await c.repo.save(doc);
          return ActionOutcome(
              'PDFから「$title」(${pages.length}ページ、目次${toc.length}件)を作りました',
              data: {
                'id': id,
                'pages': pages.length,
                'toc': toc.length,
                'folder': folder,
                if (topNew != null) 'createdFolder': topNew,
              });
        },
      );
    }),
    note('pdf_append',
        '既存のノートの最後(または指定のページの位置)に、サーバーに置いた PDF のページを足す(今のページ・書き込みは触らない)', {
      'note': _spec('string', _noteArg, required: true),
      'blob': _spec('string', blobArg, required: true),
      'at': _spec('integer', '何ページ目から入れるか(1から。省略は最後)'),
    }, (c, a) async {
      final doc = c.doc(_s(a, 'note'));
      final blob = _s(a, 'blob')!.trim();
      if (blob.isEmpty) throw ActionError('blob が空です');
      final at = _i(a, 'at');
      if (at != null && at < 1) throw ActionError('at は1以上にしてください');
      if (doc.pages.any((p) => _isPdfPageOf(c.cmdId, p.id))) {
        return ActionPlan(
          keepSnapshot: true,
          run: () async => ActionOutcome('「${doc.title}」にはすでに足してあります',
              data: {'note': doc.id}),
        );
      }
      final bytes = await _downloadPdf(c, blob);
      return ActionPlan(
        capture: [
          {'t': 'pagesAdded', 'note': doc.id, 'prefix': c.cmdId},
        ],
        run: () async {
          final rendered = await _renderPdf(bytes);
          if (rendered.images.isEmpty) {
            throw ActionError('PDFにページがありません(読めないPDFかもしれません)');
          }
          final pages = await _savePdfPages(c, rendered.images, doc.syncEnabled);
          final info = rendered.info;
          info?.applyTo(pages);
          final toc = info?.tocEntries(pages) ?? const <TocEntry>[];
          late int index;
          await c.repo.editDocument(doc.id, (d) {
            index = at == null
                ? d.pages.length
                : (at - 1).clamp(0, d.pages.length);
            d.pages.insertAll(index, pages);
            if (toc.isNotEmpty) {
              d.toc.addAll(toc);
              final meta = Map<String, dynamic>.of(d.tocMeta ?? const {});
              final based = Map<String, dynamic>.of(
                  (meta['basedOn'] as Map?)?.cast<String, dynamic>() ??
                      const {});
              based.addAll((info!.tocMeta(pages)['basedOn'] as Map).cast());
              meta['basedOn'] = based;
              meta['at'] = c.now.toIso8601String();
              d.tocMeta = meta;
            }
          });
          return ActionOutcome(
              '「${doc.title}」の ${index + 1} ページ目に、PDFの ${pages.length} ページを足しました',
              data: {
                'note': doc.id,
                'added': pages.length,
                'firstPage': index + 1,
                'pageIds': [for (final p in pages) p.id],
              });
        },
      );
    }),
  ];
}
