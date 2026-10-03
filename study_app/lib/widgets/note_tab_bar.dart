import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/models.dart';
import 'apple_design.dart';

/// 開いているノートのタブ(端末に保存し、次に開いたときも残す)。
class NoteTabs {
  NoteTabs._();

  static const _boxName = 'settings';
  static const _key = 'openNoteTabs';
  static const maxTabs = 12;

  static Box<dynamic>? get _box =>
      Hive.isBoxOpen(_boxName) ? Hive.box<dynamic>(_boxName) : null;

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
  });

  final List<StudyDocument> tabs;
  final String activeId;
  final ValueChanged<StudyDocument> onSelect;
  final ValueChanged<StudyDocument> onClose;

  static const height = 40.0;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        itemCount: tabs.length,
        itemBuilder: (context, index) {
          final doc = tabs[index];
          final active = doc.id == activeId;
          return Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Pressable(
              onTap: active ? null : () => onSelect(doc),
              hoverScale: 1.0,
              pressScale: 0.97,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 180,
                padding: const EdgeInsets.only(left: 4, right: 10),
                decoration: BoxDecoration(
                  color: active
                      ? AppleDesign.glass(context)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: active
                        ? AppleDesign.hairline(context)
                        : Colors.transparent,
                  ),
                ),
                child: Row(
                  children: [
                    Semantics(
                      button: true,
                      label: '${doc.title}のタブを閉じる',
                      child: InkResponse(
                        radius: 14,
                        onTap: () => onClose(doc),
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Icon(
                            LucideIcons.x300,
                            size: 14,
                            color: AppleDesign.secondaryLabel(context),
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
        },
      ),
    );
  }
}
