import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/app_theme.dart';
import 'package:study_app/data/pencil_input_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/apple_tool_palette.dart';

class _PaletteRepository extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}
}

StudyDocument _phoneTestDocument() {
  final now = DateTime(2026, 7, 19);
  return StudyDocument(
    id: 'phone-palette-document',
    title: 'iPhoneテスト',
    subject: '',
    createdAt: now,
    updatedAt: now,
    pages: [
      for (var i = 0; i < 2; i++)
        StudyPage(
          id: 'page-$i',
          imageKey: 'image-$i',
          imageWidth: 1170,
          imageHeight: 2532,
        ),
    ],
  );
}

void _useIPhoneSize(WidgetTester tester) {
  addTearDown(tester.view.reset);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
}

Future<void> _pumpPalette(
  WidgetTester tester,
  DocumentController controller, {
  VoidCallback? onShowAi,
  VoidCallback? onAddPage,
  VoidCallback? onSuggestStickers,
  TextScaler? textScaler,
  ThemeData? theme,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: theme ?? AppTheme.light(),
      builder: textScaler == null
          ? null
          : (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: textScaler),
                child: child!,
              ),
      home: Scaffold(
        body: AnimatedBuilder(
          animation: controller,
          builder: (context, _) => Align(
            alignment: Alignment.bottomCenter,
            child: AppleToolPalette(
              ctrl: controller,
              onPrevPage: () {},
              onNextPage: () {},
              onShowAi: onShowAi,
              onAddPage: onAddPage,
              onSuggestStickers: onSuggestStickers,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('ダーク背景でもペンと万年筆の本体とインク色を判別できる', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 768);
    final controller = DocumentController(
      _PaletteRepository(),
      _phoneTestDocument(),
    )..setTool(EditorTool.view);
    addTearDown(controller.dispose);
    final theme = AppTheme.dark();

    await _pumpPalette(tester, controller, theme: theme);

    for (final tool in const [EditorTool.pen, EditorTool.fountainPen]) {
      final toolIcon = find.byKey(ValueKey('ink-tool-${tool.name}'));
      expect(toolIcon, findsOneWidget);
      final icon = tester.widget<Icon>(
        find.descendant(of: toolIcon, matching: find.byType(Icon)),
      );
      expect(icon.color, theme.colorScheme.onSurfaceVariant);
      expect(icon.color, isNot(Color(controller.penColor)));

      final swatch = tester.widget<Container>(
        find.descendant(
          of: toolIcon,
          matching: find.byKey(const ValueKey('ink-color-swatch')),
        ),
      );
      final decoration = swatch.decoration! as BoxDecoration;
      expect(decoration.color, Color(controller.penColor));
      expect(decoration.border, isNotNull, reason: '背景と同色でも色見本の輪郭が消えない');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('iPadで暗記付箋を選ぶとAI配置提案をパレットから起動できる', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 768);
    final controller = DocumentController(
      _PaletteRepository(),
      _phoneTestDocument(),
    )..setTool(EditorTool.sticker);
    addTearDown(controller.dispose);
    var called = false;

    await _pumpPalette(
      tester,
      controller,
      onSuggestStickers: () => called = true,
    );
    final action = find.text('AIで付箋位置を提案');
    expect(action, findsOneWidget);
    await tester.tap(action);
    await tester.pump();

    expect(called, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('390x844で1段パレットと主要操作がオーバーフローしない', (tester) async {
    _useIPhoneSize(tester);
    final controller = DocumentController(
      _PaletteRepository(),
      _phoneTestDocument(),
    );
    addTearDown(controller.dispose);

    await _pumpPalette(tester, controller);

    expect(tester.getSize(find.byType(AppleToolPalette)).height, lessThan(110));
    for (final tooltip in [
      '表示・ズーム',
      'ペンの色と太さ',
      'マーカー',
      '消しゴム',
      'その他のツールと操作',
      '前のページ',
      '次のページ',
    ]) {
      final target = find.byTooltip(tooltip);
      expect(target, findsOneWidget, reason: '$tooltip が表示されている');
      final rect = tester.getRect(target);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(390));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('選択中のペンを再タップすると色と太さの設定が開く', (tester) async {
    _useIPhoneSize(tester);
    final controller = DocumentController(
      _PaletteRepository(),
      _phoneTestDocument(),
    );
    addTearDown(controller.dispose);

    await _pumpPalette(tester, controller);
    await tester.tap(find.byTooltip('ペンの色と太さ'));
    await tester.pumpAndSettle();

    expect(find.text('ツール設定'), findsOneWidget);
    expect(find.text('色'), findsOneWidget);
    expect(find.text('太さ'), findsOneWidget);
    // 太さに加え、ボールペンのペン設定(安定化・不透明度)が並ぶ。
    expect(find.text('ペン設定'), findsOneWidget);
    expect(find.text('安定化(手ぶれ補正)'), findsOneWidget);
    expect(find.byType(Slider), findsNWidgets(3));
    expect(find.byTooltip('色を選択'), findsNWidgets(penColors.length));

    await tester.tap(find.byTooltip('色を選択').at(1));
    await tester.pump();
    expect(controller.penColor, penColors[1]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('iPadで選択中の投げ縄をもう一度押すと、形と選ぶものの設定が開く', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 768);
    final controller = DocumentController(
      _PaletteRepository(),
      _phoneTestDocument(),
    )..setTool(EditorTool.view);
    addTearDown(controller.dispose);

    await _pumpPalette(tester, controller);
    await tester.tap(find.byTooltip('投げ縄選択'));
    await tester.pumpAndSettle();
    expect(controller.tool, EditorTool.lasso);
    expect(find.text('選ぶもの'), findsNothing);

    await tester.tap(find.byTooltip('投げ縄選択'));
    await tester.pumpAndSettle();
    expect(find.text('選ぶもの'), findsOneWidget);
    await tester.tap(find.text('テキスト'));
    await tester.pump();
    expect(controller.lassoPicksTexts, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('iPhoneのその他シートで、選択中の投げ縄をもう一度押すと設定のシートが開く', (tester) async {
    _useIPhoneSize(tester);
    final controller = DocumentController(
      _PaletteRepository(),
      _phoneTestDocument(),
    )..setTool(EditorTool.lasso);
    addTearDown(controller.dispose);

    await _pumpPalette(tester, controller);
    await tester.tap(find.byTooltip('その他のツールと操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('投げ縄選択'));
    await tester.pumpAndSettle();

    expect(controller.tool, EditorTool.lasso);
    expect(find.text('選ぶもの'), findsOneWidget);
    await tester.tap(find.text('四角'));
    await tester.pump();
    expect(controller.lassoRect, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('その他シートを最終項目までスクロールして選択できる', (tester) async {
    _useIPhoneSize(tester);
    final controller = DocumentController(
      _PaletteRepository(),
      _phoneTestDocument(),
    );
    addTearDown(controller.dispose);

    await _pumpPalette(
      tester,
      controller,
      onShowAi: () {},
      onAddPage: () {},
    );
    await tester.tap(find.byTooltip('その他のツールと操作'));
    await tester.pumpAndSettle();

    expect(find.text('ツールと操作'), findsOneWidget);
    expect(find.text('AI'), findsOneWidget);
    expect(find.text('ページ追加'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('あとで質問'),
      280,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('あとで質問'), findsOneWidget);
    expect(tester.getRect(find.text('あとで質問')).bottom, lessThanOrEqualTo(844));

    await tester.tap(find.text('あとで質問'));
    await tester.pumpAndSettle();
    expect(find.text('ツールと操作'), findsNothing);
    expect(controller.tool, EditorTool.question);
    expect(tester.takeException(), isNull);
  });

  testWidgets('375x667・文字サイズ130%でパレットとその他シートがoverflowしない', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 667);
    tester.view.padding = const FakeViewPadding(top: 20);
    final controller = DocumentController(
      _PaletteRepository(),
      _phoneTestDocument(),
    );
    addTearDown(controller.dispose);

    await _pumpPalette(
      tester,
      controller,
      onShowAi: () {},
      onAddPage: () {},
      textScaler: const TextScaler.linear(1.3),
    );

    expect(find.byTooltip('ペンの色と太さ'), findsOneWidget);
    expect(find.byTooltip('その他のツールと操作'), findsOneWidget);
    expect(find.byTooltip('前のページ'), findsOneWidget);
    expect(find.byTooltip('次のページ'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('その他のツールと操作'));
    await tester.pumpAndSettle();
    expect(find.text('ツールと操作'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.scrollUntilVisible(
      find.text('あとで質問'),
      240,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('あとで質問'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('狭いiPad表示でもPencil使用中の指描画を切り替えられる', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useIPhoneSize(tester);
    final pencilInput = PencilInputService.inMemory(pencilDetected: true);
    final controller = DocumentController(
      _PaletteRepository(),
      _phoneTestDocument(),
      pencilInput: pencilInput,
    );
    addTearDown(controller.dispose);

    await _pumpPalette(tester, controller);
    await tester.tap(find.byTooltip('その他のツールと操作'));
    await tester.pumpAndSettle();

    const settingLabel = 'Apple Pencil使用中は指で描画しない';
    await tester.scrollUntilVisible(
      find.text(settingLabel),
      320,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text(settingLabel), findsOneWidget);
    expect(find.text('有効：指はスクロール・ズームにだけ使います'), findsOneWidget);
    expect(controller.palmRejectionEnabled, isTrue);
    expect(controller.palmRejectionActive, isTrue);

    await tester.tap(find.text(settingLabel));
    await tester.pumpAndSettle();
    expect(controller.palmRejectionEnabled, isFalse);
    expect(find.text('指でも線を描けます'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
    expect(tester.takeException(), isNull);
  });
}
