import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/kanbun_grammar.dart';
import 'package:study_app/data/kobun_grammar.dart';
import 'package:study_app/data/kobun_table_image.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('全部の分類に項目があり、表は3列でそろっている', () {
    for (final c in KanbunGrammar.categories) {
      expect(KanbunGrammar.search('', category: c), isNotEmpty, reason: c);
    }
    final titles = KanbunGrammar.entries.map((e) => e.title).toList();
    expect(titles.toSet().length, titles.length, reason: '見出しの重複');
    for (final e in KanbunGrammar.entries) {
      expect(e.tables.first.rows, isNotEmpty, reason: e.title);
      for (final t in e.tables) {
        expect(t.header.length, 3, reason: e.title);
        for (final r in t.rows) {
          expect(r.length, 3, reason: e.title);
          expect(r.every((c) => c.trim().isNotEmpty), isTrue, reason: e.title);
        }
      }
      // 一覧の1行は句形の表から作る(例文ではない)
      expect(e.preview, e.tables.first.rows.map((r) => r.first).join('・'));
    }
  });

  test('検索: 字・読み・名前に強く、ひらがな/カタカナの違いを無視する', () {
    expect(KanbunGrammar.search('未').first.title, '未');
    expect(KanbunGrammar.search('イマダ').first.title, '未');
    expect(KanbunGrammar.search('いまだ').map((e) => e.title), contains('未'));
    expect(KanbunGrammar.search('盍').first.title, '盍');
    expect(KanbunGrammar.search('使役').first.title, '使役');
    expect(KanbunGrammar.search('反語').first.title, '反語の形');
    expect(KanbunGrammar.search('二重否定').first.title, '二重否定');
    expect(KanbunGrammar.search('部分否定').first.title, '部分否定');
    expect(KanbunGrammar.search('むしろ').map((e) => e.title), contains('選択'));
    expect(
        KanbunGrammar.search('再読', category: '再読文字')
            .every((e) => e.category == '再読文字'),
        isTrue);
    expect(KanbunGrammar.search('zzzz'), isEmpty);
    expect(KanbunGrammar.search('').length, KanbunGrammar.entries.length);
  });

  test('古典文法の検索は、これまでどおり動く', () {
    expect(KobunGrammar.search('む').first.title, 'む(ん)');
    expect(KobunGrammar.search('ぬ 識別').first.title, 'ぬ・ね');
  });

  test('文字で貼る形に、句形・例文・注意点が入る', () {
    final text = KanbunGrammar.search('未').first.pasteText;
    expect(text, contains('【未】'));
    expect(text, contains('いまだAせず'));
    expect(text, contains('未知生、焉知死'));
    expect(text, contains('未然形'));
  });

  test('表を画像にでき、横幅が決まった縦横比になる', () async {
    final font = File('/Library/Fonts/Arial Unicode.ttf');
    if (font.existsSync()) {
      final loader = FontLoader('Preview')
        ..addFont(Future.value(
            ByteData.sublistView(Uint8List.fromList(font.readAsBytesSync()))));
      await loader.load();
    }
    for (final title in ['未', '二重否定', '反語の形', '使役']) {
      final entry = KanbunGrammar.search(title).first;
      final image = await renderKobunEntry(entry, fontFamily: 'Preview');
      expect(image.png.length, greaterThan(1000));
      expect(image.width, 1520);
      expect(image.height, greaterThan(200));
    }
  });
}
