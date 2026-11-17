import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/models.dart';
import 'apple_design.dart';
import 'context_menu.dart';
import '../data/app_boxes.dart';

/// 開いているノートのタブ(端末に保存し、次に開いたときも残す)。
class NoteTabs {
  NoteTabs._();

  static const _boxName = 'settings';
  static const _key = 'openNoteTabs';
  static const maxTabs = 12;

  static Box<dynamic>? get _box => AppBoxes.maybe(_boxName);

  static List<String> load() {
    final saved = _box?.get(_key);
    return saved is List ? saved.whereType<String>().toList() : <String>[];
  }

  static void _save(List<String> ids) {
    final box = _box;
    if (box == null) return;
    unawaited(box.put(_key, ids));
  }

  /// ノートを開いたらタブに加える(すでにあれば位置はそのまま)。
  static List<String> open(String id) {
    final ids = load();
    if (!ids.contains(id)) {
      ids.add(id);
      while (ids.length > maxTabs) {
        ids.removeAt(0);
      }
      _save(ids);
    }
    return ids;
  }

  /// タブを[toIndex]の位置へ動かす(ドラッグでの並べ替え)。
  static List<String> move(String id, int toIndex) {
    final ids = load();
    final from = ids.indexOf(id);
    if (from < 0) return ids;
    ids.removeAt(from);
    ids.insert(toIndex.clamp(0, ids.length), id);
    _save(ids);
    return ids;
  }

  static List<String> close(String id) {
    final ids = load()..remove(id);
    _save(ids);
    return ids;
  }
}

/// 画面上部のノートのタブ(自由ノートの上端のタブ列)。
class NoteTabBar extends StatelessWidget {
  const NoteTabBar({
    super.key,
    required this.tabs,
    required this.activeId,
    required this.onSelect,
    required this.onClose,
    this.onReorder,
    this.onOpenInNewWindow,
    this.onCloseOthers,
  });

  /// ドラッグで並べ替えたとき(動かすノート, 移す先の番号)。
  final void Function(StudyDocument doc, int toIndex)? onReorder;
  final ValueChanged<StudyDocument>? onOpenInNewWindow;
  final ValueChanged<StudyDocument>? onCloseOthers;

  final List<StudyDocument> tabs;
  final String activeId;
  final ValueChanged<StudyDocument> onSelect;
  final ValueChanged<StudyDocument> onClose;

  static const height = 52.0;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: ReorderableListView.builder(
        scrollDirection: Axis.horizontal,
        buildDefaultDragHandles: false,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        itemCount: tabs.length,
        onReorderItem: (from, to) => onReorder?.call(tabs[from], to),
        proxyDecorator: (child, _, __) =>
            Material(type: MaterialType.transparency, child: child),
        itemBuilder: (context, index) {
          final doc = tabs[index];
          final active = doc.id == activeId;
          return ReorderableDragStartListener(
            key: ValueKey('tab-${doc.id}'),
            index: index,
            child: SecondaryClickRegion(
              onMenu: (at) => _showMenu(context, doc, at),
              child: GestureDetector(
                onLongPressStart: (d) =>
                    _showMenu(context, doc, d.globalPosition),
                child: _tab(context, doc, active),
              ),
            ),
          );
        },
      ),
    );
  }

  void _showMenu(BuildContext context, StudyDocument doc, Offset at) {
    showItemContextMenu(
      context,
      globalPosition: at,
      items: [
        if (onOpenInNewWindow != null)
          ContextMenuItem(
            label: '新しいウインドウで開く',
            icon: LucideIcons.squareArrowOutUpRight300,
            onTap: () => onOpenInNewWindow!(doc),
          ),
        if (tabs.length > 1 && onCloseOthers != null)
          ContextMenuItem(
            label: '他のタブを閉じる',
            icon: LucideIcons.panelTopClose300,
            onTap: () => onCloseOthers!(doc),
          ),
        ContextMenuItem(
          label: '閉じる',
          icon: LucideIcons.x300,
          onTap: () => onClose(doc),
        ),
      ],
    );
  }

  Widget _tab(BuildContext context, StudyDocument doc, bool active) {
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Pressable(
        onTap: active ? null : () => onSelect(doc),
        hoverScale: 1.0,
        pressScale: 0.97,
        child: AnimatedContainer(
          duration: Motion.medium,
          width: 180,
          padding: const EdgeInsets.only(left: 0, right: 10),
          decoration: BoxDecoration(
            color: active ? AppleDesign.glass(context) : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color:
                  active ? AppleDesign.hairline(context) : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              Semantics(
                button: true,
                label: '${doc.title}のタブを閉じる',
                child: GestureDetector(
                  key: ValueKey('tab-close-${doc.id}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onClose(doc),
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: Icon(
                        LucideIcons.x300,
                        size: 14,
                        color: AppleDesign.secondaryLabel(context),
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  doc.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    letterSpacing: AppleDesign.tracking(14),
                    color: active
                        ? AppleDesign.label(context)
                        : AppleDesign.secondaryLabel(context),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
