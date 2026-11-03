// 見た目確認用: リキッドガラスの屈折を、本物の描画(Impeller)で確かめるための小さな画面。
// flutter build macos -t lib/glass_preview.dart で作る(アプリ本体とは関係しない)。
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'data/app_theme.dart';
import 'widgets/apple_design.dart';
import 'widgets/liquid_glass_backdrop.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await LiquidGlassShader.load();
  runApp(const _Preview());
}

class _Preview extends StatelessWidget {
  const _Preview();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: ThemeMode.light,
      home: Builder(
          builder: (context) => Scaffold(
                body: Row(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: SizedBox(
                        width: 240,
                        child: GlassSurface(
                          liquid: true,
                          radius: 24,
                          child: ListView(
                            padding: const EdgeInsets.all(16),
                            children: [
                              Text('プリントノート',
                                  style:
                                      Theme.of(context).textTheme.titleMedium),
                              const SizedBox(height: 12),
                              for (final t in [
                                '今日の予定',
                                'すべて',
                                '未分類',
                                '問題',
                                'カード'
                              ])
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 8),
                                  child: Text(t),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Stack(
                        children: [
                          ListView(
                            padding: const EdgeInsets.fromLTRB(16, 80, 16, 16),
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: AppSurface(
                                      padding: const EdgeInsets.all(16),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text('今日',
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .titleMedium),
                                          const SizedBox(height: 40),
                                          const Text(
                                              'Vintage No.521–560 をカードで一周'),
                                        ],
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  SizedBox(
                                    width: 240,
                                    child: AppSurface(
                                      padding: const EdgeInsets.all(16),
                                      child: Text('12 日連続',
                                          style: Theme.of(context)
                                              .textTheme
                                              .headlineLarge),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 16),
                              for (var i = 0; i < 12; i++)
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 6),
                                  child: Text(
                                    'When I fell, I felt something wrong with my foot. 転んだときに足がおかしくなるのを感じた。',
                                    style:
                                        Theme.of(context).textTheme.titleLarge,
                                  ),
                                ),
                            ],
                          ),
                          Positioned(
                            top: 14,
                            right: 16,
                            child: GlassCapsule(children: [
                              GlassIconButton(
                                  icon: CupertinoIcons.arrow_up_arrow_down,
                                  tooltip: '並び替え',
                                  onPressed: () {}),
                              GlassIconButton(
                                  icon: CupertinoIcons.checkmark_circle,
                                  tooltip: '選択',
                                  onPressed: () {}),
                              GlassIconButton(
                                  icon: CupertinoIcons.ellipsis,
                                  tooltip: 'その他',
                                  onPressed: () {}),
                            ]),
                          ),
                          Positioned(
                            left: 120,
                            right: 120,
                            bottom: 260,
                            child: GlassSurface(
                              liquid: true,
                              radius: 18,
                              child: const SizedBox(
                                height: 56,
                                child:
                                    Center(child: Text('もう一度   難しい   正解   簡単')),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              )),
    );
  }
}
