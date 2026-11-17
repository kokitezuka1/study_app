import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'adaptive_sheet.dart';
import 'apple_design.dart';
import 'glass_controls.dart';
import '../data/app_boxes.dart';

/// 上部ツールバーに並べられるボタン(「戻る」と「その他」は常に表示)。
enum ToolbarItem {
  overview('ページ一覧', LucideIcons.layoutGrid300),
  undo('元に戻す', LucideIcons.undo2300),
  redo('やり直す', LucideIcons.redo2300),
  addPage('ページを追加', LucideIcons.filePlus2300),
  layers('レイヤー', LucideIcons.layers300),
  search('検索', LucideIcons.search300),
  record('録音', LucideIcons.mic300),
  recordings('録音の一覧', LucideIcons.audioLines300),
  present('プレゼンテーション', LucideIcons.squarePlay300),
  translate('翻訳', LucideIcons.globe300),
  podcast('Podcast(NotebookLM)', LucideIcons.podcast300),
  outline('アウトライン', LucideIcons.listTree300),
  duplicate('複製して読む', LucideIcons.bookCopy300),
  study('暗記モード', LucideIcons.graduationCap300),
  stickers('暗記マーカーの表示/非表示', LucideIcons.eyeOff300),
  ai('AIアシスタント', LucideIcons.messageSquareText300),
  share('共有', LucideIcons.share300),
  bookmark('しおり', LucideIcons.bookmark300);

  const ToolbarItem(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// ツールバーの並びと表示/非表示(端末に保存する)。
class ToolbarLayout {
  ToolbarLayout._();

  static const _key = 'toolbarLayout';

  /// 初期の並び(Goodnotesと同じ、よく使うものだけ)。翻訳・Podcast・プレゼン・録音などは
  /// 「カスタマイズ」でバーに足せるほか、バーに無いボタンは「その他」から開ける。
  /// すでに自分で並べ替えた人の並びは、そのまま使う。
  static const defaults = [
    ToolbarItem.overview,
    ToolbarItem.search,
    ToolbarItem.bookmark,
    ToolbarItem.share,
    ToolbarItem.undo,
    ToolbarItem.redo,
    ToolbarItem.addPage,
    ToolbarItem.outline,
  ];

  static Box<dynamic>? get _box => AppBoxes.maybe('settings');

  /// 表示するボタン(並び順どおり)。
  static List<ToolbarItem> load() {
    final saved = _box?.get(_key);
    if (saved is! List) return defaults;
    return [
      for (final name in saved.whereType<String>())
        ...ToolbarItem.values.where((item) => item.name == name),
    ];
  }

  static void save(List<ToolbarItem> items) {
    unawaited(_box?.put(_key, [for (final item in items) item.name]));
  }
}

/// 「ツールバーのカスタマイズ」: ボタンの表示と並び順を変える。
class ToolbarCustomizeSheet extends StatefulWidget {
  const ToolbarCustomizeSheet({super.key});

  static Future<bool?> show(BuildContext context, {Rect? anchor}) =>
      showAdaptiveSheet<bool>(
        context,
        anchor: anchor,
        builder: (_) => const ToolbarCustomizeSheet(),
      );

  @override
  State<ToolbarCustomizeSheet> createState() => _ToolbarCustomizeSheetState();
}

class _ToolbarCustomizeSheetState extends State<ToolbarCustomizeSheet> {
  late final List<ToolbarItem> _order;
  late final Set<ToolbarItem> _visible;

  @override
  void initState() {
    super.initState();
    final shown = ToolbarLayout.load();
    _visible = shown.toSet();
    _order = [
      ...shown,
      for (final item in ToolbarItem.values)
        if (!shown.contains(item)) item,
    ];
  }

  void _save() => ToolbarLayout.save([
        for (final item in _order)
          if (_visible.contains(item)) item
      ]);

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text('ツールバーのカスタマイズ',
                        style: AppleDesign.heading(context)
                            .copyWith(fontSize: 20)),
                  ),
                  TextButton(
                    onPressed: () {
                      setState(() {
                        _visible
                          ..clear()
                          ..addAll(ToolbarLayout.defaults);
                        _order
                          ..clear()
                          ..addAll([
                            ...ToolbarLayout.defaults,
                            for (final item in ToolbarItem.values)
                              if (!ToolbarLayout.defaults.contains(item)) item,
                          ]);
                      });
                      _save();
                    },
                    child: const Text('リセット'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('右端のつまみをドラッグして並べ替えます。「戻る」と「その他」は常に表示されます。',
                  style: AppleDesign.caption(context)),
            ),
            Flexible(
              child: ReorderableListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                itemCount: _order.length,
                onReorderItem: (from, to) {
                  setState(() => _order.insert(to, _order.removeAt(from)));
                  _save();
                },
                itemBuilder: (context, index) {
                  final item = _order[index];
                  return Padding(
                    key: ValueKey(item),
                    padding: const EdgeInsets.only(bottom: 6),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppleDesign.label(context).withValues(
                            alpha: AppleDesign.isDark(context) ? 0.07 : 0.04),
                        borderRadius:
                            BorderRadius.circular(AppleDesign.radius2xl),
                        border:
                            Border.all(color: AppleDesign.hairline(context)),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: GlassRow(
                              icon: item.icon,
                              label: item.label,
                              toggle: _visible.contains(item),
                              onToggle: (value) {
                                setState(() => value
                                    ? _visible.add(item)
                                    : _visible.remove(item));
                                _save();
                              },
                            ),
                          ),
                          ReorderableDragStartListener(
                            index: index,
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Icon(LucideIcons.gripVertical300,
                                  color: AppleDesign.secondaryLabel(context)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
