import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'document_controller.dart';

/// 修飾キーなしの1文字でのツール切り替え(Goodnotesと同じ)。
/// I=写真・図 は写真の入れ方を開くので、画面側で別に扱う。
EditorTool? toolForKey(LogicalKeyboardKey key) => switch (key) {
      LogicalKeyboardKey.keyP => EditorTool.pen,
      LogicalKeyboardKey.keyE => EditorTool.eraser,
      LogicalKeyboardKey.keyL => EditorTool.lasso,
      LogicalKeyboardKey.keyT => EditorTool.text,
      LogicalKeyboardKey.keyH => EditorTool.marker,
      LogicalKeyboardKey.keyS => EditorTool.sticker,
      LogicalKeyboardKey.keyV => EditorTool.view,
      _ => null,
    };

/// ⌘Z(取り消し)・⇧⌘Z(やり直し)と、ツールの1文字キー。当てはまらなければ null。
/// 文字入力中かどうかの判定は呼び出し側で済ませておく。
KeyEventResult? handleEditShortcut(
  DocumentController ctrl,
  LogicalKeyboardKey key, {
  HardwareKeyboard? keyboard,
}) {
  final kb = keyboard ?? HardwareKeyboard.instance;
  if (kb.isAltPressed) return null;
  if (kb.isMetaPressed || kb.isControlPressed) {
    if (key != LogicalKeyboardKey.keyZ) return null;
    if (kb.isShiftPressed) {
      ctrl.redo();
    } else if (ctrl.canUndo) {
      ctrl.undo();
    }
    return KeyEventResult.handled;
  }
  if (kb.isShiftPressed) return null;
  final tool = toolForKey(key);
  if (tool == null) return null;
  ctrl.setTool(tool);
  return KeyEventResult.handled;
}
