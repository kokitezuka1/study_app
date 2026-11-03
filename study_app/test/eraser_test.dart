import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';

class _Repository extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}
}

Stroke _stroke(String id, List<Offset> points) => Stroke(
      id: id,
      color: 0xFF000000,
      width: 4,
      isMarker: false,
      points: points,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StudyPage page;
  late DocumentController ctrl;

  setUp(() {
    page = StudyPage(
        id: 'p1', imageKey: 'img', imageWidth: 1000, imageHeight: 1400);
    final now = DateTime(2026, 11, 3);
    ctrl = DocumentController(
      _Repository(),
      StudyDocument(
        id: 'd1',
        title: 't',
        subject: 's',
        createdAt: now,
        updatedAt: now,
        pages: [page],
      ),
    );
    // 縦に並んだ3本の短い線(x=100, 200, 300)。
    for (final (i, x) in [100.0, 200.0, 300.0].indexed) {
      page.strokes.add(_stroke('s$i', [Offset(x, 90), Offset(x, 110)]));
    }
  });

  tearDown(() => ctrl.dispose());

  test('速く動かして位置が飛んでも、通り道にある線を全部消す', () {
    // 位置は(50,100)の次に(350,100)へ飛ぶ。以前は間の2本が残った。
    ctrl.eraseAlong(page, const Offset(50, 100), const Offset(350, 100), 10);
    expect(page.strokes, isEmpty);
  });

  test('通り道から外れた線は残し、1回の元に戻すで全部戻る', () {
    page.strokes
        .add(_stroke('far', [const Offset(200, 500), const Offset(200, 520)]));
    ctrl.eraseAlong(page, const Offset(50, 100), const Offset(350, 100), 10);
    expect(page.strokes.map((s) => s.id), ['far']);
    ctrl.undo();
    expect(page.strokes.map((s) => s.id), ['s0', 's1', 's2', 'far']);
  });

  test('1点だけの消しゴムは今までどおり、触れた線だけを消す', () {
    ctrl.eraseAt(page, const Offset(200, 100), 10);
    expect(page.strokes.map((s) => s.id), ['s0', 's2']);
  });

  test('部分消しゴムも、間の線を飛ばさず削り、1回で元に戻せる', () {
    ctrl.setPartialEraser(true);
    ctrl.eraseAlong(page, const Offset(50, 100), const Offset(350, 100), 10);
    // どの線も真ん中(y=100)が削られ、1点の切れ端は捨てられる。
    expect(page.strokes, isEmpty);
    ctrl.undo();
    expect(page.strokes.map((s) => s.id), ['s0', 's1', 's2']);
  });
}
