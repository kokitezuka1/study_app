import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/note_search_panel.dart';

import 'support/doc_screen_harness.dart';

void main() {
  setUpAll(initHarnessHive);

  testWidgets('検索: 件数表示と、次・前の一致へ進む(⌘Gも)', (tester) async {
    final doc = harnessDoc(pages: 3);
    doc.pages[0].extractedText = 'りんご みかん りんご';
    doc.pages[2].extractedText = 'りんご';
    final ctrl = DocumentController(HarnessRepo(), doc);
    addTearDown(ctrl.dispose);
    final opened = <int>[];
    await tester.pumpWidget(Provider<StudyRepository>.value(
      value: HarnessRepo(),
      child: MaterialApp(
        home: Scaffold(
          body: NoteSearchPanel(
              ctrl: ctrl, onClose: () {}, onOpenPage: opened.add),
        ),
      ),
    ));
    await tester.enterText(find.byType(TextField), 'りんご');
    await tester.pump();
    expect(find.text('3件'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('search-next')));
    await tester.pump();
    expect(find.text('1/3'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('search-next')));
    await tester.tap(find.byKey(const ValueKey('search-next')));
    await tester.pump();
    expect(find.text('3/3'), findsOneWidget);
    expect(opened, [0, 0, 2]);
    await tester.tap(find.byKey(const ValueKey('search-next')));
    await tester.pump();
    expect(find.text('1/3'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('search-prev')));
    await tester.pump();
    expect(find.text('3/3'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(find.text('1/3'), findsOneWidget);
  });
}
