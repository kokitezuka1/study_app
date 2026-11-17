import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/notebook_template.dart';
import 'package:study_app/widgets/export_popover.dart';

import 'support/doc_screen_harness.dart';

void main() {
  setUpAll(initHarnessHive);

  testWidgets('既定のツールバー: 共有・しおり・その他が並び、ノート名が出る', (tester) async {
    await pumpDocumentScreen(tester, harnessDoc());
    expect(find.byKey(const ValueKey('toolbar-share')), findsOneWidget);
    expect(find.byKey(const ValueKey('toolbar-bookmark')), findsOneWidget);
    expect(find.byKey(const ValueKey('toolbar-more')), findsOneWidget);
    expect(find.byKey(const ValueKey('note-title-label')), findsOneWidget);
  });

  testWidgets('狭い幅: 入りきらないボタンは「その他」に移り、その他とページ番号は残る', (tester) async {
    await pumpDocumentScreen(tester, harnessDoc(), size: const Size(600, 820));
    expect(find.byKey(const ValueKey('toolbar-more')), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.byKey(const ValueKey('toolbar-outline')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('toolbar-more')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('overflow-アウトライン')), findsOneWidget);
  });

  testWidgets('ノート名をタップしてその場で変更できる', (tester) async {
    final doc = harnessDoc();
    await pumpDocumentScreen(tester, doc);
    await tester.tap(find.byKey(const ValueKey('note-title-label')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(
        find.byKey(const ValueKey('note-title-field')), '世界史ノート');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(doc.title, '世界史ノート');
  });

  testWidgets('しおりボタンで現在のページにしおりを付け外しできる', (tester) async {
    final doc = harnessDoc();
    await pumpDocumentScreen(tester, doc);
    await tester.tap(find.byKey(const ValueKey('toolbar-bookmark')));
    await tester.pump();
    expect(doc.outline.length, 1);
    await tester.tap(find.byKey(const ValueKey('toolbar-bookmark')));
    await tester.pump();
    expect(doc.outline, isEmpty);
  });

  testWidgets('共有ボタン: 書き出しの選択肢が出る', (tester) async {
    await pumpDocumentScreen(tester, harnessDoc());
    await tester.tap(find.byKey(const ValueKey('toolbar-share')));
    await tester.pumpAndSettle();
    expect(find.text('このページ'), findsOneWidget);
    expect(find.text('書き込みを含める'), findsOneWidget);
    expect(find.text('PDF'), findsOneWidget);
    expect(find.byKey(const ValueKey('export-print')), findsOneWidget);
  });

  test('ページ範囲の読み取り', () {
    expect(parsePageRange('1-3, 5', 10), [0, 1, 2, 4]);
    expect(parsePageRange('3-1', 10), [0, 1, 2]);
    expect(parsePageRange('8-20', 10), [7, 8, 9]);
    expect(parsePageRange('abc', 10), isNull);
    expect(parsePageRange('', 10), isNull);
  });

  test('用紙の大きさは実寸の比率になる', () {
    final a4 = NotebookPaperSize.a4.pixels()!;
    expect(a4.$2 / a4.$1, closeTo(297 / 210, 0.001));
    final a5 = NotebookPaperSize.a5.pixels(landscape: true)!;
    expect(a5.$1 / a5.$2, closeTo(210 / 148, 0.001));
    expect(NotebookPaperSize.same.pixels(), isNull);
  });

  testWidgets('ページを追加ポップオーバー: 位置の選択が保持される', (tester) async {
    final doc = harnessDoc();
    await pumpDocumentScreen(tester, doc);
    await tester.tap(find.byKey(const ValueKey('toolbar-addPage')));
    await tester.pumpAndSettle();
    expect(find.text('位置'), findsOneWidget);
    await tester.tap(find.text('前'));
    await tester.pump();
    expect(AddPageOptions.last.position, AddPagePosition.before);
    AddPageOptions.last = AddPageOptions();
  });
}
