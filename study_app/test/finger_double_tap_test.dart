import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/state/finger_double_tap.dart';

void main() {
  const ms = Duration(milliseconds: 1);

  test('1回目のタップでは成立せず、300ms以内の2回目で成立する', () {
    final d = FingerDoubleTap();
    expect(d.tap(2, ms * 0, const Offset(100, 100)), isFalse);
    expect(d.tap(2, ms * 250, const Offset(110, 105)), isTrue);
  });

  test('間隔が長い・位置が遠い・本数が違うときは成立しない', () {
    final d = FingerDoubleTap();
    d.tap(2, ms * 0, const Offset(0, 0));
    expect(d.tap(2, ms * 400, const Offset(0, 0)), isFalse);
    expect(d.tap(2, ms * 500, const Offset(200, 0)), isFalse);
    expect(d.tap(3, ms * 600, const Offset(200, 0)), isFalse);
  });

  test('成立したあとの次のタップは新しい1回目になる', () {
    final d = FingerDoubleTap();
    d.tap(3, ms * 0, Offset.zero);
    expect(d.tap(3, ms * 100, Offset.zero), isTrue);
    expect(d.tap(3, ms * 150, Offset.zero), isFalse);
  });
}
