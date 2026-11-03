import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/widgets/answer_pad.dart';

void main() {
  test('手書きを読んだ文字と正解を照らす(書き方のゆれは許す)', () {
    expect(judgeHandwrittenAnswer('go', '③ go'), isTrue);
    expect(judgeHandwrittenAnswer('3', '③ go'), isTrue);
    expect(judgeHandwrittenAnswer('③', '③ go'), isTrue);
    expect(judgeHandwrittenAnswer('2', '③ go'), isFalse);
    expect(judgeHandwrittenAnswer('Allowed', '② allowed'), isTrue);
    expect(judgeHandwrittenAnswer('enter', '③ enter（to を削る）'), isTrue);
    expect(judgeHandwrittenAnswer('ムハンマド', 'ムハンマド（マホメット）'), isTrue);
    expect(judgeHandwrittenAnswer('マホメット', 'ムハンマド（マホメット）'), isFalse,
        reason: '括弧の中は補足として扱う');
    expect(judgeHandwrittenAnswer('過去・詠嘆', '過去／詠嘆'), isTrue);
    expect(judgeHandwrittenAnswer('過去', '過去／詠嘆'), isTrue);
    expect(judgeHandwrittenAnswer('advise', '④ advised'), isTrue,
        reason: '少しの読み違いは許す');
    expect(judgeHandwrittenAnswer('', 'go'), isNull);
    expect(judgeHandwrittenAnswer('assimilation', '異化'), isFalse);
  });

  testWidgets('Pencilで書いたあとは、指では線が出ない', (tester) async {
    final pad = AnswerPadController();
    addTearDown(pad.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
            width: 400, height: 200, child: AnswerPad(controller: pad)),
      ),
    ));
    final center = tester.getCenter(find.byKey(const ValueKey('answer-pad')));

    final finger =
        await tester.startGesture(center, kind: PointerDeviceKind.touch);
    await finger.moveBy(const Offset(30, 0));
    await finger.up();
    expect(pad.strokes.length, 1, reason: 'Pencilを使う前は指でも書ける');

    final pencil = await tester.startGesture(center + const Offset(0, 20),
        kind: PointerDeviceKind.stylus);
    await pencil.moveBy(const Offset(40, 10));
    await pencil.up();
    expect(pad.strokes.length, 2);

    final palm = await tester.startGesture(center + const Offset(0, 40),
        kind: PointerDeviceKind.touch);
    await palm.moveBy(const Offset(20, 0));
    await palm.up();
    expect(pad.strokes.length, 2, reason: '手のひらでは書かない');

    await tester.pump();
    await tester.tap(find.byTooltip('1つ戻す'));
    expect(pad.strokes.length, 1);
    final image = await tester.runAsync(() => pad.toImage());
    expect(image, isNotNull);
    image!.dispose();
  });
}
