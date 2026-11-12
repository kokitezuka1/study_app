import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'liquid_glass_backdrop.dart';

/// アプリ共通のデザインの値。
///
/// - 地: 霧のかかった山と湖の淡い風景([AmbientBackground])。その上にすりガラスの面を重ねる
/// - 色: 文字はスレート、強調はセージグリーン1色。淡い青とくすんだピンクは補助に少しだけ。
///   赤は間違い・締切など意味のある所だけ。ネオン色・発光・飾りのグラデーションは使わない
/// - 文字: 見出しは大きく詰め気味、本文は読みやすい行間、補足は小さく(メリハリ)
/// - 動き: [Motion] の時間・カーブ・ばねを全画面で使う
abstract final class AppleDesign {
  // スレート(文字・暗い面)と、その濃淡。
  static const slate = Color(0xFF2F3E46);
  static const slate80 = Color(0xFF4A5A62);
  static const slate60 = Color(0xFF6B7B82);
  static const slate40 = Color(0xFF98A6AB);
  static const slate20 = Color(0xFFC9D3D5);
  static const slate10 = Color(0xFFE2E8E8);

  /// 地のオフホワイト。
  static const offWhite = Color(0xFFF1F5F4);

  /// 強調のセージグリーン(1色だけ)。
  static const sage = Color(0xFF5E8B7E);
  static const sageDeep = Color(0xFF4F7A6E);
  static const sageLight = Color(0xFF86AE9F);

  /// 補助の淡い青・くすんだピンク(ごく一部だけ)。
  static const mist = Color(0xFFA7C7E7);
  static const rose = Color(0xFFE8AEB7);

  // 昔の名前(zinc)も残す。値はスレートの濃淡に合わせた。
  static const zinc50 = offWhite;
  static const zinc100 = slate10;
  static const zinc150 = Color(0xFFD7DFE0);
  static const zinc200 = slate20;
  static const zinc300 = Color(0xFFB4C0C3);
  static const zinc400 = slate40;
  static const zinc500 = slate60;
  static const zinc600 = slate80;
  static const zinc700 = Color(0xFF3B4A51);
  static const zinc800 = Color(0xFF2A363C);
  static const zinc850 = Color(0xFF222D32);
  static const zinc900 = slate;
  static const zinc950 = Color(0xFF151D21);

  static const groupedLight = offWhite;
  static const groupedDark = zinc950;
  static const surfaceLight = Color(0xFFFFFFFF);
  static const surfaceDark = Color(0xFF1E282D);
  static const surface2Light = slate10;
  static const surface2Dark = zinc850;
  static const surface3Dark = zinc800;

  static const accent = sage;
  static const accentDark = sageLight;

  // 意味のある所だけに使う色。
  static const red = Color(0xFFC25E68);
  static const orange = Color(0xFFC8935A);
  static const yellow = Color(0xFFC9A75A);
  static const green = sage;

  // 飾りに使っていた色は、すべてスレートの灰色に寄せる。
  static const gray = slate60;
  static const mint = slate60;
  static const teal = slate60;
  static const cyan = slate60;
  static const indigo = slate60;
  static const purple = slate60;
  static const pink = slate60;
  static const brown = slate60;

  static const radiusSm = 8.0;
  static const radiusMd = 12.0;
  static const radius2xl = 16.0;
  static const radius3xl = 20.0;
  static const radiusXl = 24.0;

  /// すりガラスのぼかし。
  static const blurXl = 24.0;

  static bool isDark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;

  static Color background(BuildContext context) =>
      isDark(context) ? groupedDark : groupedLight;

  /// 面(カード・リスト)の地。
  static Color surface(BuildContext context) =>
      isDark(context) ? surfaceDark : surfaceLight;

  /// 面の上の、一段沈んだ地(検索欄・入力欄・トラック・チップ)。[strength] で薄くできる。
  static Color fill(BuildContext context, [double strength = 1]) {
    final base = isDark(context)
        ? Colors.white.withValues(alpha: 0.08)
        : slate.withValues(alpha: 0.06);
    return base.withValues(alpha: base.a * strength.clamp(0, 1));
  }

  /// マウスを乗せた行の地。
  static Color hover(BuildContext context) => isDark(context)
      ? Colors.white.withValues(alpha: 0.06)
      : slate.withValues(alpha: 0.05);

  /// すりガラスの地色。
  static Color glass(BuildContext context) => isDark(context)
      ? const Color(0xFF1E282D).withValues(alpha: 0.55)
      : Colors.white.withValues(alpha: 0.52);

  /// 区切り線。
  static Color hairline(BuildContext context) => isDark(context)
      ? Colors.white.withValues(alpha: 0.09)
      : slate.withValues(alpha: 0.10);

  /// マウスを乗せたときの、少し濃いふち。
  static Color hairlineStrong(BuildContext context) => isDark(context)
      ? Colors.white.withValues(alpha: 0.18)
      : slate.withValues(alpha: 0.18);

  /// ガラスのふちの白い細い線(単色)。
  static Color glassEdge(BuildContext context) => isDark(context)
      ? Colors.white.withValues(alpha: 0.10)
      : Colors.white.withValues(alpha: 0.65);

  /// 見出し・本文の文字色。
  static Color label(BuildContext context) =>
      isDark(context) ? const Color(0xFFEFF3F2) : slate;

  /// 補足の文字色。
  static Color secondaryLabel(BuildContext context) =>
      isDark(context) ? const Color(0xFFA9B6B9) : slate60;

  /// さらに控えめな文字色(プレースホルダー・注記・矢印)。
  static Color tertiaryLabel(BuildContext context) =>
      isDark(context) ? const Color(0xFF6E7E84) : slate40;

  static Color tint(BuildContext context) =>
      isDark(context) ? accentDark : accent;

  /// 強調の色を薄く敷いた地(選んだもの)。
  static Color tintSoft(BuildContext context) => isDark(context)
      ? accentDark.withValues(alpha: 0.18)
      : accent.withValues(alpha: 0.12);

  /// なめらかな角丸の形(iOSの連続的な角丸)。
  static RoundedSuperellipseBorder shape(double radius, {BorderSide? side}) =>
      RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(radius),
        side: side ?? BorderSide.none,
      );

  /// 面の影(ふわっと広がる、ごく淡い影)。
  static List<BoxShadow> shadowCard(BuildContext context) {
    if (isDark(context)) {
      return const [
        BoxShadow(
            color: Color(0x33000000),
            offset: Offset(0, 8),
            blurRadius: 24,
            spreadRadius: -8),
      ];
    }
    return const [
      BoxShadow(
          color: Color(0x142F3E46),
          offset: Offset(0, 8),
          blurRadius: 24,
          spreadRadius: -10),
    ];
  }

  /// 浮いている操作部品(ガラス)の影。
  static List<BoxShadow> shadowGlass(BuildContext context) {
    final dark = isDark(context);
    return [
      BoxShadow(
        color: Colors.black.withValues(alpha: dark ? 0.40 : 0.10),
        offset: const Offset(0, 8),
        blurRadius: 24,
        spreadRadius: -8,
      ),
      BoxShadow(
        color: Colors.black.withValues(alpha: dark ? 0.30 : 0.05),
        offset: const Offset(0, 1),
        blurRadius: 2,
      ),
    ];
  }

  /// ポップアップの影。
  static List<BoxShadow> shadowXl(BuildContext context) {
    final dark = isDark(context);
    return [
      BoxShadow(
        color: Colors.black.withValues(alpha: dark ? 0.5 : 0.12),
        offset: const Offset(0, 16),
        blurRadius: 40,
        spreadRadius: -12,
      ),
      BoxShadow(
        color: Colors.black.withValues(alpha: dark ? 0.3 : 0.06),
        offset: const Offset(0, 2),
        blurRadius: 6,
        spreadRadius: -2,
      ),
    ];
  }

  /// 教科の色。モノトーンを保つため、教科ごとに色は変えない。
  static Color subjectColor(String subject) => gray;

  /// 字間。見出しは詰め(tracking-tight)、本文はわずかに詰める。
  static double tracking(double fontSize) => fontSize >= 22
      ? fontSize * -0.028
      : fontSize >= 16
          ? fontSize * -0.016
          : fontSize * -0.006;

  /// 見出し。
  static TextStyle heading(BuildContext context) => TextStyle(
        fontSize: 22,
        height: 1.2,
        fontWeight: FontWeight.w700,
        letterSpacing: tracking(22),
        color: label(context),
      );

  /// 補足。
  static TextStyle caption(BuildContext context) => TextStyle(
        fontSize: 13,
        height: 1.45,
        fontWeight: FontWeight.w400,
        letterSpacing: tracking(13),
        color: secondaryLabel(context),
      );
}

/// 動きの決まり。時間・カーブ・ばねを、すべての画面でそろえる。
abstract final class Motion {
  /// ホバー・押した・切り替えたなどの小さな反応。
  static const fast = Duration(milliseconds: 140);

  /// ふつうの出入り・形の変化。
  static const medium = Duration(milliseconds: 220);

  /// 画面の中の大きな入れ替わり。
  static const slow = Duration(milliseconds: 380);

  /// 入ってくる動き(速く出て、ゆっくり止まる)。
  static const enter = Cubic(0.16, 1, 0.3, 1);

  /// 出ていく動き。
  static const exit = Cubic(0.4, 0, 1, 1);

  /// 形・位置が変わる動き。
  static const standard = Cubic(0.25, 0.1, 0.25, 1);

  /// ごくわずかに行き過ぎて戻る(選んだものが「収まる」感じ)。
  static const settle = Cubic(0.3, 1.15, 0.6, 1);

  /// きびきびしたばね(押したボタンが戻る・つまみが動く)。
  static const snappy = SpringDescription(mass: 1, stiffness: 560, damping: 34);

  /// やわらかいばね(カード・パネルが収まる)。
  static const gentle = SpringDescription(mass: 1, stiffness: 280, damping: 28);

  /// 「視差効果を減らす」がオンなら、動きを止める。
  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  static Duration of(BuildContext context, Duration d) =>
      reduced(context) ? Duration.zero : d;
}

class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.onContextMenu,
    this.hoverScale = 1.0,
    this.pressScale = 0.97,
    this.haptic = false,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// 長押し(タッチ)と右クリック(マウス)で、押した位置つきで呼ぶ。メニュー用。
  final void Function(Offset globalPosition)? onContextMenu;
  final double hoverScale;
  final double pressScale;

  /// 押したときに軽い振動を返す(切り替えなど)。
  final bool haptic;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable>
    with SingleTickerProviderStateMixin {
  late final AnimationController _scale =
      AnimationController.unbounded(vsync: this, value: 1);
  bool _hovered = false;
  bool _pressed = false;

  bool get _enabled =>
      widget.onTap != null ||
      widget.onLongPress != null ||
      widget.onContextMenu != null;

  void _animate() {
    final target = !_enabled
        ? 1.0
        : _pressed
            ? widget.pressScale
            : _hovered
                ? widget.hoverScale
                : 1.0;
    if (Motion.reduced(context)) {
      _scale.value = target;
      return;
    }
    if (_pressed) {
      // 沈むときは速く、まっすぐ。
      _scale.animateTo(target,
          duration: const Duration(milliseconds: 90), curve: Curves.easeOut);
    } else {
      // 戻るときはばねで、少しだけ行き過ぎる。
      _scale.animateWith(SpringSimulation(
          Motion.snappy, _scale.value, target, _scale.velocity));
    }
  }

  void _setPressed(bool v) {
    if (_pressed == v) return;
    _pressed = v;
    if (v && widget.haptic) HapticFeedback.selectionClick();
    setState(() {});
    _animate();
  }

  @override
  void dispose() {
    _scale.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _enabled;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) {
        _hovered = true;
        _animate();
      },
      onExit: (_) {
        _hovered = false;
        _animate();
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        onLongPressStart: widget.onContextMenu == null
            ? null
            : (d) => widget.onContextMenu!(d.globalPosition),
        onSecondaryTapUp: widget.onContextMenu == null
            ? null
            : (d) => widget.onContextMenu!(d.globalPosition),
        onTapDown: enabled ? (_) => _setPressed(true) : null,
        onTapUp: enabled ? (_) => _setPressed(false) : null,
        onTapCancel: enabled ? () => _setPressed(false) : null,
        child: AnimatedBuilder(
          animation: _scale,
          builder: (context, child) =>
              Transform.scale(scale: _scale.value, child: child),
          child: AnimatedOpacity(
            // マウスを乗せると少しだけ薄く、押すともう少し薄く。
            opacity: !enabled
                ? 0.4
                : _pressed
                    ? 0.72
                    : _hovered
                        ? 0.86
                        : 1,
            duration: Motion.fast,
            curve: Motion.standard,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// iOS風のセグメントコントロール(選んだ項目の下に、白いつまみがばねで滑る)。
class GlassSegmented<T> extends StatefulWidget {
  const GlassSegmented({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
  });

  final List<(T, String)> segments;
  final T selected;
  final ValueChanged<T> onChanged;

  @override
  State<GlassSegmented<T>> createState() => _GlassSegmentedState<T>();
}

class _GlassSegmentedState<T> extends State<GlassSegmented<T>>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pos = AnimationController.unbounded(
      vsync: this, value: _indexOf(widget.selected).toDouble());

  int _indexOf(T v) {
    final i = widget.segments.indexWhere((s) => s.$1 == v);
    return i < 0 ? 0 : i;
  }

  @override
  void didUpdateWidget(GlassSegmented<T> old) {
    super.didUpdateWidget(old);
    final target = _indexOf(widget.selected).toDouble();
    if (target == _pos.value) return;
    if (Motion.reduced(context)) {
      _pos.value = target;
    } else {
      _pos.animateWith(
          SpringSimulation(Motion.snappy, _pos.value, target, _pos.velocity));
    }
  }

  @override
  void dispose() {
    _pos.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = AppleDesign.isDark(context);
    final n = widget.segments.length;
    return Container(
      height: 36,
      padding: const EdgeInsets.all(2),
      decoration: ShapeDecoration(
        color: AppleDesign.fill(context),
        shape: AppleDesign.shape(10),
      ),
      child: LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth / n;
        return Stack(
          children: [
            AnimatedBuilder(
              animation: _pos,
              builder: (context, _) => Positioned(
                left: _pos.value.clamp(0, n - 1) * w,
                top: 0,
                bottom: 0,
                width: w,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: dark ? AppleDesign.zinc700 : Colors.white,
                    shape: AppleDesign.shape(8),
                    shadows: dark
                        ? null
                        : const [
                            BoxShadow(
                                color: Color(0x1F000000),
                                blurRadius: 8,
                                offset: Offset(0, 3)),
                            BoxShadow(
                                color: Color(0x0A000000),
                                blurRadius: 1,
                                offset: Offset(0, 1)),
                          ],
                  ),
                ),
              ),
            ),
            Row(
              children: [
                for (final (value, label) in widget.segments)
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        if (value != widget.selected) {
                          HapticFeedback.selectionClick();
                        }
                        widget.onChanged(value);
                      },
                      child: Center(
                        child: AnimatedDefaultTextStyle(
                          duration: Motion.fast,
                          style:
                              Theme.of(context).textTheme.labelMedium!.copyWith(
                                    fontWeight: value == widget.selected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    color: AppleDesign.label(context),
                                  ),
                          child: Text(label),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        );
      }),
    );
  }
}

/// 一覧の項目が、順番に少しずつ下からふわっと現れる。
///
/// [index] が大きいほど遅れて出る(最大 [maxStagger] 個ぶん)。一度出たら、
/// 作り直されてもう一度は動かない([id] で覚えておく)。
class Entrance extends StatefulWidget {
  const Entrance({
    super.key,
    required this.child,
    this.index = 0,
    this.id,
    this.offset = 14,
    this.maxStagger = 8,
  });

  final Widget child;
  final int index;
  final Object? id;
  final double offset;
  final int maxStagger;

  static final Set<Object> _shown = {};

  @visibleForTesting
  static void debugReset() => _shown.clear();

  @override
  State<Entrance> createState() => _EntranceState();
}

class _EntranceState extends State<Entrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: Motion.slow);
  late final Animation<double> _t =
      CurvedAnimation(parent: _c, curve: Motion.enter);

  @override
  void initState() {
    super.initState();
    final id = widget.id;
    if (id != null && Entrance._shown.contains(id)) {
      _c.value = 1;
      return;
    }
    if (id != null) Entrance._shown.add(id);
    final delay =
        Duration(milliseconds: 35 * widget.index.clamp(0, widget.maxStagger));
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (Motion.reduced(context)) {
        _c.value = 1;
        return;
      }
      if (delay == Duration.zero) {
        _c.forward();
      } else {
        _timer = Timer(delay, () {
          if (mounted) _c.forward();
        });
      }
    });
  }

  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _t,
      builder: (context, child) => Opacity(
        opacity: _t.value.clamp(0, 1),
        child: Transform.translate(
          offset: Offset(0, (1 - _t.value) * widget.offset),
          child: child,
        ),
      ),
      child: widget.child,
    );
  }
}

/// iOS風の丸いチェック。チェックすると、丸が塗られてからチェックの線が引かれる。
class CheckCircle extends StatelessWidget {
  const CheckCircle({
    super.key,
    required this.checked,
    this.onChanged,
    this.size = 24,
    this.color,
  });

  final bool checked;
  final ValueChanged<bool>? onChanged;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? AppleDesign.tint(context);
    final ring = AppleDesign.tertiaryLabel(context);
    final circle = TweenAnimationBuilder<double>(
      tween: Tween(end: checked ? 1 : 0),
      duration: Motion.of(context, Motion.medium),
      curve: Motion.standard,
      builder: (context, t, _) => SizedBox.square(
        dimension: size,
        child: CustomPaint(painter: _CheckPainter(t, tint, ring)),
      ),
    );
    if (onChanged == null) return circle;
    return Semantics(
      checked: checked,
      button: true,
      child: Pressable(
        haptic: true,
        pressScale: 0.86,
        hoverScale: 1.0,
        onTap: () => onChanged!(!checked),
        child: Padding(padding: const EdgeInsets.all(8), child: circle),
      ),
    );
  }
}

class _CheckPainter extends CustomPainter {
  _CheckPainter(this.t, this.tint, this.ring);

  final double t;
  final Color tint;
  final Color ring;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    // 外の輪(チェックすると消える)。
    canvas.drawCircle(
        c,
        r - 0.75,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = Color.lerp(ring, tint, t)!);
    // 塗り(中心から広がる。少しだけ大きくなってから収まる)。
    final fill = (t * 1.6).clamp(0.0, 1.0);
    if (fill > 0) {
      final grow = Curves.easeOutBack.transform(fill);
      canvas.drawCircle(c, r * grow, Paint()..color = tint);
    }
    // チェックの線(塗りのあとに引く)。
    final stroke = ((t - 0.35) / 0.65).clamp(0.0, 1.0);
    if (stroke > 0) {
      final path = Path()
        ..moveTo(size.width * 0.28, size.height * 0.53)
        ..lineTo(size.width * 0.44, size.height * 0.68)
        ..lineTo(size.width * 0.73, size.height * 0.36);
      final metric = path.computeMetrics().first;
      canvas.drawPath(
          metric.extractPath(0, metric.length * stroke),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = size.width * 0.1
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round
            ..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(_CheckPainter old) =>
      old.t != t || old.tint != tint || old.ring != ring;
}

/// 面(カード)。風景の上のすりガラス(後ろをぼかし、白い細い線でふちを取る)。
/// 押せる面は、マウスを乗せるとガラスが少し明るくなり、押すと少し薄くなる。
class AppSurface extends StatefulWidget {
  const AppSurface({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.radius = AppleDesign.radius2xl,
    this.color,
    this.onTap,
    this.elevated = true,
    this.opacity,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  /// ガラスに混ぜる色(選んだもの・強調したいもの)。
  final Color? color;
  final VoidCallback? onTap;
  final bool elevated;

  /// ガラスの濃さ(0〜1)。文字を多く載せる面は濃くする。
  final double? opacity;

  @override
  State<AppSurface> createState() => _AppSurfaceState();
}

class _AppSurfaceState extends State<AppSurface> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final interactive = widget.onTap != null;
    final dark = AppleDesign.isDark(context);
    final base = widget.opacity ?? (dark ? 0.42 : 0.40);
    Widget body = GlassSurface(
      radius: widget.radius,
      padding: widget.padding,
      tint: widget.color,
      opacity: interactive && _hover ? (base + 0.10).clamp(0, 1) : base,
      shadow: widget.elevated,
      shadows: AppleDesign.shadowCard(context),
      child: widget.child,
    );
    if (!interactive) return body;
    body = AnimatedOpacity(
      duration: Motion.of(context, Motion.fast),
      opacity: _down ? 0.78 : 1,
      child: body,
    );
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onTapDown: (_) => setState(() => _down = true),
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        child: body,
      ),
    );
  }
}

/// ガラスの種類(iOS 26 の Liquid Glass と同じ2種類)。
enum GlassVariant {
  /// 標準。ぼかしが強く、上に載せた文字・アイコンが読みやすい。
  regular,

  /// 透明度が高い。後ろの内容がよく透ける(写真や紙面の上の小さなボタン)。
  clear,
}

/// 浮いている操作部品(ツールバー・ボタン・ポップアップ)の、すりガラスの素材。
///
/// 後ろをぼかして彩度を少し上げ(Appleの素材と同じ考え方)、単色の細い線でふちを取る。
/// 内容のカードには使わない(ガラスは操作の層だけ)。
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.radius = AppleDesign.radius2xl,
    this.padding = EdgeInsets.zero,
    this.tint,
    this.opacity,
    this.blur = AppleDesign.blurXl,
    this.shadow = true,
    this.shadows,
    this.variant = GlassVariant.regular,
    this.stadium = false,
    this.liquid = false,
  });

  final GlassVariant variant;

  /// 角を丸めきった形(カプセル・円)にする。
  final bool stadium;

  /// 後ろの景色をふちで曲げる、本物の屈折を使う(浮いている操作部品だけ)。
  final bool liquid;

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Color? tint;
  final double? opacity;
  final double blur;
  final bool shadow;
  final List<BoxShadow>? shadows;

  /// 後ろの色の彩度を上げる行列(1.0で元のまま)。
  static List<double> _saturate(double s) {
    const r = 0.2126, g = 0.7152, b = 0.0722;
    final i = 1 - s;
    return [
      r * i + s, g * i, b * i, 0, 0, //
      r * i, g * i + s, b * i, 0, 0,
      r * i, g * i, b * i + s, 0, 0,
      0, 0, 0, 1, 0,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final dark = AppleDesign.isDark(context);
    final ShapeBorder shape =
        stadium ? const StadiumBorder() : AppleDesign.shape(radius);
    final clear = variant == GlassVariant.clear;
    // 膜は薄く(後ろの景色がよく透けるように)。
    // 膜は薄く(後ろの景色がよく透けるように)。屈折するガラスはさらに薄くする。
    final defaultAlpha = liquid
        ? (clear ? (dark ? 0.14 : 0.06) : (dark ? 0.26 : 0.16))
        : (clear ? (dark ? 0.22 : 0.16) : (dark ? 0.42 : 0.38));
    var fill = (dark ? const Color(0xFF1E282D) : Colors.white)
        .withValues(alpha: opacity ?? defaultAlpha);
    if (tint != null) {
      fill =
          Color.alphaBlend(tint!.withValues(alpha: dark ? 0.20 : 0.14), fill);
    }
    final sigma = clear ? blur * 0.45 : blur;
    final content = CustomPaint(
      // ふちの光と影(上のふちに光が当たり、下のふちが沈んで厚みが出る)。
      foregroundPainter: _GlassLightPainter(shape: shape, dark: dark),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          shape: shape,
          // 地の色に、上から差す光のつやを重ねる(ガラスのふくらみ)。
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.alphaBlend(
                  Colors.white
                      .withValues(alpha: dark ? 0.06 : (liquid ? 0.16 : 0.30)),
                  fill),
              fill,
              Color.alphaBlend(
                  Colors.white.withValues(alpha: dark ? 0.02 : 0.08), fill),
            ],
            stops: const [0, 0.45, 1],
          ),
        ),
        child: Padding(padding: padding, child: child),
      ),
    );
    final Widget backdrop;
    if (liquid) {
      backdrop = LiquidGlassBackdrop(
        radius: stadium ? 999 : radius,
        blur: clear ? 2 : 6,
        thickness: stadium ? 16 : 22,
        aberration: 0.10,
        rimLight: dark ? 0.04 : 0.10,
        child: content,
      );
    } else {
      final filter = ui.ImageFilter.compose(
        outer: ui.ColorFilter.matrix(_saturate(clear ? 1.2 : 1.4)),
        inner: ui.ImageFilter.blur(
            sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.mirror),
      );
      final group = BackdropGroup.of(context);
      backdrop = group != null
          ? BackdropFilter.grouped(filter: filter, child: content)
          : BackdropFilter(filter: filter, child: content);
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape,
        shadows: shadow ? (shadows ?? AppleDesign.shadowGlass(context)) : null,
      ),
      child: stadium
          ? ClipPath(
              clipper: const ShapeBorderClipper(shape: StadiumBorder()),
              child: backdrop)
          : ClipRSuperellipse(
              borderRadius: BorderRadius.circular(radius), child: backdrop),
    );
  }
}

/// ガラスのふちに当たる光。上のふちは明るく、下のふちはわずかに沈ませて、厚みを見せる。
class _GlassLightPainter extends CustomPainter {
  _GlassLightPainter({required this.shape, required this.dark});

  final ShapeBorder shape;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(0.5);
    final path = shape.getOuterPath(rect);
    // 全体の細い白い線(ガラスの切り口)。
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = Colors.white.withValues(alpha: dark ? 0.08 : 0.35));
    // 上のふちの光。
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.white.withValues(alpha: dark ? 0.30 : 0.95),
              Colors.white.withValues(alpha: 0),
            ],
            stops: const [0, 0.35],
          ).createShader(rect));
    // 下のふちの沈み。
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.black.withValues(alpha: 0),
              Colors.black.withValues(alpha: dark ? 0.35 : 0.07),
            ],
            stops: const [0.6, 1],
          ).createShader(rect));
  }

  @override
  bool shouldRepaint(_GlassLightPainter old) =>
      old.dark != dark || old.shape != shape;
}

/// ガラスのカプセルに、アイコンのボタンをまとめて並べる(iOS 26 のツールバーのように、
/// 近くのボタンは1つのガラスにまとめる)。
class GlassCapsule extends StatelessWidget {
  const GlassCapsule({
    super.key,
    required this.children,
    this.variant = GlassVariant.regular,
  });

  final List<Widget> children;
  final GlassVariant variant;

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      stadium: true,
      liquid: true,
      variant: variant,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

/// ガラスの上のアイコンボタン。押すと少し縮んで沈み、離すとばねで戻る(interactive)。
/// マウスを乗せると、丸い地が薄く浮かぶ。
class GlassIconButton extends StatefulWidget {
  const GlassIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.color,
    this.size = 38,
    this.badge,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? color;
  final double size;

  /// アイコンの右上に出す小さな数字(0なら出さない)。
  final int? badge;

  @override
  State<GlassIconButton> createState() => _GlassIconButtonState();
}

class _GlassIconButtonState extends State<GlassIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final badge = widget.badge ?? 0;
    return Tooltip(
      message: widget.tooltip,
      // 長押しのしくみを外す: 起動直後など画面が詰まっているとき、指を離す処理より先に
      // 長押し(0.5秒)が成立して、1回目のタップが吸われるのを防ぐ。マウスの乗せ表示は残る。
      triggerMode: TooltipTriggerMode.manual,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: Pressable(
          onTap: widget.onPressed,
          pressScale: 0.88,
          child: AnimatedContainer(
            duration: Motion.of(context, Motion.fast),
            width: widget.size,
            height: widget.size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _hover && enabled
                  ? AppleDesign.label(context).withValues(alpha: 0.06)
                  : Colors.transparent,
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(widget.icon,
                    size: 19,
                    color: widget.color ?? AppleDesign.label(context)),
                if (badge > 0)
                  Positioned(
                    top: 5,
                    right: 4,
                    child: Container(
                      constraints: const BoxConstraints(minWidth: 15),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: ShapeDecoration(
                          color: AppleDesign.tint(context),
                          shape: const StadiumBorder()),
                      child: Text('$badge',
                          textAlign: TextAlign.center,
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(
                                  fontSize: 9.5,
                                  height: 1.4,
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700)),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 画面の地(ページごとに敷く)。霧のかかった山と湖の、淡い風景を描く(画像は使わない)。
/// 同じ画面のガラスのぼかしは [BackdropGroup] でまとめて計算する。
class AmbientBackground extends StatelessWidget {
  const AmbientBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = AppleDesign.isDark(context);
    return BackdropGroup(
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: CustomPaint(
              painter: LandscapePainter(dark: dark),
              isComplex: true,
            ),
          ),
          child,
        ],
      ),
    );
  }
}

/// 霧の山並みと湖。遠くの尾根ほど淡く、尾根のあいだに霧の帯を重ねる。
class LandscapePainter extends CustomPainter {
  const LandscapePainter({required this.dark});

  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final full = Offset.zero & size;

    // 空。
    canvas.drawRect(
      full,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? const [Color(0xFF1A2428), Color(0xFF243238), Color(0xFF1C272C)]
              : const [Color(0xFFCAD8DC), Color(0xFFE6EDEC), Color(0xFFDCE5E3)],
          stops: const [0, 0.55, 1],
        ).createShader(full),
    );

    // 尾根の線(いくつかの正弦波を重ねた、なだらかな稜線)。
    Path ridge(double baseY, double amp, double seed, {double end = 1.0}) {
      final path = Path()..moveTo(0, h);
      const steps = 240;
      for (var i = 0; i <= steps; i++) {
        final x = w * i / steps;
        final t = x / (w == 0 ? 1 : w);
        final y = baseY +
            amp *
                (0.5 * _sin(t * 3.1 + seed) +
                    0.26 * _sin(t * 7.3 + seed * 1.7) +
                    0.13 * _sin(t * 15.7 + seed * 2.3) +
                    0.07 * _sin(t * 37.0 + seed * 3.1) +
                    0.04 * _sin(t * 83.0 + seed * 5.3));
        path.lineTo(x, y);
      }
      path
        ..lineTo(w, h * end)
        ..lineTo(0, h * end)
        ..close();
      return path;
    }

    void fog(double from, double to, double alpha) {
      final rect = Rect.fromLTRB(0, h * from, w, h * to);
      final c = dark ? const Color(0xFF8FA6A8) : Colors.white;
      canvas.drawRect(
        rect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              c.withValues(alpha: 0),
              c.withValues(alpha: alpha),
              c.withValues(alpha: 0),
            ],
          ).createShader(rect),
      );
    }

    final layers = dark
        ? const [Color(0xFF2B3A40), Color(0xFF314449), Color(0xFF384E52)]
        : const [Color(0xFFB7C8C9), Color(0xFF9AB1B0), Color(0xFF7D9A97)];
    canvas.drawPath(
        ridge(h * 0.40, h * 0.07, 1.3, end: 0.72), Paint()..color = layers[0]);
    fog(0.36, 0.56, dark ? 0.10 : 0.55);
    canvas.drawPath(
        ridge(h * 0.50, h * 0.08, 4.1, end: 0.72), Paint()..color = layers[1]);
    fog(0.48, 0.66, dark ? 0.10 : 0.5);
    canvas.drawPath(
        ridge(h * 0.60, h * 0.05, 7.9, end: 0.72), Paint()..color = layers[2]);

    // 湖(尾根の下)。水面の淡い光の線を数本。
    final water = Rect.fromLTRB(0, h * 0.72, w, h);
    canvas.drawRect(
      water,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? const [Color(0xFF2A383E), Color(0xFF1B252A)]
              : const [Color(0xFFC3D2D2), Color(0xFFDDE6E5)],
        ).createShader(water),
    );
    fog(0.66, 0.82, dark ? 0.08 : 0.45);
  }

  static double _sin(double x) => math.sin(x);

  @override
  bool shouldRepaint(LandscapePainter old) => old.dark != dark;
}

class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.trailing, this.padding});

  final String text;
  final Widget? trailing;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding ?? const EdgeInsets.fromLTRB(2, 22, 2, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                    color: AppleDesign.label(context).withValues(alpha: 0.78),
                  ),
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// 小さなタグ。ふだんは灰色。[color] に赤・緑・青などを渡すと、その色を薄く敷く
/// (締切・正解など、意味のあるときだけ)。
class TagPill extends StatelessWidget {
  const TagPill(this.text, {super.key, this.color, this.icon});

  final String text;
  final Color? color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final dark = AppleDesign.isDark(context);
    final c = color;
    final neutral = c == null || c == AppleDesign.gray;
    final fg = neutral
        ? (dark ? AppleDesign.zinc300 : AppleDesign.zinc600)
        : (dark ? Color.lerp(c, Colors.white, 0.2)! : c);
    final bg = neutral
        ? AppleDesign.fill(context)
        : c.withValues(alpha: dark ? 0.18 : 0.09);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: ShapeDecoration(color: bg, shape: AppleDesign.shape(6)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: fg),
            const SizedBox(width: 3),
          ],
          Text(
            text,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  fontSize: 11.5,
                  height: 1.25,
                  fontWeight: FontWeight.w500,
                  color: fg,
                ),
          ),
        ],
      ),
    );
  }
}

/// 角丸の四角に置いたアイコン。ふだんは灰色。[color] に強調の青などを渡すと、
/// その色を薄く敷く(グラデーションは使わない)。
class IconTile extends StatelessWidget {
  const IconTile(this.icon, {super.key, this.color, this.size = 30});

  final IconData icon;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final dark = AppleDesign.isDark(context);
    final c = color;
    final neutral = c == null || c == AppleDesign.gray;
    return Container(
      width: size,
      height: size,
      decoration: ShapeDecoration(
        color: neutral
            ? AppleDesign.fill(context)
            : c.withValues(alpha: dark ? 0.18 : 0.09),
        shape: AppleDesign.shape(size * 0.26),
      ),
      child: Icon(icon,
          size: size * 0.55,
          color:
              neutral ? (dark ? AppleDesign.zinc300 : AppleDesign.zinc600) : c),
    );
  }
}

/// 細い進み具合の棒(値が変わるとなめらかに伸びる)。
class ThinProgress extends StatelessWidget {
  const ThinProgress({
    super.key,
    required this.value,
    this.color,
    this.height = 4,
    this.track,
  });

  final double value;
  final Color? color;
  final Color? track;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = color ?? AppleDesign.tint(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: value.clamp(0, 1)),
      duration: Motion.of(context, Motion.slow),
      curve: Motion.enter,
      builder: (context, v, _) => Container(
        height: height,
        decoration: ShapeDecoration(
          color: track ?? AppleDesign.fill(context),
          shape: const StadiumBorder(),
        ),
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: v,
          child: Container(
            decoration: ShapeDecoration(color: c, shape: const StadiumBorder()),
          ),
        ),
      ),
    );
  }
}

/// 丸い進み具合(真ん中に文字を置ける)。
class ProgressRing extends StatelessWidget {
  const ProgressRing({
    super.key,
    required this.value,
    this.size = 44,
    this.stroke = 5,
    this.color,
    this.child,
  });

  final double value;
  final double size;
  final double stroke;
  final Color? color;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final c = color ?? AppleDesign.tint(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: value.clamp(0, 1)),
      duration: Motion.of(context, Motion.slow),
      curve: Motion.enter,
      builder: (context, v, child) => SizedBox.square(
        dimension: size,
        child: CustomPaint(
          painter: _RingPainter(v, c, AppleDesign.fill(context), stroke),
          child: Center(child: child),
        ),
      ),
      child: child,
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.v, this.color, this.track, this.stroke);

  final double v;
  final Color color;
  final Color track;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(stroke / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, 0, 6.2832, false, paint..color = track);
    if (v > 0) {
      canvas.drawArc(rect, -1.5708, 6.2832 * v, false, paint..color = color);
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.v != v || old.color != color || old.track != track;
}

/// 数字が変わると、上下に入れ替わる。
class AnimatedCount extends StatelessWidget {
  const AnimatedCount(this.value, {super.key, this.style, this.suffix = ''});

  final int value;
  final TextStyle? style;
  final String suffix;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: Motion.of(context, Motion.medium),
      switchInCurve: Motion.enter,
      switchOutCurve: Motion.exit,
      transitionBuilder: (child, animation) {
        final incoming = child.key == ValueKey(value);
        return ClipRect(
          child: SlideTransition(
            position: Tween(
              begin: Offset(0, incoming ? 0.6 : -0.6),
              end: Offset.zero,
            ).animate(animation),
            child: FadeTransition(opacity: animation, child: child),
          ),
        );
      },
      child: Text('$value$suffix', key: ValueKey(value), style: style),
    );
  }
}
