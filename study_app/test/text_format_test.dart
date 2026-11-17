import 'dart:ui';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/widgets/editor_canvas.dart';
import 'package:study_app/widgets/text_note_style.dart';

void main() {
  test('箇条書き: 行頭の「・」をつける/外す', () {
    expect(toggleBullets('りんご\nみかん'), '・りんご\n・みかん');
    expect(toggleBullets('・りんご\n・みかん'), 'りんご\nみかん');
    expect(toggleBullets('・りんご\nみかん'), '・・りんご\n・みかん');
    expect(toggleBullets('a\n\nb'), '・a\n\n・b');
    expect(hasBullets('・a'), isTrue);
    expect(hasBullets(''), isFalse);
  });

  test('テキストボックス: 取り消し線とフォントが保存され、見た目に出る', () {
    final note = TextNote(
      id: 't',
      rect: const Rect.fromLTWH(0, 0, 100, 40),
      text: 'abc',
      color: 0xFF000000,
      fontSize: 20,
      underline: true,
      strike: true,
      fontFamily: 'Hiragino Mincho ProN',
    );
    final back = TextNote.fromJson(note.toJson());
    expect(back.strike, isTrue);
    expect(back.fontFamily, 'Hiragino Mincho ProN');
    final style = back.style(1);
    expect(style.fontFamily, 'Hiragino Mincho ProN');
    expect(style.decoration!.contains(TextDecoration.lineThrough), isTrue);
    expect(style.decoration!.contains(TextDecoration.underline), isTrue);
  });
}
