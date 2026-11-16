import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/doc_crdt.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/data/toc_collector.dart';
import 'package:study_app/data/toc_rules.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/state/toc_coordinator.dart';

class _Repo extends StudyRepository {
  @override
  Future<Uint8List?> ensureImageBytes(String key) async =>
      Uint8List.fromList([1, 2, 3]);
  @override
  Future<void> saveImageWithKey(String key, Uint8List bytes,
      {bool sync = true}) async {}
}

Stroke _stroke(String id, {double dx = 0}) => Stroke(
      id: id,
      color: 0xff000000,
      width: 3,
      isMarker: false,
      points: [Offset(dx, 0), Offset(dx + 10, 10), Offset(dx + 20, 0)],
    );

StudyPage _pg(String id, {String? text, List<Stroke>? strokes}) => StudyPage(
      id: id,
      imageKey: 'img-$id',
      imageWidth: 1000,
      imageHeight: 1400,
      extractedText: text,
      strokes: strokes,
    );

const _lines = [
  OcrTextLine('第1章 はじめに', top: 0.05, height: 0.05),
  OcrTextLine('本文', top: 0.3, height: 0.02),
];

void main() {
  late Directory dir;
  late _Repo repo;

  Future<void> seed(List<StudyPage> pages, {Map<String, dynamic>? tocMeta}) async {
    final t = DateTime(2026, 11, 1);
    await repo.save(StudyDocument(
      id: 'n',
      title: 'n',
      subject: '',
      createdAt: t,
      updatedAt: t,
      pages: pages,
    ));
  }

  List<StudyPage> live() => repo.documentById('n')!.pages;

  /// ノートを開くたびに新しい集め役ができる(開き直しの再現)。
  TocCollector open({
    Future<List<OcrTextLine>?> Function(Uint8List)? ocr,
    Future<String?> Function(StudyPage)? hw,
    DateTime? Function(String)? edited,
    Duration idle = const Duration(minutes: 2),
    DateTime Function()? now,
    bool Function()? busy,
  }) =>
      TocCollector(
        repo: repo,
        docId: 'n',
        pages: live,
        gap: Duration.zero,
        flushEvery: 2,
        useDevice: false,
        ocr: ocr ?? (_) async => _lines,
        recognizeHandwriting: hw,
        handwritingEditedAt: edited,
        handwritingIdle: idle,
        now: now,
        isBusy: busy,
      );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('toc_reopen');
    Hive.init(dir.path);
    repo = _Repo()..attachDocumentsBoxForTest(await Hive.openBox('documents'));
    await Hive.openBox<dynamic>('settings');
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  group('開き直しで読み直さない(印刷の文字)', () {
    test('全部読んだノートを開き直しても、何も読まず通知もしない', () async {
      await seed([_pg('a'), _pg('b'), _pg('c')]);
      var calls = 0;
      Future<List<OcrTextLine>?> ocr(Uint8List _) async {
        calls++;
        return _lines;
      }

      await open(ocr: ocr).run();
      expect(calls, 3);
      expect(live().every((p) => p.readMark?.img == p.imageKey), isTrue);

      final again = open(ocr: ocr);
      var notified = 0;
      again.addListener(() => notified++);
      expect(again.pending, 0);
      await again.run();
      expect(calls, 3, reason: '開き直しても読まない');
      expect(notified, 0, reason: '読むものが無ければ「読んでいます」も出さない');
    });

    test('文字が空のページも「読んだ」として覚える(開き直しで読まない)', () async {
      await seed([_pg('a')]);
      var calls = 0;
      Future<List<OcrTextLine>?> empty(Uint8List _) async {
        calls++;
        return const [];
      }

      await open(ocr: empty).run();
      expect(live().first.extractedText, '');
      await open(ocr: empty).run();
      expect(calls, 1);
      // 保存し直しても(JSON を通しても)空の結果と記録が残る。
      final back = StudyPage.fromJson(live().first.toJson());
      expect(back.extractedText, '');
      expect(back.readMark?.img, 'img-a');
    });

    test('読めなかったページは、開き直しのたびではなく、3回までしか試さない', () async {
      await seed([_pg('a')]);
      var calls = 0;
      Future<List<OcrTextLine>?> broken(Uint8List _) async {
        calls++;
        return null;
      }

      // 同じ開いている間は、何度 run しても1回だけ。
      final c = open(ocr: broken);
      await c.run();
      await c.run();
      expect(calls, 1);
      expect(live().first.readMark?.printedFails, 1);
      await open(ocr: broken).run();
      await open(ocr: broken).run();
      expect(calls, 3);
      expect(live().first.readMark?.printedFails, 3);
      final fourth = open(ocr: broken);
      expect(fourth.pending, 0, reason: '3回で打ち切る');
      await fourth.run();
      expect(calls, 3);

      // 「作り直す」で、もう一度試せる。
      await fourth.resetFailures();
      expect(open(ocr: broken).pending, 1);
      await open().run();
      expect(live().first.extractedText, contains('第1章'));
    });

    test('OCR が例外を投げても数えて、3回で打ち切る', () async {
      await seed([_pg('a')]);
      var calls = 0;
      for (var i = 0; i < 5; i++) {
        await open(ocr: (_) async {
          calls++;
          throw StateError('x');
        }).run();
      }
      expect(calls, 3);
    });

    test('他の端末の「読んだ」記録が届いていれば、読む直前に気づいて読まない', () async {
      await seed([_pg('a'), _pg('b')]);
      var busy = true;
      var calls = 0;
      final c = open(busy: () => busy, ocr: (_) async {
        calls++;
        return _lines;
      });
      final run = c.run();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // 待っている間に、別の端末が a を読んだ記録(文字と印)が同期で届く。
      await repo.editDocument('n', (d) {
        final a = d.pages.firstWhere((p) => p.id == 'a');
        a.extractedText = '別の端末が読んだ文字';
        a.readMark = PageReadMark(img: 'img-a');
      });
      busy = false;
      await run;
      expect(calls, 1, reason: 'b だけ読む');
      expect(live().first.extractedText, '別の端末が読んだ文字');
    });

    test('他の端末が先に読んだ印があれば、保存は上書きしない', () async {
      await seed([_pg('a')]);
      final r = TocCollectedPage('a')
        ..printed = '自分の読み取り'
        ..headings = const []
        ..imageKey = 'img-a';
      await repo.editDocument('n', (d) {
        d.pages.first.readMark = PageReadMark(img: 'img-a');
        d.pages.first.extractedText = '先に読まれた';
      });
      await TocCollector.saveCollected(repo, 'n', {'a': r});
      expect(live().first.extractedText, '先に読まれた');
    });

    test('画像が差し替わったページだけ、読み直す', () async {
      await seed([_pg('a'), _pg('b', text: 'PDFの文字の層')]);
      await open().run();
      expect(live()[1].extractedText, 'PDFの文字の層', reason: '記録の無い層は飛ばす');
      var calls = 0;
      await repo.editDocument('n', (d) {
        d.pages.first.imageKey = 'img-a2';
        d.pages[1].imageKey = 'img-b2';
      });
      await open(ocr: (_) async {
        calls++;
        return const [OcrTextLine('新しい文字', top: 0.1, height: 0.02)];
      }).run();
      expect(calls, 1);
      expect(live().first.extractedText, '新しい文字');
      expect(live().first.readMark?.img, 'img-a2');
    });
  });

  group('手書き', () {
    test('認識は1回。開き直しでは指紋が同じなので読まない', () async {
      await seed([_pg('a', text: 'x', strokes: [_stroke('s1')])]);
      var calls = 0;
      Future<String?> hw(StudyPage _) async {
        calls++;
        return '手書きの字';
      }

      await open(hw: hw).run();
      expect(calls, 1);
      expect(live().first.handwrittenText, '手書きの字');
      final again = open(hw: hw);
      expect(again.pending, 0);
      await again.run();
      expect(calls, 1);
    });

    test('線を足すと指紋が変わる(ただし書き終えて待つまで読まず、前の文字は残る)', () async {
      await seed([_pg('a', text: 'x', strokes: [_stroke('s1')])]);
      var calls = 0;
      Future<String?> hw(StudyPage _) async {
        calls++;
        return calls == 1 ? '前の字' : '新しい字';
      }

      await open(hw: hw).run();
      expect(calls, 1);
      // 書き足す(いま書いたところ)。
      var clock = DateTime(2026, 11, 16, 10, 0, 0);
      await repo.editDocument('n', (d) {
        d.pages.first.strokes.add(_stroke('s2', dx: 50));
      });
      final edited = clock;
      final c = open(
          hw: hw, edited: (_) => edited, idle: const Duration(minutes: 2), now: () => clock);
      expect(c.pending, 0, reason: '書いている最中は数えない');
      expect(c.deferred, 1);
      await c.run();
      expect(calls, 1);
      expect(live().first.handwrittenText, '前の字', reason: '検索のため前の文字は残す');
      // 2分経つと読み直す。
      clock = clock.add(const Duration(minutes: 3));
      expect(c.pending, 1);
      await c.run();
      expect(calls, 2);
      expect(live().first.handwrittenText, '新しい字');
      // その後は、また指紋が同じ。
      expect(open(hw: hw).pending, 0);
    });

    test('書いて消して元に戻れば(指紋が同じ)読み直さない', () async {
      await seed([_pg('a', text: 'x', strokes: [_stroke('s1')])]);
      var calls = 0;
      Future<String?> hw(StudyPage _) async {
        calls++;
        return '字';
      }

      await open(hw: hw).run();
      await repo.editDocument('n', (d) {
        d.pages.first.strokes.add(_stroke('s2'));
      });
      await repo.editDocument('n', (d) {
        d.pages.first.strokes.removeWhere((s) => s.id == 's2');
      });
      await open(hw: hw).run();
      expect(calls, 1);
    });

    test('認識できなかった手書きは3回で打ち切る。マーカーは指紋に入らない', () async {
      await seed([_pg('a', text: 'x', strokes: [_stroke('s1')])]);
      var calls = 0;
      for (var i = 0; i < 5; i++) {
        await open(hw: (_) async {
          calls++;
          return null;
        }).run();
      }
      expect(calls, 3);
      final base = handwritingFingerprint(live().first);
      live().first.strokes.add(Stroke(
          id: 'm', color: 0, width: 9, isMarker: true, points: [Offset.zero]));
      expect(handwritingFingerprint(live().first), base);
    });

    test('記録の無い旧いページ: すでにある認識結果は読み直さず、指紋だけ記録する', () async {
      final p = _pg('a', text: 'x', strokes: [_stroke('s1')])
        ..handwrittenText = '昔の認識';
      await seed([p]);
      var calls = 0;
      Future<String?> hw(StudyPage _) async {
        calls++;
        return 'x';
      }

      await open(hw: hw).run();
      expect(calls, 0);
      expect(live().first.handwrittenText, '昔の認識');
      expect(live().first.readMark?.hw, isNotNull);
      expect(open(hw: hw).pending, 0);
    });
  });

  group('司令塔(TocCoordinator)', () {
    Future<List<OcrTextLine>?> ocr(Uint8List _) async => _lines;

    test('読み終えたノートを開き直しても、AIを呼ばず、「作っています」も出ない', () async {
      await seed([_pg('a'), _pg('b'), _pg('c')]);
      var asks = 0;
      Future<String> ask(String _) async {
        asks++;
        return '{"chapters":[{"title":"第1章","level":1,"page":1,"summary":"s"}]}';
      }

      // 1回目: 読んで、目次を作る。
      final ctrl1 = DocumentController(repo, repo.documentById('n')!);
      final first = TocCoordinator(ctrl1, repo,
          ask: ask, collector: open(ocr: ocr));
      first.startCollecting();
      await _until(() => !first.collector.running && first.collector.pending == 0);
      await first.build();
      final askedAfterBuild = asks;
      expect(askedAfterBuild, greaterThan(0));
      first.dispose();
      ctrl1.dispose();

      // 2回目(開き直し): 何も起きない。
      final ctrl2 = DocumentController(repo, repo.documentById('n')!);
      var ocrCalls = 0;
      final second = TocCoordinator(ctrl2, repo,
          ask: ask,
          collector: open(ocr: (b) async {
            ocrCalls++;
            return _lines;
          }));
      var sawBuilding = false;
      second.addListener(() {
        if (second.building) sawBuilding = true;
      });
      second.startCollecting();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(ocrCalls, 0);
      expect(asks, askedAfterBuild, reason: '変わっていないのでAIを呼ばない');
      expect(sawBuilding, isFalse);
      expect(second.collector.running, isFalse);
      second.dispose();
      ctrl2.dispose();
    });

    test('新しいページが増えたときだけ、増えた分を足す', () async {
      await seed([_pg('a'), _pg('b')]);
      var asks = 0;
      Future<String> ask(String _) async {
        asks++;
        return '{"chapters":[{"title":"章","level":1,"page":1,"summary":"s"}]}';
      }

      final ctrl = DocumentController(repo, repo.documentById('n')!);
      final co = TocCoordinator(ctrl, repo, ask: ask, collector: open(ocr: ocr));
      co.startCollecting();
      await _until(() => !co.collector.running && co.collector.pending == 0);
      await co.build();
      final before = asks;
      co.dispose();
      ctrl.dispose();

      await repo.editDocument('n', (d) => d.pages.add(_pg('c')));
      final ctrl2 = DocumentController(repo, repo.documentById('n')!);
      final co2 = TocCoordinator(ctrl2, repo, ask: ask, collector: open(ocr: ocr));
      co2.startCollecting();
      await _until(() => asks > before, ms: 3000);
      expect(asks, before + 1);
      co2.dispose();
      ctrl2.dispose();
    });
  });

  group('同期と互換', () {
    test('rd の無い旧いデータは、そのまま読め、書き出さない', () {
      final j = _pg('a').toJson();
      expect(j.containsKey('rd'), isFalse);
      expect(StudyPage.fromJson(j).readMark, isNull);
      final p = _pg('a')..readMark = PageReadMark(img: 'k', hw: 'h');
      final back = StudyPage.fromJson(p.toJson());
      expect(back.readMark!.img, 'k');
      expect(back.readMark!.hw, 'h');
    });

    test('CRDT: 記録はページの設定として、どの順に混ぜても同じ結果に収まる', () {
      final a = _pg('a')
        ..extractedText = '甲'
        ..readMark = PageReadMark(img: 'img-a');
      final b = _pg('a')
        ..extractedText = '乙'
        ..readMark = PageReadMark(img: 'img-a', hw: 'x');
      final ja = a.toJson(), jb = b.toJson();
      final ab = DocCrdt.mergePage(ja, jb);
      final ba = DocCrdt.mergePage(jb, ja);
      expect(DocCrdt.deepEq(ab, ba), isTrue);
      expect(DocCrdt.deepEq(DocCrdt.mergePage(ab, ja), ab), isTrue, reason: '冪等');
      expect(ab['rd'], isNotNull);
    });
  });

  test('「文字を選択して調べる」(Live Text)のメニューは無く、位置の特定は残っている', () {
    final src = File('lib/screens/document_screen.dart').readAsStringSync();
    expect(src.contains("'liveText'"), isFalse);
    expect(src.contains('LiveTextService'), isFalse);
    expect(File('lib/data/live_text_service.dart').existsSync(), isFalse);
    expect(src.contains('WordLocator.locate'), isTrue);
    expect(TocRules.pageText(_pg('a')), isEmpty);
  });
}

Future<void> _until(bool Function() ok, {int ms = 5000}) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (!ok() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
