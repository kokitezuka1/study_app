import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/widgets/page_content_thumbnail.dart';
import 'package:study_app/widgets/page_painter.dart';

Uint8List _png() => Uint8List.fromList(
      image.encodePng(image.Image(width: 12, height: 8)),
    );

class _MemoryThumbnailRepository extends StudyRepository {
  _MemoryThumbnailRepository(this.images);

  final Map<String, Uint8List> images;

  @override
  Uint8List? imageBytes(String key) => images[key];

  @override
  Future<Uint8List?> ensureImageBytes(String key) async => images[key];
}

class _DelayedThumbnailRepository extends StudyRepository {
  final Map<String, Completer<Uint8List?>> requests = {};

  @override
  Uint8List? imageBytes(String key) => null;

  @override
  Future<Uint8List?> ensureImageBytes(String key) =>
      requests.putIfAbsent(key, Completer<Uint8List?>.new).future;
}

StudyPage _contentPage({PageLayerSettings? layerSettings}) => StudyPage(
      id: 'page',
      imageKey: 'background',
      imageWidth: 1200,
      imageHeight: 800,
      freeboardExpansion: 0.2,
      layerSettings: layerSettings,
      strokes: [
        Stroke(
          id: 'stroke',
          color: 0xFF1A73E8,
          width: 8,
          isMarker: false,
          points: const [Offset(-100, -80), Offset(1100, 760)],
        ),
      ],
      imageNotes: [
        ImageNote(
          id: 'image-note',
          rect: const Rect.fromLTWH(-80, 20, 260, 180),
          imageKey: 'inserted',
        ),
      ],
      textNotes: [
        TextNote(
          id: 'text-note',
          rect: const Rect.fromLTWH(240, 100, 420, 160),
          text: '本文メモ',
          color: 0xFF202124,
          fontSize: 56,
        ),
      ],
      stickers: [
        Sticker(
          id: 'sticker',
          rect: const Rect.fromLTWH(400, 340, 300, 180),
          color: 0xFFFFC107,
          label: '重要',
        ),
      ],
      questionMarkers: [
        QuestionMarker(
          id: 'question',
          rect: const Rect.fromLTWH(760, 420, 260, 160),
          question: '後で確認',
        ),
      ],
    );

Future<void> _pumpThumbnail(
  WidgetTester tester, {
  required StudyRepository repository,
  required StudyPage page,
  int revision = 0,
  bool settle = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 260,
            height: 220,
            child: PageContentThumbnail(
              key: const ValueKey('preview'),
              repository: repository,
              page: page,
              revision: revision,
            ),
          ),
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

void main() {
  testWidgets('サムネイルでも、手書きの線は取り込み画像の上に描かれる', (tester) async {
    final repository = _MemoryThumbnailRepository({
      'background': _png(),
      'inserted': _png(),
    });
    await _pumpThumbnail(tester, repository: repository, page: _contentPage());
    final widgets = tester.allWidgets.toList();
    final image = widgets.indexWhere((w) =>
        w.key == const ValueKey('thumbnail-image-note-image-note:inserted'));
    final strokes = widgets.indexWhere((w) =>
        w is CustomPaint &&
        w.painter is PagePainter &&
        (w.painter as PagePainter).strokes.isNotEmpty);
    final text = widgets.indexWhere(
        (w) => w.key == const ValueKey('thumbnail-text-note-text-note'));
    expect(image, greaterThanOrEqualTo(0));
    expect(strokes, greaterThan(image));
    expect(text, greaterThan(strokes), reason: 'テキストは線の上のまま');
  });

  testWidgets('元画像以外のページ内容と拡張領域もサムネイルに反映する', (tester) async {
    final repository = _MemoryThumbnailRepository({
      'background': _png(),
      'inserted': _png(),
    });
    final page = _contentPage();

    await _pumpThumbnail(
      tester,
      repository: repository,
      page: page,
      revision: 7,
    );

    expect(
      find.byKey(const ValueKey('page-thumbnail-background-background')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('thumbnail-image-note-image-note:inserted')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('thumbnail-text-note-text-note')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('thumbnail-sticker-sticker')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('thumbnail-question-question')),
      findsOneWidget,
    );
    expect(find.text('本文メモ'), findsOneWidget);
    expect(find.text('重要'), findsOneWidget);

    final pagePaint = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((widget) => widget.painter)
        .whereType<PagePainter>()
        .single;
    expect(pagePaint.image, isNull);
    expect(pagePaint.imageSize, const Size(1200, 800));
    expect(pagePaint.strokes, same(page.strokes));
    expect(pagePaint.revision, 7);
    expect(tester.takeException(), isNull);
  });

  testWidgets('非表示レイヤーはサムネイルに混ぜない', (tester) async {
    final repository = _MemoryThumbnailRepository({
      'background': _png(),
      'inserted': _png(),
    });
    final page = _contentPage(
      layerSettings: PageLayerSettings(
        visible: {
          for (final layer in PageLayer.values) layer: false,
        },
      ),
    );

    await _pumpThumbnail(tester, repository: repository, page: page);

    expect(
      find.byKey(const ValueKey('page-thumbnail-background-background')),
      findsNothing,
    );
    expect(find.text('本文メモ'), findsNothing);
    expect(find.text('重要'), findsNothing);
    expect(
      find.byKey(const ValueKey('thumbnail-image-note-image-note:inserted')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('thumbnail-question-question')),
      findsNothing,
    );
    final pagePaint = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((widget) => widget.painter)
        .whereType<PagePainter>()
        .single;
    expect(pagePaint.strokes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('遅く完了した別ページの画像でサムネイルを上書きしない', (tester) async {
    final repository = _DelayedThumbnailRepository();
    final first = StudyPage(
      id: 'first',
      imageKey: 'first-image',
      imageWidth: 1200,
      imageHeight: 800,
    );
    final second = StudyPage(
      id: 'second',
      imageKey: 'second-image',
      imageWidth: 1200,
      imageHeight: 800,
    );

    await _pumpThumbnail(
      tester,
      repository: repository,
      page: first,
      settle: false,
    );
    await _pumpThumbnail(
      tester,
      repository: repository,
      page: second,
      settle: false,
    );

    repository.requests['first-image']!.complete(_png());
    await tester.pump();
    expect(
      find.byKey(const ValueKey('page-thumbnail-background-first-image')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('page-thumbnail-background-second-image')),
      findsNothing,
    );

    repository.requests['second-image']!.complete(_png());
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('page-thumbnail-background-second-image')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
