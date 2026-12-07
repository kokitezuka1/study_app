import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:study_app/data/image_files.dart';
import 'package:study_app/data/note_prefetch.dart';
import 'package:study_app/data/power_saver.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/editor_canvas.dart';

class _Env implements PrefetchEnvironment {
  @override
  Future<bool> onWifi() async => true;
  @override
  Future<bool> isCharging() async => false;
  @override
  Stream<void> get changes => const Stream.empty();
}

class _Repository extends StudyRepository {
  _Repository()
      : bytes = Uint8List.fromList(
          image.encodePng(image.Image(width: 300, height: 200)),
        );
  final Uint8List bytes;
  @override
  Future<ui.Image> uiImage(String key) => decodeUiImage(bytes);
  @override
  Future<void> save(StudyDocument doc) async {}
  @override
  Uint8List? imageBytes(String key) => bytes;
  @override
  Future<Uint8List?> ensureImageBytes(String key) async => bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PowerSaver', () {
    test('低電力モードで、電源につながっていないときだけ節約する', () async {
      var low = true;
      var charging = false;
      final saver = PowerSaver(
        lowPower: () async => low,
        charging: () async => charging,
        cacheFor: Duration.zero,
      );
      expect(await saver.shouldDefer(), isTrue);
      charging = true;
      expect(await saver.shouldDefer(), isFalse);
      charging = false;
      low = false;
      expect(await saver.shouldDefer(), isFalse);
    });

    test('節約に入った・抜けたときに知らせる(止めた処理を続けるため)', () async {
      var charging = false;
      final saver = PowerSaver(
        lowPower: () async => true,
        charging: () async => charging,
        cacheFor: Duration.zero,
      );
      final events = <bool>[];
      saver.changes.listen(events.add);
      await saver.refresh();
      charging = true;
      await saver.refresh();
      await saver.refresh();
      await Future<void>.delayed(Duration.zero);
      expect(events, [true, false]);
      expect(saver.saving, isFalse);
    });

    test('調べられないとき(プラグインが無い等)は節約しない', () async {
      final saver = PowerSaver(
        lowPower: () async => throw StateError('no plugin'),
        cacheFor: Duration.zero,
      );
      expect(await saver.shouldDefer(), isFalse);
    });
  });

  group('前もって保存と文字起こしの節約', () {
    late Directory dir;
    late Box<dynamic> box;
    late StudyRepository repo;
    final original = PowerSaver.instance;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('powersave');
      Hive.init(dir.path);
      box = await Hive.openBox<dynamic>('documents');
      final images = ImageFiles(Directory('${dir.path}/images'));
      await images.init();
      repo = StudyRepository()
        ..attachDocumentsBoxForTest(box)
        ..attachImagesForTest(images)
        ..prefetchEnvironment = _Env();
      final at = DateTime(2026, 1, 1);
      await box.put(
          'd',
          StudyDocument(
            id: 'd',
            title: 'd',
            subject: '',
            createdAt: at,
            updatedAt: at,
            pages: [
              StudyPage(
                  id: 'p', imageKey: 'k', imageWidth: 10, imageHeight: 10)
            ],
          ).toJson());
    });

    tearDown(() async {
      PowerSaver.instance = original;
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('低電力モード(電源なし)では取りに行かず、解けたら取る', () async {
      var low = true;
      PowerSaver.instance = PowerSaver(
          lowPower: () async => low,
          charging: () async => false,
          cacheFor: Duration.zero);
      final asked = <String>[];
      Future<Uint8List?> dl(String key) async {
        asked.add(key);
        return Uint8List.fromList([1]);
      }

      expect(
          await repo.prefetchAllImages(
              mode: PrefetchMode.always, parallel: 1, download: dl),
          0);
      expect(asked, isEmpty);
      low = false;
      expect(
          await repo.prefetchAllImages(
              mode: PrefetchMode.always, parallel: 1, download: dl),
          1);
      expect(asked, ['k']);
    });
  });

  testWidgets('ノートを開いて置いておくだけでは、フレームが出続けない', (tester) async {
    final repo = _Repository();
    final page =
        StudyPage(id: 'a', imageKey: 'img', imageWidth: 300, imageHeight: 200);
    final now = DateTime(2026, 12, 7);
    final ctrl = DocumentController(
      repo,
      StudyDocument(
        id: 'd',
        title: 't',
        subject: '',
        createdAt: now,
        updatedAt: now,
        pages: [page],
      ),
    )..setTool(EditorTool.pen);
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<StudyRepository>.value(value: repo),
        ChangeNotifierProvider<DocumentController>.value(value: ctrl),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: EditorCanvas(
            key: const ValueKey('a'),
            page: page,
            onStickerTap: (_) {},
            onImageNoteTap: (_) {},
            onImageNoteCrop: (_) {},
            onQuestionTap: (_) {},
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();
    // 保存・読み込みなどの落ち着くまでを流す。
    await tester.pump(const Duration(seconds: 5));

    var frames = 0;
    SchedulerBinding.instance.addPersistentFrameCallback((_) => frames++);
    // 何も触らずに1分たっても、次のフレームを要求し続けない。
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.binding.delayed(const Duration(minutes: 1));
    expect(frames, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
