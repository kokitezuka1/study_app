import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/toc_rules.dart';
import 'package:study_app/models/models.dart';

OcrTextLine _l(String t, double top, double h) =>
    OcrTextLine(t, top: top, height: h);

void main() {
  group('見出しの書き出し(規則)', () {
    test('第N章・編・部は水準1、第N節は水準2', () {
      expect(TocRules.patternOf('第3章 産業革命')!.$1, 1);
      expect(TocRules.patternOf('第 12 章 近代')!.$1, 1);
      expect(TocRules.patternOf('第二編 古典')!.$1, 1);
      expect(TocRules.patternOf('第五部 まとめ')!.$1, 1);
      expect(TocRules.patternOf('第２節 蒸気機関')!.$1, 2);
      expect(TocRules.patternOf('第三節 工場制')!.$1, 2);
    });

    test('Chapter / Unit / Lesson N', () {
      expect(TocRules.patternOf('Chapter 4 Photosynthesis')!.$1, 1);
      expect(TocRules.patternOf('UNIT 2: Travel')!.$1, 1);
      expect(TocRules.patternOf('Lesson 10')!.$1, 1);
      expect(TocRules.patternOf('Section 3 Verbs')!.$1, 2);
    });

    test('番号つきの行: 1. / 1-2 / (1) / Ⅰ', () {
      expect(TocRules.patternOf('1. 光合成のしくみ')!.$1, 1);
      expect(TocRules.patternOf('1-2 呼吸')!.$1, 2);
      expect(TocRules.patternOf('2.3 酵素')!.$1, 2);
      expect(TocRules.patternOf('(1) 定義')!.$1, 2);
      expect(TocRules.patternOf('Ⅱ 中世')!.$1, 1);
    });

    test('見出しではない行: ページ番号・日付・長い文・普通の本文', () {
      expect(TocRules.patternOf('12'), isNull);
      expect(TocRules.patternOf('- 12 -'), isNull);
      expect(TocRules.patternOf('2026/11/16'), isNull);
      expect(TocRules.patternOf('今日はいい天気でした'), isNull);
      expect(
          TocRules.patternOf('1. これは見出しではなく、とても長い説明文が続いている箇条書きの本文であり、句点で終わる。'),
          isNull);
    });

    test('本文から拾う', () {
      final c = TocRules.fromText('はじめに\n第1章 江戸時代\nこれは本文です。\n1-1 幕藩体制\n');
      expect([for (final x in c) x.text], ['第1章 江戸時代', '1-1 幕藩体制']);
      expect([for (final x in c) x.level], [1, 2]);
    });
  });

  group('大きい文字の行(位置・高さつき)', () {
    test('ページの上の方の、周りより大きい短い行を拾う', () {
      final lines = [
        _l('光合成', 0.05, 0.05), // 大きい
        _l('植物は光を使って', 0.2, 0.02),
        _l('二酸化炭素と水から', 0.25, 0.02),
        _l('養分をつくります', 0.3, 0.02),
      ];
      final c = TocRules.fromLines(lines);
      expect([for (final x in c) x.text], ['光合成']);
    });

    test('下の方の大きい文字・長い行・数字だけの行は拾わない', () {
      final lines = [
        _l('本文その1', 0.1, 0.02),
        _l('本文その2', 0.2, 0.02),
        _l('本文その3', 0.3, 0.02),
        _l('下のほうの大きな文字', 0.8, 0.06),
        _l('42', 0.05, 0.06),
        _l('これはとても長い行でページの上にあって大きいけれど四十字を超えているので見出しとはみなさないはずです', 0.04, 0.06),
      ];
      expect(TocRules.fromLines(lines), isEmpty);
    });

    test('規則の行と大きい文字を合わせて、1ページ最大3つ', () {
      final lines = [
        _l('第2章 化学反応', 0.04, 0.05),
        _l('2-1 酸化', 0.12, 0.03),
        _l('2-2 還元', 0.16, 0.03),
        _l('2-3 燃焼', 0.2, 0.03),
        _l('本文です', 0.3, 0.02),
        _l('本文です2', 0.35, 0.02),
        _l('本文です3', 0.4, 0.02),
      ];
      final c = TocRules.fromLines(lines);
      expect(c.length, 3);
      expect(c.first.text, '第2章 化学反応', reason: '点数の高い章は残り、並びは元の順');
    });
  });

  test('ページの候補: 保存済みの見出し → 手書き → テキストボックス', () {
    final page = StudyPage(
        id: 'p', imageKey: 'k', imageWidth: 100, imageHeight: 100)
      ..headings = ['第1章 序論']
      ..handwrittenText = '1. 目的\nメモ'
      ..extractedText = '第1章 序論\n本文';
    expect(TocRules.candidatesOf(page), ['第1章 序論', '1. 目的']);
    expect(TocRules.pageText(page), contains('メモ'));
  });
}
