import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/note_ai_editor.dart';
import 'package:study_app/data/page_text_layout.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';

class _Repository extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}
}

OcrLine _line(String text, double top) => OcrLine(
      text: text,
      bounds: Rect.fromLTWH(40, top, text.length * 20.0, 20),
      chars: [
        for (var i = 0; i < text.length; i++)
          Rect.fromLTWH(40 + i * 20.0, top, 20, 20),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StudyDocument doc;
  late DocumentController ctrl;
  late StudyPage page;

  setUp(() {
    page = StudyPage(
        id: 'p1', imageKey: 'img', imageWidth: 1000, imageHeight: 1400);
    final now = DateTime(2026, 11, 1);
    doc = StudyDocument(
      id: 'd1',
      title: '世界史プリント',
      subject: '世界史',
      createdAt: now,
      updatedAt: now,
      pages: [page],
    );
    ctrl = DocumentController(_Repository(), doc);
    PageTextLayoutService.instance.debugSetLayout(
      page,
      PageTextLayout([
        _line('鎌倉幕府を開いた', 100),
        _line('源頼朝は1192年', 140),
      ]),
    );
  });

  tearDown(() => ctrl.dispose());

  test('AIの出力(前後に文字があってもよい)から説明と変更を読む。知らない操作は捨てる', () {
    final p = NoteEditProposal.parse('はい。\n{"reply":"書き足しました","ops":['
        '{"op":"add_text","page":1,"after":"L1","text":"征夷大将軍"},'
        '{"op":"rm_rf","page":1}]}\n以上');
    expect(p.reply, '書き足しました');
    expect(p.ops.map((o) => o.op), ['add_text']);
    expect(NoteEditProposal.parse('ただの文章').ops, isEmpty);
  });

  test('ノートの中身は「行番号: 文字」と短い名前(T1)で渡す', () async {
    ctrl.addTextNote(page, const Rect.fromLTWH(40, 200, 300, 30)).text = 'メモ';
    final ctx = await NoteAiContext.build(doc, _Repository(), 0);
    expect(ctx.text, contains('L0: 鎌倉幕府を開いた'));
    expect(ctx.text, contains('L1: 源頼朝は1192年'));
    expect(ctx.text, contains('T1: テキストボックス「メモ」'));
    expect(ctx.editPrompt('要点を足して'), contains('要点を足して'));
  });

  test('適用: 行の下に書き足し・暗記マーカー・書き換えを入れ、元に戻す1回で全部戻る', () async {
    final memo = ctrl.addTextNote(page, const Rect.fromLTWH(40, 300, 300, 30))
      ..text = '古い';
    final ctx = await NoteAiContext.build(doc, _Repository(), 0);
    final proposal = NoteEditProposal.parse('{"reply":"","ops":['
        '{"op":"add_text","page":1,"after":"L1","text":"征夷大将軍に任命"},'
        '{"op":"marker","page":1,"line":"L1","text":"1192"},'
        '{"op":"edit_text","id":"T1","text":"新しい"}]}');
    final count = await ctx.apply(ctrl, proposal, insertPage: (_, __, ___, ____) async {});
    expect(count, 3);
    final added = page.textNotes.last;
    expect(added.text, '征夷大将軍に任命');
    // L1(上140・高さ20)のすぐ下、同じ左端。
    expect(added.rect.left, 40);
    expect(added.rect.top, greaterThan(160));
    expect(added.rect.top, lessThan(175));
    expect(page.stickers.single.label, '1192');
    // 「1192」の4文字(左から5〜8文字目)の上。
    expect(page.stickers.single.rect.left, closeTo(40 + 4 * 20, 3));
    expect(memo.text, '新しい');

    ctrl.undo();
    expect(page.textNotes, [memo]);
    expect(memo.text, '古い');
    expect(page.stickers, isEmpty);
  });

  test('目印の行が無ければ、ページの下の空きに書き、ページからはみ出さない', () async {
    final ctx = await NoteAiContext.build(doc, _Repository(), 0);
    final r = ctx.placeText(ctrl, page,
        NoteEditOp(const {'op': 'add_text', 'page': 1, 'text': 'まとめ'}));
    expect(r.top, greaterThan(160));
    expect(r.right, lessThanOrEqualTo(1000));
    expect(r.bottom, lessThanOrEqualTo(1400));
  });
}
