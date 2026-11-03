import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/kobun_grammar.dart';
import 'package:study_app/data/kobun_table_image.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('助動詞は26語そろい、活用は6つずつ、意味の表がある', () {
    final aux = KobunGrammar.entries.where((e) => e.category == '助動詞');
    expect(aux.length, greaterThanOrEqualTo(27));
    for (final e in aux) {
      expect(e.tables.length, 2, reason: e.title);
      expect(e.tables.first.header.length, 9);
      for (final r in e.tables.first.rows) {
        expect(r.length, 9, reason: e.title);
      }
      expect(e.tables.last.rows, isNotEmpty, reason: e.title);
    }
  });

  test('検索: 見出し・意味・ひらがな/カタカナの違いに強く、見出しが先に出る', () {
    expect(KobunGrammar.search('む').first.title, 'む(ん)');
    expect(KobunGrammar.search('ムズ').first.title, 'むず(んず)');
    final suisoku = KobunGrammar.search('推量').map((e) => e.title);
    expect(suisoku, containsAll(['む(ん)', 'べし', 'らむ(らん)']));
    expect(KobunGrammar.search('ぬ 識別').first.title, 'ぬ・ね');
    expect(
        KobunGrammar.search('ぬ', category: '識別')
            .every((e) => e.category == '識別'),
        isTrue);
    expect(KobunGrammar.search('zzzz'), isEmpty);
    expect(KobunGrammar.search('').length, KobunGrammar.entries.length);
  });

  test('敬語の表がそろい、尊敬語・謙譲語・補助動詞で探せる', () {
    final keigo = KobunGrammar.search('', category: '敬語');
    expect(keigo.length, 6);
    expect(KobunGrammar.search('のたまふ').first.title, '尊敬語の動詞');
    expect(KobunGrammar.search('奏す').first.title, '謙譲語の動詞');
    expect(KobunGrammar.search('補助動詞 給ふ').first.title, '敬語の補助動詞');
    expect(KobunGrammar.search('最高敬語').first.title, '二重敬語(最高敬語)');
  });

  test('文字で貼る形に、活用と意味の表が入る', () {
    final text = KobunGrammar.search('べし').first.pasteText;
    expect(text, contains('【べし】'));
    expect(text, contains('べく(べから)'));
    expect(text, contains('スイカトメテ'));
  });

  test('表を画像にでき、横幅が決まった縦横比になる', () async {
    final font = File('/Library/Fonts/Arial Unicode.ttf');
    if (font.existsSync()) {
      final loader = FontLoader('Preview')
        ..addFont(Future.value(
            ByteData.sublistView(Uint8List.fromList(font.readAsBytesSync()))));
      await loader.load();
    }
    final out = Directory(Platform.environment['KOBUN_OUT'] ?? '');
    for (final title in ['む(ん)', 'ず', 'に', 'べし', '尊敬語の動詞', '働きが2つある敬語']) {
      final entry = KobunGrammar.search(title).first;
      final image = await tester_render(entry);
      expect(image.png.length, greaterThan(1000));
      expect(image.width, 1520);
      expect(image.height, greaterThan(200));
      if (out.path.isNotEmpty) {
        File('${out.path}/$title.png').writeAsBytesSync(image.png);
      }
    }
  });
}

Future<KobunImage> tester_render(KobunEntry e) =>
    renderKobunEntry(e, fontFamily: 'Preview');
