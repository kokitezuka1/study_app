import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:study_app/data/import_service.dart';
import 'package:study_app/data/ios_integration_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/data/shared_content_import_service.dart';
import 'package:study_app/models/models.dart';

class _MemoryRepository extends StudyRepository {
  _MemoryRepository([Map<String, StudyDocument>? initial])
      : documents = {...?initial};

  final Map<String, StudyDocument> documents;
  final Map<String, Uint8List> images = {};
  final List<String> deletedImageKeys = [];
  int _nextImage = 0;

  @override
  StudyDocument? documentById(String id) => documents[id];

  @override
  Future<String> saveImage(Uint8List bytes, {bool sync = true}) async {
    final key = 'shared-image-${++_nextImage}';
    images[key] = Uint8List.fromList(bytes);
    return key;
  }

  @override
  Future<void> deleteImage(String key) async {
    deletedImageKeys.add(key);
    images.remove(key);
  }

  @override
  Future<void> save(StudyDocument doc) async {
    documents[doc.id] = doc;
  }
}

class _RecordingImportService extends ImportService {
  _RecordingImportService(this.outputPng);

  final Uint8List outputPng;
  Uint8List? receivedPdfBytes;
  final List<({String text, String title})> receivedTexts = [];

  @override
  Future<List<Uint8List>> fromPdfBytes(
    Uint8List bytes, {
    ValueChanged<PdfImportProgress>? onProgress,
  }) async {
    receivedPdfBytes = Uint8List.fromList(bytes);
    return [outputPng];
  }

  @override
  Future<List<Uint8List>> textPages(
    String text, {
    String title = '共有されたテキスト',
  }) async {
    receivedTexts.add((text: text, title: title));
    return [outputPng];
  }
}

Uint8List _testPng({int width = 3, int height = 2}) => Uint8List.fromList(
      image.encodePng(image.Image(width: width, height: height)),
    );

StudyDocument _document(String id) {
  final now = DateTime.utc(2026, 7, 19);
  return StudyDocument(
    id: id,
    title: '既存ノート',
    subject: '英語',
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('共有PDFのファイルを生バイトのまま共通PDF変換経路へ渡す', () async {
    final directory = await Directory.systemTemp.createTemp('shared-pdf-test');
    addTearDown(() => directory.delete(recursive: true));
    final pdfBytes = Uint8List.fromList([
      0x25,
      0x50,
      0x44,
      0x46,
      0x2D,
      0x31,
      0x2E,
      0x37,
      0x0A,
      0x00,
      0xFF,
    ]);
    final pdf = File('${directory.path}/worksheet.pdf');
    await pdf.writeAsBytes(pdfBytes, flush: true);
    final repository = _MemoryRepository();
    final importer = _RecordingImportService(_testPng());
    final service = SharedContentImportService(
      repository: repository,
      importService: importer,
    );

    final result = await service.importBatch([
      SharedInboxItem(
        id: 'pdf-1',
        batchId: 'batch-1',
        type: SharedInboxItemType.pdf,
        path: pdf.uri.toString(),
        name: 'worksheet.pdf',
      ),
    ]);

    expect(importer.receivedPdfBytes, pdfBytes);
    expect(result.completedItemIds, ['pdf-1']);
    expect(result.failures, isEmpty);
    expect(result.addedPageCount, 1);
    expect(result.document!.title, 'worksheet');
    expect(result.document!.pages.single.imageWidth, 3);
    expect(result.document!.pages.single.imageHeight, 2);
    expect(repository.images.values.single, _testPng());
  });

  test('URLとテキストを白背景ページ化し、検索用本文もページへ保持する', () async {
    final repository = _MemoryRepository();
    final importer = _RecordingImportService(_testPng(width: 4, height: 5));
    final service = SharedContentImportService(
      repository: repository,
      importService: importer,
    );

    final result = await service.importBatch(const [
      SharedInboxItem(
        id: 'url-1',
        batchId: 'batch-1',
        type: SharedInboxItemType.url,
        url: ' https://example.com/lesson ',
      ),
      SharedInboxItem(
        id: 'text-1',
        batchId: 'batch-1',
        type: SharedInboxItemType.text,
        text: ' 共有された本文 ',
        name: '授業メモ',
      ),
    ]);

    expect(importer.receivedTexts, [
      (text: 'https://example.com/lesson', title: 'example.com'),
      (text: '共有された本文', title: '授業メモ'),
    ]);
    expect(result.completedItemIds, ['url-1', 'text-1']);
    expect(result.document!.pages, hasLength(2));
    expect(
      result.document!.pages.map((page) => page.extractedText),
      ['https://example.com/lesson', '共有された本文'],
    );
    expect(
      result.document!.pages.map((page) => (page.imageWidth, page.imageHeight)),
      [(4.0, 5.0), (4.0, 5.0)],
    );
  });

  test('指定された共有先が削除済みなら別ノートへ混ぜず新規作成する', () async {
    final unrelated = _document('unrelated-note');
    final repository = _MemoryRepository({unrelated.id: unrelated});
    final importer = _RecordingImportService(_testPng());
    final service = SharedContentImportService(
      repository: repository,
      importService: importer,
    );

    final result = await service.importBatch(
      const [
        SharedInboxItem(
          id: 'text-1',
          batchId: 'batch-1',
          type: SharedInboxItemType.text,
          text: '新しいページ',
          destinationDocumentId: 'deleted-note',
          destinationTitle: '共有Inbox',
        ),
      ],
      destination: unrelated,
    );

    expect(result.createdNewDocument, isTrue);
    expect(result.document, isNot(same(unrelated)));
    expect(result.document!.id, isNot(unrelated.id));
    expect(result.document!.title, '共有Inbox');
    expect(result.document!.pages, hasLength(1));
    expect(unrelated.pages, isEmpty);
    expect(repository.documents, hasLength(2));
  });

  test('実際のテキストページ生成は白背景の1600x2100 PNGを返す', () async {
    final service = ImportService();

    final pages = await service.textPages(
      'https://example.com/lesson\n共有された本文',
      title: '共有されたリンク',
    );
    final decoded = image.decodePng(pages.single);

    expect(pages.single.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
    expect(decoded, isNotNull);
    expect(decoded!.width, 1600);
    expect(decoded.height, 2100);
    expect(decoded.getPixel(0, 0).r, 255);
    expect(decoded.getPixel(0, 0).g, 255);
    expect(decoded.getPixel(0, 0).b, 255);
    await expectLater(
      service.textPages(' \r\n '),
      throwsA(isA<FormatException>()),
    );
  });

  test('\\f でページを分ける(英文和訳の1題1ページ)', () async {
    final pages = await ImportService().textPages(
      '# (1)\nFirst sentence.\n訳：\n\f\n# (2)\nSecond sentence.\n訳：\n\f\n',
      title: '英文和訳',
    );
    expect(pages, hasLength(2));
  });
}
