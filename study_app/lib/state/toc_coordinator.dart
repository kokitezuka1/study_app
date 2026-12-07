import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/claude_service.dart';
import '../data/power_saver.dart';
import '../data/repository.dart';
import '../data/toc_collector.dart';
import '../data/toc_service.dart';
import 'document_controller.dart';

/// 開いているノートの目次づくりの司令塔。
/// - ノートを開いている間、ページの文字を少しずつ集める([TocCollector])。
/// - 目次を初めて開いたとき自動で作る/「作り直す」/ページが増えたら増えた分だけ足す([TocService])。
class TocCoordinator extends ChangeNotifier {
  TocCoordinator(
    this.ctrl,
    this.repo, {
    TocAsk? ask,
    TocCollector? collector,
  })  : _ask = ask ?? ((prompt) => ClaudeService().generateToc(prompt)) {
    this.collector = collector ??
        TocCollector(
          repo: repo,
          docId: ctrl.doc.id,
          pages: () => ctrl.doc.pages,
          isBusy: () => ctrl.isActivelyEditing,
          handwritingEditedAt: ctrl.handwritingEditedAt,
        );
    this.collector.addListener(_onCollector);
    // 低電力モードで止めていた文字集めは、電源につながった・低電力モードが切れたときに続ける。
    _powerSub = PowerSaver.instance.changes.listen((saving) {
      if (!saving && !_disposed && _pagesWhenStarted >= 0 && !this.collector.running) {
        if (this.collector.pending > 0) startCollecting();
      }
    });
  }

  StreamSubscription<bool>? _powerSub;

  final DocumentController ctrl;
  final StudyRepository repo;
  final TocAsk _ask;
  late final TocCollector collector;

  bool _disposed = false;
  bool building = false;

  /// 直近の作成で、AIが使えず規則の目次にした理由(あれば)。
  String? lastError;

  /// 直近の作成で、AIを使ったか。
  bool lastUsedAi = false;

  int _pagesWhenStarted = -1;
  bool _wasRunning = false;
  DateTime? _lastCheck;
  Timer? _idleTimer;

  /// 画面の変化のたびに集める対象を調べ直さない間隔(手書きの指紋の計算が重いので)。
  static const checkEvery = Duration(seconds: 3);

  /// 文字集めを始める(ノートを開いたとき・ページが増えたとき)。
  void startCollecting({bool force = false}) {
    if (_disposed) return;
    _pagesWhenStarted = ctrl.doc.pages.length;
    unawaited(collector.run(force: force));
  }

  /// ページが増えていたら、集め直す(画面から呼ぶ)。
  void pagesMayHaveChanged() {
    // まだ始めていない(開いた直後で、画面が落ち着くのを待っている)間は、始めない。
    if (_disposed || collector.running || _pagesWhenStarted < 0) return;
    if (ctrl.doc.pages.length != _pagesWhenStarted) {
      startCollecting();
      return;
    }
    final now = DateTime.now();
    if (_lastCheck != null && now.difference(_lastCheck!) < checkEvery) return;
    _lastCheck = now;
    if (collector.pending > 0) startCollecting();
  }

  void _onCollector() {
    if (_disposed) return;
    notifyListeners();
    // 文字集めが終わったとき、何か保存していて、目次がすでにあって、目次にまだ入っていないページがあるときだけ、増えた分を足す
    // (何も集めなかったとき・変わっていないときに、AIを呼んだり「作っています」を出したりしない)。
    if (_wasRunning && !collector.running) {
      // (保存したばかりの内容は、画面のノートに届く前でも、保存先で見る。)
      final saved = repo.documentById(ctrl.doc.id) ?? ctrl.doc;
      if (collector.savedCount > 0 &&
          saved.tocMeta != null &&
          TocService.hasNewPages(saved)) {
        unawaited(build());
      }
      _scheduleIdleRetry();
    }
    _wasRunning = collector.running;
  }

  /// 手書きを書いている最中で後回しにしたページがあれば、書き終わる頃にもう一度集める。
  void _scheduleIdleRetry() {
    _idleTimer?.cancel();
    if (_disposed || collector.deferred == 0) return;
    _idleTimer = Timer(collector.handwritingIdle + const Duration(seconds: 1), () {
      if (_disposed || collector.running) return;
      if (collector.pending > 0) startCollecting();
    });
  }

  /// 目次がまだ無ければ作る(目次を初めて開いたとき)。
  Future<void> ensureBuilt() async {
    if (ctrl.doc.tocMeta == null && !building) await build();
  }

  /// 目次を作る。[regenerate] なら全ページを調べ直す(本人が直した章は残る)。
  Future<TocResult?> build({bool regenerate = false}) async {
    if (building || _disposed) return null;
    building = true;
    notifyListeners();
    try {
      // 「作り直す」は、読めなかったページもあらためて試す。
      if (regenerate) {
        await collector.resetFailures();
        if (collector.pending > 0) startCollecting(force: true);
      }
      // 画面で直したばかりの内容(章の名前など)を先に保存して、混ぜるときに見えるようにする。
      await ctrl.flush();
      final result = await TocService(repo, ask: _ask)
          .build(ctrl.doc.id, regenerate: regenerate);
      lastError = result.error;
      lastUsedAi = result.usedAi;
      return result;
    } catch (e) {
      lastError = '$e';
      return null;
    } finally {
      building = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_powerSub?.cancel());
    _idleTimer?.cancel();
    collector.removeListener(_onCollector);
    collector.stop();
    collector.dispose();
    super.dispose();
  }
}
