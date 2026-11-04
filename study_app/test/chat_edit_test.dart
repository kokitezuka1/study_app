import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/assignment_service.dart';
import 'package:study_app/data/chat_edit_tools.dart';
import 'package:study_app/data/flashcards.dart';
import 'package:study_app/data/note_ai_editor.dart';
import 'package:study_app/data/page_text_layout.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/document_chat_screen.dart';
import 'package:study_app/state/document_controller.dart';

class _Repository extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}

  @override
  Future<Uint8List?> ensureImageBytes(String key) async =>
      Uint8List.fromList([1, 2, 3]);

  @override
  Future<String> saveImage(Uint8List bytes, {bool sync = true}) async =>
      'copied-image';
}

/// kv と assignments への書き込みを、メモリに記録するテスト用の差し替え。
class _FakeBackend implements ChatEditBackend {
  final Map<String, Map<String, dynamic>> kv = {};
  final Map<String, Map<String, Object?>> assignments = {};
  final List<String> writes = [];

  @override
  Future<Map<String, dynamic>?> readKv(String key) async => kv[key];

  @override
  Future<void> writeKv(String key, Map<String, dynamic>? data) async {
    writes.add(key);
    if (data == null) {
      kv.remove(key);
    } else {
      kv[key] = data;
    }
  }

  @override
  Future<void> upsertAssignment(
      String recordId, Map<String, Object?> data) async {
    assignments[recordId] = {...?assignments[recordId], ...data};
  }
}

OcrLine _line(String text, double top) => OcrLine(
      text: text,
      bounds: Rect.fromLTWH(40, top, text.length * 20.0, 20),
      chars: [
        for (var i = 0; i < text.length; i++)
          Rect.fromLTWH(40 + i * 20.0, top, 20, 20),
      ],
    );

StudyPage _page(String id) => StudyPage(
    id: id, imageKey: 'img-$id', imageWidth: 1000, imageHeight: 1400);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('読み取り(parse)', () {
    test('新しい操作を読み、範囲外のページと知らない操作を捨てる', () {
      final p = NoteEditProposal.parse(
        '{"reply":"","ops":['
        '{"op":"insert_page","after":0,"title":"新","text":"本文"},'
        '{"op":"insert_page","after":3,"template":"grid"},'
        '{"op":"insert_page","after":4,"text":"範囲外"},'
        '{"op":"delete_page","page":3},'
        '{"op":"delete_page","page":9},'
        '{"op":"move_page","page":1,"to":3},'
        '{"op":"move_page","page":2,"to":2},'
        '{"op":"duplicate_page","page":0},'
        '{"op":"rename_note","title":"新しい名前"},'
        '{"op":"rename_note","title":" "},'
        '{"op":"sticker","page":2,"text":"1192"},'
        '{"op":"sticker","page":4,"text":"範囲外"},'
        '{"op":"format_disk"}]}',
        pageCount: 3,
      );
      expect(p.ops.map((o) => o.op), [
        'insert_page',
        'insert_page',
        'delete_page',
        'move_page',
        'rename_note',
        'sticker',
      ]);
    });

    test('変更案があるのに「できません」と書いた返事は、定型の説明に置き換える', () {
      const ops = '[{"op":"add_cards","cards":[{"front":"Q","back":"A"}]}]';
      final denied = NoteEditProposal.parse(
          '{"reply":"私にはカードを直接追加する機能はありません。コピー&ペーストで追加してください","ops":$ops}',
          pageCount: 1);
      expect(denied.ops.length, 1);
      expect(denied.reply, '次の変更を提案します。確認して適用してください。');
      final ok = NoteEditProposal.parse(
          '{"reply":"カードを1枚作りました。","ops":$ops}',
          pageCount: 1);
      expect(ok.reply, 'カードを1枚作りました。');
      // 変更が無い断りの返事はそのまま。
      expect(
          NoteEditProposal.parse('{"reply":"それはできません","ops":[]}').reply,
          'それはできません');
    });

    test('カードは30枚・問題は10問で切り、中身の無いものは捨てる', () {
      String cards(int n) => '['
          '${[for (var i = 0; i < n; i++) '{"front":"Q$i","back":"A$i"}'].join(',')}'
          ',{"front":"","back":"空"}]';
      String problems(int n) => '['
          '${[for (var i = 0; i < n; i++) '{"q":"問$i","answer":"答$i"}'].join(',')}'
          ',{"q":"答えなし"}]';
      final p = NoteEditProposal.parse(
        '{"ops":[{"op":"add_cards","cards":${cards(25)}},'
        '{"op":"add_cards","cards":${cards(25)}},'
        '{"op":"add_cards","cards":${cards(5)}},'
        '{"op":"add_problems","title":"T","problems":${problems(12)}},'
        '{"op":"add_problems","problems":[{"q":"x"}]}]}',
        pageCount: 1,
      );
      final cardOps = p.ops.where((o) => o.op == 'add_cards').toList();
      expect(cardOps.map((o) => o.cards.length), [25, 5]);
      final problemOps = p.ops.where((o) => o.op == 'add_problems').toList();
      expect(problemOps.length, 1);
      expect(problemOps.single.problems.length, 10);
    });
  });

  group('ページの編集', () {
    late StudyDocument doc;
    late DocumentController ctrl;
    late StudyPage p1, p2, p3;

    setUp(() {
      p1 = _page('p1');
      p2 = _page('p2');
      p3 = _page('p3');
      final now = DateTime(2026, 11, 1);
      doc = StudyDocument(
        id: 'd1',
        title: '世界史プリント',
        subject: '世界史',
        createdAt: now,
        updatedAt: now,
        pages: [p1, p2, p3],
      );
      ctrl = DocumentController(_Repository(), doc);
      PageTextLayoutService.instance.debugSetLayout(
        p2,
        PageTextLayout([_line('鎌倉幕府を開いた', 100), _line('源頼朝は1192年', 140)]),
      );
    });

    tearDown(() => ctrl.dispose());

    test('ページの挿入・移動・削除・複製・改名・付箋が効き、元に戻す1回で全部戻る', () async {
      final ctx = await NoteAiContext.build(doc, _Repository(), 1);
      final proposal = NoteEditProposal.parse(
        '{"ops":['
        '{"op":"sticker","page":2,"text":"1192"},'
        '{"op":"rename_note","title":"新しい名前"},'
        '{"op":"insert_page","after":1,"title":"追加","text":"本文"},'
        '{"op":"move_page","page":3,"to":1},'
        '{"op":"duplicate_page","page":2},'
        '{"op":"delete_page","page":1}]}',
        pageCount: 3,
      );
      var inserted = 0;
      final count = await ctx.apply(
        ctrl,
        proposal,
        insertPage: (at, title, text, template) async {
          inserted++;
          ctrl.insertPageAt(at, _page('new$inserted'));
        },
      );
      expect(count, 6);
      expect(inserted, 1);
      expect(doc.title, '新しい名前');
      expect(p2.stickers.single.label, '1192');
      // 元は [p1,p2,p3]。p1の後ろに new1 → [p1,new1,p2,p3]。p3をp1の位置へ → [p3,p1,new1,p2]。
      // p2を複製して直後へ → [p3,p1,new1,p2,copy]。p1を削除 → [p3,new1,p2,copy]。
      expect(doc.pages.map((p) => p.id).take(3), ['p3', 'new1', 'p2']);
      expect(doc.pages.length, 4);
      expect(doc.pages.contains(p1), isFalse);

      ctrl.undo();
      expect(doc.pages, [p1, p2, p3]);
      expect(doc.title, '世界史プリント');
      expect(p2.stickers, isEmpty);
    });

    test('最後の1ページは消さない', () async {
      final ctx = await NoteAiContext.build(doc, _Repository(), 0);
      final proposal = NoteEditProposal.parse(
          '{"ops":[{"op":"delete_page","page":1},{"op":"delete_page","page":2},'
          '{"op":"delete_page","page":3}]}',
          pageCount: 3);
      final count = await ctx.apply(ctrl, proposal,
          insertPage: (_, __, ___, ____) async {});
      expect(count, 2);
      expect(doc.pages, [p3]);
      ctrl.undo();
      expect(doc.pages, [p1, p2, p3]);
    });

    test('適用後に別の編集をしたら、まとめては戻さない', () async {
      final ctx = await NoteAiContext.build(doc, _Repository(), 1);
      final backend = _FakeBackend();
      final applier = ChatEditApplier(
          ctx: ctx,
          ctrl: ctrl,
          insertPage: (_, __, ___, ____) async {},
          backend: backend);
      final proposal = NoteEditProposal.parse(
          '{"ops":[{"op":"rename_note","title":"A"},{"op":"duplicate_page","page":1}]}',
          pageCount: 3);
      final out = await applier.apply(proposal.ops);
      expect(out.noteUndoable, isTrue);
      ctrl.setDocumentInfo(title: 'B', undoable: true);
      expect(applier.undoNote(out), isFalse);
      expect(doc.title, 'B');
    });
  });

  group('カードと問題', () {
    late Directory dir;
    final store = FlashcardStore.instance;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('chatedit');
      Hive.init(dir.path);
      await Hive.openBox<dynamic>('settings');
      await store.debugReset();
    });

    tearDown(() async {
      await Hive.close()
          .timeout(const Duration(seconds: 2), onTimeout: () => const []);
      await dir.delete(recursive: true);
    });

    test('add_cards: ほかの束を消さずに chat の束を足し、FlashcardStore に出る', () async {
      final vintage = {
        'title': 'Vintage',
        'subject': '英語',
        'style': 'grammar',
        'count': 1,
        'parts': {
          '250': {'from': 250, 'to': 259, 'by': 'page', 'count': 1},
        },
      };
      await store.debugPut({
        'vintage': vintage
      }, {
        'vintage:250': {
          'cards': [
            {'id': 'v1', 'front': 'Q', 'answer': 'A'}
          ]
        },
      });
      final backend = _FakeBackend()
        ..kv['decks'] = {
          'vintage': vintage,
          'lookup': {'title': '調べた英単語', 'count': 3, 'parts': {}},
        };

      final result = await store.addChatCards(
        noteId: 'd1',
        noteTitle: '世界史プリント',
        subject: '世界史',
        cards: const [
          ChatCardDraft(front: '鎌倉幕府を開いたのは?', back: '源頼朝', point: '1192'),
          ChatCardDraft(front: '同じ', back: 'a'),
          ChatCardDraft(front: '同じ', back: 'b'),
          ChatCardDraft(
              front: '選べ',
              back: 'イ',
              kind: 'choice',
              choices: ['ア', 'イ']),
        ],
        backend: backend,
        now: DateTime(2026, 11, 4),
      );
      expect(result.ids.length, 3);
      expect(result.skipped, 1);
      expect(result.deckId, 'chat-d1');

      // サーバー側(kv)
      final index = backend.kv['decks']!;
      expect(index.keys, containsAll(['vintage', 'lookup', 'chat-d1']));
      expect(index['chat-d1']['title'], '世界史プリントのカード');
      expect(index['chat-d1']['count'], 3);
      expect(index['chat-d1']['parts']['main']['count'], 3);
      final cards = backend.kv['deck:chat-d1:main']!['cards'] as List;
      expect(cards.first['id'], 'chat-d1:1');
      expect(cards.first['dueFrom'], '2026-11-04');
      expect(cards.last['choices'], ['ア', 'イ']);

      // 手元(アプリの束一覧)
      expect(store.deck('chat-d1')?.title, '世界史プリントのカード');
      expect(store.deck('vintage'), isNotNull);
      final shown = store.cardsOf('chat-d1');
      expect(shown.map((c) => c.front), ['鎌倉幕府を開いたのは?', '同じ', '選べ']);
      expect(shown.first.answer, '源頼朝');

      // 追加分は連番が続く。
      final more = await store.addChatCards(
          noteId: 'd1',
          noteTitle: '世界史プリント',
          cards: const [ChatCardDraft(front: '新しい', back: 'x')],
          backend: backend);
      expect(more.ids, ['chat-d1:4']);
      expect(store.cardsOf('chat-d1').length, 4);

      // 取り消す: 今回の分だけ消え、束は残る。全部消えれば束ごと外れる。
      await store.removeChatCards(more, backend: backend);
      expect(store.cardsOf('chat-d1').length, 3);
      await store.removeChatCards(result, backend: backend);
      expect(backend.kv['decks']!.keys, unorderedEquals(['vintage', 'lookup']));
      expect(backend.kv.containsKey('deck:chat-d1:main'), isFalse);
      expect(store.deck('chat-d1'), isNull);
      expect(store.deck('vintage'), isNotNull);
    });

    test('add_problems: 既存の kind(daily)・「## 問N」・解答つきの assignments が作られる', () async {
      final backend = _FakeBackend();
      final service = AssignmentService.instance;
      final result = await service.addChatProblems(
        title: '鎌倉時代の確認',
        subject: '世界史',
        noteId: 'd1',
        noteTitle: '世界史プリント',
        problems: const [
          ChatProblemDraft(q: '鎌倉幕府を開いたのは誰か。', answer: '源頼朝', explanation: '1192年'),
          ChatProblemDraft(q: '執権を世襲した氏は。', answer: '北条氏'),
        ],
        backend: backend,
        now: DateTime(2026, 11, 4, 9),
      );
      final sent = backend.assignments[result.recordId]!;
      expect(sent['kind'], 'daily');
      expect(sent['status'], 'new');
      expect(sent['deleted'], false);
      expect(sent['for_date'], '2026-11-04');
      final content = sent['content'] as Map;
      expect(content['problems_markdown'], contains('## 問1\n鎌倉幕府を開いたのは誰か。'));
      expect(content['problems_markdown'], contains('## 問2\n'));
      expect(content['problems_markdown'], isNot(contains('源頼朝')));
      expect(content['answers_markdown'], contains('## 問1\n正解: 源頼朝\n解説: 1192年'));

      // 一覧に出て、キーボードで答える画面が問ごとの入力欄を出せる形になっている。
      final shown = service.items.firstWhere(
          (a) => a.assignmentId == result.assignmentId);
      expect(shown.keyboardSuited, isTrue);
      expect([for (final i in shown.typedItems) i.no], ['問1', '問2']);
      expect(shown.todo, isTrue);

      await service.removeChatProblems(result, backend: backend);
      expect(backend.assignments[result.recordId]!['deleted'], true);
      expect(service.items.any((a) => a.assignmentId == result.assignmentId),
          isFalse);
    });
  });

  group('チャットの画面', () {
    testWidgets('チェックを外した変更は適用されない。適用後に元に戻す・取り消すが出る', (tester) async {
      Set<int>? received;
      var undone = 0;
      var cancelled = 0;
      final result = ChatEditResult(
        reply: '直しました',
        changes: [
          ChatChange(title: 'ノート名を変える'),
          ChatChange(title: 'カード2枚を追加', details: ['Q1 → A1', 'Q2 → A2']),
          ChatChange(title: '問題を追加'),
        ],
        apply: (picked) async {
          received = picked;
          return ChatApplyReport(
            message: '${picked.length}件を入れました',
            undoNote: () {
              undone++;
              return true;
            },
            undoCreated: () async => cancelled++,
          );
        },
      );
      await tester.pumpWidget(MaterialApp(
        home: DocumentChatScreen(
          initialHistory: const [],
          onAsk: (_, __, ___) async => null,
          onMessage: (_) {},
          onClear: () {},
          onEdit: (_, __) async => result,
        ),
      ));
      await tester.tap(find.text('編集'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'お願い');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();

      // 中身を開いて見られる。
      expect(find.text('・Q1 → A1'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('chat-change-expand-1')));
      await tester.pump();
      expect(find.text('・Q1 → A1'), findsOneWidget);

      // 2件目のチェックを外す。
      await tester.tap(find.byKey(const ValueKey('chat-change-1')));
      await tester.pump();
      expect(find.text('選んだ2件を適用'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('chat-edit-apply')));
      await tester.pumpAndSettle();
      expect(received, {0, 2});
      expect(find.text('適用しました'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('chat-edit-undo')));
      await tester.pump();
      expect(undone, 1);
      await tester.tap(find.byKey(const ValueKey('chat-edit-cancel-created')));
      await tester.pump();
      expect(cancelled, 1);
      expect(find.byKey(const ValueKey('chat-edit-undo')), findsNothing);
    });

    testWidgets('質問モードの[[EDIT]]は編集として扱われ、変更案が出る', (tester) async {
      final asked = <String>[];
      final edited = <String>[];
      final saved = <ChatMessage>[];
      final result = ChatEditResult(
        reply: 'カードを作りました',
        changes: [ChatChange(title: 'カード2枚を追加')],
        apply: (picked) async => ChatApplyReport(message: 'ok'),
      );
      await tester.pumpWidget(MaterialApp(
        home: DocumentChatScreen(
          initialHistory: const [],
          onAsk: (_, q, onPartial) async {
            asked.add(q);
            if (q.contains('カード')) {
              onPartial('[[ED');
              return '[[EDIT]]';
            }
            return '源頼朝です(2ページ目より)';
          },
          onMessage: saved.add,
          onClear: () {},
          onEdit: (_, q) async {
            edited.add(q);
            return result;
          },
        ),
      ));
      await tester.enterText(find.byType(TextField), 'カードを作って');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();

      expect(asked, ['カードを作って']);
      expect(edited, ['カードを作って']);
      expect(find.byKey(const ValueKey('chat-edit-apply')), findsOneWidget);
      expect(find.textContaining('[['), findsNothing);
      expect(saved.any((m) => m.text.contains('[[EDIT]]')), isFalse);
      expect(find.textContaining('ノートの編集として受け付けました'), findsOneWidget);

      // 編集に切り替わっている。質問に戻せば通常の質問は今までどおり。
      await tester.tap(find.text('質問'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '誰が開いた?');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();
      expect(find.text('源頼朝です(2ページ目より)'), findsOneWidget);
    });

    testWidgets('onEdit が無いときは[[EDIT]]を見せず短く説明する', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: DocumentChatScreen(
          initialHistory: const [],
          onAsk: (_, __, ___) async => '[[EDIT]]',
          onMessage: (_) {},
          onClear: () {},
        ),
      ));
      await tester.enterText(find.byType(TextField), 'ページを消して');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();
      expect(find.textContaining('[[EDIT]]'), findsNothing);
      expect(find.textContaining('編集できません'), findsOneWidget);
    });
  });
}
