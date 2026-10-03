import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/pencil_input_service.dart';

void main() {
  test('iPadOSのPencilジェスチャーを型付きイベントへ変換する', () {
    final event = PencilInteractionEvent.fromMethodCall(
      const MethodCall('interaction', {
        'gesture': 'squeeze',
        'preferredAction': 'showContextualPalette',
        'x': 120.5,
        'y': 240,
      }),
    );

    expect(event?.gesture, PencilGesture.squeeze);
    expect(event?.preferredAction, 'showContextualPalette');
    expect(event?.hoverLocation, const Offset(120.5, 240));
  });

  test('未知のネイティブイベントは無視する', () {
    expect(
      PencilInteractionEvent.fromMethodCall(
        const MethodCall('interaction', {'gesture': 'unknown'}),
      ),
      isNull,
    );
  });

  test('Pencil未検出の端末では指描画を維持する', () {
    final service = PencilInputService.inMemory();

    expect(
      service.shouldRejectPointer(
        PointerDeviceKind.touch,
        isFreehandTool: true,
      ),
      isFalse,
    );
  });

  test('Pencil検出後は手のタッチだけをフリーハンドから除外する', () {
    final service = PencilInputService.inMemory();
    expect(service.recordPencilInput(), isTrue);
    expect(service.recordPencilInput(), isFalse);

    expect(
      service.shouldRejectPointer(
        PointerDeviceKind.touch,
        isFreehandTool: true,
      ),
      isTrue,
    );
    expect(
      service.shouldRejectPointer(
        PointerDeviceKind.stylus,
        isFreehandTool: true,
      ),
      isFalse,
    );
    expect(
      service.shouldRejectPointer(
        PointerDeviceKind.touch,
        isFreehandTool: false,
      ),
      isFalse,
    );
  });

  test('設定をOFFにするとPencil検出後も指で描ける', () {
    final service = PencilInputService.inMemory(pencilDetected: true);
    expect(service.setPalmRejectionEnabled(false), isTrue);

    expect(
      service.shouldRejectPointer(
        PointerDeviceKind.touch,
        isFreehandTool: true,
      ),
      isFalse,
    );
  });
}
