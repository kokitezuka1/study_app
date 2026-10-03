import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:study_app/data/scan_correction_service.dart';

void main() {
  test('暗い机が写ったプリントの外側を切り、白背景を明るく補正する', () async {
    final source = image.Image(width: 800, height: 1000);
    image.fill(source, color: image.ColorRgb8(45, 48, 52));
    image.fillRect(
      source,
      x1: 100,
      y1: 80,
      x2: 699,
      y2: 919,
      color: image.ColorRgb8(220, 216, 205),
    );
    for (var y = 160; y <= 820; y += 55) {
      image.drawLine(
        source,
        x1: 155,
        y1: y,
        x2: 640,
        y2: y + 8,
        thickness: 4,
        color: image.ColorRgb8(55, 55, 58),
      );
    }

    final corrected = await const ScanCorrectionService().correct(
      image.encodeJpg(source, quality: 92),
    );
    final decoded = image.decodeJpg(corrected);

    expect(decoded, isNotNull);
    expect(decoded!.width, lessThan(720), reason: '机の余白がトリミングされる');
    expect(decoded.height, lessThan(940));
    final paper = decoded.getPixel(decoded.width ~/ 2, decoded.height ~/ 2);
    expect(paper.luminance, greaterThan(225), reason: '黄ばみ・影を明るくする');
  });
}
