import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:study_app/data/image_crop_service.dart';
import 'package:study_app/screens/image_crop_screen.dart';

void main() {
  test('指定したピクセル範囲を画像として切り出す', () async {
    final source = img.Image(width: 100, height: 80);
    img.fill(source, color: img.ColorRgb8(240, 240, 240));
    final bytes = img.encodePng(source);

    final cropped = await cropImageBytes(
      bytes,
      const Rect.fromLTWH(10, 20, 40, 30),
    );
    final decoded = img.decodeImage(cropped);

    expect(decoded, isNotNull);
    expect(decoded!.width, 40);
    expect(decoded.height, 30);
  });

  testWidgets('切り取り画面を表示してピンチ操作の案内を出す', (tester) async {
    final source = img.Image(width: 120, height: 80);
    img.fill(source, color: img.ColorRgb8(30, 120, 220));

    await tester.pumpWidget(
      MaterialApp(
        home: ImageCropScreen(
          bytes: img.encodePng(source),
          aspectRatio: 1.5,
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();

    expect(find.text('切り取り'), findsOneWidget);
    expect(find.text('ピンチで拡大・縮小、ドラッグで位置を調整'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
