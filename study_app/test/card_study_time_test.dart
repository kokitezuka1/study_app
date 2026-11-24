import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/flashcards.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final store = FlashcardStore.instance;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cardtime');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>('settings');
    await store.debugReset();
    await store.load();
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('束ごと・日ごとに答えた時間を足していく', () {
    final day = DateTime(2026, 11, 24, 21);
    store.addStudyTime('kobun-daily', 30000, at: day);
    store.addStudyTime('kobun-daily', 45000, at: day);
    store.addStudyTime('vintage', 60000, at: day);
    store.addStudyTime('vintage', 0, at: day);
    store.addStudyTime('vintage', 5000, at: DateTime(2026, 11, 25, 0, 5));

    expect(store.studyTimeOn(day), {'kobun-daily': 75000, 'vintage': 60000});
    expect(store.studyTimeOn(DateTime(2026, 11, 25)), {'vintage': 5000});
    expect(FlashcardStore.dayKey(day), '20261124');
  });
}
