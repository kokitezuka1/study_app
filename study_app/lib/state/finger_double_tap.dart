import 'dart:ui';

/// 指のダブルタップ判定(Goodnotes: 2本指ダブルタップ=元に戻す、3本指=やり直す)。
/// 1回目のタップは記録するだけで、同じ本数の2回目が間隔・位置の条件内で来たら true。
class FingerDoubleTap {
  FingerDoubleTap({
    this.maxGap = const Duration(milliseconds: 300),
    this.maxDistance = 40,
  });

  final Duration maxGap;
  final double maxDistance;

  int _fingers = 0;
  Duration? _at;
  Offset _center = Offset.zero;

  /// タップ(指を全部離した時点)を渡す。2回目として成立したら true。
  bool tap(int fingers, Duration at, Offset center) {
    final lastAt = _at;
    if (lastAt != null &&
        _fingers == fingers &&
        at - lastAt <= maxGap &&
        (center - _center).distance <= maxDistance) {
      _at = null;
      _fingers = 0;
      return true;
    }
    _at = at;
    _fingers = fingers;
    _center = center;
    return false;
  }

  void reset() {
    _at = null;
    _fingers = 0;
  }
}
