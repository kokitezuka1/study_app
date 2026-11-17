import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/widgets/page_painter.dart';

Stroke _stroke(String id, double y) => Stroke(
      id: id,
      color: Colors.black.toARGB32(),
      width: 6,
      isMarker: false,
      points: [Offset(10, y), Offset(60, y + 5), Offset(100, y)],
    );

Future<Uint8List> _paint(List<Stroke> strokes, {int revision = 0}) async {
  final recorder = ui.PictureRecorder();
  PagePainter(
    imageSize: const Size(120, 90),
    strokes: strokes,
    drawImage: false,
    revision: revision,
  ).paint(Canvas(recorder), const Size(120, 90));
  final image = await recorder.endRecording().toImage(120, 90);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('確定済みの線の絵は、線が変わらない間は作り直さず、足す・消すで作り直す', () async {
    final strokes = [_stroke('a', 20)];
    final base = pagePainterPictureBuilds;
    final first = await _paint(strokes);
    final again = await _paint(strokes);
    expect(pagePainterPictureBuilds - base, 1);
    expect(again, first);

    final b = _stroke('b', 50);
    strokes.add(b); // 線を足す(元に戻す・消しゴムも同じく、リストの中身が変わる)
    final withB = await _paint(strokes);
    expect(pagePainterPictureBuilds - base, 2);
    expect(withB, isNot(first));

    strokes.remove(b); // 元に戻す
    final undone = await _paint(strokes);
    expect(pagePainterPictureBuilds - base, 3);
    expect(undone, first);

    // 中身が書き換わっても(色)、世代番号が同じでも見た目が古いままにならない。
    strokes.first.color = Colors.red.toARGB32();
    final recolored = await _paint(strokes);
    expect(recolored, isNot(first));

    // 世代番号が進んだら作り直す。
    final builds = pagePainterPictureBuilds;
    await _paint(strokes, revision: 5);
    expect(pagePainterPictureBuilds, builds + 1);
  });

  test('線を選んでいる間も、選んでいない線の絵は使い回し、選んだ線だけが変換どおりに動く', () async {
    final keep = _stroke('keep', 20);
    final moved = _stroke('moved', 60);
    final strokes = [keep, moved];

    Future<Uint8List> paintSelected(Matrix4? transform) async {
      final recorder = ui.PictureRecorder();
      PagePainter(
        imageSize: const Size(120, 90),
        strokes: strokes,
        drawImage: false,
        selected: {moved},
        selectionTransformBuilder: () => transform,
      ).paint(Canvas(recorder), const Size(120, 90));
      final image = await recorder.endRecording().toImage(120, 90);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!.buffer.asUint8List();
    }

    int alphaAt(Uint8List px, int x, int y) => px[(y * 120 + x) * 4 + 3];

    final base = pagePainterPictureBuilds;
    final rest = await paintSelected(null);
    final shifted = await paintSelected(Matrix4.translationValues(0, -25, 0));
    final shiftedMore =
        await paintSelected(Matrix4.translationValues(0, -30, 0));
    expect(pagePainterPictureBuilds - base, 1, reason: '動かす間、選んでいない線は1回だけ記録する');
    // 選んでいない線(y≈20)はそのまま、選んだ線は y≈60 から y≈35 へ動く。
    expect(alphaAt(rest, 60, 22), greaterThan(0));
    expect(alphaAt(shifted, 60, 22), greaterThan(0));
    expect(alphaAt(rest, 60, 65), greaterThan(0));
    expect(alphaAt(shifted, 60, 65), 0);
    expect(alphaAt(shifted, 60, 40), greaterThan(0));
    expect(shiftedMore, isNot(shifted));
  });

  test('末尾にペンの線を1本足しただけなら、前の絵に重ねて作り、全体を描き直したのと同じ絵になる', () async {
    final strokes = [_stroke('a', 20), _stroke('b', 40)];
    await _paint(strokes);
    final base = pagePainterPictureAppends;
    strokes.add(_stroke('c', 65));
    final appended = await _paint(strokes);
    expect(pagePainterPictureAppends - base, 1);
    // 同じ内容を新しいリストで描く(キャッシュなし)と、見た目が一致する。
    final fresh = await _paint([for (final s in strokes) s]);
    expect(appended, fresh);

    // 蛍光ペンを足すときは重なる順が変わるので、全体を描き直す。
    final marker = Stroke(
      id: 'm',
      color: Colors.yellow.toARGB32(),
      width: 14,
      isMarker: true,
      points: [const Offset(10, 30), const Offset(100, 32)],
    );
    strokes.add(marker);
    final withMarker = await _paint(strokes);
    expect(pagePainterPictureAppends - base, 1);
    expect(withMarker, await _paint([for (final s in strokes) s]));

    // 前の線が書き換わっていたら、足すのと同時でも古い絵を使わない。
    strokes.first.color = Colors.red.toARGB32();
    strokes.add(_stroke('d', 75));
    final changed = await _paint(strokes);
    expect(changed, await _paint([for (final s in strokes) s]));
  });
}
