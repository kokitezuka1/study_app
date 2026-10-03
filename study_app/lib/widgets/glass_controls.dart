import 'package:flutter/material.dart';

import 'apple_design.dart';
import 'liquid_glass.dart';

/// すりガラスのバーに並べる丸いアイコンボタン(自由ノートの上部ツールバー風)。
class GlassToolbarButton extends StatelessWidget {
  const GlassToolbarButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onTap,
    this.selected = false,
    this.badge = false,
  });

  final IconData icon;
  final String tooltip;

  /// 押したボタン自身の位置(ポップアップの基準)を受け取る。
  final void Function(Rect anchor)? onTap;
  final bool selected;

  /// 右上の小さな赤い点(録音中など)。
  final bool badge;

  @override
  Widget build(BuildContext context) {
    final tint = AppleDesign.tint(context);
    final enabled = onTap != null;
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 600),
      child: Semantics(
        button: true,
        label: tooltip,
        selected: selected,
        child: Builder(
          builder: (buttonContext) => Pressable(
            onTap: enabled ? () => onTap!(globalRectOf(buttonContext)) : null,
            hoverScale: 1.06,
            pressScale: 0.92,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected
                    ? tint.withValues(alpha: 0.16)
                    : Colors.transparent,
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Icon(
                    icon,
                    size: 22,
                    color: selected ? tint : AppleDesign.label(context),
                  ),
                  if (badge)
                    const Positioned(
                      top: 9,
                      right: 9,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Color(0xFFFF3B30),
                          shape: BoxShape.circle,
                        ),
                        child: SizedBox(width: 7, height: 7),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 設定パネル内の、角丸でまとめた項目のグループ(iOSの設定アプリ風)。
class GlassGroup extends StatelessWidget {
  const GlassGroup({super.key, this.title, required this.children});

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        rows.add(Padding(
          padding: const EdgeInsets.only(left: 52),
          child: Divider(height: 1, color: AppleDesign.hairline(context)),
        ));
      }
      rows.add(children[i]);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
              child: Text(
                title!,
                style: AppleDesign.caption(context).copyWith(fontSize: 12),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: AppleDesign.label(context).withValues(
                  alpha: AppleDesign.isDark(context) ? 0.07 : 0.04),
              borderRadius: BorderRadius.circular(AppleDesign.radius2xl),
              border: Border.all(color: AppleDesign.hairline(context)),
            ),
            child: Column(children: rows),
          ),
        ],
      ),
    );
  }
}

/// 設定パネルの1行(アイコン・名前・右側の値や矢印・スイッチ)。
class GlassRow extends StatelessWidget {
  const GlassRow({
    super.key,
    required this.icon,
    required this.label,
    this.subtitle,
    this.value,
    this.onTap,
    this.toggle,
    this.onToggle,
    this.destructive = false,
    this.chevron = false,
  });

  final IconData icon;
  final String label;
  final String? subtitle;

  /// 右側に出す現在の値(「垂直」「右側」など)。
  final String? value;
  final VoidCallback? onTap;

  /// スイッチの状態。nullならスイッチを出さない。
  final bool? toggle;
  final ValueChanged<bool>? onToggle;
  final bool destructive;
  final bool chevron;

  @override
  Widget build(BuildContext context) {
    final color = destructive
        ? const Color(0xFFFF3B30)
        : AppleDesign.label(context);
    final enabled = onTap != null || onToggle != null;
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        children: [
          Icon(icon, size: 22, color: color),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 16,
                    letterSpacing: AppleDesign.tracking(16),
                    color: color,
                  ),
                ),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      subtitle!,
                      style:
                          AppleDesign.caption(context).copyWith(fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
          if (value != null)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(value!, style: AppleDesign.caption(context)),
            ),
          if (toggle != null)
            Switch.adaptive(
              value: toggle!,
              activeTrackColor: AppleDesign.tint(context),
              onChanged: onToggle,
            ),
          if (chevron || (value != null && toggle == null))
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Icon(Icons.chevron_right_rounded,
                  size: 20, color: AppleDesign.secondaryLabel(context)),
            ),
        ],
      ),
    );
    return Opacity(
      opacity: enabled ? 1 : 0.4,
      child: InkWell(
        onTap: onTap ?? (onToggle == null ? null : () => onToggle!(!toggle!)),
        borderRadius: BorderRadius.circular(AppleDesign.radius2xl),
        child: content,
      ),
    );
  }
}
