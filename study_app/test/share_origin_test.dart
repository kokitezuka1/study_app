import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus/share_plus.dart';
import 'package:study_app/data/share_helper.dart';

void main() {
  test('共有は必ず出す位置(sharePositionOrigin)付きで呼ばれる', () async {
    final calls = <ShareParams>[];
    final saved = shareFunction;
    shareFunction = (p) async => calls.add(p);
    addTearDown(() => shareFunction = saved);

    await shareFilesWithOrigin(files: [XFile('a.pdf')]);
    await shareFilesWithOrigin(
        files: [XFile('a.pdf')], origin: const Rect.fromLTWH(10, 20, 44, 44));
    expect(calls.length, 2);
    expect(calls[0].sharePositionOrigin, isNotNull);
    expect(calls[0].sharePositionOrigin!.isEmpty, isFalse);
    expect(calls[1].sharePositionOrigin, const Rect.fromLTWH(10, 20, 44, 44));
  });

  test('lib内で SharePlus を直接呼ぶのは share_helper だけ', () {
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      if (f.path.endsWith('share_helper.dart')) continue;
      final text = f.readAsStringSync();
      if (text.contains('SharePlus.') || text.contains('Share.share')) {
        offenders.add(f.path);
      }
    }
    expect(offenders, isEmpty);
  });
}
