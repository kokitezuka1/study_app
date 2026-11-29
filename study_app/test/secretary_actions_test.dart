import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/agenda_service.dart';
import 'package:study_app/data/flashcards.dart';
import 'package:study_app/data/image_files.dart';
import 'package:study_app/data/import_service.dart';
import 'package:study_app/data/folder_store.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/data/sapuri_service.dart';
import 'package:study_app/data/secretary_actions.dart';
import 'package:study_app/data/secretary_service.dart';
import 'package:study_app/data/study_goals.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';

class _Backend implements SecretaryBackend {
  final kv = <String, Map<String, dynamic>>{};
  final writes = <String>[];
  final blobs = <String, Uint8List>{};
  void Function(String key)? beforeWrite;
  void Function(String key)? afterWrite;
  @override
  String device = 'dev-a';

  @override
  Future<Map<String, dynamic>?> readKv(String key) async => kv[key];

  @override
  Future<void> writeKv(String key, Map<String, dynamic>? data) async {
    beforeWrite?.call(key);
    writes.add(key);
    if (data == null) {
      kv.remove(key);
    } else {
      kv[key] = (jsonDecode(jsonEncode(data)) as Map).cast<String, dynamic>();
    }
    afterWrite?.call(key);
  }

  @override
  Future<Uint8List?> downloadBlob(String key) async => blobs[key];

  @override
  Future<void> upsertAssignment(String recordId, Map<String, Object?> data) =>
      throw UnimplementedError();

  @override
  Future<List<Map<String, dynamic>>> listKv(String prefix,
          {int limit = 200}) async =>
      [
        for (final e in kv.entries)
          if (e.key.startsWith(prefix)) {'key': e.key, 'data': e.value},
      ];
}

class _Repo extends StudyRepository {
  @override
  Future<Uint8List?> ensureImageBytes(String key) async =>
      Uint8List.fromList([1, 2, 3]);
  @override
  Future<void> saveImageWithKey(String key, Uint8List bytes,
      {bool sync = true}) async {}
}

StudyPage _pg(String id) => StudyPage(
    id: id, imageKey: 'img-$id', imageWidth: 1000, imageHeight: 1400);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late _Repo repo;
  late _Backend backend;
  late SecretaryActions svc;
  var now = DateTime(2026, 11, 13, 10);
  var seq = 0;
  var dateSeq = 0;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sec_actions');
    Hive.init(dir.path);
    repo = _Repo()..attachDocumentsBoxForTest(await Hive.openBox('documents'));
    await Hive.openBox<dynamic>('settings');
    await Hive.openBox<dynamic>('app_meta');
    await FlashcardStore.instance.debugReset();
    FolderStore.instance.load();
    backend = _Backend();
    now = DateTime(2026, 11, 13, 10);
    svc = SecretaryActions(
      repo: repo,
      backend: backend,
      clock: () => now,
      pageMaker: (id, t, w, h) async => StudyPage(
          id: id, imageKey: '$id-bg', imageWidth: w, imageHeight: h)
        ..backgroundTemplateStyle = t.style.name
        ..backgroundSpacingMm = t.spacingMm,
    )..claimSettle = Duration.zero;
    SecretaryActions.openHandler = null;
  });

  tearDown(() async {
    svc.dispose();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<void> seedNote(String id,
      {String title = 'ノートA', String group = '', int pages = 2}) async {
    final t = DateTime(2026, 11, 1);
    await repo.save(StudyDocument(
      id: id,
      title: title,
      subject: '英語',
      group: group,
      createdAt: t,
      updatedAt: t,
      pages: [for (var i = 1; i <= pages; i++) _pg('$id-p$i')],
    ));
  }

  Future<Map<String, dynamic>> run(String action, Map<String, dynamic> args,
      {String? id, Map<String, dynamic>? extra}) async {
    final cid = id ?? 'c-20261113-100000-${(++seq).toString().padLeft(4, '0')}';
    await svc.receive(cid, {
      'id': cid,
      'action': action,
      'args': args,
      'at': SecretaryService.jstIso(now),
      'origin': 'test',
      ...?extra,
    });
    return backend.kv['${SecretaryActions.resPrefix}$cid'] ?? {};
  }

  String noteState(String id) {
    final j = Map<String, dynamic>.of(repo.documentById(id)!.toJson())
      ..remove('updated');
    return jsonEncode(j);
  }

  /// 実行 → 戻す → 元どおり → 戻したことを戻す → 実行後と同じ。
  Future<Map<String, dynamic>> roundTrip(String action, Map<String, dynamic> args,
      Object? Function() state) async {
    final before = jsonEncode(state());
    final res = await run(action, args);
    expect(res['state'], 'done', reason: '${res['error']}');
    expect(res['ok'], true);
    expect(res['summary'], isA<String>());
    final after = jsonEncode(state());
    expect(after, isNot(before), reason: '$action は何かを変えるはず');
    expect(res['inverse']['action'], 'restore_snapshot');
    final token = res['inverse']['args']['token'];
    expect(backend.kv['${SecretaryActions.snapPrefix}$token'], isNotNull);
    final undo = await run('restore_snapshot', {'token': token});
    expect(undo['state'], 'done', reason: '${undo['error']}');
    expect(jsonEncode(state()), before, reason: '$action を戻せる');
    final redo = await run('restore_snapshot', undo['inverse']['args']);
    expect(redo['state'], 'done');
    expect(jsonEncode(state()), after, reason: '戻したことも戻せる');
    return res;
  }

  Future<void> seedDeck() async {
    final index = {
      'd1': {
        'title': '英単語',
        'subject': '英語',
        'style': 'words',
        'count': 2,
        'parts': {
          'main': {'from': 0, 'to': 1, 'by': 'part', 'count': 2},
        },
      },
    };
    final part = {
      'cards': [
        {'id': 'd1:1', 'no': '1', 'kind': 'word', 'front': 'apple', 'answer': 'りんご'},
        {'id': 'd1:2', 'no': '2', 'kind': 'word', 'front': 'pear', 'answer': 'なし'},
      ],
    };
    backend.kv['decks'] = index;
    backend.kv['deck:d1:main'] = part;
    await FlashcardStore.instance.debugPut(index, {'d1:main': part});
  }

  Object? deckState() => [
        backend.kv['decks'],
        backend.kv['deck:d1:main'],
        backend.kv.keys.where((k) => k.startsWith('deck:')).toList()..sort(),
      ];

  group('一覧・presence', () {
    test('命令の一覧を書く(version・各命令の形)。同じなら書き直さない', () async {
      expect(await svc.publishCatalog(), isTrue);
      expect(await svc.publishCatalog(), isFalse);
      final c = backend.kv[SecretaryActions.catalogKey]!;
      expect(c['version'], isA<String>());
      final names = {for (final a in c['actions'] as List) a['name']};
      expect(names, containsAll(['note_create', 'text_edit', 'restore_snapshot', 'open']));
      for (final a in c['actions'] as List) {
        expect(a['description'], isNotEmpty);
        expect(a['args'], isA<Map>());
        expect(a['readOnly'], isA<bool>());
        expect(a['needsDevice'], isA<bool>());
      }
      backend.kv[SecretaryActions.catalogKey] = {'version': 'old'};
      expect(await svc.publishCatalog(), isTrue);
      expect(backend.kv[SecretaryActions.catalogKey]!['version'], c['version']);
      // 禁止の語を含む命令名・設定キーは無い。
      final bad = RegExp('sync|server|passphrase|purge|empty', caseSensitive: false);
      expect(names.where((n) => bad.hasMatch('$n')), isEmpty);
      expect(settingDefs().keys.where(bad.hasMatch), isEmpty);
    });

    test('presence を書く(前面・裏)', () async {
      await svc.writePresence();
      var p = backend.kv['secretary:presence:dev-a']!;
      expect(p['foreground'], true);
      expect(p['platform'], isA<String>());
      expect(p.containsKey('name'), isTrue);
      expect(p['at'], endsWith('+09:00'));
      svc.didChangeAppLifecycleState(AppLifecycleState.paused);
      await Future<void>.delayed(Duration.zero);
      expect(backend.kv['secretary:presence:dev-a']!['foreground'], false);
      svc.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(backend.kv['secretary:presence:dev-a']!['foreground'], true);
      p = backend.kv['secretary:presence:dev-a']!;
      expect(p['at'], isNotEmpty);
    });

    test('起動前に届いていた命令も、start で一覧・presence と一緒に実行される', () async {
      await seedNote('n1');
      backend.kv['${SecretaryActions.cmdPrefix}c-1'] = {
        'id': 'c-1',
        'action': 'note_rename',
        'args': {'note': 'n1', 'title': '先に届いた'},
        'at': SecretaryService.jstIso(now),
      };
      await svc.start();
      expect(repo.documentById('n1')!.title, '先に届いた');
      expect(backend.kv['${SecretaryActions.resPrefix}c-1']!['state'], 'done');
      expect(backend.kv[SecretaryActions.catalogKey], isNotNull);
      expect(backend.kv['secretary:presence:dev-a'], isNotNull);
    });
  });

  group('読むだけ', () {
    test('notes_list / note_read / folders_list', () async {
      await seedNote('n1', group: '英語/単語');
      await seedNote('n2', title: 'ノートB');
      var r = await run('notes_list', {});
      expect(r['state'], 'done');
      expect(r.containsKey('inverse'), isFalse);
      expect((r['data']['notes'] as List).length, 2);
      r = await run('notes_list', {'folder': '英語'});
      expect((r['data']['notes'] as List).single['id'], 'n1');
      r = await run('note_read', {'note': 'n1'});
      expect(r['data']['title'], 'ノートA');
      expect((r['data']['pages'] as List).length, 2);
      r = await run('folders_list', {});
      final paths = [for (final f in r['data']['folders']) f['path']];
      expect(paths, containsAll(['英語', '英語/単語']));
      expect(backend.writes.where((k) => k.startsWith(SecretaryActions.snapPrefix)), isEmpty);
    });

    test('decks_list / deck_read / goals_list / vocab_list / settings_read / devices_list / agenda_read', () async {
      await seedDeck();
      var r = await run('decks_list', {});
      expect(r['data']['decks'].single['id'], 'd1');
      r = await run('deck_read', {'deck': 'd1'});
      expect((r['data']['cards'] as List).length, 2);
      r = await run('goals_list', {});
      expect(r['state'], 'done');
      await seedNote('n1');
      r = await run('vocab_add', {'note': 'n1', 'word': 'apple'});
      r = await run('vocab_list', {'note': 'n1'});
      expect(r['data']['vocabulary'].single['word'], 'apple');
      r = await run('settings_read', {}, extra: {'device': 'dev-a'});
      expect(r['state'], 'done');
      expect((r['data']['settings'] as Map).containsKey('theme'), isTrue);
      backend.kv['secretary:presence:dev-x'] = {'foreground': true};
      r = await run('devices_list', {});
      expect(r['data']['devices'].single['device'], 'dev-x');
      r = await run('agenda_read', {'date': '2026-12-01'});
      expect(r['state'], 'done');
    });

    test('prefetch_status: 設定・手元の量・残りの画像・文字起こしの済み/残りを返す(端末の指定が要る)', () async {
      final images = ImageFiles(Directory('${dir.path}/images'));
      await images.init();
      repo.attachImagesForTest(images);
      await seedNote('n1');
      var r = await run('prefetch_status', {});
      expect(r['state'], 'failed');
      r = await run('prefetch_status', {}, extra: {'device': 'dev-a'});
      expect(r['state'], 'done');
      final data = r['data'] as Map;
      for (final k in [
        'mode',
        'localBytes',
        'localSize',
        'imagesRemaining',
        'ocrPagesDone',
        'ocrPagesRemaining',
      ]) {
        expect(data.containsKey(k), isTrue, reason: k);
      }
    });
  });

  group('ノートとページ', () {
    test('note_create(題・フォルダ・教科・用紙)→ 戻すとゴミ箱へ(消さない)', () async {
      final res = await run('note_create', {
        'title': '新しいノート',
        'folder': '理科/物理',
        'subject': '理科',
        'paper': 'grid',
      });
      expect(res['state'], 'done', reason: '${res['error']}');
      final id = res['data']['id'] as String;
      final doc = repo.documentById(id)!;
      expect(doc.group, '理科/物理');
      expect(doc.pages.single.backgroundTemplateStyle, 'grid');
      expect(res['inverse']['action'], 'restore_snapshot');
      final undo = await run('restore_snapshot', res['inverse']['args']);
      expect(repo.documentById(id)!.trashed, isTrue, reason: '完全には消さない');
      await run('restore_snapshot', undo['inverse']['args']);
      expect(repo.documentById(id)!.trashed, isFalse);
    });

    test('rename / move / set_subject / trash / restore', () async {
      await seedNote('n1');
      await roundTrip('note_rename', {'note': 'n1', 'title': '改名'}, () => noteState('n1'));
      await roundTrip('note_move', {'note': 'n1', 'folder': '英語'}, () => noteState('n1'));
      await roundTrip('note_set_subject', {'note': 'n1', 'subject': '数学'}, () => noteState('n1'));
      await roundTrip('note_trash', {'note': 'n1'}, () => noteState('n1'));
      expect(repo.documentById('n1')!.trashed, isTrue, reason: '最後はやり直した状態');
      await roundTrip('note_restore', {'note': 'n1'}, () => noteState('n1'));
    });

    test('note_duplicate は1冊だけ増え、戻すとコピーはゴミ箱へ', () async {
      await seedNote('n1');
      final res = await run('note_duplicate', {'note': 'n1'});
      expect(res['state'], 'done', reason: '${res['error']}');
      final id = res['data']['id'] as String;
      expect(repo.documentById(id)!.title, 'ノートAのコピー');
      await run('restore_snapshot', res['inverse']['args']);
      expect(repo.documentById(id)!.trashed, isTrue);
      expect(repo.documentById('n1')!.trashed, isFalse);
    });

    test('page_add / page_delete / page_move / page_set_template', () async {
      await seedNote('n1', pages: 3);
      final add = await roundTrip('page_add', {'note': 'n1', 'at': 2, 'paper': 'dotGrid'}, () => noteState('n1'));
      expect(repo.documentById('n1')!.pages[1].id, add['data']['page']);
      await roundTrip('page_delete', {'note': 'n1', 'page': 2}, () => noteState('n1'));
      await roundTrip('page_move', {'note': 'n1', 'page': 1, 'to': 3}, () => noteState('n1'));
      await roundTrip('page_set_template', {'note': 'n1', 'page': 1, 'paper': 'horizontalLines'}, () => noteState('n1'));
    });

    test('page_duplicate: 直後に複製(書き込みごと・新しいid)。戻せて、同じ命令を2回しても1つ', () async {
      await seedNote('n1', pages: 2);
      await repo.editDocument('n1', (d) {
        d.pages.first.strokes.add(Stroke(
            id: 's1',
            color: 1,
            width: 2,
            isMarker: false,
            points: const [Offset(1, 1), Offset(5, 5)]));
      });
      final first = repo.documentById('n1')!.pages.first;
      final res = await roundTrip(
          'page_duplicate', {'note': 'n1', 'page': 1}, () => noteState('n1'));
      final pages = repo.documentById('n1')!.pages;
      expect(pages.length, 3);
      expect(pages[1].id, res['data']['page']);
      expect(pages[1].id, isNot(first.id));
      expect(pages[1].strokes.single.points, first.strokes.single.points);
      expect(pages[1].strokes.single.id, isNot('s1'));
      expect(pages[1].imageKey, isNot(first.imageKey));
      await run('page_duplicate', {'note': 'n1', 'page': 1}, id: 'c-dup2');
      await run('page_duplicate', {'note': 'n1', 'page': 1}, id: 'c-dup2');
      expect(repo.documentById('n1')!.pages.length, 4, reason: '同じ命令の2回目は増やさない');
    });

    test('note_favorite: お気に入りに入れる・外す(戻せる)', () async {
      await seedNote('n1');
      await roundTrip('note_favorite', {'note': 'n1', 'favorite': true}, () => noteState('n1'));
      expect(repo.documentById('n1')!.favorite, isTrue);
      expect(repo.documentById('n1')!.toJson()['favorite'], true);
      await roundTrip('note_favorite', {'note': 'n1', 'favorite': false}, () => noteState('n1'));
    });

    test('note_set_binding: 右とじ・左とじにする(戻せる)', () async {
      await seedNote('n1');
      await roundTrip('note_set_binding', {'note': 'n1', 'rightToLeft': true}, () => noteState('n1'));
      expect(repo.documentById('n1')!.rightToLeft, isTrue);
      await roundTrip('note_set_binding', {'note': 'n1', 'rightToLeft': false}, () => noteState('n1'));
      expect(repo.documentById('n1')!.rightToLeft, isFalse);
    });

    test('最後の1ページは消せない', () async {
      await seedNote('n1', pages: 1);
      final r = await run('page_delete', {'note': 'n1', 'page': 1});
      expect(r['state'], 'failed');
      expect(repo.documentById('n1')!.pages.length, 1);
    });

    test('text_add / text_edit / text_delete と、付箋・アウトライン・単語', () async {
      await seedNote('n1');
      final add = await roundTrip('text_add', {'note': 'n1', 'page': 1, 'text': 'こんにちは'}, () => noteState('n1'));
      final tid = add['data']['id'] as String;
      await run('text_add', {'note': 'n1', 'page': 1, 'text': '文字'}, id: 'c-fixed');
      await roundTrip('text_edit', {'note': 'n1', 'id': tid, 'text': '直した', 'color': 0xFFD93025}, () => noteState('n1'));
      await roundTrip('text_delete', {'note': 'n1', 'id': tid}, () => noteState('n1'));
      await roundTrip('sticker_add', {'note': 'n1', 'page': 2, 'label': 'apple'}, () => noteState('n1'));
      final o = await roundTrip('outline_add', {'note': 'n1', 'page': 2, 'title': '第1章'}, () => noteState('n1'));
      final oid = o['data']['id'];
      await run('outline_add', {'note': 'n1', 'page': 1, 'title': '章'}, id: 'c-o2');
      final oid2 = repo.documentById('n1')!.outline.last.id;
      await roundTrip('outline_rename', {'note': 'n1', 'id': oid2, 'title': '改'}, () => noteState('n1'));
      await roundTrip('outline_delete', {'note': 'n1', 'id': oid2}, () => noteState('n1'));
      expect(oid, isNotNull);
      final v = await roundTrip('vocab_add', {'note': 'n1', 'word': 'apple', 'meaning': 'りんご'}, () => noteState('n1'));
      await roundTrip('vocab_delete', {'note': 'n1', 'id': v['data']['id']}, () => noteState('n1'));
    });

    test('目次: toc_read / toc_generate / toc_rename(控えがあり、戻せる。本人が直した章は残る)', () async {
      await seedNote('n1', pages: 4);
      // 文字のあるページが無いと作れない。
      var r = await run('toc_generate', {'note': 'n1'});
      expect(r['state'], 'failed');
      await repo.editDocument('n1', (d) {
        for (var i = 0; i < d.pages.length; i++) {
          d.pages[i]
            ..extractedText = i == 0 ? '第1章 はじめに\n本文' : i == 2 ? '第2章 本論\n本文' : '本文'
            ..headings = [if (i == 0) '第1章 はじめに', if (i == 2) '第2章 本論'];
        }
      });
      var asks = 0;
      SecretaryActions.tocAsk = (prompt) async {
        asks++;
        return jsonEncode({
          'chapters': [
            {'title': 'はじめに', 'level': 1, 'page': 1, 'summary': '導入'},
            {'title': '本論', 'level': 1, 'page': 3},
          ],
        });
      };
      addTearDown(() => SecretaryActions.tocAsk = null);

      r = await run('toc_read', {'note': 'n1'});
      expect(r['state'], 'done');
      expect(r['data']['toc'], isEmpty);

      final gen = await roundTrip('toc_generate', {'note': 'n1'}, () => noteState('n1'));
      expect(asks, greaterThan(0));
      expect(gen['data']['usedAi'], isTrue);
      expect(gen['data']['count'], 2);
      r = await run('toc_read', {'note': 'n1'});
      final toc = (r['data']['toc'] as List).cast<Map>();
      expect([for (final t in toc) t['title']], ['はじめに', '本論']);
      expect([for (final t in toc) t['page']], [1, 3]);
      expect([for (final t in toc) t['to']], [2, 4], reason: '章の範囲');
      expect(toc.first['summary'], '導入');

      final id = toc.first['id'] as String;
      await roundTrip('toc_rename', {'note': 'n1', 'id': id, 'title': '序章'}, () => noteState('n1'));
      expect(repo.documentById('n1')!.toc.first.source, TocEntry.sourceUser);
      // 作り直しでも、直した章は残る。
      await run('toc_generate', {'note': 'n1'}, id: 'c-toc-regen');
      expect(repo.documentById('n1')!.toc.first.title, '序章');
      expect(repo.documentById('n1')!.toc.length, 2);
      // 戻す: 作り直しの前の状態へ。
      final before = noteState('n1');
      final again = await run('toc_generate', {'note': 'n1'});
      await run('restore_snapshot', again['inverse']['args']);
      expect(noteState('n1'), before);
    });

    test('開いているノートが更新され、入力中のテキストボックスは上書きしない', () async {
      await seedNote('n1');
      await run('text_add', {'note': 'n1', 'page': 1, 'text': '元'}, id: 'c-t');
      final changes = <String>[];
      repo.homeSync.remoteChanges.listen(changes.add);
      final tid = repo.documentById('n1')!.pages.first.textNotes.single.id;
      await run('text_edit', {'note': 'n1', 'id': tid, 'text': '秘書'});
      await Future<void>.delayed(Duration.zero);
      expect(changes, contains('n1'), reason: '開いているノートに知らせる');
    });
  });

  group('開いているノート', () {
    test('開いているノートに反映され、入力中のテキストボックスは上書きしない', () async {
      await seedNote('n1');
      await run('text_add', {'note': 'n1', 'page': 1, 'text': '元'}, id: 'c-a');
      await run('text_add', {'note': 'n1', 'page': 1, 'text': '別'}, id: 'c-b');
      final doc = repo.documentById('n1')!;
      final ctrl = DocumentController(repo, doc);
      final boxes = doc.pages.first.textNotes;
      final editing = boxes.first;
      final other = boxes.last;
      ctrl.beginTextEdit(editing, isNew: false);
      await run('text_edit', {'note': 'n1', 'id': editing.id, 'text': '秘書が直した'});
      await run('text_edit', {'note': 'n1', 'id': other.id, 'text': '秘書が直した2'});
      await Future<void>.delayed(const Duration(milliseconds: 50));
      TextNote now(String id) =>
          ctrl.doc.pages.first.textNotes.firstWhere((t) => t.id == id);
      expect(now(other.id).text, '秘書が直した2', reason: '入力中でない箱は、開いている画面に反映される');
      expect(now(editing.id).text, '元', reason: '入力中の箱は上書きしない');
      ctrl.dispose();
    });
  });

  group('フォルダ', () {
    test('create / rename(ノートも移る)/ color / delete', () async {
      await seedNote('n1', group: '英語/単語');
      Object? st() => [FolderStore.instance.treeOf(''), noteState('n1')];
      await roundTrip('folder_create', {'name': '数学'}, st);
      await roundTrip('folder_rename', {'path': '英語', 'name': '外国語'}, st);
      await roundTrip('folder_color', {'path': '外国語', 'color': 0xFF2F7CF6}, st);
      await roundTrip('folder_delete', {'path': '外国語/単語'}, st);
      Object? fav() => [
        FolderStore.instance.favoritePaths,
        (FolderStore.instance.treeOf('').entries.toList()..sort((a, b) => a.key.compareTo(b.key))).map((e) => '${e.key}:${e.value}').toList(),
      ];
      await roundTrip('folder_favorite', {'path': '数学', 'favorite': true}, fav);
      await run('folder_favorite', {'path': '数学', 'favorite': true}, id: 'c-ffav');
      expect(FolderStore.instance.isFavorite('数学'), isTrue);
      // 名前を変えても、お気に入りの印はついていく。消すと印も消え、戻すと印も戻る。
      await roundTrip('folder_rename', {'path': '数学', 'name': '算数'}, fav);
      expect(FolderStore.instance.isFavorite('算数'), isTrue);
      await roundTrip('folder_delete', {'path': '算数'}, fav);
      expect(FolderStore.instance.isFavorite('算数'), isFalse, reason: '消したら印も消える');
    });
  });

  group('単語カード', () {
    test('deck_create / deck_rename / card_add / card_edit / card_delete', () async {
      await seedDeck();
      final created = await run('deck_create', {'title': '新しい束', 'subject': '国語'});
      expect(created['state'], 'done', reason: '${created['error']}');
      final id = created['data']['id'] as String;
      expect(id.contains(':'), isFalse);
      await run('restore_snapshot', created['inverse']['args']);
      expect(backend.kv['decks']!.containsKey(id), isFalse);
      await roundTrip('deck_rename', {'deck': 'd1', 'title': '改名'}, deckState);
      final add = await roundTrip('card_add', {'deck': 'd1', 'front': 'orange', 'answer': 'みかん'}, deckState);
      expect((backend.kv['decks']!['d1'] as Map)['count'], 3);
      final cid = add['data']['id'];
      await run('card_add', {'deck': 'd1', 'front': 'z', 'answer': 'y'}, id: 'c-card2');
      await roundTrip('card_edit', {'deck': 'd1', 'id': 'd1:1', 'answer': 'リンゴ'}, deckState);
      await roundTrip('card_delete', {'deck': 'd1', 'id': 'd1:2'}, deckState);
      expect(cid, isNotNull);
    });

    test('card_reset と test_range_set', () async {
      await seedDeck();
      final store = FlashcardStore.instance;
      await store.restoreProgressBulk('d1', {
        'd1:1': const CardProgress(stability: 9, reps: 3, due: 5),
      });
      String prog() => jsonEncode(store.stateOf('d1', 'd1:1').toJson()
        ..remove('t'));
      await roundTrip('card_reset', {'deck': 'd1', 'id': 'd1:1'}, prog);
      await roundTrip('test_range_set', {'deck': 'd1', 'from': 1, 'to': 2, 'by': 'no'},
          () => (store.rawTestRange('d1')?.toJson() ?? {})..remove('updated'));
    });
  });

  group('予定・目標・設定・画面', () {
    test('agenda_check / uncheck / hide / unhide(同じ命令を2回しても同じ)', () async {
      final date = '2027-01-${(++dateSeq + 10)}';
      await Hive.box('settings').put(
          'agenda:$date',
          jsonEncode({
            'date': date,
            'blocks': [
              {'id': 'b1', 'slot': 's', 'items': [{'id': 'i1', 'task': 'x', 'minutes': 10}]},
            ],
          }));
      final a = AgendaService.instance;
      Object? st() => [a.isChecked(date, 'i1'), a.isHidden(date, 'i1')];
      await roundTrip('agenda_check', {'date': date, 'item': 'i1'}, st);
      await run('agenda_check', {'date': date, 'item': 'i1'});
      await run('agenda_check', {'date': date, 'item': 'i1'});
      expect(a.isChecked(date, 'i1'), isTrue);
      await roundTrip('agenda_uncheck', {'date': date, 'item': 'i1'}, st);
      await roundTrip('agenda_hide', {'date': date, 'item': 'i1'}, st);
      await run('agenda_hide', {'date': date, 'item': 'i1'});
      await roundTrip('agenda_unhide', {'date': date, 'item': 'i1'}, st);
    });

    test('sapuri_read(URLを含まない)と sapuri_self_report(2回実行しても同じ・戻せる)', () async {
      const url = 'https://private.example/secret-token-xyz';
      await Hive.box('settings').put(
          SapuriService.scheduleKey,
          jsonEncode({
            'updated': 'u',
            'courses': {
              'eng': {
                'label': '英語',
                'url': url,
                'lectures': [
                  {'n': 1, 'name': '一', 'status': 'done'},
                  {'n': 2, 'name': '二', 'status': 'todo'},
                ],
              },
            },
            'weeks': [
              {
                'start': '2026-11-09',
                'cells': {
                  'eng': {'lectures': [1, 2], 'status': ['done', 'todo'], 'done': 1, 'total': 2, 'ratio': 0.5},
                },
              },
            ],
          }));
      SapuriService.instance.reload();
      final r = await run('sapuri_read', {});
      expect(r['state'], 'done', reason: '${r['error']}');
      expect(jsonEncode(r), isNot(contains('secret-token')));
      expect(jsonEncode(r), isNot(contains('http')));
      final lectures = r['data']['courses'].single['lectures'] as List;
      expect(lectures.map((l) => l['verifiedStatus']), ['done', 'todo']);
      final svc = SapuriService.instance;
      Object? st() => [svc.isSelfReported('eng', 1), svc.isSelfReported('eng', 2)];
      await roundTrip('sapuri_self_report', {'course': 'eng', 'lecture': 2, 'done': true}, st);
      await run('sapuri_self_report', {'course': 'eng', 'lecture': 2, 'done': true});
      await run('sapuri_self_report', {'course': 'eng', 'lecture': 2, 'done': true});
      expect(svc.isSelfReported('eng', 2), isTrue);
      // 表の確認済みの状態は変わらない。
      expect(svc.schedule!.course('eng')!.lecture(2)!.status, SapuriStatus.todo);
      await roundTrip('sapuri_self_report', {'course': 'eng', 'lecture': 2, 'done': false}, st);
    });

    test('english_add は kv englishDrill:add:{id} に仕様どおり書き、戻すと消える', () async {
      Object? st() => {
            for (final e in backend.kv.entries)
              if (e.key.startsWith('englishDrill:add:')) e.key: e.value
          };
      final res = await roundTrip(
          'english_add',
          {
            'type': 'ja2en',
            'prompt': '私は毎日英語を勉強する。',
            'points': ['時制'],
            'model': 'I study English every day.',
            'note': '2023 阪大 第4問',
            'now': true,
          },
          st);
      final id = res['data']['id'];
      final row = backend.kv['englishDrill:add:$id']!;
      expect(row['type'], 'ja2en');
      expect(row['points'], ['時制']);
      expect(row['source'], 'secretary');
      expect(row['now'], true);
      final again = await run('english_add', {'type': 'free', 'prompt': 'Write.', 'words': 80});
      final key = 'englishDrill:add:${again['data']['id']}';
      final data = backend.kv[key]!;
      expect(data['type'], 'free');
      expect(data['prompt'], 'Write.');
      expect(data['words'], 80);
      expect(data['source'], 'secretary');
      expect(data['now'], false);
      expect(data['at'], now.millisecondsSinceEpoch);
      expect(data.containsKey('model'), isFalse);
      final bad = await run('english_add', {'type': 'essay', 'prompt': 'x'});
      expect(bad['state'], 'failed');
      expect((await run('english_add', {'type': 'free', 'prompt': '  '}))['state'], 'failed');
    });

    test('goal_add / goal_edit / goal_delete', () async {
      Object? st() => ([for (final g in StudyGoals.instance.goals) g.toMap()]..sort((a, b) => '${a['id']}'.compareTo('${b['id']}')));
      final add = await roundTrip('goal_add', {'title': '共通テスト', 'date': '2027-01-16'}, st);
      await run('goal_add', {'title': '共通テスト', 'date': '2027-01-16'}, id: 'c-g2');
      final id = add['data']['id'];
      await roundTrip('goal_edit', {'id': id, 'title': '本番', 'pinned': true}, st);
      await roundTrip('goal_delete', {'id': id}, st);
    });

    test('setting_set(許可リスト・型の確認・戻す)', () async {
      final d = {'device': 'dev-a'};
      Future<Map<String, dynamic>> set(String k, Object? v) async {
        final res = await run('setting_set', {'key': k, 'value': v}, extra: d);
        return res;
      }

      var res = await set('pageTurnDefault', 'vertical');
      expect(res['state'], 'done', reason: '${res['error']}');
      expect((await set('writing.railLeft', true))['state'], 'done');
      expect((await set('penColor', {'slot': 'ball', 'color': 0xFFD93025}))['state'], 'done');
      expect((await set('theme', 'dark'))['state'], 'done');
      expect(settingDefs()['theme']!.read(), 'dark');
      expect(settingDefs()['pageTurnDefault']!.read(), 'vertical');
      final undo = await run('restore_snapshot', res['inverse']['args']);
      expect(undo['state'], 'done');
      expect(settingDefs()['pageTurnDefault']!.read(), isNull);
      // 型・許可リストの確認。
      expect((await set('pageTurnDefault', 'diagonal'))['state'], 'failed');
      expect((await set('writing.railLeft', 'yes'))['state'], 'failed');
      expect((await set('homeServerUrl', 'x'))['state'], 'failed');
      expect((await set('toolbarLayout', ['nope']))['state'], 'failed');
      expect((await set('penStyles', {'pen': {'opacity': 3}}))['state'], 'failed');
    });

    test('open は device 指定の端末で実行され、画面を開く口を呼ぶ', () async {
      await seedNote('n1');
      final opened = <Map<String, dynamic>>[];
      SecretaryActions.openHandler = (args) async => opened.add(args);
      var r = await run('open', {'target': 'note', 'note': 'n1', 'page': 2}, extra: {'device': 'dev-a'});
      expect(r['state'], 'done', reason: '${r['error']}');
      expect(opened.single['pageIndex'], 1);
      r = await run('open', {'target': 'note', 'note': 'n1'});
      expect(r['state'], 'failed', reason: 'device の指定が要る');
      expect(opened.length, 1);
      r = await run('open', {'target': 'note', 'note': 'nope'}, extra: {'device': 'dev-a'});
      expect(r['state'], 'failed');
      SecretaryActions.openHandler = null;
      r = await run('open', {'target': 'agenda'}, extra: {'device': 'dev-a'});
      expect(r['state'], 'failed');
    });
  });

  group('引数の誤り・存在しない id', () {
    test('すべての書く命令が、誤った引数・存在しない id で failed になり、何も変えない', () async {
      await seedNote('n1');
      await seedDeck();
      final bad = <String, List<Map<String, dynamic>>>{
        'note_create': [{}, {'title': ''}, {'title': 1}, {'title': 'a', 'paper': 'zzz'}],
        'note_rename': [{'note': 'n1'}, {'note': 'none', 'title': 'x'}],
        'note_move': [{'note': 'none', 'folder': 'a'}],
        'note_set_subject': [{'note': 'none', 'subject': 'a'}],
        'note_duplicate': [{'note': 'none'}],
        'note_trash': [{'note': 'none'}],
        'note_restore': [{'note': 'none'}],
        'page_add': [{'note': 'none'}, {'note': 'n1', 'paper': 'zzz'}],
        'page_delete': [{'note': 'n1', 'page': 99}, {'note': 'none', 'page': 1}],
        'page_duplicate': [{'note': 'n1', 'page': 99}, {'note': 'none', 'page': 1}],
        'note_favorite': [{'note': 'none', 'favorite': true}, {'note': 'n1'}, {'note': 'n1', 'favorite': 'yes'}],
        'note_set_binding': [{'note': 'none', 'rightToLeft': true}, {'note': 'n1'}, {'note': 'n1', 'rightToLeft': 'yes'}],
        'folder_favorite': [{'path': 'none', 'favorite': true}, {'path': '', 'favorite': true}, {'path': 'none'}],
        'page_move': [{'note': 'n1', 'page': 1, 'to': 99}],
        'page_set_template': [{'note': 'n1', 'page': 1}, {'note': 'n1', 'page': 9, 'paper': 'grid'}],
        'text_add': [{'note': 'n1', 'text': ' '}, {'note': 'none', 'text': 'a'}, {'note': 'n1', 'page': 9, 'text': 'a'}],
        'text_edit': [{'note': 'n1', 'id': 'none', 'text': 'a'}],
        'text_delete': [{'note': 'n1', 'id': 'none'}],
        'outline_add': [{'note': 'n1', 'page': 1, 'title': ''}],
        'outline_rename': [{'note': 'n1', 'id': 'none', 'title': 'a'}],
        'outline_delete': [{'note': 'n1', 'id': 'none'}],
        'toc_generate': [{'note': 'none'}, {'note': 'n1'}, {}],
        'toc_rename': [{'note': 'n1', 'id': 'none', 'title': 'a'}, {'note': 'none', 'id': 'x', 'title': 'a'}],
        'toc_read': [{'note': 'none'}, {}],
        'sticker_add': [{'note': 'none'}, {'note': 'n1', 'page': 9}],
        'folder_create': [{}, {'name': ' '}],
        'folder_rename': [{'path': 'none', 'to': 'x'}, {'path': 'none'}],
        'folder_color': [{'path': 'none', 'color': 1}],
        'folder_delete': [{'path': 'none'}],
        'deck_create': [{'title': ''}],
        'deck_rename': [{'deck': 'none', 'title': 'a'}],
        'card_add': [{'deck': 'none', 'front': 'a', 'answer': 'b'}, {'deck': 'd1', 'front': 'a'}],
        'card_edit': [{'deck': 'd1', 'id': 'none'}],
        'card_delete': [{'deck': 'd1', 'id': 'none'}],
        'card_reset': [{'deck': 'none'}, {'deck': 'd1', 'id': 'none'}],
        'test_range_set': [{'deck': 'none', 'from': 1, 'to': 2}, {'deck': 'd1', 'from': 5, 'to': 2}, {'deck': 'd1'}],
        'agenda_check': [{'item': 'x', 'date': 'bad'}, {'item': 'x', 'date': '2030-01-01'}],
        'agenda_uncheck': [{'item': 'x', 'date': 'bad'}],
        'agenda_hide': [{'item': 'x', 'date': '2030-01-01'}],
        'agenda_unhide': [{'item': 'x', 'date': 'bad'}],
        'sapuri_self_report': [{'course': 'none', 'lecture': 1, 'done': true}, {'course': 'eng', 'lecture': 99, 'done': true}, {'course': 'eng', 'done': true}],
        'sapuri_read': [{'week': 'bad'}],
        'goal_add': [{'title': 'a', 'date': 'bad'}, {'title': '', 'date': '2027-01-01'}],
        'english_add': [{'type': 'essay', 'prompt': 'x'}, {'type': 'free', 'prompt': ' '}, {'type': 'free'}],
        'goal_edit': [{'id': 'none'}],
        'goal_delete': [{'id': 'none'}],
        'vocab_add': [{'note': 'n1', 'word': ' '}, {'note': 'none', 'word': 'a'}],
        'vocab_delete': [{'note': 'n1', 'id': 'none'}],
        'setting_set': [{'key': 'nope', 'value': 1}, {'key': 'theme', 'value': 'red'}],
        'open': [{'target': 'zzz'}, {'target': 'deck', 'deck': 'none'}],
        'restore_snapshot': [{'token': 'none'}, {}],
        'note_read': [{'note': 'none'}, {}],
        'deck_read': [{'deck': 'none'}],
        'notes_list': [{'limit': 'x'}],
        'folders_list': [],
        'decks_list': [],
        'agenda_read': [{'date': 'bad'}],
        'goals_list': [],
        'vocab_list': [{'note': 'none'}],
        'settings_read': [{'keys': ['nope']}],
        'devices_list': [],
        'prefetch_status': [],
        'pdf_import': [{}, {'blob': 'x'}, {'title': 'a'}, {'blob': ' ', 'title': 'a'}, {'blob': 'x', 'title': ' '}, {'blob': 'missing.pdf', 'title': 'a', 'folder': '新しい/下'}],
        'pdf_append': [{'note': 'none', 'blob': 'x'}, {'note': 'n1'}, {'note': 'n1', 'blob': 'missing.pdf'}, {'note': 'n1', 'blob': 'x', 'at': 0}],
      };
      expect({for (final a in svc.actions) a.name}, bad.keys.toSet(),
          reason: '新しい命令には、誤りのテストも足すこと');
      final before = noteState('n1');
      final deckBefore = jsonEncode(deckState());
      for (final e in bad.entries) {
        for (final args in e.value) {
          final extra = e.key == 'open' || e.key == 'setting_set' || e.key == 'settings_read'
              ? {'device': 'dev-a'}
              : null;
          final r = await run(e.key, args, extra: extra);
          expect(r['state'], 'failed', reason: '${e.key} $args');
          expect(r['ok'], false);
          expect(r['error'], isNotEmpty);
        }
      }
      expect(noteState('n1'), before);
      expect(jsonEncode(deckState()), deckBefore);
    });
  });

  group('PDFの取り込み', () {
    // 1x1 の PNG(画像の大きさを読めればよい)。
    final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==');
    var renders = 0;

    // 結果が消えた状態で、別の端末(新しい実行器)が同じ命令を受ける。
    void forget(String id) {
      backend.kv.remove('${SecretaryActions.resPrefix}$id');
      svc.dispose();
      svc = SecretaryActions(
          repo: repo, backend: backend, clock: () => now)
        ..claimSettle = Duration.zero;
    }

    setUp(() {
      renders = 0;
      backend.blobs['secretary/a.pdf'] = Uint8List.fromList([37, 80, 68, 70]);
      SecretaryActions.pdfRenderer = (bytes) async {
        renders++;
        final images = [for (var i = 0; i < 3; i++) Uint8List.fromList(png)];
        return PdfPages(
          images,
          PdfImportInfo(
            images: images,
            texts: ['第1章 はじめに\n本文', '', '第2章 つづき\n本文'],
            headings: [['第1章 はじめに'], [], ['第2章 つづき']],
            outline: [
              (title: '第1章', level: 1, page: 0),
              (title: '第2章', level: 1, page: 2),
            ],
          ),
        );
      };
    });
    tearDown(() => SecretaryActions.pdfRenderer = null);

    test('pdf_import: ノートができる(ページ・文字の層・しおりの目次・フォルダ)。戻すとゴミ箱とフォルダ', () async {
      final r = await run('pdf_import',
          {'blob': 'secretary/a.pdf', 'title': '過去問', 'folder': '英語/長文', 'subject': '英語'},
          id: 'c-pdf1');
      expect(r['state'], 'done', reason: '${r['error']}');
      final id = r['data']['id'] as String;
      final doc = repo.documentById(id)!;
      expect(doc.title, '過去問');
      expect(doc.subject, '英語');
      expect(doc.group, '英語/長文');
      expect(doc.pages.length, 3);
      expect(doc.pages.first.imageKey, isNotEmpty);
      expect(doc.pages[0].extractedText, contains('第1章'));
      expect(doc.pages[1].extractedText, anyOf(isNull, isEmpty));
      expect(doc.toc.map((t) => t.title), ['第1章', '第2章']);
      expect(doc.toc.every((t) => t.source == TocEntry.sourcePdf), isTrue);
      expect(doc.toc[1].pageId, doc.pages[2].id);
      expect(FolderStore.instance.allFolders([doc]), containsAll(['英語', '英語/長文']));
      expect(r['data']['createdFolder'], '英語');

      final undo = await run('restore_snapshot', r['inverse']['args']);
      expect(undo['state'], 'done', reason: '${undo['error']}');
      expect(repo.documentById(id)!.trashedAt, isNotNull, reason: '消さずにゴミ箱へ');
      expect(FolderStore.instance.treeOf(''), isEmpty, reason: '作ったフォルダは戻す');
      final redo = await run('restore_snapshot', undo['inverse']['args']);
      expect(redo['state'], 'done');
      expect(repo.documentById(id)!.trashedAt, isNull);
      expect(FolderStore.instance.allFolders([repo.documentById(id)!]), contains('英語/長文'));
    });

    test('pdf_import: 同じ命令を2回実行しても1つ(控えは最初のまま)', () async {
      final r1 = await run('pdf_import', {'blob': 'secretary/a.pdf', 'title': '一つ'}, id: 'c-pdf2');
      forget('c-pdf2');
      final r2 = await run('pdf_import', {'blob': 'secretary/a.pdf', 'title': '一つ'}, id: 'c-pdf2');
      expect(r2['state'], 'done');
      expect(renders, 1, reason: '2回目は描画し直さない');
      expect(repo.localDocumentIds().where((i) => i.startsWith('c-pdf2-')).length, 1);
      expect(repo.documentById(r1['data']['id'])!.pages.length, 3);
      expect(r2['inverse']['args']['token'], r1['inverse']['args']['token']);
      await run('restore_snapshot', r2['inverse']['args']);
      expect(repo.documentById(r1['data']['id'])!.trashedAt, isNotNull);
    });

    test('pdf_import: blob が無ければ failed(何も作らない・フォルダも作らない)', () async {
      final r = await run('pdf_import', {'blob': 'nope.pdf', 'title': 'x', 'folder': '新規'});
      expect(r['state'], 'failed');
      expect(r['error'], contains('nope.pdf'));
      expect(repo.localDocumentIds(), isEmpty);
      expect(FolderStore.instance.treeOf(''), isEmpty);
      // 空のPDFも、ページが無ければ failed。
      SecretaryActions.pdfRenderer = (_) async => PdfPages([], null);
      final e = await run('pdf_import', {'blob': 'secretary/a.pdf', 'title': 'y'});
      expect(e['state'], 'failed');
      expect(repo.localDocumentIds(), isEmpty);
    });

    test('pdf_import: 既存のフォルダはそのまま使い、戻してもフォルダは消えない', () async {
      await seedNote('n1', group: '英語');
      final r = await run('pdf_import', {'blob': 'secretary/a.pdf', 'title': 'x', 'folder': '英語'});
      expect(r['state'], 'done');
      expect(r['data'].containsKey('createdFolder'), isFalse);
      await run('restore_snapshot', r['inverse']['args']);
      expect(FolderStore.instance.allFolders([repo.documentById('n1')!]), contains('英語'));
    });

    test('pdf_append: 最後・指定位置に足し、戻すと足したページだけが消える(ほかの編集は残る)', () async {
      await seedNote('n1', pages: 2);
      final r = await run('pdf_append', {'note': 'n1', 'blob': 'secretary/a.pdf'}, id: 'c-app1');
      expect(r['state'], 'done', reason: '${r['error']}');
      var doc = repo.documentById('n1')!;
      expect(doc.pages.length, 5);
      expect(doc.pages.take(2).map((p) => p.id), ['n1-p1', 'n1-p2']);
      expect(doc.pages.skip(2).map((p) => p.id), ['c-app1-p1', 'c-app1-p2', 'c-app1-p3']);
      expect(doc.toc.length, 2);
      expect(doc.pages[2].extractedText, contains('第1章'));
      expect(r['data']['firstPage'], 3);
      // 足したあとの、本人の編集。
      await repo.editDocument('n1', (d) => d.title = '本人が改名');
      final undo = await run('restore_snapshot', r['inverse']['args']);
      expect(undo['state'], 'done', reason: '${undo['error']}');
      doc = repo.documentById('n1')!;
      expect(doc.pages.map((p) => p.id), ['n1-p1', 'n1-p2']);
      expect(doc.toc, isEmpty);
      expect(doc.tocMeta, isNull);
      expect(doc.title, '本人が改名', reason: 'ほかの編集は残る');
      final redo = await run('restore_snapshot', undo['inverse']['args']);
      expect(redo['state'], 'done');
      expect(repo.documentById('n1')!.pages.length, 5);
      expect(repo.documentById('n1')!.toc.length, 2);
      await run('restore_snapshot', redo['inverse']['args']);
      expect(repo.documentById('n1')!.pages.length, 2);

      // 指定の位置(1ページ目の前)。2回実行しても足されるのは1回。
      final r2 = await run('pdf_append', {'note': 'n1', 'blob': 'secretary/a.pdf', 'at': 1}, id: 'c-app2');
      expect(r2['state'], 'done');
      expect(repo.documentById('n1')!.pages.first.id, 'c-app2-p1');
      expect(repo.documentById('n1')!.pages.length, 5);
      forget('c-app2');
      final r3 = await run('pdf_append', {'note': 'n1', 'blob': 'secretary/a.pdf', 'at': 1}, id: 'c-app2');
      expect(r3['state'], 'done');
      expect(repo.documentById('n1')!.pages.length, 5);
      expect(r3['inverse']['args']['token'], 'c-app2');
    });

    test('実行中は running の at を書き直す(止まったと見なされない)', () async {
      final ats = <String>[];
      backend.beforeWrite = (key) {};
      backend.afterWrite = (key) {
        final v = backend.kv[key]!;
        if (key == '${SecretaryActions.resPrefix}c-hb' && v['state'] == 'running') {
          ats.add('${v['at']}');
        }
      };
      svc.runningHeartbeat = const Duration(milliseconds: 20);
      SecretaryActions.pdfRenderer = (bytes) async {
        now = now.add(const Duration(minutes: 3));
        await Future<void>.delayed(const Duration(milliseconds: 100));
        now = now.add(const Duration(minutes: 3));
        await Future<void>.delayed(const Duration(milliseconds: 100));
        return PdfPages([Uint8List.fromList(png)], null);
      };
      final r = await run('pdf_import', {'blob': 'secretary/a.pdf', 'title': '長い'}, id: 'c-hb');
      expect(r['state'], 'done', reason: '${r['error']}');
      expect(ats.toSet().length, greaterThanOrEqualTo(3), reason: '$ats');
      expect(backend.kv['${SecretaryActions.resPrefix}c-hb']!['state'], 'done');
    });
  });

  group('命令の取り扱い', () {
    test('控えは実行より先に書かれ、結果に inverse が付く', () async {
      await seedNote('n1');
      String? atSnapshot;
      backend.beforeWrite = (key) {
        if (key.startsWith(SecretaryActions.snapPrefix)) {
          atSnapshot = repo.documentById('n1')!.title;
        }
      };
      final r = await run('note_rename', {'note': 'n1', 'title': '後'});
      expect(atSnapshot, 'ノートA', reason: '控えを書く時点では、まだ変わっていない');
      expect(r['inverse']['args']['token'], isNotEmpty);
      expect(r['device'], 'dev-a');
      expect(r['at'], isNotEmpty);
    });

    test('同じ命令を2回実行しても、作られるものは1つ(結果が消えていても)', () async {
      await seedNote('n1');
      for (var i = 0; i < 2; i++) {
        backend.kv.remove('${SecretaryActions.resPrefix}c-same');
        svc = SecretaryActions(repo: repo, backend: backend, clock: () => now,
            pageMaker: (id, t, w, h) async => StudyPage(id: id, imageKey: 'k', imageWidth: w, imageHeight: h))
          ..claimSettle = Duration.zero;
        final r = await run('page_add', {'note': 'n1'}, id: 'c-same');
        expect(r['state'], 'done');
      }
      expect(repo.documentById('n1')!.pages.length, 3);
      for (var i = 0; i < 2; i++) {
        backend.kv.remove('${SecretaryActions.resPrefix}c-n');
        await run('note_create', {'title': '一つだけ'}, id: 'c-n');
      }
      expect(repo.localDocumentIds().where((id) => id.startsWith('c-n-')).length, 1);
      // 結果がある命令は、2台目が手を出さない。
      final before = repo.documentById('n1')!.pages.length;
      await run('page_add', {'note': 'n1'}, id: 'c-same');
      expect(repo.documentById('n1')!.pages.length, before);
    });

    test('期限切れ・device 違いは実行しない', () async {
      await seedNote('n1');
      var r = await run('note_rename', {'note': 'n1', 'title': 'x'},
          extra: {'expires': SecretaryService.jstIso(now.subtract(const Duration(hours: 1)))});
      expect(r['state'], 'failed');
      expect(r['error'], '期限切れ');
      r = await run('note_rename', {'note': 'n1', 'title': 'x'},
          extra: {'at': SecretaryService.jstIso(now.subtract(const Duration(days: 2)))});
      expect(r['error'], '期限切れ', reason: '既定は24時間');
      r = await run('note_rename', {'note': 'n1', 'title': 'x'}, extra: {'device': 'dev-b'}, id: 'c-other');
      expect(r, isEmpty, reason: '他の端末宛ては、結果も書かない');
      expect(repo.documentById('n1')!.title, 'ノートA');
      r = await run('note_rename', {'note': 'n1', 'title': 'y'}, extra: {'device': 'dev-a'});
      expect(r['state'], 'done');
    });

    test('running の claim を尊重する(他端末の running・自分の古い running)', () async {
      await seedNote('n1');
      backend.kv['${SecretaryActions.resPrefix}c-run'] = {
        'id': 'c-run', 'state': 'running', 'device': 'dev-b', 'at': SecretaryService.jstIso(now),
      };
      await run('note_rename', {'note': 'n1', 'title': 'x'}, id: 'c-run');
      expect(repo.documentById('n1')!.title, 'ノートA');
      expect(backend.kv['${SecretaryActions.resPrefix}c-run']!['device'], 'dev-b');
      // 同時に claim したとき、あとから running を書いた端末が実行する(こちらが負けたら手を出さない)。
      svc.claimSettle = const Duration(milliseconds: 1);
      backend.afterWrite = (key) {
        if (key == '${SecretaryActions.resPrefix}c-race' &&
            backend.kv[key]!['device'] == 'dev-a' &&
            backend.kv[key]!['state'] == 'running') {
          backend.kv[key] = {...backend.kv[key]!, 'device': 'dev-b'};
        }
      };
      await run('note_rename', {'note': 'n1', 'title': 'x'}, id: 'c-race');
      expect(repo.documentById('n1')!.title, 'ノートA');
      backend.afterWrite = null;
      // 自分の running が10分以上止まっていたら、やり直す。
      backend.kv['${SecretaryActions.resPrefix}c-stale'] = {
        'id': 'c-stale', 'state': 'running', 'device': 'dev-a',
        'at': SecretaryService.jstIso(now.subtract(const Duration(minutes: 11))),
      };
      await run('note_rename', {'note': 'n1', 'title': 'やり直し'}, id: 'c-stale');
      expect(repo.documentById('n1')!.title, 'やり直し');
    });

    test('知らない命令は failed', () async {
      final r = await run('format_disk', {});
      expect(r['state'], 'failed');
    });
  });
}
