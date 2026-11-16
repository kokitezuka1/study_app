import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// 横めくり: 指に合わせてページを動かし、離したら速さを見てページに合わせる。
///
/// 続けてはじく(フリック)と、動いている途中の位置と向きから次のページを決めるので、
/// 5回はじけば5ページ進む。1回のはじきで進むのは1ページ(Goodnotesと同じ)。
class PageSnapDriver {
  PageSnapDriver(this.controller);

  final PageController controller;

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
      _target = null;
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
