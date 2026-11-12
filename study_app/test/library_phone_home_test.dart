import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:provider/provider.dart';
import 'package:study_app/data/agenda_service.dart';
import 'package:study_app/data/ios_integration_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/data/shared_content_import_service.dart';
import 'package:study_app/data/review_done_service.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/library_screen.dart';
import 'package:study_app/state/library_provider.dart';

Map<String, dynamic> _agenda() => {
      'date': AgendaService.today,
      'summary': '阪大合格に向けて。',
      'blocks': [
        {
          'id': 'p1',
          'slot': '最優先(今日中に必ず)',
          'kind': 'must',
          'items': [
            {'id': 'p1-1', 'subject': '英語', 'task': '英作文を1題', 'minutes': 30},
            {'id': 'p1-2', 'subject': '数学', 'task': '微分の復習', 'minutes': 20},
          ],
        },
      ],
    };

StudyDocument _doc(String id, String title, {String group = ''}) =>
    StudyDocument(
      id: id,
      title: title,
      subject: '英語',
      group: group,
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 7, 19),
      pages: const [],
    );

class _Repository extends StudyRepository {
  _Repository(this.docs);
  final List<StudyDocument> docs;
  @override
  Stream<List<StudyDocument>> watchAll() => Stream.value(docs);
  @override
  Stream<List<GroupQuizBatch>> watchGroupQuizzes() => Stream.value(const []);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('library_phone');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>('settings');
  });

  tearDown(() async {
    await Hive.close()
        .timeout(const Duration(seconds: 2), onTimeout: () => const []);
    await dir.delete(recursive: true);
  });

  Future<void> open(WidgetTester tester, Size size,
      {double textScale = 1}) async {
    final today = AgendaService.today;
    AgendaService.instance.checksFor(today).clear();
    await tester.runAsync(() => Hive.box<dynamic>('settings')
        .put('agenda:$today', jsonEncode(_agenda())));
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _Repository([
      _doc('a', 'リスニング演習', group: '英語'),
      _doc('b', '数学ノート'),
    ]);
    final library = LibraryProvider(repo);
    final reviewDone = ReviewDoneService();
    final integration = IosIntegrationService(
        channel: const MethodChannel('study_app/library_phone_home_test'));
    addTearDown(integration.dispose);
    addTearDown(library.dispose);
    addTearDown(reviewDone.dispose);
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<StudyRepository>.value(value: repo),
        ChangeNotifierProvider<LibraryProvider>.value(value: library),
        ChangeNotifierProvider<ReviewDoneService>.value(value: reviewDone),
        Provider<IosIntegrationService>.value(value: integration),
        Provider<SharedContentImportService>.value(
            value: SharedContentImportService(repository: repo)),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            padding: const EdgeInsets.only(top: 47, bottom: 34),
          ),
          child: child!,
        ),
        home: const LibraryScreen(),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  for (final size in const [Size(375, 667), Size(390, 844)]) {
    for (final scale in const [1.0, 1.6]) {
      testWidgets(
          'iPhone ${size.width.toInt()}x${size.height.toInt()} 文字$scale倍: '
          'あふれず、作成ボタンは右上でカードに重ならない', (tester) async {
        await open(tester, size, textScale: scale);
        expect(tester.takeException(), isNull);

        final tasks = tester.getRect(find.byKey(const ValueKey('dash-agenda')));
        final cards =
            tester.getRect(find.byKey(const ValueKey('dash-review-row')));
        expect(tasks.bottom, lessThanOrEqualTo(cards.top));
        expect(find.byKey(const ValueKey('dash-cards')), findsOneWidget);
        expect(find.byKey(const ValueKey('dash-review')), findsOneWidget);
        expect(find.byKey(const ValueKey('dash-problems')), findsOneWidget);
        expect(find.text('英作文を1題'), findsOneWidget);
        expect(tasks.right, lessThanOrEqualTo(size.width));
        expect(cards.right, lessThanOrEqualTo(size.width));

        final compose =
            tester.getRect(find.byKey(const ValueKey('compose-button')));
        expect(compose.right, lessThanOrEqualTo(size.width));
        expect(compose.top, lessThan(100));
        expect(compose.overlaps(tasks), isFalse);
        expect(compose.overlaps(cards), isFalse);
        expect(find.byType(FloatingActionButton), findsNothing);

        // 最後までスクロールしても、あふれず、ノートが画面内に収まる。
        await tester.dragUntilVisible(find.text('数学ノート'),
            find.byType(CustomScrollView), const Offset(0, -80));
        await tester.pump();
        expect(tester.takeException(), isNull);
        final note = tester.getRect(find.text('数学ノート'));
        expect(note.right, lessThanOrEqualTo(size.width));
        expect(note.overlaps(compose), isFalse);
      });
    }
  }

  testWidgets('ホームの順序: タスク → カード → フォルダ → ノート、作成ボタンはフォルダに重ならない',
      (tester) async {
    await open(tester, const Size(390, 1800));
    final tasks = tester.getRect(find.byKey(const ValueKey('dash-agenda')));
    final cards = tester.getRect(find.byKey(const ValueKey('dash-review-row')));
    final folderLabel = tester.getRect(find.text('フォルダ'));
    final note = tester.getRect(find.text('数学ノート'));
    expect(tasks.bottom, lessThanOrEqualTo(cards.top));
    expect(cards.bottom, lessThanOrEqualTo(folderLabel.top));
    expect(folderLabel.top, lessThan(note.top));
    final compose =
        tester.getRect(find.byKey(const ValueKey('compose-button')));
    final folderCard = tester.getRect(find.text('英語').last);
    expect(compose.overlaps(folderCard), isFalse);
    expect(tester.takeException(), isNull);
  });
}
