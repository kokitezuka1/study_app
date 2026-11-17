import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/widgets/adaptive_sheet.dart';

Future<void> _open(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => showAdaptiveSheet<void>(context,
              anchor: const Rect.fromLTWH(300, 40, 44, 44),
              builder: (_) => const SizedBox(
                  height: 100, child: Center(child: Text('中身')))),
          child: const Text('open'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('iPadの幅: ボタンの横のポップオーバーで出る(シートではない)', (tester) async {
    await _open(tester, const Size(1024, 768));
    expect(find.text('中身'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    final top = tester.getTopLeft(find.text('中身')).dy;
    expect(top, lessThan(200));
  });

  testWidgets('iPhoneの幅: 下からのシートで出る', (tester) async {
    await _open(tester, const Size(390, 800));
    expect(find.byType(BottomSheet), findsOneWidget);
  });

  test('パネルを横に並べる幅は1か所で決まっている', () {
    expect(SidePanel.ai.fits(1049), isFalse);
    expect(SidePanel.ai.fits(1050), isTrue);
    expect(SidePanel.search.minWidth, 900);
  });
}
