import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/claude_service.dart';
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
          isBusy: () => ctrl.isInteracting,
        );
    this.collector.addListener(_onCollector);
  }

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

  /// 文字集めを始める(ノートを開いたとき・ページが増えたとき)。
  void startCollecting() {
    if (_disposed) return;
    _pagesWhenStarted = ctrl.doc.pages.length;
    unawaited(collector.run());
  }

  /// ページが増えていたら、集め直す(画面から呼ぶ)。
  void pagesMayHaveChanged() {
    if (_disposed || collector.running) return;
    if (ctrl.doc.pages.length != _pagesWhenStarted || collector.pending > 0) {
      startCollecting();
    }
  }

  void _onCollector() {
    if (_disposed) return;
    notifyListeners();
    // 文字集めが終わったとき、目次がすでにあれば、増えたページだけ足す。
    if (_wasRunning && !collector.running && ctrl.doc.tocMeta != null) {
      unawaited(build());
    }
    _wasRunning = collector.running;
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
    collector.removeListener(_onCollector);
    collector.stop();
    collector.dispose();
    super.dispose();
  }
}
