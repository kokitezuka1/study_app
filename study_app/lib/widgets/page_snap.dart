import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// 横めくり: 指に合わせてページを動かし、離したら速さを見てページに合わせる。
///
/// 続けてはじく(フリック)と、動いている途中の位置と向きから次のページを決めるので、
/// 5回はじけば5ページ進む。1回のはじきで進むのは1ページ(Goodnotesと同じ)。
class PageSnapDriver {
  PageSnapDriver(this.controller);

  final PageController controller;

  /// 最後のページをさらに引っ張って(はじいて)離したとき(ページを足す合図)。
  VoidCallback? onPastEnd;

  /// 最後のページをこれだけ引っ張って離したら、ページを足す(指の移動量)。
  static const double pullToAddDistance = 70;

  /// 最後のページの端を越えて引っ張っている量(指の移動量)。
  double _pull = 0;

  int? _target;

  /// 指で動かしているか(はじきの前に、なぞっていたか)。
  bool _dragging = false;

  /// はじいたと見なす速さ(pt/秒)。これより遅く離したら、近いほうのページへ。
  static const double flickSpeed = 250;

  void dragBy(double dx) {
    if (!controller.hasClients) return;
    final pos = controller.position;
    if (!_dragging) {
      _dragging = true;
    }
    if (_pull > 0 || (pos.pixels >= pos.maxScrollExtent && dx < 0)) {
      // 最後のページの先へ引っ張る: 引っ張るほど重く(ゴムのように)。
      _pull = math.max(0, _pull - dx);
      final stretch = _pull * 0.4;
      pos.jumpTo(pos.maxScrollExtent + stretch);
      return;
    }
    pos.jumpTo((pos.pixels - dx)
        .clamp(pos.minScrollExtent, pos.maxScrollExtent)
        .toDouble());
  }

  /// [velocity]は指の速さ(右向きが正)。
  void dragEnd(double velocity, int pageCount) {
    if (!controller.hasClients || !_dragging) return;
    _dragging = false;
    final pos = controller.position;
    final extent = pos.viewportDimension;
    if (extent <= 0 || pageCount <= 0) return;
    final pulled = _pull;
    _pull = 0;
    final page = pos.pixels / extent;
    int target;
    if (velocity.abs() >= flickSpeed) {
      final dir = velocity < 0 ? 1 : -1;
      final pending = _target;
      target = pending != null && (pending - page) * dir > 0.001
          ? pending + dir // まだ動いている途中のはじきに、続けてはじいた
          : (dir > 0 ? page.floor() + 1 : page.ceil() - 1);
    } else {
      target = page.round();
    }
    final past = target > pageCount - 1 ||
        (pulled >= pullToAddDistance && target >= pageCount - 1);
    target = target.clamp(0, pageCount - 1).toInt();
    snapTo(target, from: page);
    if (past && page >= pageCount - 1 - 0.001) onPastEnd?.call();
  }

  /// マウスのホイール・トラックパッドの横スワイプなど、1回ぶんのページ送り。
  void step(int direction, int pageCount) {
    if (!controller.hasClients || pageCount <= 0) return;
    final pos = controller.position;
    final extent = pos.viewportDimension;
    if (extent <= 0) return;
    final page = pos.pixels / extent;
    final pending = _target;
    var target = pending != null && (pending - page) * direction > 0.001
        ? pending + direction
        : (direction > 0 ? page.floor() + 1 : page.ceil() - 1);
    if (target > pageCount - 1 && page >= pageCount - 1 - 0.001) {
      onPastEnd?.call();
    }
    target = target.clamp(0, pageCount - 1).toInt();
    snapTo(target, from: page);
  }

  void snapTo(int target, {required double from}) {
    final pos = controller.position;
    _target = target;
    final pages = (target - from).abs();
    final duration =
        Duration(milliseconds: 200 + (math.min(pages, 2.0) * 60).round());
    pos
        .animateTo(target * pos.viewportDimension,
            duration: duration, curve: Curves.easeOutCubic)
        .whenComplete(() {
      if (_target == target) _target = null;
    });
  }
}

/// コントローラのページ位置[target]と、見えているページがずれているか。
/// 横めくり(PageView)は真ん中のページ[shown]が同じか、縦つなぎ(PageColumn)は
/// [target]のページが画面にいくらかでも見えているか([visible])で見る
/// (縦つなぎでは、指で触れたページが「いまのページ」になり、画面の真ん中でなくてよい)。
bool pageViewDesynced({
  required int target,
  int? shown,
  bool Function(int index)? visible,
}) {
  if (visible != null) return !visible(target);
  return shown != null && shown != target;
}
