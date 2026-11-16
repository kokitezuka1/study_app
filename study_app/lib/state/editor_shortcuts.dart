import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'document_controller.dart';

/// 修飾キーなしの1文字でのツール切り替え(Goodnotesと同じ)。
/// P=ペン、2=鉛筆、H=蛍光ペン、E=消しゴム、V=なげなわ、L=レーザー、S=図形、T=テキスト、R=定規。
/// I=写真・図 は写真の入れ方を開くので、画面側で別に扱う。
/// Goodnotesにないこのアプリ独自のツールは、Goodnotesが使わないキーに割り当てる:
/// M=暗記マーカー、Q=あとで質問。
/// (N=付箋ノート、A=テープ は、このアプリにそのツールがないので割り当てない。)
EditorTool? toolForKey(LogicalKeyboardKey key) => switch (key) {
      LogicalKeyboardKey.keyP => EditorTool.pen,
      LogicalKeyboardKey.digit2 => EditorTool.pencil,
      LogicalKeyboardKey.keyH => EditorTool.marker,
      LogicalKeyboardKey.keyE => EditorTool.eraser,
      LogicalKeyboardKey.keyV => EditorTool.lasso,
      LogicalKeyboardKey.keyL => EditorTool.laser,
      LogicalKeyboardKey.keyS => EditorTool.shape,
      LogicalKeyboardKey.keyT => EditorTool.text,
      LogicalKeyboardKey.keyR => EditorTool.ruler,
      LogicalKeyboardKey.keyM => EditorTool.sticker,
      LogicalKeyboardKey.keyQ => EditorTool.question,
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
