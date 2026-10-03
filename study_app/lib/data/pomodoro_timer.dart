import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';

enum PomodoroPhase {
  focus('集中'),
  rest('休憩');

  const PomodoroPhase(this.label);
  final String label;
}

/// ポモドーロタイマー(集中と休憩をくり返す)。画面を移ってもアプリ全体で1つ。
class PomodoroTimer extends ChangeNotifier {
  PomodoroTimer._() {
    final saved = _box?.get(_key);
    if (saved is Map) {
      focusMinutes = (saved['focus'] as int?) ?? focusMinutes;
      restMinutes = (saved['rest'] as int?) ?? restMinutes;
    }
    _remaining = Duration(minutes: focusMinutes);
  }

  static final instance = PomodoroTimer._();

  static const _key = 'pomodoro';
  static Box<dynamic>? get _box =>
      Hive.isBoxOpen('settings') ? Hive.box<dynamic>('settings') : null;

  int focusMinutes = 25;
  int restMinutes = 5;
  PomodoroPhase phase = PomodoroPhase.focus;

  /// 今日終えた集中の回数。
  int completedFocus = 0;

  Duration _remaining = const Duration(minutes: 25);
  Duration get remaining => _remaining;

  DateTime? _endsAt;
  Timer? _ticker;

  bool get running => _endsAt != null;
  bool get started => running || _remaining != Duration(minutes: _phaseMinutes);

  int get _phaseMinutes =>
      phase == PomodoroPhase.focus ? focusMinutes : restMinutes;

  /// 今のフェーズの進み具合(0〜1)。
  double get progress {
    final total = _phaseMinutes * 60;
    if (total <= 0) return 0;
    return (1 - _remaining.inSeconds / total).clamp(0.0, 1.0);
  }

  String get label {
    final m = _remaining.inMinutes;
    final s = _remaining.inSeconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  void setMinutes({int? focus, int? rest}) {
    if (focus != null) focusMinutes = focus;
    if (rest != null) restMinutes = rest;
    unawaited(_box?.put(_key, {'focus': focusMinutes, 'rest': restMinutes}));
    if (!running) _remaining = Duration(minutes: _phaseMinutes);
    notifyListeners();
  }

  void start() {
    if (running) return;
    _endsAt = DateTime.now().add(_remaining);
    _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) => _tick());
    notifyListeners();
  }

  void pause() {
    if (!running) return;
    _tick();
    _endsAt = null;
    _ticker?.cancel();
    notifyListeners();
  }

  void reset() {
    _endsAt = null;
    _ticker?.cancel();
    _remaining = Duration(minutes: _phaseMinutes);
    notifyListeners();
  }

  /// 今のフェーズを終えて、次へ進む。
  void skip() => _finishPhase(notify: false);

  void _tick() {
    final end = _endsAt;
    if (end == null) return;
    final left = end.difference(DateTime.now());
    if (left <= Duration.zero) {
      _finishPhase(notify: true);
      return;
    }
    _remaining = Duration(seconds: (left.inMilliseconds / 1000).ceil());
    notifyListeners();
  }

  void _finishPhase({required bool notify}) {
    final wasRunning = running;
    _ticker?.cancel();
    _endsAt = null;
    if (phase == PomodoroPhase.focus) completedFocus++;
    phase =
        phase == PomodoroPhase.focus ? PomodoroPhase.rest : PomodoroPhase.focus;
    _remaining = Duration(minutes: _phaseMinutes);
    if (notify) {
      unawaited(HapticFeedback.heavyImpact());
      unawaited(SystemSound.play(SystemSoundType.alert));
    }
    // 時間切れで切り替わったときは、そのまま次のフェーズを始める。
    if (wasRunning && notify) start();
    notifyListeners();
  }
}
