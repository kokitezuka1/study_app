import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:study_app/data/function_graph_service.dart';

void main() {
  const service = FunctionGraphService();

  test('手書きOCR文字列から2次関数を検出する', () {
    final suggestion = service.detect('今日の問題\ny = 2x² - 3x + 1');

    expect(suggestion, isNotNull);
    expect(suggestion!.equation, 'y = 2x²-3x+1');
    expect(suggestion.evaluate(0), closeTo(1, 1e-9));
    expect(suggestion.evaluate(2), closeTo(3, 1e-9));
  });

  test('f(x)表記と三角関数を解釈する', () {
    final suggestion = service.detect('f(x) = sin(x) + 0.5x');

    expect(suggestion, isNotNull);
    expect(suggestion!.evaluate(0), closeTo(0, 1e-9));
    expect(suggestion.evaluate(1), closeTo(1.3414709848, 1e-8));
  });

  test('関数でない手書きには提案しない', () {
    expect(service.detect('今日の授業メモです'), isNull);
    expect(service.detect('x + 1 = 3'), isNull);
  });

  testWidgets('検出した関数から座標軸付きPNGを生成する', (tester) async {
    final suggestion = service.detect('y=x^2')!;
    late final Uint8List bytes;
    await tester.runAsync(() async {
      bytes = await service.render(suggestion, width: 600, height: 410);
    });

    final decoded = image.decodePng(bytes);
    expect(decoded, isNotNull);
    expect(decoded!.width, 600);
    expect(decoded.height, 410);
    var bluePixels = 0;
    for (final pixel in decoded) {
      if (pixel.b > 170 && pixel.b > pixel.r * 1.35) bluePixels++;
    }
    expect(bluePixels, greaterThan(250), reason: '青い関数曲線が実際に描画される');
  });
}
