import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';


import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:study_app/data/auto_ocr.dart';
import 'package:study_app/data/doc_crdt.dart';
import 'package:study_app/data/hlc.dart';
import 'package:study_app/data/image_files.dart';
import 'package:study_app/data/page_text_layout.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';

/// Vision の返す形(0〜1の座標)の1行。
Map<Object?, Object?> _line(String text, double top) => {
      'text': text,
      'box': [0.1, top, 0.5, 0.05],
      'chars': [
        for (var i = 0; i < text.runes.length; i++) ...[
          0.1 + i * 0.05,
          top,
          0.05,
          0.05
        ],
      ],
    };

StudyDocument _doc(String id, DateTime at, List<StudyPage> pages,
        {bool sync = false}) =>
    StudyDocument(
      id: id,
      title: id,
      subject: '',
      createdAt: at,
      updatedAt: at,
      pages: pages,
      syncEnabled: sync,
    );

StudyPage _page(String id, String key) =>
    StudyPage(id: id, imageKey: key, imageWidth: 1000, imageHeight: 2000);

Stroke _stroke(String id) => Stroke(
    id: id,
    color: 0xFF000000,
    width: 2,
    isMarker: false,
    points: const [Offset(1, 1), Offset(5, 5)]);

void main() {
  late Directory dir;
  late Box<dynamic> box;
  late ImageFiles images;
  late StudyRepository repo;
  final read = <String>[];
  final uploaded = <String>[];
  var uploadOk = true;

  Future<List<Map<Object?, Object?>>?> fakeVision(Uint8List image) async {
    read.add('${image.first}');
    return [_line('日本史', 0.05), _line('第一章 はじめに', 0.2)];
  }

  AutoOcr makeOcr({
    LayoutRecognizer? recognize,
    Future<bool> Function()? allowed,
  }) =>
      AutoOcr(
        repo,
        recognize: recognize ?? fakeVision,
        available: () => true,
        allowed: allowed,
        upload: (key, bytes) async {
          if (uploadOk) uploaded.add(key);
          return uploadOk;
        },
        gap: Duration.zero,
        flushEvery: 2,
      );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('auto_ocr');
    Hive.init(dir.path);
    box = await Hive.openBox<dynamic>('documents');
    images = ImageFiles(Directory('${dir.path}/images'));
    await images.init();
    repo = StudyRepository()
      ..attachDocumentsBoxForTest(box)
      ..attachImagesForTest(images);
    read.clear();
    uploaded.clear();
    uploadOk = true;
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<void> putDoc(StudyDocument d) async => box.put(d.id, d.toJson());

  Map<String, dynamic> pageJson(String docId, String pageId) {
    final json = Map<String, dynamic>.from(box.get(docId) as Map);
    return Map<String, dynamic>.from((json['pages'] as List)
        .firstWhere((p) => (p as Map)['id'] == pageId) as Map);
  }

  test('tlk の無いページだけ読み、結果で tlk・txt が入る(blob は手元とサーバーに置く)', () async {
    await images.write('k1', Uint8List.fromList([1]));
    await images.write('k2', Uint8List.fromList([2]));
    final done = _page('p1', 'k1')..textLayoutKey = 'txl-k1';
    await putDoc(_doc('n', DateTime(2026, 1, 1), [done, _page('p2', 'k2')],
        sync: true));

    final n = await makeOcr().run();
    expect(n, 1);
    expect(read, ['2']); // p1 は読まない

    final p2 = pageJson('n', 'p2');
    expect(p2['tlk'], 'txl-k2');
    expect(p2['txt'], '日本史\n第一章 はじめに');
    expect(uploaded, ['txl-k2']);
    // blob は手元にあり、配置として読み戻せる。
    final layout = PageTextLayout.fromBlob(images.read('txl-k2')!, 1000, 2000)!;
    expect(layout.lines.length, 2);
    expect(layout.fullText, '日本史\n第一章 はじめに');
    expect(layout.lines.first.chars.length, 3);

    // もう読むものが無い。
    read.clear();
    expect(await makeOcr().run(), 0);
    expect(read, isEmpty);
  });

  test('ゴミ箱・背景テンプレート・フリーボードのページは読まない。新しいノートから読む', () async {
    await images.write('ka', Uint8List.fromList([1]));
    await images.write('kb', Uint8List.fromList([2]));
    await images.write('kt', Uint8List.fromList([3]));
    final order = <String>[];
    await putDoc(_doc('old', DateTime(2026, 1, 1), [_page('pa', 'ka')]));
    await putDoc(_doc('new', DateTime(2026, 2, 1), [
      _page('pb', 'kb'),
      _page('tmpl', 'kt')..backgroundTemplateStyle = 'grid',
      _page('free', 'kt')..infiniteBoard = true,
    ]));
    final trashed = _doc('trash', DateTime(2026, 3, 1), [_page('pc', 'kt')])
      ..trashedAt = DateTime(2026, 3, 1);
    await putDoc(trashed);

    await makeOcr(recognize: (image) async {
      order.add('${image.first}');
      return [_line('x', 0.1)];
    }).run();
    expect(order, ['2', '1']);
    expect(pageJson('new', 'tmpl').containsKey('tlk'), isFalse);
    expect(pageJson('trash', 'pc').containsKey('tlk'), isFalse);
  });

  test('imageKey が変わったら、読み直す(古い tlk は合わない)', () async {
    await images.write('k1', Uint8List.fromList([1]));
    await images.write('k1b', Uint8List.fromList([9]));
    final p = _page('p1', 'k1');
    await putDoc(_doc('n', DateTime(2026, 1, 1), [p]));
    await makeOcr().run();
    expect(pageJson('n', 'p1')['tlk'], 'txl-k1');
    expect(pageJson('n', 'p1')['rd'], {'img': 'k1'});

    // 画像を差し替える(回転・切り抜きなど)。
    await repo.editDocument('n', (d) => d.pages.first.imageKey = 'k1b',
        touch: false);
    expect(pageNeedsTextLayout(pageJson('n', 'p1')), isTrue);
    read.clear();
    await makeOcr(recognize: (image) async {
      read.add('${image.first}');
      return [_line('新しい画像', 0.1)];
    }).run();
    expect(read, ['9']);
    expect(pageJson('n', 'p1')['tlk'], 'txl-k1b');
    expect(pageJson('n', 'p1')['txt'], '新しい画像'); // 古い文字は新しい画像のものに替わる
    expect(PageTextLayoutService.hasStoredLayout(
        StudyPage.fromJson(pageJson('n', 'p1'))), isTrue);
  });

  test('保存するのは tlk・txt(と目次用の見出し・読んだ記録)だけ。線・更新日時は変わらない', () async {
    await images.write('k1', Uint8List.fromList([1]));
    final p = _page('p1', 'k1')..strokes.add(_stroke('s1'));
    await putDoc(_doc('n', DateTime(2026, 1, 1), [p]));
    final before = pageJson('n', 'p1');
    final updatedBefore = (box.get('n') as Map)['updated'];

    await makeOcr().run();
    final after = pageJson('n', 'p1');
    expect(after['strokes'], before['strokes']);
    expect(after['layers'], before['layers']);
    final changed = {
      for (final k in {...before.keys, ...after.keys})
        if (!DocCrdt.deepEq(before[k], after[k])) k,
    }..removeAll(['v', 'z']);
    expect(changed, {'tlk', 'txt', 'hd', 'rd'});
    expect((box.get('n') as Map)['updated'], updatedBefore);
  });

  test('すでにある文字(AI・PDFの層)は上書きしない。tlk だけ足す', () async {
    await images.write('k1', Uint8List.fromList([1]));
    final p = _page('p1', 'k1')..extractedText = 'AIが読んだ文字';
    await putDoc(_doc('n', DateTime(2026, 1, 1), [p]));
    await makeOcr().run();
    expect(pageJson('n', 'p1')['txt'], 'AIが読んだ文字');
    expect(pageJson('n', 'p1')['tlk'], 'txl-k1');
  });

  test('読んでいる間に、ほかの端末・開いている画面が書いた線は消えない', () async {
    await images.write('k1', Uint8List.fromList([1]));
    await putDoc(_doc('n', DateTime(2026, 1, 1), [_page('p1', 'k1')]));
    await makeOcr(recognize: (image) async {
      // 文字を読んでいる最中に、別の書き手が線を足して保存する。
      await repo.editDocument(
          'n', (d) => d.pages.first.strokes.add(_stroke('other')));
      return [_line('日本史', 0.1)];
    }).run();
    final p = StudyPage.fromJson(pageJson('n', 'p1'));
    expect(p.strokes.map((s) => s.id), ['other']);
    expect(p.textLayoutKey, 'txl-k1');
    expect(p.extractedText, '日本史');
  });

  test('読んでいる間に画像が変わっていたら、結果は書かない', () async {
    await images.write('k1', Uint8List.fromList([1]));
    await putDoc(_doc('n', DateTime(2026, 1, 1), [_page('p1', 'k1')]));
    await makeOcr(recognize: (image) async {
      await repo.editDocument('n', (d) => d.pages.first.imageKey = 'other');
      return [_line('日本史', 0.1)];
    }).run();
    final p = pageJson('n', 'p1');
    expect(p['img'], 'other');
    expect(p.containsKey('tlk'), isFalse);
  });

  test('サーバーに置けなかったら、ページには書かない(あとでやり直す)', () async {
    await images.write('k1', Uint8List.fromList([1]));
    await putDoc(_doc('n', DateTime(2026, 1, 1), [_page('p1', 'k1')],
        sync: true));
    uploadOk = false;
    expect(await makeOcr().run(), 0);
    expect(pageJson('n', 'p1').containsKey('tlk'), isFalse);
  });

  test('条件を満たさない(iOS で Wi-Fi でない等)ときは読まない', () async {
    await images.write('k1', Uint8List.fromList([1]));
    await putDoc(_doc('n', DateTime(2026, 1, 1), [_page('p1', 'k1')]));
    expect(await makeOcr(allowed: () async => false).run(), 0);
    expect(read, isEmpty);
    final ocr = makeOcr();
    expect(ocr.remainingPages(), 1);
    expect(ocr.donePages(), 0);
  });

  group('CRDT', () {
    test('tlk・txt の保存は、そのページの設定だけに新しい版を付け、同時に書かれた線とも混ざる', () {
      final hlcA = Hlc(device: 'a', now: () => 1000000000000);
      final hlcB = Hlc(device: 'b', now: () => 1000000000500);
      final base = DocCrdt.stamp(
          _doc('n', DateTime(2026, 1, 1), [_page('p1', 'k1')..strokes.add(_stroke('s0'))])
              .toJson(),
          null,
          hlcA);

      // 端末A: 自動の文字起こし(tlk・txt を書く)。
      final ownA = _doc('n', DateTime(2026, 1, 1), [
        _page('p1', 'k1')
          ..strokes.add(_stroke('s0'))
          ..textLayoutKey = 'txl-k1'
          ..extractedText = '全文'
      ]).toJson();
      final a = DocCrdt.stamp(ownA, base, hlcA);
      final pa = (a['pages'] as List).single as Map;
      final s0a = (pa['strokes'] as List).single as Map;
      final s0base =
          ((base['pages'] as List).single['strokes'] as List).single as Map;
      expect(s0a['v'], s0base['v']); // 線の版は動かない
      expect(DocCrdt.versionOf(pa).compareTo(DocCrdt.versionOf(base['pages'][0] as Map)), greaterThan(0));

      // 端末B: 同時に線を足す。
      final ownB = _doc('n', DateTime(2026, 1, 1), [
        _page('p1', 'k1')
          ..strokes.add(_stroke('s0'))
          ..strokes.add(_stroke('s1'))
      ]).toJson();
      final b = DocCrdt.stamp(ownB, base, hlcB);

      for (final merged in [
        DocCrdt.mergeDoc(a, b),
        DocCrdt.mergeDoc(b, a),
      ]) {
        final page = StudyPage.fromJson(
            Map<String, dynamic>.from((merged['pages'] as List).single as Map));
        expect(page.strokes.map((s) => s.id).toSet(), {'s0', 's1'});
        expect(page.textLayoutKey, 'txl-k1');
        expect(page.extractedText, '全文');
      }
    });
  });

  group('配置の保存と、使う側', () {
    test('toBlob → fromBlob で、文字・枠・1文字ごとの枠が戻る', () {
      final layout = PageTextLayout([
        OcrLine(
            text: 'ab',
            bounds: const Rect.fromLTWH(100, 200, 300, 40),
            chars: const [
              Rect.fromLTWH(100, 200, 150, 40),
              Rect.fromLTWH(250, 200, 150, 40),
            ]),
      ]);
      final back = PageTextLayout.fromBlob(layout.toBlob(1000, 2000), 1000, 2000)!;
      expect(back.lines.single.text, 'ab');
      expect(back.lines.single.bounds.left, closeTo(100, 0.1));
      expect(back.lines.single.chars[1].left, closeTo(250, 0.1));
      // ページの大きさが違っても、割合で戻る。
      final half = PageTextLayout.fromBlob(layout.toBlob(1000, 2000), 500, 1000)!;
      expect(half.lines.single.bounds.left, closeTo(50, 0.1));
      expect(PageTextLayout.fromBlob(Uint8List.fromList([1, 2, 3]), 1, 1), isNull);
    });

    test('文字の選択: tlk があれば blob から配置を作り、Vision は呼ばない', () async {
      final service = PageTextLayoutService.instance..debugClear();
      final layout = PageTextLayout([
        OcrLine(
            text: 'ab',
            bounds: const Rect.fromLTWH(0, 0, 100, 10),
            chars: const [Rect.fromLTWH(0, 0, 50, 10), Rect.fromLTWH(50, 0, 50, 10)]),
      ]);
      final page = StudyPage(
          id: 'sel', imageKey: 'img', imageWidth: 100, imageHeight: 10)
        ..textLayoutKey = PageTextLayoutService.layoutKeyFor('img');
      var loads = 0;
      final got = await service.storedLayoutFor(page, (key) async {
        loads++;
        expect(key, 'txl-img');
        return layout.toBlob(100, 10);
      });
      expect(got, isNotNull);
      expect(got!.hit(const Offset(75, 5)), const OcrCaret(0, 1));
      // 2回目はメモリから(blob も読まない)。検索・選択の既存の経路(cached)からも見える。
      expect(service.cached(page), same(got));
      await service.storedLayoutFor(page, (key) async {
        loads++;
        return null;
      });
      expect(loads, 1);

      // 画像が変わったら(tlk が合わない)使わない。
      page.imageKey = 'img2';
      expect(PageTextLayoutService.hasStoredLayout(page), isFalse);
      expect(service.cached(page), isNull);
      expect(await service.storedLayoutFor(page, (key) async => Uint8List(1)),
          isNull);
      service.debugClear();
    });

    test('tlk はページの JSON に出入りし、CRDT ではページの設定として扱われる', () {
      final p = _page('p', 'k')..textLayoutKey = 'txl-k';
      final json = p.toJson();
      expect(json['tlk'], 'txl-k');
      expect(StudyPage.fromJson(json).textLayoutKey, 'txl-k');
      expect(_page('q', 'k').toJson().containsKey('tlk'), isFalse);
      expect(DocCrdt.samePageSettings(json, _page('p', 'k').toJson()), isFalse);
    });
  });
}
