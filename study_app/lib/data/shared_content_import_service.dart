import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'import_service.dart';
import 'ios_integration_service.dart';
import 'repository.dart';

/// Share ExtensionがApp Groupへ渡した項目を、通常のノートと同じ形式で保存する。
///
/// 1itemごとに変換・画像保存を完結させ、成功IDだけを返す。これにより
/// native側は成功分だけを受信箱からcompleteできる。
class SharedContentImportService {
  SharedContentImportService({
    required StudyRepository repository,
    ImportService? importService,
  })  : _repository = repository,
        _importService = importService ?? ImportService();

  final StudyRepository _repository;
  final ImportService _importService;

  Future<SharedContentImportResult> importBatch(
    List<SharedInboxItem> items, {
    StudyDocument? destination,
  }) async {
    if (items.isEmpty) return const SharedContentImportResult();
    String? requestedDestinationId;
    for (final item in items) {
      if (item.destinationDocumentId != null) {
        requestedDestinationId = item.destinationDocumentId;
        break;
      }
    }
    StudyDocument? target;
    if (requestedDestinationId != null) {
      // 一覧に残った古いobjectをそのまま信用すると、別端末で削除
      // 済みのノートを復活させてしまう。必ずlocalの単一ソースで
      // 現存を確認し、削除済みなら新規ノートへ退避する。
      final persisted = _repository.documentById(requestedDestinationId);
      if (persisted != null) {
        target =
            destination?.id == requestedDestinationId ? destination : persisted;
      }
    }

    // 指定先が削除済みなら、他の既存ノートに勝手に追加せず
    // 新規ノートへフォールバックする。
    final createdNewDocument = target == null;
    final syncEnabled = target?.syncEnabled ?? true;
    final completedIds = <String>[];
    final failures = <SharedContentImportFailure>[];
    final savedPages = <StudyPage>[];
    final savedImageKeys = <String>[];

    for (final item in items) {
      final itemKeys = <String>[];
      try {
        final payloads = await _pagePayloads(item);
        if (payloads.isEmpty) throw const FormatException('取り込めるページがありません');
        final pages = <StudyPage>[];
        for (final payload in payloads) {
          final image = await decodeUiImage(payload.bytes);
          try {
            final key = await _repository.saveImage(
              payload.bytes,
              sync: syncEnabled,
            );
            itemKeys.add(key);
            pages.add(StudyPage(
              id: newId(),
              imageKey: key,
              imageWidth: image.width.toDouble(),
              imageHeight: image.height.toDouble(),
              extractedText: payload.extractedText,
            ));
          } finally {
            image.dispose();
          }
        }
        savedPages.addAll(pages);
        savedImageKeys.addAll(itemKeys);
        completedIds.add(item.id);
      } catch (error, stackTrace) {
        for (final key in itemKeys) {
          await _repository.deleteImage(key);
        }
        debugPrint(
          'Could not import shared item ${item.id}: $error\n$stackTrace',
        );
        failures.add(SharedContentImportFailure(item: item, error: error));
      }
    }

    if (savedPages.isEmpty) {
      return SharedContentImportResult(failures: failures);
    }

    final now = DateTime.now();
    target ??= StudyDocument(
      id: newId(),
      title: _documentTitle(items, now),
      subject: '',
      syncEnabled: syncEnabled,
      createdAt: now,
      updatedAt: now,
    );
    final previousPageCount = target.pages.length;
    target.pages.addAll(savedPages);
    try {
      await _repository.save(target);
    } catch (_) {
      target.pages.removeRange(previousPageCount, target.pages.length);
      for (final key in savedImageKeys) {
        await _repository.deleteImage(key);
      }
      rethrow;
    }

    return SharedContentImportResult(
      document: target,
      createdNewDocument: createdNewDocument,
      completedItemIds: completedIds,
      failures: failures,
      addedPageCount: savedPages.length,
    );
  }

  Future<List<_SharedPagePayload>> _pagePayloads(
    SharedInboxItem item,
  ) async {
    final kind = _resolvedType(item);
    switch (kind) {
      case SharedInboxItemType.image:
        return [_SharedPagePayload(await _readItemBytes(item))];
      case SharedInboxItemType.pdf:
        final pages = await _importService.fromPdfBytes(
          await _readItemBytes(item),
        );
        return [for (final page in pages) _SharedPagePayload(page)];
      case SharedInboxItemType.url:
        final value = await _textValue(item);
        final title = item.name ?? _urlTitle(value) ?? '共有されたリンク';
        final pages = await _importService.textPages(value, title: title);
        return [
          for (var index = 0; index < pages.length; index++)
            _SharedPagePayload(
              pages[index],
              // 検索用の原文は1回だけ保存し、長文共有で
              // ドキュメントJSONがページ数倍に膨らむのを防ぐ。
              extractedText: index == 0 ? value : null,
            ),
        ];
      case SharedInboxItemType.text:
        final value = await _textValue(item);
        final title = item.name ?? '共有されたテキスト';
        final pages = await _importService.textPages(value, title: title);
        return [
          for (var index = 0; index < pages.length; index++)
            _SharedPagePayload(
              pages[index],
              extractedText: index == 0 ? value : null,
            ),
        ];
      case SharedInboxItemType.file:
        throw UnsupportedError(
          '「${item.name ?? 'このファイル'}」の形式にはまだ対応していません',
        );
    }
  }

  SharedInboxItemType _resolvedType(SharedInboxItem item) {
    if (item.type != SharedInboxItemType.file) return item.type;
    final mime = item.mimeType?.toLowerCase() ?? '';
    final extension = _extensionOf(item.name ?? item.path ?? '');
    if (mime == 'application/pdf' || extension == 'pdf') {
      return SharedInboxItemType.pdf;
    }
    if (mime.startsWith('image/') || _imageExtensions.contains(extension)) {
      return SharedInboxItemType.image;
    }
    if (mime.startsWith('text/') || _textExtensions.contains(extension)) {
      return SharedInboxItemType.text;
    }
    return SharedInboxItemType.file;
  }

  Future<Uint8List> _readItemBytes(SharedInboxItem item) async {
    final path = _localPath(item.path);
    if (path == null) throw const FormatException('共有ファイルの保存先がありません');
    final file = File(path);
    if (!await file.exists()) {
      throw const FileSystemException('共有ファイルが見つかりません');
    }
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) throw const FormatException('共有ファイルが空です');
    return bytes;
  }

  Future<String> _textValue(SharedInboxItem item) async {
    final direct = item.text ?? item.url;
    if (direct != null && direct.trim().isNotEmpty) return direct.trim();
    final bytes = await _readItemBytes(item);
    final value = utf8.decode(bytes, allowMalformed: true).trim();
    if (value.isEmpty) throw const FormatException('共有テキストが空です');
    return value;
  }

  String _documentTitle(List<SharedInboxItem> items, DateTime now) {
    for (final item in items) {
      final title = item.destinationTitle?.trim();
      if (title != null && title.isNotEmpty) return title;
    }
    final first = items.first;
    final name = first.name?.trim();
    if (name != null && name.isNotEmpty) return _withoutExtension(name);
    final urlTitle = first.url == null ? null : _urlTitle(first.url!);
    if (urlTitle != null && urlTitle.isNotEmpty) return urlTitle;
    final fileName = _fileName(first.path)?.trim();
    if (fileName != null && fileName.isNotEmpty) {
      return _withoutExtension(fileName);
    }
    return '共有ノート ${now.month}/${now.day}';
  }

  String? _urlTitle(String value) {
    final uri = Uri.tryParse(value.trim());
    return uri == null || uri.host.isEmpty ? null : uri.host;
  }

  String? _localPath(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    final uri = Uri.tryParse(value);
    if (uri != null && uri.scheme == 'file') return uri.toFilePath();
    return value;
  }

  String? _fileName(String? path) {
    if (path == null || path.isEmpty) return null;
    final normalized = path.replaceAll('\\', '/');
    final segments = normalized.split('/');
    return segments.isEmpty ? null : segments.last;
  }

  String _extensionOf(String value) {
    final name = _fileName(value) ?? value;
    final dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  }

  String _withoutExtension(String value) {
    final dot = value.lastIndexOf('.');
    return dot <= 0 ? value : value.substring(0, dot);
  }

  static const _imageExtensions = {
    'jpg',
    'jpeg',
    'png',
    'heic',
    'heif',
    'gif',
    'webp',
    'bmp',
    'tif',
    'tiff',
  };

  static const _textExtensions = {
    'txt',
    'md',
    'markdown',
    'rtf',
    'csv',
    'tsv',
    'json',
    'xml',
    'html',
    'htm',
    'url',
  };
}

@immutable
class SharedContentImportFailure {
  const SharedContentImportFailure({required this.item, required this.error});

  final SharedInboxItem item;
  final Object error;

  String get message => error is UnsupportedError
      ? error.toString().replaceFirst('Unsupported operation: ', '')
      : '${item.name ?? '共有項目'}を取り込めませんでした';
}

@immutable
class SharedContentImportResult {
  const SharedContentImportResult({
    this.document,
    this.createdNewDocument = false,
    this.completedItemIds = const [],
    this.failures = const [],
    this.addedPageCount = 0,
  });

  final StudyDocument? document;
  final bool createdNewDocument;
  final List<String> completedItemIds;
  final List<SharedContentImportFailure> failures;
  final int addedPageCount;
}

class _SharedPagePayload {
  const _SharedPagePayload(this.bytes, {this.extractedText});

  final Uint8List bytes;
  final String? extractedText;
}
