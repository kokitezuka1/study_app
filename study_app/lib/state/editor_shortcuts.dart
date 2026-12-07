import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../ink/pen_case.dart';
import 'document_controller.dart';

/// 修飾キーなしの1文字でのツール切り替え(Goodnotesと同じ)。
/// P=ペン1、2=ペン2、E=消しゴム、V=なげなわ、S=図形、T=テキスト、R=定規。
/// I=写真・図 は写真の入れ方を開くので、画面側で別に扱う。
/// このアプリ独自のツール: M=暗記マーカー、Q=あとで質問。
/// 外したペンの仲間(蛍光ペン・レーザー)のキー(H・L)は何もしない。
EditorTool? toolForKey(LogicalKeyboardKey key) => switch (key) {
      LogicalKeyboardKey.keyP || LogicalKeyboardKey.digit2 => EditorTool.pen,
      LogicalKeyboardKey.keyE => EditorTool.eraser,
      LogicalKeyboardKey.keyV => EditorTool.lasso,
      LogicalKeyboardKey.keyS => EditorTool.shape,
      LogicalKeyboardKey.keyT => EditorTool.text,
      LogicalKeyboardKey.keyR => EditorTool.ruler,
      LogicalKeyboardKey.keyM => EditorTool.sticker,
      LogicalKeyboardKey.keyQ => EditorTool.question,
      _ => null,
    };

/// キーに対応するペンケースの枠(ペン1・ペン2・消しゴム・投げ縄)。なければ null。
int? _slotForKey(DocumentController ctrl, LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.keyP) return ctrl.penSlotIndex(0);
  if (key == LogicalKeyboardKey.digit2) return ctrl.penSlotIndex(1);
  final type = key == LogicalKeyboardKey.keyE
      ? PenType.eraser
      : key == LogicalKeyboardKey.keyV
          ? PenType.lasso
          : null;
  if (type == null) return null;
  for (final i in ctrl.barSlotIndices) {
    if (ctrl.penCase[i].type == type) return i;
  }
  return null;
}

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
  final slot = _slotForKey(ctrl, key);
  if (slot != null) {
    ctrl.selectPenSlot(slot);
  } else {
    ctrl.setTool(tool);
  }
  return KeyEventResult.handled;
}
