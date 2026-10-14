import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import 'widgets/activity_bar.dart';
import 'widgets/liquid_glass_backdrop.dart';
import 'data/agenda_service.dart';
import 'data/app_boxes.dart';
import 'data/app_windows.dart';
import 'data/folder_store.dart';
import 'data/app_theme.dart';
import 'data/import_service.dart';
import 'data/ios_integration_service.dart';
import 'data/notification_service.dart';
import 'data/pencil_input_service.dart';
import 'data/podcast_service.dart';
import 'data/repository.dart';
import 'data/shared_content_import_service.dart';
import 'data/streak_service.dart';
import 'data/sync_identity.dart';
import 'data/theme_service.dart';
import 'firebase_options.dart';
import 'screens/library_screen.dart';
import 'state/library_provider.dart';

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  if (kIsWeb && kDebugMode) {
    // Webのデバッグ版(DDC)は数千個あるアイコン定義を初回参照時に初期化する。
    // 画面の深い位置で初めて参照するとスタックが溢れるため、ここで先に読み込む。
    debugPrint('icons ready: ${LucideIcons.pencil300.codePoint}');
  }
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    // Flutterのリサンプリングは線を均す代わりに入力を数ms遅らせる。
    // アプリ側でPencil向け平滑化を行うため、生イベントをそのまま使って
    // ペン先への追従を優先する。
    binding.resamplingEnabled = false;
  }
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  FirebaseFirestore.instance.settings =
      const Settings(persistenceEnabled: true);
  // iPadの複数ウィンドウ: 保存データを持つのは最初のウィンドウだけ。
  await AppWindows.init();
  AppBoxes.start();
  // Hive はどの Box を開くより前に一度だけ初期化する。
  await Hive.initFlutter('study_app');
  final sync = SyncIdentity();
  await sync.init();
  final repo = StudyRepository();
  await repo.init();
  repo.setSyncId(sync.id);
  final pencilInput = PencilInputService();
  await pencilInput.init();
  final streak = StreakService();
  await streak.init();
  final notifications = NotificationService();
  await notifications.init();
  final themeService = ThemeService();
  await themeService.init();
  final iosIntegration = IosIntegrationService();
  await iosIntegration.initialize();
  // 前回の起動で作っていたPodcastの続きを待つ(ホストのウィンドウだけ)。
  if (AppWindows.isHost) PodcastService.instance.resume();
  FolderStore.instance.load();
  // リキッドガラスの屈折シェーダーを先に読んでおく。
  unawaited(LiquidGlassShader.load());
  // 学習マネージャーの予定が変わったら、時間帯の通知を予約し直す。
  if (AppWindows.isHost) {
    AgendaService.instance.addListener(
        () => unawaited(notifications.syncAgenda(AgendaService.instance)));
  }
  final sharedContentImport = SharedContentImportService(
    repository: repo,
    importService: ImportService(),
  );
  runApp(StudyApp(
      repository: repo,
      sync: sync,
      pencilInput: pencilInput,
      streak: streak,
      notifications: notifications,
      themeService: themeService,
      iosIntegration: iosIntegration,
      sharedContentImport: sharedContentImport));
}

class StudyApp extends StatelessWidget {
  const StudyApp(
      {super.key,
      required this.repository,
      required this.sync,
      required this.pencilInput,
      required this.streak,
      required this.notifications,
      required this.themeService,
      required this.iosIntegration,
      required this.sharedContentImport});

  final StudyRepository repository;
  final SyncIdentity sync;
  final PencilInputService pencilInput;
  final StreakService streak;
  final NotificationService notifications;
  final ThemeService themeService;
  final IosIntegrationService iosIntegration;
  final SharedContentImportService sharedContentImport;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<StudyRepository>.value(value: repository),
        Provider<SyncIdentity>.value(value: sync),
        Provider<PencilInputService>.value(value: pencilInput),
        ChangeNotifierProvider(create: (_) => LibraryProvider(repository)),
        ChangeNotifierProvider<StreakService>.value(value: streak),
        ChangeNotifierProvider<NotificationService>.value(value: notifications),
        ChangeNotifierProvider<ThemeService>.value(value: themeService),
        Provider<IosIntegrationService>.value(value: iosIntegration),
        Provider<SharedContentImportService>.value(value: sharedContentImport),
      ],
      child: Consumer<ThemeService>(
        builder: (context, theme, _) => MaterialApp(
          title: 'プリントノート',
          debugShowCheckedModeBanner: false,
          scrollBehavior: _MouseDragScrollBehavior(),
          themeMode: theme.themeMode,
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          builder: (context, child) => CupertinoTheme(
            data: CupertinoThemeData(
              brightness: Theme.of(context).brightness,
              primaryColor: Theme.of(context).colorScheme.primary,
              scaffoldBackgroundColor:
                  Theme.of(context).scaffoldBackgroundColor,
            ),
            // 読み込み中の表示は画面の上に重ねるだけで、操作はふさがない。
            child: Stack(
              fit: StackFit.expand,
              children: [
                child ?? const SizedBox.shrink(),
                const Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: ActivityBarOverlay(),
                ),
              ],
            ),
          ),
          home: const LibraryScreen(),
        ),
      ),
    );
  }
}

/// Mac版はトラックパッド/マウスしか使えないため、PageViewなどの
/// スワイプ操作をマウスドラッグでも行えるようにする
/// (Flutterの既定はタッチ/スタイラスのみでマウスドラッグは対象外)。
class _MouseDragScrollBehavior extends MaterialScrollBehavior {
  @override
  Set<PointerDeviceKind> get dragDevices => {
        ...super.dragDevices,
        PointerDeviceKind.mouse,
      };
}
