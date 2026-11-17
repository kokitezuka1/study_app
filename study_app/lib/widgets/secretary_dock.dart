import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../data/app_boxes.dart';
import '../data/home_sync_api.dart';
import 'secretary_flight.dart';

/// 右下の秘書ボタンを、アプリの全画面に常駐させるための状態。
///
/// ボタン本体はアプリの根元([SecretaryDockOverlay])に1つだけ置く。
/// 画面ごとの事情(ノートでの位置・下の操作バー・秘書の画面)は、
/// ここに登録して根元のボタンに伝える。複数ウィンドウ(iPad)は、
/// ウィンドウごとに別の実行環境なので、自然にウィンドウごとに1つになる。
class SecretaryDock extends ChangeNotifier {
  SecretaryDock._();

  static final SecretaryDock instance = SecretaryDock._();

  static const _key = 'secretary_dock_visible';

  bool _memory = true;

  /// アプリ全体の「秘書を表示」。既定は表示。
  bool get enabled {
    final stored = AppBoxes.maybe('settings')?.get(_key);
    return stored is bool ? stored : _memory;
  }

  set enabled(bool value) {
    if (enabled == value) return;
    _memory = value;
    final box = AppBoxes.maybe('settings');
    if (box != null) {
      // ignore: discarded_futures
      box.put(_key, value);
    }
    notifyListeners();
  }

  final Set<Object> _suppressors = {};
  final Map<Object, LayerLink> _slots = {};
  final Map<Object, double> _lifts = {};

  /// 秘書の画面そのものを開いている間は、ボタンを出さない。
  bool get suppressed => _suppressors.isNotEmpty;

  void suppress(Object owner) {
    if (_suppressors.add(owner)) _notifySoon();
  }

  void unsuppress(Object owner) {
    if (_suppressors.remove(owner)) _notifySoon();
  }

  /// ノートが「ここに秘書を置く」と決めている場所(なければ右下の角)。
  LayerLink? get slotLink => _slots.isEmpty ? null : _slots.values.last;

  void addSlot(Object owner, LayerLink link) {
    _slots[owner] = link;
    _notifySoon();
  }

  void removeSlot(Object owner) {
    if (_slots.remove(owner) != null) _notifySoon();
  }

  /// 画面の下にある操作バーの高さ(画面の下端から)。ボタンはこの分だけ上へ逃げる。
  double get lift => _lifts.values.fold(0.0, math.max);

  void setLift(Object owner, double height) {
    if (_lifts[owner] == height) return;
    _lifts[owner] = height;
    _notifySoon();
  }

  void removeLift(Object owner) {
    if (_lifts.remove(owner) != null) _notifySoon();
  }

  /// ビルド中に呼ばれても大丈夫なよう、フレームの後で知らせる。
  void _notifySoon() {
    final binding = SchedulerBinding.instance;
    binding.addPostFrameCallback((_) => notifyListeners());
    binding.scheduleFrame();
  }

  @visibleForTesting
  void resetForTest() {
    _memory = true;
    _suppressors.clear();
    _slots.clear();
    _lifts.clear();
  }
}

/// シート・ダイアログ・ポップアップが一番上にある間は、右下の秘書ボタンを隠す
/// (シートの右下の「保存」などを覆ってしまうため)。[MaterialApp.navigatorObservers] に付ける。
class SecretaryDockRouteObserver extends NavigatorObserver {
  SecretaryDockRouteObserver({SecretaryDock? dock})
      : _dock = dock ?? SecretaryDock.instance;

  final SecretaryDock _dock;

  void _add(Route<dynamic> route) {
    if (route is PopupRoute) _dock.suppress(route);
  }

  void _remove(Route<dynamic> route) {
    if (route is PopupRoute) _dock.unsuppress(route);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _add(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _remove(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _remove(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) _remove(oldRoute);
    if (newRoute != null) _add(newRoute);
  }
}

/// アプリの根元に重ねる、秘書ボタンの層。画面を移ってもこのボタンは同じもの。
///
/// 自前の [Overlay] を持つので、ナビゲーターの上でもツールチップが使える。
/// 操作を受けるのはボタンの上だけで、ほかは下の画面に通す。
class SecretaryDockOverlay extends StatefulWidget {
  const SecretaryDockOverlay({
    super.key,
    required this.navigatorKey,
    this.apiOf,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final HomeSyncApi? Function()? apiOf;

  @override
  State<SecretaryDockOverlay> createState() => _SecretaryDockOverlayState();
}

class _SecretaryDockOverlayState extends State<SecretaryDockOverlay> {
  late final OverlayEntry _entry =
      OverlayEntry(builder: (context) => _layer(context));

  SecretaryDock get _dock => SecretaryDock.instance;

  /// キーボード中、入力欄を避けるためにボタンを上げる高さ(欄の配置が済んだ後に測る)。
  final _fieldBottom = ValueNotifier<double?>(null);

  @override
  void dispose() {
    _fieldBottom.dispose();
    _entry.remove();
    _entry.dispose();
    super.dispose();
  }

  Widget _layer(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_dock, _fieldBottom]),
      builder: (context, _) {
        if (!_dock.enabled || _dock.suppressed) {
          return const SizedBox.shrink();
        }
        final button = SecretaryFlightButton(
          key: const ValueKey('secretary-dock-button'),
          api: widget.apiOf?.call(),
          hostContext: () => widget.navigatorKey.currentContext,
        );
        final link = _dock.slotLink;
        if (link != null) {
          // ノート: 右下の隅(ノートが空けた場所)にぴったり重ねる。
          return Align(
            alignment: Alignment.topLeft,
            child: CompositedTransformFollower(
              link: link,
              showWhenUnlinked: false,
              targetAnchor: Alignment.bottomRight,
              followerAnchor: Alignment.bottomRight,
              child: button,
            ),
          );
        }
        final mq = MediaQuery.of(context);
        final keyboard = mq.viewInsets.bottom;
        final lift = _dock.lift;
        var bottom = keyboard > 0
            ? keyboard + 12 + lift
            : math.max(mq.padding.bottom + 16, lift + 12);
        if (keyboard > 0) {
          bottom = math.max(bottom, _fieldBottom.value ?? 0);
          WidgetsBinding.instance
              .addPostFrameCallback((_) => _measureField(context));
        } else if (_fieldBottom.value != null) {
          WidgetsBinding.instance
              .addPostFrameCallback((_) => _fieldBottom.value = null);
        }
        return Positioned(
          right: mq.padding.right + 16,
          bottom: bottom,
          child: button,
        );
      },
    );
  }

  /// キーボードが出ていて、入力中の欄がボタンの場所に重なるなら、
  /// ボタンを欄の上に出す高さ(画面の下端から)を返す。
  void _measureField(BuildContext context) {
    if (!mounted) return;
    final v = _aboveFocusedField(MediaQuery.of(context));
    if (v != _fieldBottom.value) _fieldBottom.value = v;
  }

  double? _aboveFocusedField(MediaQueryData mq) {
    try {
      final object =
          FocusManager.instance.primaryFocus?.context?.findRenderObject();
      if (object is! RenderBox || !object.attached || !object.hasSize) {
        return null;
      }
      final field = object.localToGlobal(Offset.zero) & object.size;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return null;
      final screen = box.size;
      final buttonLeft = screen.width - mq.padding.right - 16 - 56;
      if (field.right < buttonLeft) return null;
      final buttonTop = screen.height - mq.viewInsets.bottom - 12 - 56;
      if (field.bottom < buttonTop) return null;
      // 欄の枠(装飾)は焦点の箱より少し外にあるので、余白を多めに取る。
      return screen.height - field.top + 24;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(child: Overlay(initialEntries: [_entry]));
  }
}

/// ノートの右下に、秘書ボタンの場所を空けておく目印。
/// 根元のボタンは、ここに重なって表示される。
class SecretarySlot extends StatefulWidget {
  const SecretarySlot({super.key});

  @override
  State<SecretarySlot> createState() => _SecretarySlotState();
}

class _SecretarySlotState extends State<SecretarySlot> {
  final _link = LayerLink();
  bool _registered = false;

  SecretaryDock get _dock => SecretaryDock.instance;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 別の画面に隠れている間(ティッカーが止まる)は、場所を譲って角に戻す。
    final active = TickerMode.valuesOf(context).enabled;
    if (active && !_registered) {
      _registered = true;
      _dock.addSlot(this, _link);
    } else if (!active && _registered) {
      _registered = false;
      _dock.removeSlot(this);
    }
  }

  @override
  void dispose() {
    if (_registered) _dock.removeSlot(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(
      link: _link,
      child: const SizedBox(width: 56, height: 56),
    );
  }
}

/// 画面の下に操作バーがあるとき、それで包む。バーの高さの分だけ、
/// 秘書ボタンが上に逃げて重ならない。
class SecretaryLift extends StatefulWidget {
  const SecretaryLift({super.key, required this.child});

  final Widget child;

  @override
  State<SecretaryLift> createState() => _SecretaryLiftState();
}

class _SecretaryLiftState extends State<SecretaryLift> {
  SecretaryDock get _dock => SecretaryDock.instance;
  bool _active = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    if (active != _active) {
      _active = active;
      if (!active) _dock.removeLift(this);
    }
  }

  @override
  void dispose() {
    _dock.removeLift(this);
    super.dispose();
  }

  void _measure() {
    if (!mounted || !_active) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final top = box.localToGlobal(Offset.zero).dy;
    final screen = MediaQuery.sizeOf(context).height;
    _dock.setLift(this, math.max(0, screen - top));
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    return widget.child;
  }
}
