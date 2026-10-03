import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/page_turn_settings.dart';

class _Repository extends StudyRepository {
  @override
  Future<ui.Image> uiImage(String key) async =>
      decodeUiImage(Uint8List.fromList(const []));

  @override
  Future<void> save(StudyDocument doc) async {}
}

StudyDocument _doc({PageTurnMode? pageTurn}) {
  final now = DateTime(2026, 10, 2);
  return StudyDocument(
    id: 'd',
    title: 'めくり方',
    subject: '',
    createdAt: now,
    updatedAt: now,
    pageTurn: pageTurn,
    pages: [
      for (var i = 0; i < 5; i++)
        StudyPage(id: 'p$i', imageKey: 'k', imageWidth: 100, imageHeight: 140),
    ],
  );
}

void main() {
  test('ノートで指定がなければデフォルトのめくり方を使う', () {
    final ctrl = DocumentController(_Repository(), _doc());
    addTearDown(ctrl.dispose);
    expect(ctrl.pageTurnMode, PageTurnMode.horizontal);

    ctrl.setDefaultPageTurn(PageTurnMode.vertical);
    expect(ctrl.pageTurnMode, PageTurnMode.vertical);

    ctrl.setNotePageTurn(PageTurnMode.twoPage);
    expect(ctrl.pageTurnMode, PageTurnMode.twoPage);
    expect(ctrl.spreadView, isTrue);

    // ノートの設定はデフォルトを変えても優先される。
    ctrl.setDefaultPageTurn(PageTurnMode.horizontal);
    expect(ctrl.pageTurnMode, PageTurnMode.twoPage);
  });

  test('2ページ表示の左ページは、今のページを含む見開きの奇数ページ', () {
    final ctrl = DocumentController(
        _Repository(), _doc(pageTurn: PageTurnMode.twoPage));
    addTearDown(ctrl.dispose);
    ctrl.setPageIndex(3);
    expect(ctrl.spreadStart, 2);
    ctrl.setPageIndex(4);
    expect(ctrl.spreadStart, 4);
  });

  test('ノートのめくり方はJSONで保存される', () {
    final restored =
        StudyDocument.fromJson(_doc(pageTurn: PageTurnMode.vertical).toJson());
    expect(restored.pageTurn, PageTurnMode.vertical);
    expect(StudyDocument.fromJson(_doc().toJson()).pageTurn, isNull);
  });

  testWidgets('設定画面で「現在のノート」と「デフォルト」を個別に変えられる', (tester) async {
    final ctrl = DocumentController(_Repository(), _doc());
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Center(child: PageTurnSettings(ctrl: ctrl))),
    ));
    expect(find.text('ページめくりの方法'), findsOneWidget);
    expect(find.text('現在のノート'), findsOneWidget);
    expect(find.text('デフォルト'), findsOneWidget);

    await tester.tap(find.text('2ページ').first);
    await tester.pumpAndSettle();
    expect(ctrl.doc.pageTurn, PageTurnMode.twoPage);
    expect(ctrl.defaultPageTurn, PageTurnMode.horizontal);

    await tester.tap(find.text('垂直').last);
    await tester.pumpAndSettle();
    expect(ctrl.defaultPageTurn, PageTurnMode.vertical);
    expect(ctrl.pageTurnMode, PageTurnMode.twoPage);
  });
}
