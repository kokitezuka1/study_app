import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/study_log.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('school_classes');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>('settings');
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('授業の時間(時間割)の間だけ「授業中」になる', () async {
    await Hive.box<dynamic>('settings').put('schoolClasses', {
      'days': {
        '2026-11-04': [
          ['08:50', '09:40', '数Ⅱ'],
          ['13:25', '14:15', '体育'],
        ],
      },
    });
    final log = StudyLog.instance;
    expect(log.inClass(DateTime(2026, 11, 4, 8, 50)), isTrue);
    expect(log.inClass(DateTime(2026, 11, 4, 9, 39)), isTrue);
    expect(log.inClass(DateTime(2026, 11, 4, 9, 40)), isFalse); // 休み時間
    expect(log.inClass(DateTime(2026, 11, 4, 12, 50)), isFalse); // 昼休み
    expect(log.inClass(DateTime(2026, 11, 4, 14, 0)), isTrue);
    expect(log.inClass(DateTime(2026, 11, 4, 20, 0)), isFalse);
    // 時間割がない日(休日など)は、いつでも数える。
    expect(log.inClass(DateTime(2026, 11, 3, 10, 0)), isFalse);
  });
}
