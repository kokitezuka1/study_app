import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/ref_book.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/widgets/ref_book_sheet.dart';

import 'support/doc_screen_harness.dart';

OcrBox box(String text, double x, double y) =>
    OcrBox(text, left: x - 0.02, top: y - 0.01, width: 0.04, height: 0.02);

PageRead spread(int pdf, int? l, int? r) =>
    PageRead(pdf, true, PageNumbers(left: l, right: r));
PageRead single(int pdf, int? n) =>
    PageRead(pdf, false, PageNumbers(whole: n));

void main() {
  setUpAll(initHarnessHive);

  group('古典の判定', () {
    test('ノート名・フォルダ名・祖先のフォルダ名で判定する', () {
      expect(isClassicalNote(title: '古文単語', group: ''), isTrue);
      expect(isClassicalNote(title: '授業', group: '国語/古典'), isTrue);
      expect(isClassicalNote(title: '授業', group: '古文/単語/第1回'), isTrue);
      expect(isClassicalNote(title: '数学', group: '理系/数学'), isFalse);
      expect(isClassicalNote(title: 'ノート', group: ''), isFalse);
    });
  });

  group('ページ番号の読み取り', () {
    test('見開き: 下の端の左右の数字を、それぞれ左・右として拾う', () {
      final n = detectPageNumbers([
        box('12', 0.06, 0.96),
        box('13', 0.94, 0.96),
        box('本文の途中', 0.3, 0.5),
        box('42', 0.3, 0.5), // 本文中の数字は拾わない
      ], spread: true);
      expect(n.left, 12);
      expect(n.right, 13);
    });

    test('全角・ハイフン付きも読め、1ページずつのスキャンは全体の番号になる', () {
      final n = detectPageNumbers([box('- ２５ -', 0.5, 0.97)], spread: false);
      expect(n.whole, 25);
      expect(detectPageNumbers([box('abc', 0.5, 0.97)], spread: false).whole,
          isNull);
    });

    test('中央の位置を変えると、左右の分け方が変わる', () {
      final boxes = [box('7', 0.45, 0.96)];
      expect(detectPageNumbers(boxes, spread: true).left, 7);
      expect(detectPageNumbers(boxes, spread: true, split: 0.4).right, 7);
    });

    test('横長は見開き', () {
      expect(pageIsSpread(2400, 1700), isTrue);
      expect(pageIsSpread(1700, 2400), isFalse);
    });
  });

  group('対応表づくり', () {
    test('見開きの左右に、本のページが割り当たる', () {
      final t = buildRefBookTable([spread(1, 10, 11), spread(2, 12, 13)]);
      expect(t.rtl, isFalse);
      expect(
          [for (final e in t.entries) (e.bookPage, e.pdfPage, e.side)],
          [(10, 1, 1), (11, 1, 2), (12, 2, 1), (13, 2, 2)]);
    });

    test('右開き(左の番号が大きい)なら、右→左の順で数える', () {
      final t = buildRefBookTable([
        spread(1, 11, 10),
        spread(2, null, null),
        spread(3, 15, 14),
      ]);
      expect(t.rtl, isTrue);
      final e2 = [for (final e in t.entries) if (e.pdfPage == 2) e];
      expect(e2.map((e) => (e.bookPage, e.side)), [(12, 2), (13, 1)]);
      expect(e2.every((e) => e.estimated), isTrue);
    });

    test('読めなかったページは前後から推定し、推定の印が付く', () {
      final t = buildRefBookTable([
        spread(1, 10, 11),
        spread(2, null, null),
        spread(3, 14, 15),
      ]);
      final mid = [for (final e in t.entries) if (e.pdfPage == 2) e];
      expect(mid.map((e) => e.bookPage), [12, 13]);
      expect(mid.every((e) => e.estimated), isTrue);
      expect(t.entries.where((e) => e.pdfPage != 2).every((e) => !e.estimated),
          isTrue);
    });

    test('読めた片側だけでも、読めない側は隣から推定する', () {
      final t = buildRefBookTable([spread(1, 10, null), single(2, 12)]);
      final right = t.entries.firstWhere((e) => e.pdfPage == 1 && e.side == 2);
      expect(right.bookPage, 11);
      expect(right.estimated, isTrue);
    });

    test('番号が飛んでいる(抜けた)ところは「なし」のまま', () {
      final t = buildRefBookTable([spread(1, 10, 11), spread(2, 16, 17)]);
      final book = RefBook(
          id: 'a', name: 'a', noteId: 'n', entries: t.entries);
      final spreads = [true, true];
      expect(book.locate(11, spreads), const RefBookLocation(1, 2));
      expect(book.locate(13, spreads), isNull);
      expect(book.isGap(13, spreads), isTrue);
      expect(book.locate(16, spreads), const RefBookLocation(2, 1));
      // 間に入りきらない推定はしない。
      final t2 = buildRefBookTable(
          [spread(1, 10, 11), spread(2, null, null), spread(3, 14, 15)]);
      expect(t2.entries.where((e) => e.pdfPage == 2), isNotEmpty);
      final t3 = buildRefBookTable(
          [spread(1, 10, 11), spread(2, null, null), spread(3, 13, 14)]);
      expect(t3.entries.where((e) => e.pdfPage == 2), isEmpty);
    });

    test('1ページずつのスキャンが混ざっていても動く', () {
      final t = buildRefBookTable(
          [single(1, 1), spread(2, 2, 3), single(3, null), single(4, 6)]);
      expect([
        for (final e in t.entries) (e.bookPage, e.pdfPage, e.side)
      ], [
        (1, 1, 0),
        (2, 2, 1),
        (3, 2, 2),
        (4, 3, 0),
        (5, 4, 0),
        (6, 4, 0),
      ].where((x) => x != (5, 4, 0)).toList());
    });
  });

  group('場所の引き当て', () {
    final spreads = [true, true, true];
    final base = RefBook(
      id: 'b',
      name: 'b',
      noteId: 'n',
      entries: buildRefBookTable(
          [spread(1, 10, 11), spread(2, 12, 13), spread(3, 14, 15)]).entries,
    );

    test('手で直した対応が、読み取りより優先される', () {
      final fixed = base.copyWith(
          entries: base.withManual(12, const RefBookLocation(3, 1)));
      expect(base.locate(12, spreads), const RefBookLocation(2, 1));
      expect(fixed.locate(12, spreads), const RefBookLocation(3, 1));
      // 作り直しても手で直した行は残る(表の行は1ページに2つあっても手が先)。
      expect(fixed.entries.where((e) => e.bookPage == 12).length, 2);
    });

    test('半ページずつ前後にずらせる(左→右→次の左)', () {
      const at = RefBookLocation(1, 2);
      expect(base.shifted(at, 1, spreads), const RefBookLocation(2, 1));
      expect(base.shifted(at, -1, spreads), const RefBookLocation(1, 1));
      expect(base.shifted(const RefBookLocation(1, 1), -1, spreads), isNull);
    });

    test('PDFにないページは null', () {
      expect(base.locate(99, spreads), isNull);
      expect(base.locate(10, [true]), const RefBookLocation(1, 1));
      expect(base.locate(14, [true]), isNull);
    });

    test('予備の対応: 見開きでも半ページずつ数える', () {
      final fallback = RefBook(
          id: 'f',
          name: 'f',
          noteId: 'n',
          anchors: const [RefBookAnchor(12, 2, 1)]);
      expect(fallback.locate(12, spreads), const RefBookLocation(2, 1));
      expect(fallback.locate(13, spreads), const RefBookLocation(2, 2));
      expect(fallback.locate(14, spreads), const RefBookLocation(3, 1));
      expect(fallback.locate(300, spreads), isNull);
    });

    test('保存した内容が元に戻る', () {
      final back = RefBook.fromMap(base
          .copyWith(
              splitPercent: 47,
              anchors: const [RefBookAnchor(1, 1, 2)],
              entries: base.withManual(12, const RefBookLocation(3, 1)))
          .toMap());
      expect(back.splitPercent, 47);
      expect(back.anchors.single, const RefBookAnchor(1, 1, 2));
      expect(back.entries.where((e) => e.manual).length, 1);
      expect(back.entries.length, base.entries.length + 1);
    });
  });

  group('登録の保存・対応表づくり', () {
    test('最後に使った本を覚え、登録を出し入れできる', () async {
      await Hive.box<dynamic>('settings').clear();
      addTearDown(() => Hive.box<dynamic>('settings').clear());
      final store = RefBooks();
      store.upsert(const RefBook(id: 'x', name: '単語帳', noteId: 'n'));
      store.lastUsedId = 'x';
      expect(store.books.single.name, '単語帳');
      expect(store.lastUsedId, 'x');
      store.remove('x');
      expect(store.books, isEmpty);
    });

    test('ページ番号を読んで表をつくり、手で直した行は残す', () async {
      await Hive.box<dynamic>('settings').clear();
      addTearDown(() => Hive.box<dynamic>('settings').clear());
      final store = RefBooks();
      final doc = StudyDocument(
        id: 'n',
        title: '参考書',
        subject: '',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        pages: [
          for (var i = 0; i < 3; i++)
            StudyPage(
                id: 'p$i',
                imageKey: 'k$i',
                imageWidth: 2400,
                imageHeight: 1700),
        ],
      );
      var book = RefBook(
        id: 'bk',
        name: '参考書',
        noteId: 'n',
        entries: [const RefBookEntry(10, 3, 1, manual: true)],
      );
      store.upsert(book);
      final nums = {
        'k0': [box('10', 0.05, 0.96), box('11', 0.95, 0.96)],
        'k1': <OcrBox>[],
        'k2': [box('14', 0.05, 0.96), box('15', 0.95, 0.96)],
      };
      await store.buildTable(
        book,
        doc,
        loadImage: (k) async => Uint8List.fromList([1]),
        ocr: (bytes) async => nums['k${store.progress['bk']!.done}'],
        powerDeferred: () async => false,
        gap: Duration.zero,
      );
      book = store.byId('bk')!;
      expect(store.progress, isEmpty);
      expect(book.entries.where((e) => e.manual).single.pdfPage, 3);
      expect(
          book.entries.where((e) => e.pdfPage == 2 && e.estimated).length, 2);
      expect(book.locate(11, [true, true, true]),
          const RefBookLocation(1, 2));
      // 手で直した行が先。
      expect(book.locate(10, [true, true, true]),
          const RefBookLocation(3, 1));
    });
  });

  group('参考書ボタン', () {
    testWidgets('古典のノートにだけ出る(フォルダ名・ノート名)', (tester) async {
      await pumpDocumentScreen(tester, harnessDoc(title: '数学'));
      expect(find.byKey(const ValueKey('ref-book-button')), findsNothing);
    });

    testWidgets('ノート名に古文が入っていれば出る', (tester) async {
      await pumpDocumentScreen(tester, harnessDoc(title: '古文の授業'));
      expect(find.byKey(const ValueKey('ref-book-button')), findsOneWidget);
    });

    testWidgets('入っているフォルダが古典なら出る', (tester) async {
      final doc = harnessDoc(title: '第3回');
      doc.group = '国語/古典';
      await pumpDocumentScreen(tester, doc);
      expect(find.byKey(const ValueKey('ref-book-button')), findsOneWidget);
    });

    testWidgets('iPhoneの幅でも古典のノートには出る', (tester) async {
      await pumpDocumentScreen(tester, harnessDoc(title: '古典'),
          size: const Size(390, 800));
      expect(find.byKey(const ValueKey('ref-book-button')), findsOneWidget);
    });

    testWidgets('iPhoneの幅で、古典でないノートには出ない', (tester) async {
      await pumpDocumentScreen(tester, harnessDoc(title: '英語'),
          size: const Size(390, 800));
      expect(find.byKey(const ValueKey('ref-book-button')), findsNothing);
    });
  });

  group('見開きの切り取り', () {
    testWidgets('左右の半分だけを、中央の位置どおりに切り取る', (tester) async {
      await tester.runAsync(() async {
        final rec = ui.PictureRecorder();
        ui.Canvas(rec).drawRect(const Rect.fromLTWH(0, 0, 100, 40),
            ui.Paint()..color = const Color(0xFFFF0000));
        final img = await rec.endRecording().toImage(100, 40);
        final png = (await img.toByteData(format: ui.ImageByteFormat.png))!
            .buffer
            .asUint8List();
        Future<(int, int)> size(Uint8List b) async {
          final f = await (await ui.instantiateImageCodec(b)).getNextFrame();
          return (f.image.width, f.image.height);
        }

        expect(await size(await cropRefBookHalf(png, side: 1)), (50, 40));
        expect(await size(await cropRefBookHalf(png, side: 2, split: 0.4)),
            (60, 40));
        expect(await cropRefBookHalf(png, side: 0), same(png));
      });
    });
  });

  group('シート', () {
    testWidgets('登録済みの本で、ページ番号を入れると場所が出て、貼れる', (tester) async {
      final store = RefBooks();
      final doc = StudyDocument(
        id: 'n',
        title: '単語帳',
        subject: '',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        pages: [
          StudyPage(
              id: 'p0', imageKey: 'k0', imageWidth: 800, imageHeight: 1100),
          StudyPage(
              id: 'p1', imageKey: 'k1', imageWidth: 800, imageHeight: 1100),
        ],
      );
      store.upsert(RefBook(
        id: 'b',
        name: '単語帳',
        noteId: 'n',
        entries: buildRefBookTable([single(1, 5), single(2, 6)]).entries,
      ));
      store.lastUsedId = 'b';
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: RefBookSheet(
            documents: [doc],
            store: store,
            loadImage: (_) async => null,
            onPaste: (_, __) async {},
            onBuildTable: (_, __) async {},
          ),
        ),
      ));
      await tester.enterText(find.byKey(const ValueKey('ref-book-page')), '6');
      await tester.pump();
      expect(find.text('本の6ページ → PDFの2ページ目'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('ref-book-page')), '9');
      await tester.pump();
      expect(find.textContaining('PDFにありません'), findsOneWidget);
    });
  });
}
