
import 'package:flutter/material.dart';

import 'apple_design.dart';

/// Appleのリキッドガラス風の素材(HIGのMaterials)。
///
/// backdrop-blur-xl + bg-white/70(ダークはzinc-900/70)、
/// border-black/5(ダークはwhite/10)、shadow-xl shadow-black/5。
class LiquidGlass extends StatelessWidget {
  const LiquidGlass({
    super.key,
    required this.child,
    this.borderRadius = AppleDesign.radius3xl,
    this.padding = EdgeInsets.zero,
    this.blur = AppleDesign.blurXl,
    this.elevated = true,
  });

  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry padding;
  final double blur;

  /// 浮いて見える影を付けるか(パネル内の小さな部品ではfalse)。
  final bool elevated;

  @override
  Widget build(BuildContext context) => GlassSurface(
        liquid: true,
        radius: borderRadius,
        padding: padding,
        blur: blur,
        opacity: AppleDesign.isDark(context) ? 0.5 : 0.5,
        shadow: elevated,
        shadows: AppleDesign.shadowXl(context),
        child: child,
      );
}

/// [anchor](画面座標)の横に、リキッドガラスのポップアップを出す。
///
/// 外側をタップすると閉じる。[side]はアンカーのどちら側に出すか。
Future<T?> showGlassPopover<T>({
  required BuildContext context,
  required Rect anchor,
  required WidgetBuilder builder,
  AxisDirection side = AxisDirection.left,
  double width = 300,
}) {
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '閉じる',
    barrierColor: Colors.transparent,
    transitionDuration: Motion.medium,
    // アンカーは画面座標なので、SafeAreaで原点をずらさずに全画面で配置する。
    pageBuilder: (context, _, __) => CustomSingleChildLayout(
      delegate: _PopoverLayout(
        anchor: anchor,
        side: side,
        width: width,
        padding: MediaQuery.paddingOf(context),
      ),
      child: LiquidGlass(
        borderRadius: AppleDesign.radius3xl,
        child: Material(
          type: MaterialType.transparency,
          child: builder(context),
        ),
      ),
    ),
    transitionBuilder: (context, animation, _, child) {
      // 出るときは、アンカーの側から少しだけ弾んで収まる。消えるときは素早く引く。
      final scale = CurvedAnimation(
          parent: animation, curve: Motion.settle, reverseCurve: Motion.exit);
      final fade = CurvedAnimation(
          parent: animation, curve: Motion.enter, reverseCurve: Motion.exit);
      final alignment = switch (side) {
        AxisDirection.left => Alignment.centerRight,
        AxisDirection.right => Alignment.centerLeft,
        AxisDirection.up => Alignment.bottomCenter,
        AxisDirection.down => Alignment.topCenter,
      };
      return FadeTransition(
        opacity: fade,
        child: ScaleTransition(
          scale: Tween(begin: 0.9, end: 1.0).animate(scale),
          alignment: alignment,
          child: child,
        ),
      );
    },
  );
}

class _PopoverLayout extends SingleChildLayoutDelegate {
  _PopoverLayout({
    required this.anchor,
    required this.side,
    required this.width,
    required this.padding,
  });

  final Rect anchor;
  final AxisDirection side;
  final double width;

  /// ステータスバーなどの安全領域。ここには重ねない。
  final EdgeInsets padding;
  static const _gap = 12.0;
  static const _margin = 12.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        maxWidth: (constraints.maxWidth - _margin * 2).clamp(0, width),
        maxHeight: constraints.maxHeight - padding.vertical - _margin * 2,
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    double clampX(double x) =>
        x.clamp(_margin, size.width - childSize.width - _margin).toDouble();
    double clampY(double y) => y
        .clamp(padding.top + _margin,
            size.height - padding.bottom - childSize.height - _margin)
        .toDouble();
    return switch (side) {
      AxisDirection.left => Offset(
          clampX(anchor.left - _gap - childSize.width),
          clampY(anchor.center.dy - childSize.height / 2),
        ),
      AxisDirection.right => Offset(
          clampX(anchor.right + _gap),
          clampY(anchor.center.dy - childSize.height / 2),
        ),
      AxisDirection.down => Offset(
          clampX(anchor.center.dx - childSize.width / 2),
          clampY(anchor.bottom + _gap),
        ),
      AxisDirection.up => Offset(
          clampX(anchor.center.dx - childSize.width / 2),
          clampY(anchor.top - _gap - childSize.height),
        ),
    };
  }

  @override
  bool shouldRelayout(_PopoverLayout old) =>
      old.anchor != anchor ||
      old.side != side ||
      old.width != width ||
      old.padding != padding;
}

/// ウィジェットの画面上の矩形(ポップアップのアンカー用)。
Rect globalRectOf(BuildContext context) {
  final box = context.findRenderObject() as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}
