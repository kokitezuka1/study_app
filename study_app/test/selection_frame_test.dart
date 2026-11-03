import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/widgets/selection_frame.dart';

void main() {
  const frame = FrameGeometry(Rect.fromLTWH(100, 100, 200, 100));

  group('hitFrameHandle', () {
    test('四隅・回転つまみ・中を見分け、つまみの大きさは画面のピクセルで決まる', () {
      // 画面の2倍表示(画像1が画面2px)。当たり判定は画面で20px=画像で10。
      expect(hitFrameHandle(frame, const Offset(300, 200), 2),
          FrameHandle.bottomRight);
      expect(hitFrameHandle(frame, const Offset(306, 206), 2),
          FrameHandle.bottomRight);
      expect(hitFrameHandle(frame, const Offset(100, 100), 2),
          FrameHandle.topLeft);
      // 下辺の中央から、画面で24px(画像で12)下(Goodnotesと同じ位置)。
      expect(
          hitFrameHandle(frame, const Offset(200, 212), 2), FrameHandle.rotate);
      expect(hitFrameHandle(frame, const Offset(200, 88), 2), isNull,
          reason: '上には回転つまみは無い');
      expect(
          hitFrameHandle(frame, const Offset(200, 150), 2), FrameHandle.move);
      expect(hitFrameHandle(frame, const Offset(500, 500), 2), isNull);
      // 拡大すると画像での判定範囲は小さくなる(画面の大きさは同じ)。
      expect(hitFrameHandle(frame, const Offset(306, 206), 8), isNull);
    });

    test('辺のつまみは使うときだけ有効', () {
      expect(
          hitFrameHandle(frame, const Offset(300, 150), 2,
              enabled: {FrameHandle.move, FrameHandle.right}),
          FrameHandle.right);
      expect(hitFrameHandle(frame, const Offset(300, 150), 2),
          isNot(FrameHandle.right));
    });

    test('回した枠でも、枠に合わせた位置のつまみを選べる', () {
      const turned = FrameGeometry(Rect.fromLTWH(100, 100, 200, 100), 90);
      // 90°回すと、右下のつまみは中心の左下へ来る。
      final corner = turned.toPage(const Offset(300, 200));
      expect(hitFrameHandle(turned, corner, 2), FrameHandle.bottomRight);
    });
  });

  group('dragFrame', () {
    test('右下のつまみを外へ引くと、左上が止まったまま比率を保って大きくなる', () {
      final next = dragFrame(frame, FrameHandle.bottomRight,
          const Offset(300, 200), const Offset(500, 300));
      expect(next.rect.topLeft, frame.rect.topLeft);
      expect(next.rect.width, closeTo(400, 0.001));
      expect(next.rect.height, closeTo(200, 0.001));
      expect(next.rect.width / next.rect.height, closeTo(2, 0.001));
      // 縦だけ大きく引いても、比率は変わらない(大きいほうに合わせる)。
      final tall = dragFrame(frame, FrameHandle.bottomRight,
          const Offset(300, 200), const Offset(300, 400));
      expect(tall.rect.width / tall.rect.height, closeTo(2, 0.001));
      expect(tall.rect.topLeft, frame.rect.topLeft);
    });

    test('左上のつまみは、右下が止まる', () {
      final next = dragFrame(frame, FrameHandle.topLeft, const Offset(100, 100),
          const Offset(0, 50));
      expect(next.rect.bottomRight, frame.rect.bottomRight);
      expect(next.rect.width, greaterThan(frame.rect.width));
    });

    test('Optionを押すと中心から広がる', () {
      final next = dragFrame(frame, FrameHandle.bottomRight,
          const Offset(300, 200), const Offset(400, 250),
          fromCenter: true);
      expect(next.rect.center.dx, closeTo(frame.rect.center.dx, 0.001));
      expect(next.rect.center.dy, closeTo(frame.rect.center.dy, 0.001));
      expect(next.rect.width, closeTo(400, 0.001));
    });

    test('回した枠でも、対角のすみがページ上で動かない', () {
      const turned = FrameGeometry(Rect.fromLTWH(100, 100, 200, 100), 30);
      final anchor = turned.toPage(turned.rect.topLeft);
      final grab = turned.toPage(turned.rect.bottomRight);
      final next = dragFrame(
          turned, FrameHandle.bottomRight, grab, grab + const Offset(60, 20));
      final after = next.toPage(next.rect.topLeft);
      expect(after.dx, closeTo(anchor.dx, 0.001));
      expect(after.dy, closeTo(anchor.dy, 0.001));
      expect(next.rotation, 30);
    });

    test('辺のつまみは、その方向だけ伸びる', () {
      final next = dragFrame(frame, FrameHandle.right, const Offset(300, 150),
          const Offset(350, 190),
          keepAspect: false);
      expect(next.rect, const Rect.fromLTRB(100, 100, 350, 200));
    });

    test('移動', () {
      final next = dragFrame(frame, FrameHandle.move, const Offset(150, 150),
          const Offset(170, 140));
      expect(next.rect, frame.rect.shift(const Offset(20, -10)));
    });

    test('回転つまみを90°回すと90、14°なら15に吸い付く', () {
      final c = frame.center;
      // 真上(-90°)から、右(0°)へ。
      final up = c + const Offset(0, -100);
      final right =
          dragFrame(frame, FrameHandle.rotate, up, c + const Offset(100, 0));
      expect(right.rotation, closeTo(90, 0.0001));
      expect(right.rect, frame.rect);

      Offset onCircle(double deg) =>
          c +
          Offset(math.sin(deg * math.pi / 180),
                  -math.cos(deg * math.pi / 180)) *
              100;
      expect(
          dragFrame(frame, FrameHandle.rotate, up, onCircle(14)).rotation, 15);
      expect(dragFrame(frame, FrameHandle.rotate, up, onCircle(19)).rotation,
          closeTo(19, 0.0001),
          reason: '3°より離れたところは吸い付かない');
      // 反時計回りは0〜360に正規化する。
      expect(dragFrame(frame, FrameHandle.rotate, up, onCircle(-45)).rotation,
          closeTo(315, 0.0001));
    });
  });

  group('snapFrame', () {
    const page = Size(300, 200);

    test('中心がそろうと点線(center)、端がそろうと実線', () {
      // 横の中心が、ページの中央(150)の近く。
      final centered = snapFrame(const Rect.fromLTWH(100, 20, 100, 40),
          FrameHandle.move, const [], page, 3);
      expect(centered.rect.center.dx, 150);
      expect(centered.lines,
          const [GuideLine(vertical: true, at: 150, center: true)]);

      // 右の端がページの右端(300)の近く。
      final edge = snapFrame(const Rect.fromLTWH(198, 20, 100, 40),
          FrameHandle.move, const [], page, 3);
      expect(edge.rect.right, 300);
      expect(edge.lines,
          const [GuideLine(vertical: true, at: 300, center: false)]);
    });

    test('ほかの箱の端・中心にも吸い付く。遠いと線は出ない', () {
      const other = Rect.fromLTWH(20, 100, 60, 40);
      final near = snapFrame(const Rect.fromLTWH(21, 30, 50, 20),
          FrameHandle.move, const [other], page, 3);
      expect(near.rect.left, 20);
      expect(near.lines.single.center, isFalse);

      final far = snapFrame(const Rect.fromLTWH(31, 30, 45, 20),
          FrameHandle.move, const [other], page, 3);
      expect(far.lines, isEmpty);
      expect(far.rect, const Rect.fromLTWH(31, 30, 45, 20));
    });

    test('縦横は別々に吸い付き、動かしていない辺は動かない', () {
      final r = snapFrame(const Rect.fromLTRB(60, 50, 148, 90),
          FrameHandle.right, const [], page, 3);
      expect(r.rect, const Rect.fromLTRB(60, 50, 150, 90));
      expect(r.lines.single.vertical, isTrue);
    });
  });

  group('FrameTransform', () {
    test('拡大縮小は基準の点まわり、回転は中心まわりに点を写す', () {
      const to = FrameGeometry(Rect.fromLTWH(100, 100, 400, 200));
      final t = FrameTransform(frame, to);
      expect(t.scale, 2);
      expect(t.apply(frame.rect.topLeft), to.rect.topLeft);
      expect(t.apply(frame.rect.bottomRight), to.rect.bottomRight);

      final turned = FrameTransform(frame, frame.copyWith(rotation: 90));
      final p = turned.apply(frame.rect.centerRight);
      expect(p.dx, closeTo(frame.center.dx, 0.0001));
      expect(p.dy, closeTo(frame.center.dy + 100, 0.0001));
    });

    test('描画用の行列は apply と同じ結果になる', () {
      const to = FrameGeometry(Rect.fromLTWH(30, 40, 400, 200), 45);
      final t = FrameTransform(frame, to);
      for (final p in const [Offset(100, 100), Offset(250, 180)]) {
        final viaMatrix = MatrixUtils.transformPoint(t.matrix, p);
        final direct = t.apply(p);
        expect(viaMatrix.dx, closeTo(direct.dx, 0.001));
        expect(viaMatrix.dy, closeTo(direct.dy, 0.001));
      }
    });
  });
}
