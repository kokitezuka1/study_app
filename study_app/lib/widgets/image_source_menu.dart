import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'apple_design.dart';
import 'liquid_glass.dart';

/// 「写真・図」を押したときの、どこから入れるかのメニュー。
///
/// iPad(広い画面)はボタンからのポップオーバー、iPhoneは下からのシート。
/// 戻り値は 'photos' / 'camera' / 'files' / 'clipboard' / 'note'(アプリ内でコピーした画像)。
class ImageSourceMenu {
  const ImageSourceMenu._();

  static Future<String?> show(
    BuildContext context, {
    required Rect anchor,
    required bool cameraAvailable,
    required bool hasClipboardImage,
    required bool hasCopiedNote,
  }) {
    Widget content(BuildContext menuContext) => _Items(
          cameraAvailable: cameraAvailable,
          hasClipboardImage: hasClipboardImage,
          hasCopiedNote: hasCopiedNote,
        );
    if (MediaQuery.sizeOf(context).width >= 600) {
      return showGlassPopover<String>(
        context: context,
        anchor: anchor,
        width: 280,
        builder: content,
      );
    }
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(child: content(sheetContext)),
    );
  }
}

/// Goodnotesの「イメージ」ポップオーバーと同じ形: 見出し「イメージ」、右上にカメラ、
/// 下に項目、いちばん下の「次から挿入…」を押すと 写真 / ファイル(/ ペースト)が開く。
class _Items extends StatefulWidget {
  const _Items({
    required this.cameraAvailable,
    required this.hasClipboardImage,
    required this.hasCopiedNote,
  });

  final bool cameraAvailable;
  final bool hasClipboardImage;
  final bool hasCopiedNote;

  @override
  State<_Items> createState() => _ItemsState();
}

class _ItemsState extends State<_Items> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget item(String key, IconData icon, String label) => Pressable(
          key: ValueKey('image-source-$key'),
          onTap: () => Navigator.pop(context, key),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            child: Row(
              children: [
                Icon(icon, size: 22, color: AppleDesign.label(context)),
                const SizedBox(width: 14),
                Text(label, style: theme.textTheme.bodyLarge),
              ],
            ),
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text('イメージ',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700)),
                ),
                if (widget.cameraAvailable)
                  Pressable(
                    key: const ValueKey('image-source-camera'),
                    onTap: () => Navigator.pop(context, 'camera'),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Icon(LucideIcons.camera300,
                          size: 24, color: AppleDesign.label(context)),
                    ),
                  ),
              ],
            ),
          ),
          if (widget.hasCopiedNote)
            item('note', LucideIcons.clipboardPaste300, 'コピーした画像を貼り付け'),
          Pressable(
            key: const ValueKey('image-source-more'),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text('次から挿入…', style: theme.textTheme.bodyLarge),
                  ),
                  Icon(
                    _expanded ? LucideIcons.chevronUp : LucideIcons.chevronDown,
                    size: 18,
                    color: AppleDesign.label(context),
                  ),
                ],
              ),
            ),
          ),
          if (_expanded) ...[
            item('photos', LucideIcons.images300, '写真'),
            item('files', LucideIcons.folder300, 'ファイル'),
            if (widget.hasClipboardImage)
              item('clipboard', LucideIcons.clipboardPaste300, 'ペースト'),
          ],
        ],
      ),
    );
  }
}
