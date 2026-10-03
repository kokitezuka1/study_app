import 'package:flutter/material.dart';

/// Apple HIG風デザインの共通の値(Tailwindのzincパレットに対応)。
///
/// - 背景: zinc-50 / zinc-950
/// - 素材: すりガラス(白70% / zinc-900 70%、ぼかし24px)
/// - 境界線: 黒5% / 白10%
/// - 影: shadow-xl shadow-black/5
/// - 角丸: 16(rounded-2xl) / 24(rounded-3xl)
abstract final class AppleDesign {
  static const zinc50 = Color(0xFFFAFAFA);
  static const zinc100 = Color(0xFFF4F4F5);
  static const zinc400 = Color(0xFFA1A1AA);
  static const zinc500 = Color(0xFF71717A);
  static const zinc900 = Color(0xFF18181B);
  static const zinc950 = Color(0xFF09090B);

  /// iOSのシステムブルー。
  static const accent = Color(0xFF007AFF);
  static const accentDark = Color(0xFF0A84FF);

  static const radius2xl = 16.0;
  static const radius3xl = 24.0;

  /// backdrop-blur-xl
  static const blurXl = 24.0;

  static bool isDark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;

  static Color background(BuildContext context) =>
      isDark(context) ? zinc950 : zinc50;

  /// すりガラスの地色(bg-white/70 dark:bg-zinc-900/70)。
  static Color glass(BuildContext context) => isDark(context)
      ? zinc900.withValues(alpha: 0.70)
      : Colors.white.withValues(alpha: 0.70);

  /// border-black/5 dark:border-white/10
  static Color hairline(BuildContext context) => isDark(context)
      ? Colors.white.withValues(alpha: 0.10)
      : Colors.black.withValues(alpha: 0.05);

  /// 見出し・本文の文字色(zinc-900 / zinc-100)。
  static Color label(BuildContext context) =>
      isDark(context) ? zinc100 : zinc900;

  /// サブテキストの文字色(zinc-500 / zinc-400)。
  static Color secondaryLabel(BuildContext context) =>
      isDark(context) ? zinc400 : zinc500;

  static Color tint(BuildContext context) =>
      isDark(context) ? accentDark : accent;

  /// shadow-xl shadow-black/5(0 20px 25px -5px, 0 8px 10px -6px)。
  static List<BoxShadow> shadowXl(BuildContext context) {
    final alpha = isDark(context) ? 0.35 : 0.05;
    return [
      BoxShadow(
        color: Colors.black.withValues(alpha: alpha),
        offset: const Offset(0, 20),
        blurRadius: 25,
        spreadRadius: -5,
      ),
      BoxShadow(
        color: Colors.black.withValues(alpha: alpha),
        offset: const Offset(0, 8),
        blurRadius: 10,
        spreadRadius: -6,
      ),
    ];
  }

  /// tracking-tight(-0.025em)。
  static double tracking(double fontSize) => fontSize * -0.025;

  /// 見出し(text-2xl font-semibold tracking-tight)。
  static TextStyle heading(BuildContext context) => TextStyle(
        fontSize: 24,
        height: 1.33,
        fontWeight: FontWeight.w600,
        letterSpacing: tracking(24),
        color: label(context),
      );

  /// サブテキスト(text-sm font-normal)。
  static TextStyle caption(BuildContext context) => TextStyle(
        fontSize: 14,
        height: 1.43,
        fontWeight: FontWeight.w400,
        letterSpacing: tracking(14),
        color: secondaryLabel(context),
      );
}

/// ホバーで少し大きく、押すと少し小さくなるボタンの振る舞い
/// (transition-all duration-200 hover:scale-[1.01] active:scale-[0.99])。
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.hoverScale = 1.01,
    this.pressScale = 0.99,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double hoverScale;
  final double pressScale;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    final scale = !enabled
        ? 1.0
        : _pressed
            ? widget.pressScale
            : _hovered
                ? widget.hoverScale
                : 1.0;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
        child: AnimatedScale(
          scale: scale,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          child: AnimatedOpacity(
            opacity: enabled ? (_pressed ? 0.85 : 1) : 0.4,
            duration: const Duration(milliseconds: 200),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// iOS風のセグメントコントロール(角丸のトラックに、選択中の項目だけ白く浮かぶ)。
class GlassSegmented<T> extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final dark = AppleDesign.isDark(context);
    return Container(
      height: 40,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppleDesign.label(context).withValues(alpha: dark ? 0.10 : 0.06),
        borderRadius: BorderRadius.circular(AppleDesign.radius2xl),
        border: Border.all(color: AppleDesign.hairline(context)),
      ),
      child: Row(
        children: [
          for (final (value, label) in segments)
            Expanded(
              child: Pressable(
                onTap: () => onChanged(value),
                hoverScale: 1.0,
                pressScale: 0.97,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOut,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: value == selected
                        ? (dark ? const Color(0xFF3F3F46) : Colors.white)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(13),
                    boxShadow: value == selected
                        ? [
                            BoxShadow(
                              color: Colors.black
                                  .withValues(alpha: dark ? 0.3 : 0.08),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ]
                        : null,
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight:
                          value == selected ? FontWeight.w600 : FontWeight.w400,
                      letterSpacing: AppleDesign.tracking(14),
                      color: AppleDesign.label(context),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

