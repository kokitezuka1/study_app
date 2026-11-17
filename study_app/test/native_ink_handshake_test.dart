import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:flutter/services.dart';
import 'package:study_app/data/marker_suggestion_service.dart';
import 'package:study_app/ink/native_ink_bridge.dart';
import 'package:study_app/ink/pen_style.dart';
import 'package:study_app/data/page_text_layout.dart';
import 'package:study_app/data/pencil_input_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/state/note_clipboard.dart';
import 'package:study_app/widgets/editor_canvas.dart';
import 'package:study_app/widgets/image_note_thumb.dart';
import 'package:study_app/widgets/page_painter.dart';
import 'package:study_app/widgets/selection_frame.dart';

class _CanvasRepository extends StudyRepository {
  _CanvasRepository()
      : bytes = Uint8List.fromList(
          image.encodePng(image.Image(width: 300, height: 200)),
        );

  final Uint8List bytes;

  @override
  Future<ui.Image> uiImage(String key) => decodeUiImage(bytes);

  @override
  Future<void> save(StudyDocument doc) async {}

  // 画像メモの中身(Hiveを使わず、テスト用の画像を返す)。
  @override
  Uint8List? imageBytes(String key) => bytes;

  @override
  Future<String> saveImage(Uint8List bytes, {bool sync = true}) async =>
      'saved-image';

  @override
  Future<Uint8List?> ensureImageBytes(String key) async => bytes;
}

StudyDocument _canvasDocument() {
  final now = DateTime(2026, 7, 20);
  return StudyDocument(
    id: 'pencil-document',
    title: 'Pencil入力テスト',
    subject: '',
    createdAt: now,
    updatedAt: now,
    pages: [
      StudyPage(
        id: 'page',
        imageKey: 'background',
        imageWidth: 300,
        imageHeight: 200,
      ),
    ],
  );
}

Future<void> _pumpCanvas(
  WidgetTester tester,
  _CanvasRepository repository,
  DocumentController controller, {
  List<VocabularyEntry> vocabulary = const [],
  void Function(VocabularyEntry)? onVocabularyTap,
  void Function(int)? onPageSwipe,
  void Function(Offset)? onPanBy,
  void Function(Offset)? onPanEnd,
  void Function(Sticker)? onStickerTap,
  VoidCallback? onHandwritingChanged,
  Axis pageSwipeAxis = Axis.horizontal,
}) async {
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<StudyRepository>.value(value: repository),
        ChangeNotifierProvider<DocumentController>.value(value: controller),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SizedBox.expand(
            child: EditorCanvas(
              page: controller.currentPage,
              onStickerTap: onStickerTap ?? (_) {},
              onImageNoteTap: (_) {},
              onImageNoteCrop: (_) {},
              onQuestionTap: (_) {},
              vocabulary: vocabulary,
              onVocabularyTap: onVocabularyTap,
              onPageSwipe: onPageSwipe,
              onPanBy: onPanBy,
              onPanEnd: onPanEnd,
              onHandwritingChanged: onHandwritingChanged,
              pageSwipeAxis: pageSwipeAxis,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 30)),
  );
  await tester.pump();
  expect(find.byType(Listener), findsWidgets);
}


const _channel = MethodChannel('study_app/ink');

class _Client implements NativeInkClient {
  final ended = <NativeInkStroke>[];
  @override
  void onNativeHold(String id, List<Offset> points) {}
  @override
  void onNativeStrokeEnded(NativeInkStroke stroke) => ended.add(stroke);
}

NativeInkConfig _config() => NativeInkConfig(
      origin: Offset.zero,
      scale: 1,
      clip: const Rect.fromLTWH(0, 0, 100, 100),
      board: const Rect.fromLTWH(0, 0, 100, 100),
      color: 0xFF000000,
      width: 2,
      style: PenStyle.defaults(PenKind.ball),
      holdToShape: false,
    );

void main() {
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    NativeInkBridge.instance.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return call.method == 'configure' ? true : null;
    });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  group('ネイティブ描画の受け付け確認', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
    tearDown(() => debugDefaultTargetPlatformOverride = null);
    test('beganが来れば線のidで返り、先に届いていても照合できる', () async {
      final bridge = NativeInkBridge.instance;
      final waiting = bridge.awaitTouch(const Duration(seconds: 3));
      await bridge.handleCallForTest('began', {'id': 'a', 't': 3.01});
      expect(await waiting, 'a');
      await bridge.handleCallForTest('began', {'id': 'b', 't': 4.0});
      expect(await bridge.awaitTouch(const Duration(seconds: 4)), 'b');
    });

    test('断られた・返事がなければnull。遅れて届いた受け付けは取り消す', () async {
      final bridge = NativeInkBridge.instance;
      final declined = bridge.awaitTouch(const Duration(seconds: 1));
      await bridge.handleCallForTest(
          'declined', {'t': 1.0, 'reason': 'outsideClip'});
      expect(await declined, isNull);

      final timedOut = await bridge.awaitTouch(const Duration(seconds: 2),
          timeout: const Duration(milliseconds: 5));
      expect(timedOut, isNull);
      await bridge.handleCallForTest('began', {'id': 'late', 't': 2.0});
      await Future<void>.delayed(Duration.zero);
      expect(calls.where((c) => c.method == 'reject').single.arguments,
          {'id': 'late'});
      expect(bridge.strokeActive, isFalse);
    });

    test('snappedの有無が確定通知でそのまま渡る', () async {
      final bridge = NativeInkBridge.instance;
      final client = _Client();
      await bridge.configure(client, _config());
      for (final snapped in [false, true]) {
        await bridge.handleCallForTest('strokeEnded', {
          'id': 's$snapped',
          'began': 1.0,
          'points': Float64List.fromList([1, 1, 2, 2]),
          'pressures': Float64List.fromList([.5, .5]),
          'width': 2.0,
          'spacing': 0.5,
          'snapped': snapped,
        });
      }
      expect(client.ended.map((s) => s.snapped), [false, true]);
    });

    test('書いている間は担当・設定の切り替えを見送り、離してから反映する', () async {
      final bridge = NativeInkBridge.instance;
      final a = _Client(), b = _Client();
      await bridge.configure(a, _config());
      calls.clear();
      await bridge.handleCallForTest('began', {'id': 'x', 't': 1.0});
      expect(bridge.strokeActive, isTrue);
      // 縦スクロールで今のページが変わり、Aが止まりBが始める。
      await bridge.configure(a, null);
      await bridge.configure(b, _config());
      expect(calls, isEmpty, reason: '描きかけの間はネイティブへ何も送らない');
      expect(bridge.readyFor(a), isTrue);
      await bridge.handleCallForTest('strokeEnded', {
        'id': 'x',
        'began': 1.0,
        'points': Float64List.fromList([1, 1, 2, 2]),
        'pressures': Float64List.fromList([.5, .5]),
        'width': 2.0,
        'spacing': 0.5,
      });
      expect(a.ended, hasLength(1), reason: '線は書き始めたキャンバスへ届く');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.readyFor(b), isTrue);
      expect(bridge.readyFor(a), isFalse);
    });
  });

  testWidgets('ネイティブが受け付けなければ、Flutterの描画で線を保存する', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    controller.setTool(EditorTool.pen);
    await _pumpCanvas(tester, repository, controller);
    // 設定がネイティブへ届いて、ネイティブ描画が有効になる。
    await tester.pump();
    await tester.pump();
    expect(NativeInkBridge.instance.readyFor(
        tester.state(find.byType(EditorCanvas)) as NativeInkClient), isTrue);

    final center = tester.getCenter(find.byType(EditorCanvas));
    Future<void> send(PointerEvent e) => tester.sendEventToBinding(e);
    await send(PointerDownEvent(
      pointer: 7,
      device: 7,
      position: center,
      kind: ui.PointerDeviceKind.stylus,
      buttons: kPrimaryButton,
      pressure: 0.45,
      pressureMin: 0,
      pressureMax: 1,
      timeStamp: const Duration(seconds: 9),
    ));
    for (var i = 1; i <= 8; i++) {
      await send(PointerMoveEvent(
        pointer: 7,
        device: 7,
        position: center + Offset(i * 6.0, i * 3.0),
        delta: const Offset(6, 3),
        kind: ui.PointerDeviceKind.stylus,
        buttons: kPrimaryButton,
        pressure: 0.5,
        pressureMin: 0,
        pressureMax: 1,
        timeStamp: Duration(seconds: 9, milliseconds: i * 4),
      ));
    }
    await send(PointerUpEvent(
      pointer: 7,
      device: 7,
      position: center + const Offset(48, 24),
      kind: ui.PointerDeviceKind.stylus,
      timeStamp: const Duration(seconds: 9, milliseconds: 40),
    ));
    expect(controller.currentPage.strokes, isEmpty, reason: '返事を待っている間は溜めておく');
    // ネイティブからの返事がないまま時間が過ぎる。
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump();
    expect(controller.currentPage.strokes, hasLength(1),
        reason: 'ネイティブが描いていなくても線は失われない');
    expect(controller.currentPage.strokes.single.points.length, greaterThan(3));
    await controller.flush();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('ネイティブが受け付けたら、Flutterでは描かず確定通知で保存する', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    controller.setTool(EditorTool.pen);
    await _pumpCanvas(tester, repository, controller);
    await tester.pump();
    await tester.pump();
    final state = tester.state(find.byType(EditorCanvas)) as NativeInkClient;
    final startColor = controller.currentColor;
    final center = tester.getCenter(find.byType(EditorCanvas));
    await tester.sendEventToBinding(PointerDownEvent(
      pointer: 8,
      device: 8,
      position: center,
      kind: ui.PointerDeviceKind.stylus,
      buttons: kPrimaryButton,
      timeStamp: const Duration(seconds: 12),
    ));
    await NativeInkBridge.instance
        .handleCallForTest('began', {'id': 'n1', 't': 12.0});
    await tester.pump();
    // 書いている途中にツールを替えても、書き始めのペンで保存する。
    controller.setTool(EditorTool.lasso);
    await tester.sendEventToBinding(PointerUpEvent(
      pointer: 8,
      device: 8,
      position: center,
      kind: ui.PointerDeviceKind.stylus,
      timeStamp: const Duration(seconds: 12, milliseconds: 80),
    ));
    expect(controller.currentPage.strokes, isEmpty);
    state.onNativeStrokeEnded(NativeInkStroke(
      id: 'n1',
      began: const Duration(seconds: 12),
      points: const [Offset(10, 10), Offset(60, 40)],
      pressures: const [0.5, 0.5],
      width: 2,
      spacing: 0.5,
    ));
    await tester.pump();
    expect(controller.currentPage.strokes, hasLength(1));
    expect(controller.currentPage.strokes.single.color, startColor,
        reason: '色は書き始めの時点のもの');
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(calls.where((c) => c.method == 'commit'), hasLength(1));
    expect(controller.currentPage.strokes.single.isMarker, isFalse);
    await controller.flush();
    debugDefaultTargetPlatformOverride = null;
  });
}
