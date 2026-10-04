// 見た目の確認用: 主な画面をサンプルデータで描いて PNG に書き出す(ふだんのテストでは動かさない)。
//
//   SHOTS_DIR=/path/to/out flutter test test_shots/shots_test.dart
//
// Mac のヒラギノ・SF のフォントを読み込んで、実機に近い文字で描く。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:study_app/data/agenda_service.dart';
import 'package:study_app/data/app_theme.dart';
import 'package:study_app/data/flashcards.dart';
import 'package:study_app/data/ios_integration_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/data/shared_content_import_service.dart';
import 'package:study_app/data/streak_service.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/agenda_screen.dart';
import 'package:study_app/screens/flashcards_screen.dart';
import 'package:study_app/screens/goals_screen.dart';
import 'package:study_app/screens/study_time_screen.dart';
import 'package:study_app/screens/library_screen.dart';
import 'package:study_app/state/library_provider.dart';

final _out = Platform.environment['SHOTS_DIR'] ?? '/tmp/shots';

Future<void> _loadFonts() async {
  Future<void> family(String name, List<String> paths) async {
    final loader = FontLoader(name);
    for (final p in paths) {
      final f = File(p);
      if (f.existsSync()) {
        loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
      }
    }
    await loader.load();
  }

  const fonts = '/System/Library/Fonts';
  await family('SFNS', ['$fonts/SFNS.ttf']);
  await family('Hiragino', [
    for (final w in [3, 4, 5, 6, 7]) '$fonts/ヒラギノ角ゴシック W$w.ttc',
  ]);
  final pub = '${Platform.environment['HOME']}/.pub-cache/hosted/pub.dev';
  final cupertino = Directory(pub)
      .listSync()
      .whereType<Directory>()
      .where((d) => d.path.contains('cupertino_icons-'))
      .map((d) => '${d.path}/assets/CupertinoIcons.ttf')
      .toList();
  await family('packages/cupertino_icons/CupertinoIcons', cupertino);
  await family('MaterialIcons',
      ['/opt/homebrew/share/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf']);
}

class _Repository extends StudyRepository {
  _Repository(this.documents);

  final List<StudyDocument> documents;
  final Uint8List thumb = Uint8List.fromList(image.encodePng(
      image.Image(width: 300, height: 420)..clear(image.ColorRgb8(252, 252, 248))));

  @override
  Stream<List<StudyDocument>> watchAll() => Stream.value(documents);
  @override
  Stream<List<GroupQuizBatch>> watchGroupQuizzes() => Stream.value(const []);
  @override
  Uint8List? imageBytes(String key) => thumb;
  @override
  Future<Uint8List?> ensureImageBytes(String key) async => thumb;
  @override
  Future<void> save(StudyDocument doc) async {}
}

StudyDocument _doc(String id, String title, String subject, String group, int day) =>
    StudyDocument(
      id: id,
      title: title,
      subject: subject,
      group: group,
      createdAt: DateTime(2026, 9, day),
      updatedAt: DateTime(2026, 10, day % 4 + 1),
      pages: [
        StudyPage(id: 'p$id', imageKey: 'k$id', imageWidth: 300, imageHeight: 420),
      ],
    );

const _agenda = {
  'summary': '英CⅡの小テストと世界史の提出を落とさない。すき間時間は Vintage のカードで語法を固める。',
  'blocks': [
    {
      'id': 'b1', 'slot': '朝(登校前)', 'start': '06:30', 'end': '07:20', 'kind': 'morning',
      'items': [
        {'id': 'b1-1', 'subject': '英語', 'task': 'Vintage No.521–560 をカードで一周', 'minutes': 20,
         'reason': '5限の小テスト範囲', 'due': '2026-10-05',
         'cards': {'deck': 'vintage', 'by': 'no', 'from': 521, 'to': 560}},
        {'id': 'b1-2', 'subject': '数学', 'task': '数B 数列の小テスト直しを解き直す', 'minutes': 25,
         'reason': '昨日の×が3問'},
      ],
    },
    {
      'id': 'b2', 'slot': '3限 世界史(内職)', 'start': '10:50', 'end': '11:40', 'kind': 'class',
      'items': [
        {'id': 'b2-1', 'subject': '世界史', 'task': '福本プリント 第11章の一問一答', 'minutes': 30,
         'reason': '中間範囲の弱点'},
      ],
    },
    {
      'id': 'b3', 'slot': '帰宅後', 'start': '18:30', 'end': '20:00', 'kind': 'home',
      'items': [
        {'id': 'b3-1', 'subject': '化学', 'task': 'ニューグロ 計算問題 p.40-45', 'minutes': 40,
         'reason': '金曜提出', 'due': '2026-10-09', 'assignment_id': 'x'},
      ],
    },
  ],
  'deadlines': [
    {'date': '2026-10-05', 'title': '英CⅡ小テスト', 'subject': '英語'},
    {'date': '2026-10-09', 'title': 'ニューグロ提出', 'subject': '化学'},
  ],
  'untilTest': {
    'title': '2学期期末考査', 'date': '2026-11-24',
    'days': [{'date': '2026-10-06', 'focus': 'Vintage p.250-269'}],
  },
};

Future<void> _putDecks() => FlashcardStore.instance.debugPut({
      'vintage': {
        'title': 'Vintage', 'subject': '英語', 'style': 'grammar', 'book': true, 'count': 3,
        'parts': {
          '250': {'from': 250, 'to': 259, 'by': 'page', 'count': 3, 'noFrom': 563, 'noTo': 565,
                  'sections': ['Section 148', 'Section 149']},
        },
      },
      'mf811ae40': {
        'title': '福本プリント 第11章', 'subject': '世界史', 'style': 'term', 'count': 1,
        'parts': {'0': {'from': 0, 'to': 0, 'by': 'part', 'count': 1}},
      },
    }, {
      'vintage:250': {
        'cards': [
          {'id': 'vintage:564', 'no': '564', 'page': 250, 'section': 'Section 148', 'kind': 'choice',
           'front': 'When I fell, I felt something（　）wrong with my foot.',
           'choices': ['goes', 'has gone', 'go', 'will go'], 'answer': '③ go',
           'point': 'feel A do「Aが…するのを感じる」。知覚動詞の後は原形不定詞。',
           'ja': '転んだときに、足がどこかおかしくなるのを感じた。'},
          {'id': 'vintage:565', 'no': '565', 'page': 250, 'front': 'The doctor（　）me to go home.',
           'choices': ['suggested', 'said', 'agreed', 'advised'], 'answer': '④ advised'},
          {'id': 'vintage:566', 'no': '566', 'page': 250, 'front': 'He（　）me to take a day off.',
           'choices': ['admitted', 'allowed', 'forgave', 'let'], 'answer': '② allowed'},
        ],
      },
      'mf811ae40:0': {
        'cards': [
          {'id': 'mf811ae40:0:1', 'no': '1', 'front': '1453年にコンスタンティノープルを攻略したオスマン帝国のスルタンは？',
           'answer': 'メフメト2世'},
        ],
      },
    });

Future<void> _shoot(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final img = await boundary.toImage(pixelRatio: 1);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    Directory(_out).createSync(recursive: true);
    File('$_out/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('study_app/shots');
  late Directory dir;

  setUpAll(_loadFonts);

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => const []);
    dir = await Directory.systemTemp.createTemp('shots');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>('settings');
    await FlashcardStore.instance.debugReset();
  });

  tearDown(() async {
    await Hive.close().timeout(const Duration(seconds: 2), onTimeout: () => const []);
  });

  for (final dark in [false, true]) {
    final suffix = dark ? '-dark' : '';

    Future<GlobalKey> pump(WidgetTester tester, Widget home,
        {Size size = const Size(1180, 820)}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final docs = [
        _doc('a', '英単語テスト 10/2', '英語', '英語', 2),
        _doc('b', 'Vintage 第12回 小テスト', '英語', '英語', 3),
        _doc('c', '数列 小テスト3・4', '数学', '数学', 4),
        _doc('d', '光合成のしくみ', '生物', '', 5),
        _doc('e', '福本プリント 第11章', '世界史', '世界史', 6),
        _doc('f', 'こころ 読解メモ', '国語', '', 7),
      ];
      final repo = _Repository(docs);
      final library = LibraryProvider(repo);
      final streak = StreakService();
      final integration = IosIntegrationService(channel: channel);
      addTearDown(library.dispose);
      addTearDown(streak.dispose);
      addTearDown(integration.dispose);
      final key = GlobalKey();
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<StudyRepository>.value(value: repo),
          ChangeNotifierProvider<LibraryProvider>.value(value: library),
          ChangeNotifierProvider<StreakService>.value(value: streak),
          Provider<IosIntegrationService>.value(value: integration),
          Provider<SharedContentImportService>.value(
              value: SharedContentImportService(repository: repo)),
        ],
        child: RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.light(
                fontFamily: 'SFNS', fontFamilyFallback: const ['Hiragino']),
            darkTheme: AppTheme.dark(
                fontFamily: 'SFNS', fontFamilyFallback: const ['Hiragino']),
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            home: home,
          ),
        ),
      ));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }
      return key;
    }

    testWidgets('library$suffix', (tester) async {
      await tester.runAsync(() async {
        final now = DateTime.now();
        const minutes = [42, 18, 65, 30, 0, 55, 24];
        for (var i = 0; i < 7; i++) {
          final d = DateTime(now.year, now.month, now.day - (6 - i));
          await Hive.box<dynamic>('settings').put(
              'studyLog:${AgendaService.dateKey(d)}', {
            'notes': {
              'n1': {'title': 'x', 'subject': '英語', 'seconds': minutes[i] * 60},
            },
          });
        }
        await Hive.box<dynamic>('settings')
            .put('agenda:${AgendaService.today}', jsonEncode(_agenda));
        await _putDecks();
      });
      final key = await pump(tester, const LibraryScreen());
      await _shoot(tester, key, 'library$suffix');
      final phone = await pump(tester, const LibraryScreen(), size: const Size(390, 844));
      await _shoot(tester, phone, 'library-phone$suffix');
      await tester.pump(const Duration(seconds: 61));
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('agenda$suffix', (tester) async {
      await tester.runAsync(() async {
        await Hive.box<dynamic>('settings')
            .put('agenda:${AgendaService.today}', jsonEncode(_agenda));
        await Hive.box<dynamic>('settings').put(
            'agendaChecks:${AgendaService.today}', {'b1-2': '2026-10-05T07:00'});
        await _putDecks();
      });
      final key = await pump(tester, const AgendaScreen());
      await _shoot(tester, key, 'agenda$suffix');
      await tester.pump(const Duration(seconds: 61));
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('study$suffix', (tester) async {
      await tester.runAsync(() async {
        final now = DateTime.now();
        const minutes = [42, 18, 65, 30, 0, 55, 24];
        final box = Hive.box<dynamic>('settings');
        for (var i = 0; i < 7; i++) {
          final d = DateTime(now.year, now.month, now.day - (6 - i));
          await box.put('studyLog:${AgendaService.dateKey(d)}', {
            'notes': {
              'n1': {'title': 'Vintage 第12回 小テスト', 'subject': '英語', 'seconds': minutes[i] * 60},
            },
            if (i == 6)
              'manual': [
                {'id': 'm1', 'subject': '数学', 'title': '青チャート 数II p.120–128', 'seconds': 3000,
                 'at': now.subtract(const Duration(hours: 2)).toIso8601String(), 'source': 'timer'},
                {'id': 'm2', 'subject': '化学', 'title': 'セミナー化学 p.40', 'seconds': 1800,
                 'at': now.subtract(const Duration(hours: 1)).toIso8601String(), 'source': 'manual'},
              ],
          });
        }
        await box.put('studyGoals', {
          'goals': [
            {'id': 'g1', 'title': '共通テスト', 'date': '2027-01-16', 'pinned': true},
            {'id': 'g2', 'title': '2学期中間テスト', 'date': AgendaService.dateKey(now.add(const Duration(days: 12)))},
          ],
          'updated': '2026-10-05T00:00:00Z',
        });
        await box.put('studyTimer', {
          'subject': '物理', 'title': 'リードα 力学',
          'startedAt': now.subtract(const Duration(minutes: 23, seconds: 14)).millisecondsSinceEpoch,
          'accumulated': 0,
        });
      });
      final key = await pump(tester, const StudyTimeScreen());
      await _shoot(tester, key, 'study$suffix');
      final phone = await pump(tester, const StudyTimeScreen(), size: const Size(390, 844));
      await _shoot(tester, phone, 'study-phone$suffix');
      final goals = await pump(tester, const GoalsScreen(), size: const Size(390, 844));
      await _shoot(tester, goals, 'goals-phone$suffix');
      await tester.runAsync(() => Hive.box<dynamic>('settings').delete('studyTimer'));
      final lib = await pump(tester, const LibraryScreen());
      await _shoot(tester, lib, 'study-library$suffix');
      await tester.pump(const Duration(seconds: 61));
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('cards$suffix', (tester) async {
      await tester.runAsync(_putDecks);
      final key = await pump(tester, const FlashcardsScreen());
      await _shoot(tester, key, 'cards$suffix');
      final deck = await pump(tester, const DeckScreen(deckId: 'vintage'));
      await _shoot(tester, deck, 'deck$suffix');
      final cards = [
        for (final c in FlashcardStore.instance
            .select(const CardRange(deck: 'vintage', by: 'page', from: 250, to: 259)))
          ('vintage', c),
      ];
      final session = await pump(
          tester, FlashcardSessionScreen(title: 'Vintage p.250–259', cards: cards));
      await _shoot(tester, session, 'session$suffix');
      await tester.tap(find.text('答えを見る'));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await _shoot(tester, session, 'session-answer$suffix');
      final phone = await pump(
          tester, FlashcardSessionScreen(title: 'Vintage p.250–259', cards: cards),
          size: const Size(390, 844));
      await _shoot(tester, phone, 'session-phone$suffix');
      await tester.pump(const Duration(seconds: 61));
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
