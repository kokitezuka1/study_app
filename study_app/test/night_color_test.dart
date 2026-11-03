import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/widgets/page_painter.dart';

void main() {
  test('ナイト表示の色: 白は暗く、黒は明るく、赤は赤みを保つ', () {
    final white = nightColor(Colors.white);
    final black = nightColor(Colors.black);
    final red = nightColor(const Color(0xFFE53935));
    expect(white.computeLuminance(), lessThan(0.05));
    expect(black.computeLuminance(), greaterThan(0.8));
    expect(red.r, greaterThan(red.g));
    expect(red.r, greaterThan(red.b));
    expect(
        nightColor(Colors.black.withValues(alpha: 0.4)).a, closeTo(0.4, 0.01));
  });
}
