import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';

void main() {
  test('前の鮮やかな付箋の色は、読み込み時にビンテージ調の色になる', () {
    final s = Sticker.fromJson({
      'id': 'a',
      'rect': [0, 0, 10, 10],
      'color': 0xFFFFC107,
    });
    expect(s.color, stickerColors.first);
    expect(vintageStickerColor(0xFF123456), 0xFF123456);
  });
}
