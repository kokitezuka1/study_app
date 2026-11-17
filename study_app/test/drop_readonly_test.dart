import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/doc_screen_harness.dart';

void main() {
  setUpAll(initHarnessHive);

  testWidgets('読み取り専用: iOSに「ドロップを断る」と伝え、落ちてきた文字も置かない', (tester) async {
    final states = <bool>[];
    const channel = MethodChannel('study_app/drop');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      if (call.method == 'setDropState') {
        states.add((call.arguments as Map)['enabled'] as bool);
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    final doc = harnessDoc();
    await pumpDocumentScreen(tester, doc);
    expect(states.last, isTrue);

    await tester.tap(find.byKey(const ValueKey('read-only-toggle')));
    await tester.pump();
    expect(states.last, isFalse);

    // 読み取り専用のあいだに文字が落ちてきても、テキストボックスは増えない。
    const codec = StandardMethodCodec();
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'study_app/drop',
      codec.encodeMethodCall(
          const MethodCall('dropText', {'x': 400.0, 'y': 400.0, 'text': 'メモ'})),
      (_) {},
    );
    await tester.pump();
    expect(doc.pages.every((p) => p.textNotes.isEmpty), isTrue);
  });
}
