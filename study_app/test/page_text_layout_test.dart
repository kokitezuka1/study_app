import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/marker_suggestion_service.dart';
import 'package:study_app/data/page_text_layout.dart';
import 'package:study_app/models/models.dart';

/// 1文字10px幅で並ぶ行。
OcrLine line(String text, double left, double top) {
  final glyphs = text.split('');
  return OcrLine(
    text: text,
    bounds: Rect.fromLTWH(left, top, glyphs.length * 10.0, 12),
    chars: [
      for (var i = 0; i < glyphs.length; i++)
        Rect.fromLTWH(left + i * 10.0, top, 10, 12),
    ],
  );
}

void main() {
  final layout = PageTextLayout([
    line('鎌倉幕府を開いた', 20, 60),
    line('1192年 源頼朝が', 20, 20),
    line('右の列', 200, 22),
  ]);

  test('行を上から下、同じ高さなら左から右の順に並べる', () {
    expect(layout.lines.map((l) => l.text), ['1192年 源頼朝が', '右の列', '鎌倉幕府を開いた']);
  });

  test('タップした文字と、なぞった先の最寄りの文字を求める', () {
    expect(layout.hit(const Offset(95, 26)), const OcrCaret(0, 7));
    expect(layout.hit(const Offset(95, 120)), isNull);
    // 行の右の余白へなぞると、その行の最後の文字になる。
    expect(layout.nearest(const Offset(150, 64)), const OcrCaret(2, 7));
  });

  test('複数行にまたがる選択の文字列と矩形', () {
    final s = OcrSelection(const OcrCaret(2, 3), const OcrCaret(0, 7));
    expect(layout.textFor(s), '頼朝が\n右の列\n鎌倉幕府');
    final rects = layout.rectsFor(s);
    expect(rects, hasLength(3));
    expect(rects.first, const Rect.fromLTWH(90, 20, 30, 12));
    expect(rects.last, const Rect.fromLTWH(20, 60, 40, 12));
  });

  test('タップで漢字・数字などのまとまりを1語として選ぶ', () {
    final word = layout.wordAt(const OcrCaret(0, 7));
    expect(layout.textFor(word), '源頼朝');
    expect(layout.textFor(layout.wordAt(const OcrCaret(0, 1))), '1192');
  });

  test('AIが返した文字列を、全角・空白の違いを無視して位置に合わせる', () {
    expect(layout.locate(0, '源 頼朝'), const Rect.fromLTWH(80, 20, 30, 12));
    expect(layout.locate(0, '１１９２'), const Rect.fromLTWH(20, 20, 40, 12));
    expect(layout.locate(0, '足利'), isNull);
  });

  test('サーバーの候補を、読み取った文字の位置で枠にする', () {
    final page = StudyPage(
      id: 'p',
      imageKey: 'k',
      imageWidth: 400,
      imageHeight: 200,
      stickers: [
        Sticker(id: 's', rect: const Rect.fromLTWH(20, 60, 40, 12), color: 0),
      ],
    );
    final result = MarkerSuggestionService.parse({
      'suggestions': [
        {'line': 0, 'text': '源頼朝', 'reason': '人物', 'priority': 1},
        {'line': 0, 'text': '源頼朝', 'reason': '重複', 'priority': 1},
        {'line': 2, 'text': '鎌倉幕府', 'reason': '既存と重複'},
        {
          'line': null,
          'box': [0.5, 0.5, 0.1, 0.05],
          'reason': '数式'
        },
        {'line': 0, 'text': 'ない語'},
      ],
    }, page: page, layout: layout);
    expect(result.map((s) => s.reason), ['人物', '数式']);
    expect(result.first.rect.center, const Offset(95, 26));
    expect(result.first.rect.width, greaterThan(30));
    expect(result.last.rect, const Rect.fromLTWH(200, 100, 40, 10));
  });
}
