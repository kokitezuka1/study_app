import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'apple_design.dart';
import 'liquid_glass.dart';

/// 時間のかかる処理(読み込み・変換・作成など)を、画面をふさがずに知らせる。
///
/// 画面のいちばん上に細い進み具合の線と、小さなガラスの札(何をしているか)を出す。
/// 札はタッチを受けないので、その間もほかの操作はいつもどおりできる。
class ActivityCenter extends ChangeNotifier {
  ActivityCenter._();

  static final instance = ActivityCenter._();

  final List<ActivityTask> _tasks = [];

  List<ActivityTask> get tasks => List.unmodifiable(_tasks);

  void _changed() => notifyListeners();

  /// [label]を出しながら[action]を実行する。終われば(失敗しても)消える。
  /// [action]は渡された[ActivityTask]で、進み具合や表示を変えられる。
  Future<T> run<T>(
    String label,
    Future<T> Function(ActivityTask task) action,
  ) async {
    final task = ActivityTask._(this, label);
    _tasks.add(task);
    notifyListeners();
    try {
      return await action(task);
    } finally {
      _tasks.remove(task);
      notifyListeners();
    }
  }
}

/// 進行中の1つの処理。
class ActivityTask {
  ActivityTask._(this._center, this._label);

  final ActivityCenter _center;
  String _label;
  double? _progress;

  String get label => _label;

  /// 0〜1。nullなら、どれくらいか分からない(流れる線)。
  double? get progress => _progress;

  void update({String? label, double? progress}) {
    if (label != null) _label = label;
    _progress = progress?.clamp(0.0, 1.0);
    _center._changed();
  }
}

/// アプリ全体の上に重ねる表示(main.dart の MaterialApp.builder から)。
class ActivityBarOverlay extends StatelessWidget {
  const ActivityBarOverlay({super.key});

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: ActivityCenter.instance,
        builder: (context, _) {
          final tasks = ActivityCenter.instance.tasks;
          final task = tasks.isEmpty ? null : tasks.last;
          return AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            child: task == null
                ? const SizedBox.shrink(key: ValueKey('idle'))
                : Column(
                    key: const ValueKey('busy'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        height: 3,
                        child: LinearProgressIndicator(
                          value: task.progress,
                          minHeight: 3,
                          backgroundColor: Colors.transparent,
                          color: AppleDesign.tint(context),
                        ),
                      ),
                      // 札は、上のツールバー・見出しにかからない少し下に出す。
                      SizedBox(height: top + 58),
                      Center(
                        child: LiquidGlass(
                          key: const ValueKey('activity-pill'),
                          borderRadius: 18,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 8),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const SizedBox.square(
                                dimension: 14,
                                child: CupertinoActivityIndicator(radius: 7),
                              ),
                              const SizedBox(width: 8),
                              ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 320),
                                child: Text(
                                  tasks.length > 1
                                      ? '${task.label}(ほか${tasks.length - 1}件)'
                                      : task.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelMedium,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
          );
        },
      ),
    );
  }
}
