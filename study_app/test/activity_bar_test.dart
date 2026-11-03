import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/widgets/activity_bar.dart';
import 'package:study_app/widgets/loading_dialog.dart';

void main() {
  testWidgets('読み込み中は上に表示を出すだけで、ほかの操作はふさがない', (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => Stack(
        fit: StackFit.expand,
        children: [
          child!,
          const Positioned(
              top: 0, left: 0, right: 0, child: ActivityBarOverlay()),
        ],
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => taps++,
              child: const Text('ボタン'),
            ),
          ),
        ),
      ),
    ));
    final done = Completer<int>();
    final context = tester.element(find.text('ボタン'));
    final result =
        withLoadingDialog(context, 'PDFを読み込んでいます', () => done.future);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('PDFを読み込んでいます'), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);

    // 読み込み中でも、下のボタンは押せる。
    await tester.tap(find.text('ボタン'));
    expect(taps, 1);

    done.complete(7);
    expect(await result, 7);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.text('PDFを読み込んでいます'), findsNothing);
  });
}
