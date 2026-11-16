import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/widgets/go_to_page_dialog.dart';

void main() {
  Future<int?> open(WidgetTester tester, {required Future<void> Function() act}) async {
    int? result;
    var done = false;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            result = await showGoToPageDialog(context,
                pageCount: 12, currentIndex: 2);
            done = true;
          },
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await act();
    await tester.pumpAndSettle();
    expect(done, isTrue);
    return result;
  }

  testWidgets('ページ番号を入力して移動(1始まり→0始まりで返る)', (tester) async {
    final r = await open(tester, act: () async {
      expect(find.text('ページへ移動'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('go-to-page-field')), '7');
      await tester.tap(find.text('移動'));
    });
    expect(r, 6);
  });

  testWidgets('範囲外は端のページに丸める', (tester) async {
    final r = await open(tester, act: () async {
      await tester.enterText(find.byKey(const ValueKey('go-to-page-field')), '99');
      await tester.testTextInput.receiveAction(TextInputAction.done);
    });
    expect(r, 11);
  });

  testWidgets('キャンセルは null', (tester) async {
    final r = await open(tester, act: () async {
      await tester.tap(find.text('キャンセル'));
    });
    expect(r, isNull);
  });
}
