import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/import_service.dart';

void main() {
  test('A4のPDFは長辺約3600px(約300dpi)で画像にする', () {
    const a4LongInches = 297 / 25.4;
    final dpi = ImportService.pdfRasterDpi(a4LongInches);
    expect(dpi, closeTo(308, 1));
    expect(dpi * a4LongInches, closeTo(3600, 1));
  });

  test('大判のPDFでも画像が大きくなりすぎない', () {
    const a0LongInches = 1189 / 25.4;
    final dpi = ImportService.pdfRasterDpi(a0LongInches);
    expect(dpi * a0LongInches, lessThanOrEqualTo(3601));
  });

  test('小さいページは400dpiまでに抑える', () {
    expect(ImportService.pdfRasterDpi(3), 400);
    expect(ImportService.pdfRasterDpi(0), greaterThan(0));
  });
}
