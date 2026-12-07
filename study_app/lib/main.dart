import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import 'widgets/activity_bar.dart';
import 'widgets/secretary_dock.dart';
import 'widgets/liquid_glass_backdrop.dart';
import 'data/agenda_service.dart';
import 'data/sapuri_service.dart';
import 'data/brief_service.dart';
import 'data/assignment_service.dart';
import 'data/class_questions.dart';
import 'data/secretary_actions.dart';
import 'data/secretary_service.dart';
import 'data/study_goals.dart';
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
import 'data/review_done_service.dart';
import 'data/sync_identity.dart';
import 'data/theme_service.dart';
import 'firebase_options.dart';
import 'screens/library_screen.dart';
import 'state/library_provider.dart';
import 'data/perf_log.dart';
import 'data/power_saver.dart';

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
  // 互いに関係しない起動処理は並べて待つ(1つずつ待つと、その合計だけ最初の画面が遅れる)。
  await Future.wait<void>([
    Future<void>(() async {
      await Firebase.initializeApp(
          options: DefaultFirebaseOptions.currentPlatform);
      FirebaseFirestore.instance.settings =
          const Settings(persistenceEnabled: true);
    }),
    // iPadの複数ウィンドウ: 保存データを持つのは最初のウィンドウだけ。
    AppWindows.init(),
    // Hive はどの Box を開くより前に一度だけ初期化する。
    Hive.initFlutter('study_app'),
  ]);
  AppBoxes.start();
  // 複数ウィンドウ: ほかのウィンドウで変わった値(カード・予定のチェックなど)を
  // 読み直し、どのウィンドウとウィジェットでも同じ内容を出す。
  AgendaService.instance.watchWindows();
  SapuriService.instance.watchWindows();
  BriefService.instance.watchWindows();
  StudyGoals.instance.watchWindows();
  FolderStore.instance.watchWindows();
  AssignmentService.instance.watchWindows();
  ClassQuestions.instance.watchWindows();
  SecretaryService.instance.watchWindows();
  final sync = SyncIdentity();
  final repo = StudyRepository();
  final pencilInput = PencilInputService();
  final reviewDone = ReviewDoneService();
  final notifications = NotificationService();
  final themeService = ThemeService();
  final iosIntegration = IosIntegrationService();
  await Future.wait<void>([
    Future<void>(() async {
      await sync.init();
      await repo.init();
      repo.setSyncId(sync.id);
    }),
    // 予定の通知の予約は、設定のbox(pencilInput が開く)を読むので、そのあとに行う。
    Future<void>(() async {
      await pencilInput.init();
      await notifications.init();
    }),
    reviewDone.init(),
    themeService.init(),
    iosIntegration.initialize(),
  ]);
  // 秘書の「設定を変える」命令が、動いている画面の設定にも届くように。
  SecretaryActions.themeService = themeService;
  SecretaryActions.pencilInput = pencilInput;
  // 前回の起動で作っていたPodcastの続きを待つ(ホストのウィンドウだけ)。
  if (AppWindows.isHost) PodcastService.instance.resume();
  FolderStore.instance.load();
  // 低電力モード(電源なし)のときは、裏の重い処理と通信を控える。
  PowerSaver.instance.start();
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
  // 計測用(--dart-define=PERF_LOG=true のときだけ): 遅れたコマの処理時間を出す。
  if (PerfLog.enabled) {
    await PerfLog.start();
    // 何もしていない間に画面を描き直していないか(電池)。10秒ごとに描いたコマ数を書く。
    var frames = 0;
    SchedulerBinding.instance.addPersistentFrameCallback((_) => frames++);
    Timer.periodic(const Duration(seconds: 10), (_) {
      if (frames > 0) {
        // 何が描き直しを起こしているか: 動いている時計(Ticker)の数、ガラスの描き直し回数、
        // 画面にある「くるくる」の読み込み表示とその親。
        final spinners = <String>[];
        void visit(Element e) {
          final w = e.widget;
          if (w is ProgressIndicator || w is CupertinoActivityIndicator) {
            final chain = <String>[];
            e.visitAncestorElements((a) {
              final t = a.widget.runtimeType.toString();
              if (!t.startsWith('_') && chain.length < 6) chain.add(t);
              return chain.length < 6;
            });
            spinners.add('${w.runtimeType}<${chain.join('<')}');
          }
          e.visitChildren(visit);
        }

        WidgetsBinding.instance.rootElement?.visitChildren(visit);
        PerfLog.add('PERF frames/10s=$frames tickers='
            '${SchedulerBinding.instance.transientCallbackCount} '
            'glassPaints=${RenderLiquidGlassBackdrop.debugPaints} '
            'spinners=${spinners.length} ${spinners.take(3).join(' | ')}');
        RenderLiquidGlassBackdrop.debugPaints = 0;
      }
      frames = 0;
    });
    SchedulerBinding.instance.addTimingsCallback((timings) {
      for (final t in timings) {
        if (t.totalSpan.inMilliseconds < 20) continue;
        PerfLog.add('PERF build=${t.buildDuration.inMilliseconds}ms '
            'raster=${t.rasterDuration.inMilliseconds}ms '
            'total=${t.totalSpan.inMilliseconds}ms');
      }
    });
  }
  runApp(StudyApp(
      repository: repo,
      sync: sync,
      pencilInput: pencilInput,
      reviewDone: reviewDone,
      notifications: notifications,
      themeService: themeService,
      iosIntegration: iosIntegration,
      sharedContentImport: sharedContentImport));
}

final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();

class StudyApp extends StatelessWidget {
  const StudyApp(
      {super.key,
      required this.repository,
      required this.sync,
      required this.pencilInput,
      required this.reviewDone,
      required this.notifications,
      required this.themeService,
      required this.iosIntegration,
      required this.sharedContentImport});

  final StudyRepository repository;
  final SyncIdentity sync;
  final PencilInputService pencilInput;
  final ReviewDoneService reviewDone;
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
        ChangeNotifierProvider<ReviewDoneService>.value(value: reviewDone),
        ChangeNotifierProvider<NotificationService>.value(value: notifications),
        ChangeNotifierProvider<ThemeService>.value(value: themeService),
        Provider<IosIntegrationService>.value(value: iosIntegration),
        Provider<SharedContentImportService>.value(value: sharedContentImport),
      ],
      child: Consumer<ThemeService>(
        builder: (context, theme, _) => MaterialApp(
          navigatorKey: _navigatorKey,
          navigatorObservers: [SecretaryDockRouteObserver()],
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
                // 右下の秘書は、どの画面でも同じ1つのボタン。
                SecretaryDockOverlay(
                  navigatorKey: _navigatorKey,
                  apiOf: () => repository.homeSync.api,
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
