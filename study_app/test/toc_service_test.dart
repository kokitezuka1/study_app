import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/doc_crdt.dart';
import 'package:study_app/data/hlc.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/data/toc_collector.dart';
import 'package:study_app/data/toc_rules.dart';
import 'package:study_app/data/toc_service.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';

class _Repo extends StudyRepository {
  @override
  Future<Uint8List?> ensureImageBytes(String key) async =>
      Uint8List.fromList([1, 2, 3]);
  @override
  Future<void> saveImageWithKey(String key, Uint8List bytes,
      {bool sync = true}) async {}
}

StudyPage _pg(String id, {String? text, List<String>? headings}) => StudyPage(
      id: id,
      imageKey: 'img-$id',
      imageWidth: 1000,
      imageHeight: 1400,
      extractedText: text,
      headings: headings,
    );

Map<int, String> _ids(int n) => {for (var i = 1; i <= n; i++) i: 'p$i'};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AIの返事の読み取り', () {
    test('前後に文章・コードブロックがあっても読める', () {
      final list = TocService.parseAi('''
了解しました。
```json
{"chapters":[{"title":"第1章 序論","level":1,"page":1,"summary":"はじめに"},
{"title":"1-1 目的","level":2,"page":2}]}
```''', _ids(5))!;
      expect(list.length, 2);
      expect(list[0].pageId, 'p1');
      expect(list[0].summary, 'はじめに');
      expect(list[1].level, 2);
      expect(list.every((e) => e.source == TocEntry.sourceAi), isTrue);
    });

    test('配列だけの返事・ページが数字の文字列でも読める。範囲外のページは捨てる', () {
      final list = TocService.parseAi(
          '[{"title":"A","level":1,"page":"3"},{"title":"B","level":1,"page":99},{"title":"","page":1}]',
          _ids(5))!;
      expect([for (final e in list) e.pageId], ['p3']);
    });

    test('壊れた返事は null(落ちない)', () {
      expect(TocService.parseAi('すみません、できません', _ids(3)), isNull);
      expect(TocService.parseAi('{"chapters": [{"title": "途中で', _ids(3)), isNull);
      expect(TocService.parseAi('{"chapters": "none"}', _ids(3)), isNull);
      expect(TocService.parseAi('{"chapters": []}', _ids(3)), isNull);
    });

    test('依頼文に、候補と先頭200字・ページ番号が入る', () {
      final long = 'あ' * 500;
      final prompt = TocService.buildPrompt([
        TocPageInput(
            pageId: 'p7', number: 7, text: long, candidates: ['第2章 戦国']),
      ], title: '日本史');
      expect(prompt, contains('p.7'));
      expect(prompt, contains('第2章 戦国'));
      expect(prompt, contains('あ' * 200));
      expect(prompt, isNot(contains('あ' * 201)));
      expect(prompt, contains('"chapters"'));
    });

    test('毎ページ出るヘッダは候補から外す', () {
      final inputs = [
        for (var i = 1; i <= 8; i++)
          TocPageInput(
              pageId: 'p$i',
              number: i,
              text: '',
              candidates: ['日本史 授業ノート', if (i == 3) '第2章 室町']),
      ];
      final out = TocService.withoutRunningHeaders(inputs);
      expect(out[0].candidates, isEmpty);
      expect(out[2].candidates, ['第2章 室町']);
    });
  });

  group('いまの章と範囲', () {
    final pages = [for (var i = 1; i <= 10; i++) _pg('p$i')];
    TocEntry e(String id, String page, int lv) =>
        TocEntry(id: id, title: id, pageId: page, level: lv);
    final toc = [
      e('c1', 'p2', 1),
      e('s1', 'p4', 2),
      e('s2', 'p6', 2),
      e('c2', 'p8', 1),
    ];

    test('ページ番号から、そのページ以前で最後に始まった項目', () {
      expect(TocNav.current(toc, pages, 0), isNull, reason: '最初の章より前');
      expect(TocNav.current(toc, pages, 1)!.id, 'c1');
      expect(TocNav.current(toc, pages, 3)!.id, 's1');
      expect(TocNav.current(toc, pages, 5)!.id, 's2');
      expect(TocNav.current(toc, pages, 7)!.id, 'c2');
      expect(TocNav.current(toc, pages, 9)!.id, 'c2');
    });

    test('章の範囲は次の同じ以上の水準の項目の前まで(節は次の節か章の前まで)', () {
      final c1 = TocNav.range(toc[0], toc, pages);
      expect((c1.start, c1.end), (1, 6), reason: 'p2〜p7(c2の前まで)');
      final s1 = TocNav.range(toc[1], toc, pages);
      expect((s1.start, s1.end), (3, 4));
      final c2 = TocNav.range(toc[3], toc, pages);
      expect((c2.start, c2.end), (7, 9));
      expect(c1.toString(), 'p.2–7');
    });

    test('ページが消えた項目は一覧に出ない・同じページは元の並び', () {
      final list = TocNav.sorted([
        e('x', 'gone', 1),
        e('a', 'p3', 1),
        e('b', 'p3', 2),
      ], pages);
      expect([for (final t in list) t.id], ['a', 'b']);
    });
  });

  group('作る・作り直す・足す', () {
    late Directory dir;
    late _Repo repo;
    var calls = 0;
    String? lastPrompt;
    Future<String> aiOk(String prompt) async {
      calls++;
      lastPrompt = prompt;
      // プロンプトの p.N を見て、p.1 と p.4 を章にする。
      return jsonEncode({
        'chapters': [
          {'title': 'AIの第1章', 'level': 1, 'page': 1, 'summary': 'ひとつめ'},
          if (prompt.contains('p.4'))
            {'title': 'AIの第2章', 'level': 1, 'page': 4, 'summary': 'ふたつめ'},
          if (prompt.contains('p.7'))
            {'title': 'AIの第3章', 'level': 1, 'page': 7},
        ],
      });
    }

    setUp(() async {
      calls = 0;
      lastPrompt = null;
      dir = await Directory.systemTemp.createTemp('toc_service');
      Hive.init(dir.path);
      repo = _Repo()..attachDocumentsBoxForTest(await Hive.openBox('documents'));
      await Hive.openBox<dynamic>('settings');
    });

    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    Future<void> seed({int pages = 6}) async {
      final t = DateTime(2026, 11, 1);
      await repo.save(StudyDocument(
        id: 'n',
        title: '日本史',
        subject: '社会',
        createdAt: t,
        updatedAt: t,
        pages: [
          for (var i = 1; i <= pages; i++)
            _pg('p$i', text: 'ページ$iの本文です', headings: [
              if (i == 1) '第1章 はじめに',
              if (i == 4) '第2章 本論',
            ]),
        ],
      ));
    }

    test('AIで章にまとめ、メタ(指紋・時刻)を保存する', () async {
      await seed();
      final r = await TocService(repo, ask: aiOk).build('n');
      expect(r.usedAi, isTrue);
      expect([for (final e in r.entries) e.title], ['AIの第1章', 'AIの第2章']);
      final doc = repo.documentById('n')!;
      expect(doc.toc.length, 2);
      expect(doc.toc.first.summary, 'ひとつめ');
      expect(doc.tocBasedOn.keys.toSet(), {for (var i = 1; i <= 6; i++) 'p$i'});
      expect(doc.tocMeta!['at'], isNotNull);
      expect(lastPrompt, contains('第2章 本論'));
    });

    test('AIの返事が壊れていたら、規則の見出しで作る', () async {
      await seed();
      final r = await TocService(repo, ask: (_) async => 'はい!{"chapters": [')
          .build('n');
      expect(r.usedAi, isFalse);
      expect(r.error, isNotNull);
      expect([for (final e in r.entries) e.title], ['第1章 はじめに', '第2章 本論']);
      expect(r.entries.every((e) => e.source == TocEntry.sourceRule), isTrue);
    });

    test('AIが使えない(例外・429)ときも規則の目次。AIが無い設定でも落ちない', () async {
      await seed();
      var asked = 0;
      final r = await TocService(repo, ask: (_) async {
        asked++;
        throw Exception('429');
      }).build('n');
      expect(asked, 1);
      expect(r.entries.length, 2);
      expect(r.error, contains('429'));
      final r2 = await TocService(repo).build('n', regenerate: true);
      expect(r2.entries.length, 2);
    });

    test('作り直しても、本人が直した章(名前の変更・足した章)は残る', () async {
      await seed();
      await TocService(repo, ask: aiOk).build('n');
      // 本人が「AIの第1章」を直し、p3 に章を足す。
      await repo.editDocument('n', (d) {
        d.toc.first
          ..title = '私の序章'
          ..source = TocEntry.sourceUser;
        d.toc.add(TocEntry(
            id: 'mine',
            title: '手で足した章',
            pageId: 'p3',
            source: TocEntry.sourceUser));
      });
      final r = await TocService(repo, ask: aiOk).build('n', regenerate: true);
      final titles = [for (final e in r.entries) e.title];
      expect(titles, ['私の序章', '手で足した章', 'AIの第2章']);
      expect(titles, isNot(contains('AIの第1章')),
          reason: '直した章と同じページ・水準のAIの章は足さない');
      expect(r.entries.firstWhere((e) => e.id == 'mine').source, 'user');
    });

    test('消した章は作り直しでも戻らない(消した記録+CRDTの墓石)', () async {
      await seed();
      await TocService(repo, ask: aiOk).build('n');
      final doc = repo.documentById('n')!;
      final victim = doc.toc.firstWhere((e) => e.title == 'AIの第2章');
      // コントローラの「章を消す」と同じ形で消す。
      final ctrl = DocumentController(repo, doc);
      ctrl.removeToc(victim);
      await ctrl.flush();
      expect(repo.documentById('n')!.toc.length, 1);
      final gone =
          (repo.localDocumentJson('n')!['metaGone'] as Map)['toc'] as Map;
      expect(gone.containsKey(victim.id), isTrue, reason: '墓石');
      final r = await TocService(repo, ask: aiOk).build('n', regenerate: true);
      expect([for (final e in r.entries) e.title], ['AIの第1章']);
      ctrl.dispose();
    });

    test('開いているノートに、作った目次と集めた文字が反映される(他の編集を消さない)', () async {
      await seed();
      final doc = repo.documentById('n')!;
      final ctrl = DocumentController(repo, doc);
      addTearDown(ctrl.dispose);
      // 画面側でテキストを書いたあと、裏で目次が作られる。
      await TocService(repo, ask: aiOk).build('n');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ctrl.doc.toc.length, 2);
      expect(ctrl.doc.tocMeta!['basedOn'], isNotEmpty);
      expect(ctrl.currentToc, isNotNull);
      // 画面で章の名前を変えて保存 → 目次の作り直しでも残り、画面にも出る。
      ctrl.renameToc(ctrl.doc.toc.first, '私の序章');
      await ctrl.flush();
      await TocService(repo, ask: aiOk).build('n', regenerate: true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ctrl.doc.toc.first.title, '私の序章');
      expect(ctrl.doc.toc.length, 2);
    });

    test('増えたページだけを足す(全体は作り直さない)', () async {
      await seed(pages: 6);
      await TocService(repo, ask: aiOk).build('n');
      expect(calls, 1);
      final before = [for (final e in repo.documentById('n')!.toc) e.id];

      // 変えずに呼んでも、AIは呼ばない。
      await TocService(repo, ask: aiOk).build('n');
      expect(calls, 1, reason: '調べるページが無い');

      // 7〜8ページ目を足す(p7 から新しい章)。
      await repo.editDocument('n', (d) {
        d.pages
          ..add(_pg('p7', text: '新しい章の本文', headings: ['第3章 発展']))
          ..add(_pg('p8', text: '続き'));
      });
      final r = await TocService(repo, ask: aiOk).build('n');
      expect(calls, 2);
      expect(lastPrompt, contains('p.7'));
      expect(lastPrompt, contains('p.8'));
      expect(lastPrompt, isNot(contains('p.2 ')),
          reason: '送るのは増えたページだけ');
      expect(r.analyzedPages, 2);
      final doc = repo.documentById('n')!;
      expect([for (final e in doc.toc) e.title],
          ['AIの第1章', 'AIの第2章', 'AIの第3章']);
      expect([for (final e in doc.toc.take(2)) e.id], before,
          reason: '前の章はそのまま(同じ id)');
      expect(doc.tocBasedOn.length, 8);
    });

    test('文字がまだ無いページは、目次に取り込まない(あとで文字が入ったら足す)', () async {
      await seed(pages: 3);
      await repo.editDocument('n', (d) => d.pages.add(_pg('p4')));
      await TocService(repo, ask: aiOk).build('n');
      expect(repo.documentById('n')!.tocBasedOn.containsKey('p4'), isFalse);
      await repo.editDocument('n', (d) {
        d.pages.last
          ..extractedText = '第2章 本論\n本文'
          ..headings = ['第2章 本論'];
      });
      await TocService(repo, ask: aiOk).build('n');
      expect(repo.documentById('n')!.tocBasedOn.containsKey('p4'), isTrue);
      expect(repo.documentById('n')!.toc.any((e) => e.pageId == 'p4'), isTrue);
    });

    test('200ページを超えるノートは分けて送り、つなぎ目の同じ題は1つにする', () async {
      final t = DateTime(2026, 11, 1);
      await repo.save(StudyDocument(
        id: 'big',
        title: '大きいノート',
        subject: '',
        createdAt: t,
        updatedAt: t,
        pages: [for (var i = 1; i <= 235; i++) _pg('q$i', text: '本文$i')],
      ));
      final prompts = <String>[];
      final r = await TocService(repo, ask: (prompt) async {
        prompts.add(prompt);
        return jsonEncode({
          'chapters': prompts.length == 1
              ? [
                  {'title': '前半の章', 'level': 1, 'page': 1},
                  {'title': 'つなぎ目の章', 'level': 1, 'page': 190},
                ]
              : [
                  {'title': 'つなぎ目の章', 'level': 1, 'page': 201},
                  {'title': '後半の章', 'level': 1, 'page': 210},
                ],
        });
      }).build('big');
      expect(prompts.length, 2);
      expect(prompts[0], contains('p.200'));
      expect(prompts[0], isNot(contains('p.201')));
      expect(prompts[1], contains('p.201'));
      expect(prompts[1], contains('p.235'));
      expect(prompts[1], contains('つなぎ目の章'), reason: '前の分の末尾を渡してつなぐ');
      // 「つなぎ目の章」は p190 と p201 に2回出るが、続けて並ぶ同じ題は1つに。
      final titles = [for (final e in r.entries) e.title];
      expect(titles.where((x) => x == 'つなぎ目の章').length, 1);
      expect(titles, ['前半の章', 'つなぎ目の章', '後半の章']);
    });
  });

  group('CRDT: 目次は1件ごとに混ざる', () {
    Map<String, dynamic> doc(List<Map<String, dynamic>> toc, {Map? gone}) => {
          'id': 'n',
          'title': 'a',
          'pages': [],
          'toc': toc,
          if (gone != null) 'metaGone': {'toc': gone},
        };

    test('別々の端末で足した章が両方残る。消した章は墓石で消えたまま', () {
      Map<String, dynamic> e(String id, String v) =>
          {'id': id, 'title': id, 'lv': 1, 'page': 'p1', 'src': 'ai', 'v': v};
      final a = doc([e('x', '0000000000001-0000-a'), e('onlyA', '0000000000002-0000-a')]);
      final b = doc([e('x', '0000000000001-0000-a'), e('onlyB', '0000000000002-0000-b')]);
      final merged = DocCrdt.mergeDoc(a, b);
      expect({for (final t in merged['toc'] as List) (t as Map)['id']},
          {'x', 'onlyA', 'onlyB'});
      final withGone = DocCrdt.mergeDoc(
          doc([e('x', '0000000000001-0000-a')]),
          doc([], gone: {'x': '0000000000009-0000-b'}));
      expect(withGone['toc'] as List, isEmpty);
    });

    test('toc は欄ごとの版の対象ではなく、一覧として stamp される', () {
      final own = doc([
        {'id': 'a', 'title': 't', 'lv': 1, 'page': 'p1', 'src': 'ai'},
      ]);
      final stamped = DocCrdt.stamp(own, null, Hlc());
      expect(((stamped['toc'] as List).single as Map)['v'], isA<String>());
      expect(stamped['mv'] ?? const {}, isNot(contains('toc')));
    });
  });

  group('文字集め(ノートを開いている間のバックグラウンド)', () {
    late Directory dir;
    late _Repo repo;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('toc_collect');
      Hive.init(dir.path);
      repo = _Repo()..attachDocumentsBoxForTest(await Hive.openBox('documents'));
      await Hive.openBox<dynamic>('settings');
      final t = DateTime(2026, 11, 1);
      await repo.save(StudyDocument(
        id: 'n',
        title: 'n',
        subject: '',
        createdAt: t,
        updatedAt: t,
        pages: [
          _pg('a'),
          _pg('b', text: 'PDFの文字の層'),
          _pg('c'),
          _pg('d'),
        ],
      ));
    });

    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('文字のあるページは飛ばし、1ページずつ読んで保存する(空の欄だけ)', () async {
      final seen = <int>[];
      var concurrent = 0, maxConcurrent = 0;
      final live = repo.documentById('n')!;
      final collector = TocCollector(
        repo: repo,
        docId: 'n',
        pages: () => live.pages,
        gap: Duration.zero,
        flushEvery: 2,
        useDevice: false,
        ocr: (bytes) async {
          concurrent++;
          maxConcurrent = maxConcurrent < concurrent ? concurrent : maxConcurrent;
          seen.add(seen.length);
          await Future<void>.delayed(const Duration(milliseconds: 5));
          concurrent--;
          return [
            const OcrTextLine('第1章 はじめに', top: 0.05, height: 0.05),
            const OcrTextLine('本文', top: 0.3, height: 0.02),
            const OcrTextLine('本文2', top: 0.4, height: 0.02),
          ];
        },
      );
      expect(collector.pending, 3, reason: 'b は文字の層があるので飛ばす');
      // 読んでいる間に、ほかの編集(ページ c への書き込み)が入っても消さない。
      final run = collector.run();
      await repo.editDocument('n', (d) {
        d.pages.firstWhere((p) => p.id == 'd').extractedText = '先に入った文字';
      });
      await run;
      expect(maxConcurrent, 1, reason: '1ページずつ');
      final doc = repo.documentById('n')!;
      expect(doc.pages[0].extractedText, contains('第1章 はじめに'));
      expect(doc.pages[0].headings, ['第1章 はじめに']);
      expect(doc.pages[1].extractedText, 'PDFの文字の層');
      expect(doc.pages[2].extractedText, isNotNull);
      expect(doc.pages[3].extractedText, '先に入った文字',
          reason: '保存の時点で空でなくなっていたら上書きしない');
    });

    test('ペンが触れている間は進まない(離れたら続ける)', () async {
      var busy = true;
      final live = repo.documentById('n')!;
      var ocrCalls = 0;
      final collector = TocCollector(
        repo: repo,
        docId: 'n',
        pages: () => live.pages,
        gap: Duration.zero,
        isBusy: () => busy,
        useDevice: false,
        ocr: (_) async {
          ocrCalls++;
          return const [];
        },
      );
      final run = collector.run();
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(ocrCalls, 0);
      busy = false;
      await run;
      expect(ocrCalls, 3);
    });

    test('止められる(ノートを閉じたとき)', () async {
      final live = repo.documentById('n')!;
      late TocCollector collector;
      var calls = 0;
      collector = TocCollector(
        repo: repo,
        docId: 'n',
        pages: () => live.pages,
        gap: Duration.zero,
        useDevice: false,
        ocr: (_) async {
          if (++calls == 1) collector.stop();
          return const [];
        },
      );
      await collector.run();
      expect(calls, 1);
      expect(collector.running, isFalse);
    });

    test('認識結果の読み取り(上から下の順)', () {
      final lines = TocOcr.parse([
        {'text': '下', 'box': [0.1, 0.8, 0.5, 0.02]},
        {'text': '上', 'box': [0.1, 0.1, 0.5, 0.05]},
        {'text': 'こわれた'},
      ]);
      expect([for (final l in lines) l.text], ['上', '下']);
      expect(lines.first.height, 0.05);
    });
  });
}
