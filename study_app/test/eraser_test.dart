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

  test('なぞり中は通知も保存もせず、終わりに1回だけ。変わった範囲を返す', () {
    var notified = 0;
    ctrl.addListener(() => notified++);
    ctrl.beginErase(page);
    final damage = ctrl.eraseAlongQuiet(
        page, const Offset(50, 100), const Offset(250, 100), 10);
    expect(damage, isNotNull);
    // 消えた線(x=100,200)の範囲を含む。
    expect(damage!.contains(const Offset(100, 100)), isTrue);
    expect(damage.contains(const Offset(200, 100)), isTrue);
    expect(damage.contains(const Offset(300, 100)), isFalse);
    expect(
        ctrl.eraseAlongQuiet(
            page, const Offset(260, 400), const Offset(270, 400), 10),
        isNull);
    expect(notified, 0);
    expect(page.strokes.map((s) => s.id), ['s2']);
    ctrl.endErase(page);
    expect(notified, 1);
    ctrl.undo();
    expect(page.strokes.map((s) => s.id), ['s0', 's1', 's2']);
  });

  test('何も消えなかったなぞりは、保存も元に戻す履歴も増やさない', () {
    var notified = 0;
    ctrl.addListener(() => notified++);
    ctrl.beginErase(page);
    ctrl.eraseAlongQuiet(
        page, const Offset(10, 900), const Offset(40, 900), 10);
    ctrl.endErase(page);
    expect(notified, 0);
    expect(page.strokes.length, 3);
  });

  group('消しゴムの種類・フィルタ(Goodnotes)', () {
    setUp(() {
      page.strokes
        ..clear()
        ..add(_stroke('long', [const Offset(0, 100), const Offset(200, 100)]));
    });

    test('精密: 円の縁ぴったりで切り、円の中だけを消す(2本に分かれる)', () {
      ctrl.setEraserType(EraserType.precise);
      ctrl.eraseAt(page, const Offset(100, 100), 10); // 当たり半径は 10 + 太さ/2 = 12
      expect(page.strokes, hasLength(2));
      final left = page.strokes[0], right = page.strokes[1];
      expect(left.points.first, const Offset(0, 100));
      expect(left.points.last.dx, closeTo(88, 1e-6));
      expect(right.points.first.dx, closeTo(112, 1e-6));
      expect(right.points.last, const Offset(200, 100));
      ctrl.undo();
      expect(page.strokes.single.id, 'long');
    });

    test('精密: 円に触れない線はそのまま、円を通り抜ける速い動きでも切る', () {
      ctrl.setEraserType(EraserType.precise);
      page.strokes.add(_stroke('far', [const Offset(0, 300), const Offset(200, 300)]));
      ctrl.eraseAlong(page, const Offset(100, 60), const Offset(100, 140), 10);
      expect(page.strokes.where((s) => s.id == 'far'), hasLength(1));
      expect(page.strokes.where((s) => s.id != 'far'), hasLength(2));
    });

    test('標準: 点が円に入っていなくても、円を横切る長い線分は取り除く', () {
      ctrl.setEraserType(EraserType.standard);
      ctrl.eraseAt(page, const Offset(100, 100), 10);
      expect(page.strokes, isEmpty, reason: '2点だけの線で、その間を円が横切った');
    });

    test('ストローク: 触れた線をまるごと消す', () {
      ctrl.setEraserType(EraserType.stroke);
      ctrl.eraseAt(page, const Offset(100, 100), 10);
      expect(page.strokes, isEmpty);
    });

    test('種類は覚えていて、部分消しゴム(旧設定)と互換', () {
      ctrl.setEraserType(EraserType.precise);
      expect(ctrl.eraserType, EraserType.precise);
      expect(ctrl.partialEraser, isTrue);
      ctrl.setPartialEraser(false);
      expect(ctrl.eraserType, EraserType.stroke);
      ctrl.setPartialEraser(true);
      expect(ctrl.eraserType, EraserType.standard);
    });

    test('消去フィルタ: 蛍光ペンだけ消す(ペンの線は残る)', () {
      page.strokes
        ..clear()
        ..add(_stroke('pen', [const Offset(90, 90), const Offset(110, 110)]))
        ..add(Stroke(
          id: 'hl',
          color: 0xFFFFEB3B,
          width: 8,
          isMarker: true,
          points: const [Offset(90, 110), Offset(110, 90)],
        ));
      ctrl.setEraseFilter(EraseKind.pen, false);
      ctrl.setEraseFilter(EraseKind.pencil, false);
      for (final type in EraserType.values) {
        ctrl.setEraserType(type);
        page.strokes
          ..clear()
          ..add(_stroke('pen', [const Offset(90, 90), const Offset(110, 110)]))
          ..add(Stroke(
            id: 'hl',
            color: 0xFFFFEB3B,
            width: 8,
            isMarker: true,
            points: const [Offset(90, 110), Offset(110, 90)],
          ));
        ctrl.eraseAt(page, const Offset(100, 100), 15);
        expect(page.strokes.map((s) => s.id), ['pen'], reason: type.name);
      }
    });

    test('自動で選択解除: 消し終えたら前のツールに戻る', () {
      ctrl.setTool(EditorTool.pen);
      ctrl.setTool(EditorTool.eraser);
      ctrl.setEraserAutoDeselect(true);
      ctrl.setEraserType(EraserType.stroke);
      ctrl.eraseAt(page, const Offset(100, 100), 10);
      expect(ctrl.tool, EditorTool.pen);
    });

    test('自動で選択解除がオフなら、消しゴムのまま', () {
      ctrl.setTool(EditorTool.eraser);
      ctrl.eraseAt(page, const Offset(100, 100), 10);
      expect(ctrl.tool, EditorTool.eraser);
    });

    test('ページを消去: すべてのインクが消え、1回の元に戻すで戻る', () {
      page.strokes.add(_stroke('b', [const Offset(5, 5), const Offset(9, 9)]));
      ctrl.clearPageInk(page);
      expect(page.strokes, isEmpty);
      ctrl.undo();
      expect(page.strokes.map((s) => s.id), ['long', 'b']);
    });
  });
}
