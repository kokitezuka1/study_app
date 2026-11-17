import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/page_painter.dart';

class _Repo extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}
}

void paintOnce(DocumentController ctrl, StudyPage page) {
  final recorder = ui.PictureRecorder();
  PagePainter(
    imageSize: const Size(300, 200),
    strokes: page.strokes,
    drawImage: false,
    revision: ctrl.pageBaseRevision(page.id),
  ).paint(Canvas(recorder), const Size(300, 200));
  recorder.endRecording().dispose();
}

Stroke _stroke(String id, double y) => Stroke(
      id: id,
      color: 0xFF000000,
      width: 4,
      isMarker: false,
      points: [Offset(10, y), Offset(60, y + 5), Offset(100, y)],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('実際のコントローラで書き足していくと、2本目以降は前の絵に重ねる(全体を描き直さない)', () async {
    final now = DateTime(2026, 11, 17);
    final ctrl = DocumentController(
        _Repo(),
        StudyDocument(
          id: 'd',
          title: 't',
          subject: '',
          createdAt: now,
          updatedAt: now,
          pages: [
            StudyPage(
                id: 'p', imageKey: 'k', imageWidth: 300, imageHeight: 200)
          ],
        ));
    addTearDown(ctrl.dispose);
    final page = ctrl.currentPage;
    ctrl.addStroke(page, _stroke('a', 20));
    paintOnce(ctrl, page);
    final appends = pagePainterPictureAppends;
    for (var i = 0; i < 5; i++) {
      ctrl.addStroke(page, _stroke('s$i', 40.0 + i * 10));
      paintOnce(ctrl, page);
    }
    expect(pagePainterPictureAppends - appends, 5,
        reason: '普通に書き足すだけなら、毎回重ねるだけで済む');
    await ctrl.flush();
  });

  test('同じ線のリストに1本足したら、ペンを離したあとの絵を描き直す(書いた線が消えない)', () async {
    final now = DateTime(2026, 11, 18);
    final ctrl = DocumentController(
        _Repo(),
        StudyDocument(
          id: 'd2',
          title: 't',
          subject: '',
          createdAt: now,
          updatedAt: now,
          pages: [
            StudyPage(
                id: 'p', imageKey: 'k', imageWidth: 300, imageHeight: 200)
          ],
        ));
    addTearDown(ctrl.dispose);
    final page = ctrl.currentPage;
    PagePainter build() => PagePainter(
          imageSize: const Size(300, 200),
          strokes: page.strokes,
          drawImage: false,
          revision: ctrl.pageBaseRevision(page.id),
        );
    ctrl.addStroke(page, _stroke('a', 20));
    final before = build();
    ctrl.addStroke(page, _stroke('b', 60));
    final after = build();
    expect(after.revision, before.revision, reason: '足しただけでは基準の版は進まない');
    expect(after.shouldRepaint(before), isTrue,
        reason: '本数が増えたら描き直さないと、書いた線が画面に出ない');
    expect(build().shouldRepaint(after), isFalse, reason: '何も変わらなければ描き直さない');
    await ctrl.flush();
  });
}
