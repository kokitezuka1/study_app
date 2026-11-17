import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/widgets/note_tab_bar.dart';

import 'support/doc_screen_harness.dart';

void main() {
  setUpAll(initHarnessHive);

  testWidgets('タブ: 閉じるの当たりは44pt・長押しでメニュー(他のタブを閉じる)', (tester) async {
    final a = harnessDoc(title: 'A');
    final b = harnessDoc(title: 'B', id: 'doc-b');
    final closed = <String>[];
    final others = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: NoteTabBar(
          tabs: [a, b],
          activeId: a.id,
          onSelect: (_) {},
          onClose: (d) => closed.add(d.title),
          onCloseOthers: (d) => others.add(d.title),
          onOpenInNewWindow: (_) {},
        ),
      ),
    ));
    final close = find.byKey(ValueKey('tab-close-${a.id}')).first;
    expect(tester.getSize(close).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(close).height, greaterThanOrEqualTo(44));

    await tester.longPress(find.text('B'));
    await tester.pumpAndSettle();
    expect(find.text('新しいウインドウで開く'), findsOneWidget);
    await tester.tap(find.text('他のタブを閉じる'));
    await tester.pumpAndSettle();
    expect(others, ['B']);
  });

  testWidgets('タブが1つだけなら、タブの帯を出さない', (tester) async {
    await pumpDocumentScreen(tester, harnessDoc());
    expect(find.byType(NoteTabBar), findsNothing);
  });
}
