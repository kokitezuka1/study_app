import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/note_lock.dart';
import 'package:study_app/data/page_text_layout.dart';
import 'package:study_app/data/pomodoro_timer.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/note_popovers.dart';
import 'package:study_app/widgets/note_settings_popover.dart';

class _Repository extends StudyRepository {
  @override
  Future<String> saveImage(Uint8List bytes, {bool sync = true}) async => 'k';

  @override
  Future<void> save(StudyDocument doc) async {}
}

StudyDocument _doc() => StudyDocument(
      id: 'doc',
      title: 'ノート',
      subject: '',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      pages: [
        StudyPage(id: 'p', imageKey: 'k', imageWidth: 100, imageHeight: 100),
      ],
    );

NoteSettingsActions _actions(List<String> log) => NoteSettingsActions(
      export: () => log.add('export'),
      changeTemplate: () => log.add('template'),
      addPage: () => log.add('addPage'),
      copyPage: () => log.add('copy'),
      rotatePage: () => log.add('rotate'),
      freeboard: () => log.add('freeboard'),
      deletePage: () => log.add('delete'),
      pageTurn: () => log.add('pageTurn'),
      basicInfo: () => log.add('info'),
      aiAssistantVisible: false,
      setAiAssistantVisible: (_) {},
      saveVersion: () => log.add('saveVersion'),
    );

void main() {
  setUpAll(() async {
    Hive.init(Directory.systemTemp.createTempSync('hive').path);
    await Hive.openBox<dynamic>('settings');
  });

  testWidgets('設定パネル: 4つのタブを切り替え、項目から操作を呼べる', (tester) async {
    final ctrl = DocumentController(_Repository(), _doc());
    addTearDown(ctrl.dispose);
    final log = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => NoteSettingsPopover.show(
              context,
              anchor: const Rect.fromLTWH(100, 40, 44, 44),
              ctrl: ctrl,
              actions: _actions(log),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('エクスポート'), findsOneWidget);
    expect(find.text('ページめくりの方法'), findsOneWidget);

    await tester.tap(find.text('キャンバス'));
    await tester.pumpAndSettle();
    expect(find.text('ページを回転'), findsOneWidget);

    await tester.tap(find.text('書き込み'));
    await tester.pumpAndSettle();
    expect(find.text('こすって消去'), findsOneWidget);
    await tester.tap(find.text('通常'));
    await tester.pump();
    expect(ctrl.multiplyHighlights, isFalse);

    await tester.tap(find.text('その他'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('キャンバス自由移動'));
    await tester.pump();
    expect(ctrl.freeCanvas, isTrue);

    await tester.tap(find.text('現在のノートを履歴バージョンに保存'));
    await tester.pumpAndSettle();
    expect(log, ['saveVersion']);
    ctrl.setWritingFlag('freeCanvas', false);
    ctrl.setWritingFlag('highlightNormal', false);
  });

  testWidgets('ページを追加: テンプレートの見本を選ぶとそのテンプレートを返す', (tester) async {
    AddPageChoice? choice;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => choice = await AddPagePopover.show(
              context,
              anchor: const Rect.fromLTWH(100, 40, 44, 44),
              current: null,
              scannerAvailable: false,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('横罫'));
    await tester.pumpAndSettle();
    expect(choice, isA<AddTemplatePage>());
    expect((choice! as AddTemplatePage).template.style.name, 'horizontalLines');
  });

  test('ポモドーロ: 次へで集中と休憩が入れ替わり、回数が増える', () {
    final timer = PomodoroTimer.instance..setMinutes(focus: 25, rest: 5);
    timer.reset();
    expect(timer.phase, PomodoroPhase.focus);
    expect(timer.label, '25:00');
    timer.skip();
    expect(timer.phase, PomodoroPhase.rest);
    expect(timer.label, '05:00');
    expect(timer.completedFocus, 1);
    timer.skip();
    expect(timer.phase, PomodoroPhase.focus);
  });

  test('ノートのロック: 正しいパスコードだけで開ける', () {
    NoteLock.setPasscode('locked-doc', '2580');
    expect(NoteLock.isLocked('locked-doc'), isTrue);
    expect(NoteLock.unlock('locked-doc', '0000'), isFalse);
    expect(NoteLock.unlock('locked-doc', '2580'), isTrue);
    NoteLock.removeLock('locked-doc');
    expect(NoteLock.isLocked('locked-doc'), isFalse);
  });

  test('ノート内検索: 一致した文字を全部見つける', () {
    final layout = PageTextLayout([
      OcrLine(
        text: '光合成と光の強さ',
        bounds: const Rect.fromLTWH(0, 0, 80, 10),
        chars: [
          for (var i = 0; i < 8; i++) Rect.fromLTWH(i * 10.0, 0, 10, 10),
        ],
      ),
    ]);
    final rects = layout.findAll('光');
    expect(rects,
        const [Rect.fromLTWH(0, 0, 10, 10), Rect.fromLTWH(40, 0, 10, 10)]);
    expect(layout.findAll('光合成'), const [Rect.fromLTWH(0, 0, 30, 10)]);
  });
}
