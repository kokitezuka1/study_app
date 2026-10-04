import 'package:flutter/cupertino.dart';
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
              duration: Motion.medium,
              curve: Motion.enter,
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
    final dark = AppleDesign.isDark(context);
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        rows.add(Padding(
          padding: const EdgeInsets.only(left: 54),
          child: Divider(height: 0.5, color: AppleDesign.hairline(context)),
        ));
      }
      rows.add(children[i]);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 7),
              child: Text(
                title!,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: AppleDesign.secondaryLabel(context),
                    fontWeight: FontWeight.w500),
              ),
            ),
          GlassSurface(
            radius: 14,
            shadow: false,
            opacity: dark ? 0.5 : 0.72,
            child: Material(
              type: MaterialType.transparency,
              child: Column(children: rows),
            ),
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
    this.iconColor,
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

  /// アイコンの色(指定がなければ強調色)。
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final labelColor =
        destructive ? AppleDesign.red : AppleDesign.label(context);
    final glyph =
        destructive ? AppleDesign.red : iconColor ?? AppleDesign.tint(context);
    final interactive = onTap != null || onToggle != null;
    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            SizedBox(width: 24, child: Icon(icon, size: 21, color: glyph)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                      style: theme.textTheme.bodyLarge
                          ?.copyWith(fontSize: 16, color: labelColor)),
                  if (subtitle != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(subtitle!,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(fontSize: 12.5)),
                    ),
                ],
              ),
            ),
            if (value != null)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(value!,
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: AppleDesign.secondaryLabel(context))),
              ),
            if (toggle != null)
              Switch.adaptive(
                value: toggle!,
                activeTrackColor: AppleDesign.tint(context),
                onChanged: onToggle,
              ),
            if (chevron || (value != null && toggle == null))
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Icon(CupertinoIcons.chevron_right,
                    size: 14, color: AppleDesign.tertiaryLabel(context)),
              ),
          ],
        ),
      ),
    );
    if (!interactive) return content;
    return InkWell(
      onTap: onTap ?? () => onToggle!(!toggle!),
      child: content,
    );
  }
}
