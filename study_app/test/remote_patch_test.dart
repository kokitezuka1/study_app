import 'dart:async';
import 'dart:convert';
import 'dart:ui';


import 'package:flutter/foundation.dart' show Listenable;

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/doc_crdt.dart';
import 'package:study_app/data/hlc.dart';
import 'package:study_app/data/pencil_input_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';

/// Hive の代わりに、最新の JSON を返し、他の端末の変更を流せるテスト用リポジトリ。
class _Repo extends StudyRepository {
  final StreamController<String> remote = StreamController<String>.broadcast();
  Map<String, dynamic>? hive;

  @override
  Stream<String> get remoteDocumentChanges => remote.stream;

  @override
  Map<String, dynamic>? localDocumentJson(String id) => hive;

  @override
  Future<void> save(StudyDocument doc) async {}
}

Stroke _stroke(String id) => Stroke(
    id: id,
    color: 0,
    width: 2,
    isMarker: false,
    points: const [Offset(0, 0), Offset(5, 5)]);

StudyDocument _doc() => StudyDocument(
      id: 'doc',
      title: 't',
      subject: '',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      pages: [
        StudyPage(
          id: 'page',
          imageKey: 'img',
          imageWidth: 1000,
          imageHeight: 1400,
          strokes: [_stroke('s1'), _stroke('s2')],
          textNotes: [
            TextNote(
                id: 't1',
                rect: const Rect.fromLTWH(0, 0, 100, 40),
                text: '元',
                color: 0,
                fontSize: 24),
          ],
        ),
      ],
    );

Map<String, dynamic> _json(StudyDocument d) =>
    (jsonDecode(jsonEncode(d.toJson())) as Map).cast<String, dynamic>();

/// [d] の内容に、相手の変更(版つき)を加えた Hive の最新の JSON。
Map<String, dynamic> _remote(StudyDocument d, void Function(Map page) change) {
  final base = _json(d);
  final stamped = DocCrdt.stamp(base, null, Hlc(device: 'a'));
  final own = _json(d);
  change((own['pages'] as List).first as Map);
  final next = DocCrdt.stamp(own, stamped, Hlc(device: 'remote'));
  next['updated'] = '2026-11-13T00:00:00.000';
  return next;
}

void main() {
  DocumentController make(_Repo repo, StudyDocument doc) {
    repo.hive = _json(doc);
    return DocumentController(repo, doc,
        pencilInput: PencilInputService.inMemory());
  }

  test('相手の線が届いても、変わっていない線・編集中の箱は同じオブジェクトのまま', () {
    final repo = _Repo();
    final doc = _doc();
    final ctrl = make(repo, doc);
    final page = doc.pages.first;
    final s1 = page.strokes[0], s2 = page.strokes[1];
    final t1 = page.textNotes.single;
    ctrl.beginTextEdit(t1, isNew: false);
    final shell = _count(ctrl.shell);
    final content = _count(ctrl.pageContent('page'));

    final fresh = _remote(doc, (p) {
      (p['strokes'] as List).add({
        'id': 'sr',
        'color': 0,
        'width': 2.0,
        'marker': false,
        'pts': [1.0, 1.0, 2.0, 2.0],
      });
      (p['textNotes'] as List).first['text'] = '相手が直した';
    });
    ctrl.applyRemotePatch(fresh);

    expect(page.strokes.map((s) => s.id), ['s1', 's2', 'sr']);
    expect(page.strokes[0], same(s1));
    expect(page.strokes[1], same(s2));
    expect(page.textNotes.single, same(t1), reason: '入力中の箱は差し替えない');
    expect(page.textNotes.single.text, '元');
    expect(content.value, greaterThan(0), reason: 'そのページだけ描き直す');
    expect(shell.value, 0, reason: '画面の枠は作り直さない');
    ctrl.dispose();
  });

  test('入力中でない箱は、相手が直した文字に差し替わり、消された線は外れる', () {
    final repo = _Repo();
    final doc = _doc();
    final ctrl = make(repo, doc);
    final page = doc.pages.first;
    final s2 = page.strokes[1];
    final fresh = _remote(doc, (p) {
      (p['strokes'] as List).removeWhere((s) => (s as Map)['id'] == 's1');
      (p['textNotes'] as List).first['text'] = '相手が直した';
    });
    ctrl.applyRemotePatch(fresh);
    expect(page.strokes.map((s) => s.id), ['s2']);
    expect(page.strokes.single, same(s2));
    expect(page.textNotes.single.text, '相手が直した');
    ctrl.dispose();
  });

  test('相手がページを足し、題名を変えても、開いているページのオブジェクトは同じ', () {
    final repo = _Repo();
    final doc = _doc();
    final ctrl = make(repo, doc);
    final page = doc.pages.first;
    final fresh = _remote(doc, (p) {});
    (fresh['pages'] as List).add({
      'id': 'p2',
      'img': 'k',
      'w': 100.0,
      'h': 100.0,
      'strokes': <Object>[],
      'stickers': <Object>[],
      'textNotes': <Object>[],
      'imageNotes': <Object>[],
      'questions': <Object>[],
      'z': 5.0,
    });
    fresh['title'] = '新しい題名';
    ctrl.applyRemotePatch(fresh);
    expect(doc.pages.map((p) => p.id), ['page', 'p2']);
    expect(doc.pages.first, same(page));
    expect(doc.title, '新しい題名');
    ctrl.dispose();
  });

  testWidgets('ペンが触れている間は反映を後回しにし、離れたらすぐ反映する', (tester) async {
    final repo = _Repo();
    final doc = _doc();
    final ctrl = make(repo, doc);
    final page = doc.pages.first;
    ctrl.pointerContact(1, down: true);
    repo.hive = _remote(doc, (p) {
      (p['strokes'] as List).add({
        'id': 'sr',
        'color': 0,
        'width': 2.0,
        'marker': false,
        'pts': [1.0, 1.0, 2.0, 2.0],
      });
    });
    repo.remote.add('doc');
    await tester.pump(const Duration(seconds: 3));
    expect(page.strokes.map((s) => s.id), ['s1', 's2'], reason: '触れている間は待つ');
    ctrl.pointerContact(1, down: false);
    expect(page.strokes.map((s) => s.id), ['s1', 's2', 'sr'], reason: '離れたらすぐ');
    ctrl.dispose();
    await tester.pump(const Duration(seconds: 1));
  });
}

class _Counter {
  int value = 0;
}

_Counter _count(Listenable l) {
  final c = _Counter();
  l.addListener(() => c.value++);
  return c;
}
