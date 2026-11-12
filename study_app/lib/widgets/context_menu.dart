import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'apple_design.dart';

/// 長押し/右クリックのメニューの1項目(iOS のコンテキストメニューと同じ:文字が左、アイコンが右)。
class ContextMenuItem {
  const ContextMenuItem({
    required this.label,
    this.icon,
    this.onTap,
    this.destructive = false,
    this.dividerBefore = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;

  /// 削除など。赤で出す。
  final bool destructive;

  /// この項目の前に太めの区切りを入れる(iOS のグループ分け)。
  final bool dividerBefore;
}

/// 押した位置から出る Apple 風のポップアップメニュー。長押し(タッチ)・右クリック(マウス)で使う。
/// 項目を選ぶと閉じてから [ContextMenuItem.onTap] を呼ぶ。外側のタップで閉じる。
Future<void> showItemContextMenu(
  BuildContext context, {
  required Offset globalPosition,
  required List<ContextMenuItem> items,
}) async {
  if (items.isEmpty) return;
  HapticFeedback.selectionClick();
  final picked = await showGeneralDialog<ContextMenuItem>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'メニューを閉じる',
    barrierColor: Colors.transparent,
    transitionDuration: Motion.of(context, const Duration(milliseconds: 160)),
    pageBuilder: (ctx, _, __) =>
        _ContextMenuLayer(position: globalPosition, items: items),
    transitionBuilder: (ctx, anim, _, child) {
      final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween(begin: 0.92, end: 1.0).animate(curved),
          alignment: Alignment.topLeft,
          child: child,
        ),
      );
    },
  );
  picked?.onTap?.call();
}

class _ContextMenuLayer extends StatelessWidget {
  const _ContextMenuLayer({required this.position, required this.items});

  final Offset position;
  final List<ContextMenuItem> items;

  static const _width = 250.0;
  static const _rowHeight = 44.0;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final height = items.length * _rowHeight +
        items.where((i) => i.dividerBefore).length * 6 +
        12.0;
    // 画面の外へはみ出さない。下に入らなければ押した位置の上へ。
    var left = position.dx;
    var top = position.dy;
    if (left + _width > size.width - 8) left = size.width - _width - 8;
    if (left < 8) left = 8;
    if (top + height > size.height - pad.bottom - 8) {
      top = position.dy - height;
    }
    if (top < pad.top + 8) top = pad.top + 8;
    final dark = AppleDesign.isDark(context);
    return Stack(children: [
      Positioned(
        left: left,
        top: top,
        width: _width,
        child: Material(
          color: dark ? const Color(0xFF2A363C) : Colors.white,
          elevation: 12,
          shadowColor: Colors.black.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < items.length; i++) ...[
                  if (items[i].dividerBefore)
                    Container(height: 6, color: AppleDesign.fill(context)),
                  if (i > 0 && !items[i].dividerBefore)
                    Divider(
                        height: 0.5,
                        thickness: 0.5,
                        color: AppleDesign.hairline(context)),
                  _row(context, items[i]),
                ],
              ],
            ),
          ),
        ),
      ),
    ]);
  }

  Widget _row(BuildContext context, ContextMenuItem item) {
    final color = item.destructive
        ? AppleDesign.red
        : (AppleDesign.isDark(context) ? Colors.white : AppleDesign.slate);
    return InkWell(
      onTap: () => Navigator.of(context).pop(item),
      child: SizedBox(
        height: _rowHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            Expanded(
              child: Text(item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 16,
                      color: color,
                      fontWeight: FontWeight.w400,
                      decoration: TextDecoration.none)),
            ),
            if (item.icon != null) Icon(item.icon, size: 20, color: color),
          ]),
        ),
      ),
    );
  }
}

/// ふだんの削除・移動のあとに出す「元に戻す」付きのスナックバー(Apple のメールと同じ流れ)。
void showUndoSnackBar(
  BuildContext context,
  String message,
  VoidCallback onUndo,
) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(message),
      duration: const Duration(seconds: 5),
      action: SnackBarAction(label: '元に戻す', onPressed: onUndo),
    ));
}

/// マウスの右クリック(副ボタン)と長押しの両方で、位置つきで [onMenu] を呼ぶ薄いラッパー。
/// 子のタップは邪魔しない(長押しと副ボタンだけを拾う)。
class ContextMenuRegion extends StatelessWidget {
  const ContextMenuRegion({
    super.key,
    required this.child,
    required this.onMenu,
    this.longPress = true,
  });

  final Widget child;
  final void Function(Offset globalPosition) onMenu;
  final bool longPress;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapUp: (d) => onMenu(d.globalPosition),
      onLongPressStart: longPress ? (d) => onMenu(d.globalPosition) : null,
      child: child,
    );
  }
}

/// 右クリックだけ拾う(長押しはドラッグなど別の仕組みが使うとき)。
class SecondaryClickRegion extends StatelessWidget {
  const SecondaryClickRegion(
      {super.key, required this.child, required this.onMenu});
  final Widget child;
  final void Function(Offset globalPosition) onMenu;

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) {
          if (e.kind == PointerDeviceKind.mouse &&
              e.buttons == kSecondaryMouseButton) {
            onMenu(e.position);
          }
        },
        child: child,
      );
}

/// チャットの吹き出しの長押し/右クリックのメニュー(秘書・ノートのAIで共通)。
/// 「コピー」「文字を選ぶ」と、自分の発言なら「もう一度送る」。
/// 長押しですぐコピーはしない(メッセージの Apple 純正と同じ)。
Future<void> showMessageContextMenu(
  BuildContext context, {
  required Offset globalPosition,
  required String text,
  VoidCallback? onResend,
}) {
  return showItemContextMenu(
    context,
    globalPosition: globalPosition,
    items: [
      ContextMenuItem(
        label: 'コピー',
        icon: Icons.copy_rounded,
        onTap: () => Clipboard.setData(ClipboardData(text: text)),
      ),
      ContextMenuItem(
        label: '文字を選ぶ',
        icon: Icons.text_fields_rounded,
        onTap: () => showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (sheetContext) => SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.7),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                child: SelectableText(text,
                    style: Theme.of(sheetContext).textTheme.bodyLarge),
              ),
            ),
          ),
        ),
      ),
      if (onResend != null)
        ContextMenuItem(
          label: 'もう一度送る',
          icon: Icons.refresh_rounded,
          onTap: onResend,
        ),
    ],
  );
}
