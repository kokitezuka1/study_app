import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../state/document_controller.dart';
import 'eraser_settings.dart';
import 'lasso_settings.dart';
import 'liquid_glass.dart' show globalRectOf;
import '../ink/pen_case.dart';
import 'pen_slot_panel.dart';
import 'pen_style_settings.dart';
import 'apple_design.dart';
import 'context_menu.dart';

/// Appleメモのマークアップパレットに寄せた、二段構成の描画ツール。
///
/// 下段に頻繁に使うツールとページ移動を固定し、色・太さ・図形などの
/// 設定は選択中のツールに必要なときだけ上段に表示する。
class AppleToolPalette extends StatelessWidget {
  const AppleToolPalette({
    super.key,
    required this.ctrl,
    required this.onPrevPage,
    required this.onNextPage,
    this.onShowAi,
    this.onAddPage,
    this.onSuggestStickers,
    this.aiStickerSuggesting = false,
    this.penCaseRail = false,
    this.onPickImage,
  });

  /// ペン系のツールを右端のペンケース(PenCaseRail)に任せる場合はtrue。
  /// このパレットには元に戻す・ページ移動・挿入などだけを残す。
  final bool penCaseRail;

  final DocumentController ctrl;
  final VoidCallback? onPrevPage;
  final VoidCallback? onNextPage;
  final VoidCallback? onShowAi;
  final VoidCallback? onAddPage;
  final VoidCallback? onSuggestStickers;
  final bool aiStickerSuggesting;

  /// 「写真・図」を押した(もう一度押した)とき、ボタンの位置を渡して呼ぶ。
  /// 入れ方のメニューを開くのは画面側。
  final void Function(Rect anchor)? onPickImage;

  /// ツールを選ぶ。「写真・図」は選ぶとすぐ入れ方のメニューを開く(押し直しでも開く)。
  void _selectTool(BuildContext context, EditorTool tool) {
    ctrl.setTool(tool);
    if (tool == EditorTool.image) onPickImage?.call(_anchorOf(context));
  }

  Rect _anchorOf(BuildContext context) {
    final box = context.findRenderObject();
    return box is RenderBox && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : Rect.zero;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasSettings = isDrawingTool(ctrl.tool) ||
        ctrl.tool == EditorTool.eraser ||
        ctrl.tool == EditorTool.shape ||
        ctrl.tool == EditorTool.ruler ||
        ctrl.tool == EditorTool.sticker;
    final settingsInRail = penCaseRail &&
        (isDrawingTool(ctrl.tool) ||
            ctrl.tool == EditorTool.eraser ||
            ctrl.tool == EditorTool.lasso ||
            ctrl.tool == EditorTool.laser);

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(10, 4, 10, 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final phoneLayout = constraints.maxWidth < 600;
          if (phoneLayout) {
            return _phonePalette(context, theme, constraints.maxWidth);
          }
          final expanded = constraints.maxWidth >= 720;
          final barWidth =
              constraints.maxWidth > 880 ? 880.0 : constraints.maxWidth;
          final settingsWidth =
              constraints.maxWidth > 700 ? 700.0 : constraints.maxWidth;
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 240),
                reverseDuration: Motion.fast,
                switchInCurve: Motion.settle,
                switchOutCurve: Motion.exit,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: SizeTransition(
                    sizeFactor: animation,
                    alignment: Alignment.bottomCenter,
                    child: child,
                  ),
                ),
                child: hasSettings && !settingsInRail
                    ? Padding(
                        key: ValueKey(ctrl.tool),
                        padding: const EdgeInsets.only(bottom: 7),
                        child: SizedBox(
                          width: settingsWidth,
                          child: _glassSurface(
                            theme,
                            borderRadius: 18,
                            child: SizedBox(
                              height: 50,
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 8),
                                child: _contextControls(theme),
                              ),
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
              // ペンケースがあるときは、ツールも挿入も元に戻すも上と横にあるので、
              // 下の帯は出さずに、図形・付箋などの設定だけを必要なときに出す。
              if (!penCaseRail)
                SizedBox(
                  width: barWidth,
                  child: _glassSurface(
                    theme,
                    borderRadius: 25,
                    elevation: 12,
                    child: SizedBox(
                      height: 64,
                      child: Row(
                        children: [
                          Expanded(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.only(left: 7, right: 4),
                              child: Row(
                                children: _primaryTools(theme, expanded),
                              ),
                            ),
                          ),
                          _divider(theme),
                          IconButton(
                            tooltip: '元に戻す',
                            icon: const Icon(Icons.undo_rounded),
                            onPressed: ctrl.canUndo ? ctrl.undo : null,
                          ),
                          _pageControl(theme),
                          const SizedBox(width: 6),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _phonePalette(
    BuildContext context,
    ThemeData theme,
    double availableWidth,
  ) {
    final selectedInMore = const {
      EditorTool.lasso,
      EditorTool.shape,
      EditorTool.ruler,
      EditorTool.text,
      EditorTool.image,
      EditorTool.sticker,
      EditorTool.question,
    }.contains(ctrl.tool);

    return SizedBox(
      width: availableWidth,
      child: _glassSurface(
        theme,
        borderRadius: 21,
        elevation: 8,
        child: SizedBox(
          height: 58,
          child: Row(
            children: [
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _phoneToolButton(
                      context,
                      theme,
                      tool: EditorTool.view,
                      icon: Icons.pan_tool_alt_outlined,
                      tooltip: '表示・ズーム',
                    ),
                    // ペン1・ペン2・消しゴム(ペンケースの枠)。投げ縄・暗記マーカーは「その他」から。
                    for (final (n, index) in ctrl.barSlotIndices.indexed)
                      if (ctrl.penCase[index].type != PenType.lasso)
                        _phoneSlotButton(context, theme, index, n),
                    IconButton(
                      tooltip: 'その他のツールと操作',
                      isSelected: selectedInMore,
                      selectedIcon: const Icon(Icons.more_horiz),
                      icon: const Icon(Icons.more_horiz),
                      style: IconButton.styleFrom(
                        fixedSize: const Size(44, 44),
                        padding: EdgeInsets.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        backgroundColor: selectedInMore
                            ? theme.colorScheme.primaryContainer
                            : Colors.transparent,
                        foregroundColor: selectedInMore
                            ? theme.colorScheme.onPrimaryContainer
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                      onPressed: () => _showPhoneMore(context),
                    ),
                  ],
                ),
              ),
              _divider(theme),
              _compactPageControl(theme),
              const SizedBox(width: 4),
            ],
          ),
        ),
      ),
    );
  }

  /// ペン1・ペン2・消しゴム(ペンケースの枠)のボタン。
  /// 選んでいるものをもう一度押す(長押しも)と、設定を開く。
  Widget _phoneSlotButton(
    BuildContext context,
    ThemeData theme,
    int slotIndex,
    int position,
  ) {
    final slot = ctrl.penCase[slotIndex];
    final selected = ctrl.activeSlotIndex == slotIndex;
    final isPen = DocumentController.isBarPenType(slot.type);
    final penNumber = ctrl.barSlotIndices
        .take(position + 1)
        .where((i) => DocumentController.isBarPenType(ctrl.penCase[i].type))
        .length;
    final (icon, tooltip) = switch (slot.type) {
      PenType.eraser => (Icons.cleaning_services_outlined, '消しゴム'),
      _ => (Icons.edit_rounded, 'ペン$penNumber'),
    };
    final iconColor = selected
        ? theme.colorScheme.onPrimaryContainer
        : theme.colorScheme.onSurfaceVariant;
    Widget toolIcon() => isPen
        ? _InkToolIcon(
            key: ValueKey('ink-slot-${slot.id}'),
            icon: icon,
            inkColor: Color(slot.color),
            iconColor: iconColor,
          )
        : Icon(icon, color: iconColor);
    return Builder(
      builder: (buttonContext) {
        void openSettings() {
          if (slot.type == PenType.eraser) {
            _showPhoneToolSettings(buttonContext);
          } else {
            PenSlotPanel.show(
              buttonContext,
              ctrl: ctrl,
              slotId: slot.id,
              anchor: globalRectOf(buttonContext),
              side: AxisDirection.up,
            );
          }
        }

        void select() {
          if (defaultTargetPlatform == TargetPlatform.iOS) {
            HapticFeedback.selectionClick();
          }
          ctrl.selectPenSlot(slotIndex);
        }

        return AnimatedScale(
          scale: selected ? 1.08 : 1,
          duration: Motion.medium,
          curve: Motion.settle,
          child: SecondaryClickRegion(
            onMenu: (_) {
              select();
              openSettings();
            },
            child: IconButton(
              tooltip: selected ? '$tooltipの設定' : tooltip,
              isSelected: selected,
              selectedIcon: toolIcon(),
              icon: toolIcon(),
              style: IconButton.styleFrom(
                fixedSize: const Size(44, 44),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                backgroundColor: selected
                    ? theme.colorScheme.primaryContainer
                    : Colors.transparent,
                foregroundColor: iconColor,
              ),
              onPressed: selected ? openSettings : select,
              onLongPress: () {
                select();
                openSettings();
              },
            ),
          ),
        );
      },
    );
  }

  Widget _phoneToolButton(
    BuildContext context,
    ThemeData theme, {
    required EditorTool tool,
    required IconData icon,
    required String tooltip,
    Color? accent,
  }) {
    final selected = ctrl.tool == tool;
    final hasSettings = isDrawingTool(tool) || tool == EditorTool.eraser;
    final iconColor = selected
        ? theme.colorScheme.onPrimaryContainer
        : theme.colorScheme.onSurfaceVariant;
    Widget toolIcon() => accent == null
        ? Icon(icon, color: iconColor)
        : _InkToolIcon(
            key: ValueKey('ink-tool-${tool.name}'),
            icon: icon,
            inkColor: accent,
            iconColor: iconColor,
          );
    // 長押し・右クリック: 選ばれていなくても、そのツールを選んで設定を開く。
    void selectAndOpenSettings() {
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        HapticFeedback.selectionClick();
      }
      ctrl.setTool(tool);
      if (_toolHasSettings(tool)) _showPhoneToolSettings(context);
    }

    return AnimatedScale(
      scale: selected ? 1.08 : 1,
      duration: Motion.medium,
      curve: Motion.settle,
      child: SecondaryClickRegion(
        onMenu: (_) => selectAndOpenSettings(),
        child: IconButton(
          tooltip: selected && hasSettings ? '$tooltipの色と太さ' : tooltip,
          isSelected: selected,
          selectedIcon: toolIcon(),
          icon: toolIcon(),
          style: IconButton.styleFrom(
            fixedSize: const Size(44, 44),
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            backgroundColor: selected
                ? theme.colorScheme.primaryContainer
                : Colors.transparent,
            foregroundColor: iconColor,
          ),
          onPressed: selected && hasSettings
              ? () => _showPhoneToolSettings(context)
              : () {
                  if (defaultTargetPlatform == TargetPlatform.iOS) {
                    HapticFeedback.selectionClick();
                  }
                  ctrl.setTool(tool);
                },
          onLongPress: selectAndOpenSettings,
        ),
      ),
    );
  }

  Future<void> _showPhoneMore(BuildContext context) async {
    final selection = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final height = MediaQuery.sizeOf(sheetContext).height;
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: height * 0.78),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              children: [
                Text('ツールと操作', style: theme.textTheme.titleLarge),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _phoneActionChip(
                      sheetContext,
                      icon: Icons.undo_rounded,
                      label: '元に戻す',
                      value: _PhonePaletteAction.undo,
                      enabled: ctrl.canUndo,
                    ),
                    _phoneActionChip(
                      sheetContext,
                      icon: Icons.tune,
                      label: '色と太さ',
                      value: _PhonePaletteAction.settings,
                      enabled: _toolHasSettings(ctrl.tool),
                    ),
                    _phoneActionChip(
                      sheetContext,
                      icon: CupertinoIcons.text_bubble,
                      label: 'AI',
                      value: _PhonePaletteAction.ai,
                      enabled: onShowAi != null,
                    ),
                    _phoneActionChip(
                      sheetContext,
                      icon: LucideIcons.highlighter300,
                      label: aiStickerSuggesting ? '付箋を解析中' : 'AI付箋提案',
                      value: _PhonePaletteAction.suggestStickers,
                      enabled:
                          onSuggestStickers != null && !aiStickerSuggesting,
                    ),
                    _phoneActionChip(
                      sheetContext,
                      icon: Icons.note_add_outlined,
                      label: 'ページ追加',
                      value: _PhonePaletteAction.addPage,
                      enabled: onAddPage != null,
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Text('描画・選択', style: theme.textTheme.titleMedium),
                const SizedBox(height: 6),
                _phoneToolTile(
                  sheetContext,
                  tool: EditorTool.lasso,
                  icon: Icons.gesture,
                  label: '投げ縄選択',
                ),
                _phoneToolTile(
                  sheetContext,
                  tool: EditorTool.shape,
                  icon: Icons.category_outlined,
                  label: '図形',
                ),
                _phoneToolTile(
                  sheetContext,
                  tool: EditorTool.ruler,
                  icon: Icons.straighten,
                  label: '角度定規',
                ),
                const SizedBox(height: 12),
                Text('ページに挿入', style: theme.textTheme.titleMedium),
                const SizedBox(height: 6),
                _phoneToolTile(
                  sheetContext,
                  tool: EditorTool.text,
                  icon: Icons.text_fields,
                  label: 'テキスト',
                ),
                _phoneToolTile(
                  sheetContext,
                  tool: EditorTool.image,
                  icon: Icons.add_photo_alternate_outlined,
                  label: '写真・図',
                ),
                _phoneToolTile(
                  sheetContext,
                  tool: EditorTool.sticker,
                  icon: Icons.sticky_note_2_outlined,
                  label: '暗記付箋',
                ),
                _phoneToolTile(
                  sheetContext,
                  tool: EditorTool.question,
                  icon: Icons.help_outline,
                  label: 'あとで質問',
                ),
                if (defaultTargetPlatform == TargetPlatform.iOS) ...[
                  const Divider(height: 28),
                  Text('Apple Pencil', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 4),
                  AnimatedBuilder(
                    animation: ctrl.shell,
                    builder: (context, _) => SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      secondary: Icon(
                        ctrl.palmRejectionActive
                            ? Icons.back_hand
                            : Icons.back_hand_outlined,
                      ),
                      title: const Text('Apple Pencil使用中は指で描画しない'),
                      subtitle: Text(
                        ctrl.palmRejectionActive
                            ? '有効：指はスクロール・ズームにだけ使います'
                            : ctrl.palmRejectionEnabled
                                ? 'Apple Pencilを検出すると自動で有効になります'
                                : '指でも線を描けます',
                      ),
                      value: ctrl.palmRejectionEnabled,
                      onChanged: (enabled) {
                        if (enabled != ctrl.palmRejectionEnabled) {
                          ctrl.togglePalmRejection();
                        }
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
    if (!context.mounted || selection == null) return;
    if (selection is EditorTool) {
      _selectTool(context, selection);
      return;
    }
    switch (selection) {
      case _PhonePaletteAction.undo:
        if (ctrl.canUndo) ctrl.undo();
      case _PhonePaletteAction.settings:
        await _showPhoneToolSettings(context);
      case _PhonePaletteAction.ai:
        onShowAi?.call();
      case _PhonePaletteAction.addPage:
        onAddPage?.call();
      case _PhonePaletteAction.suggestStickers:
        onSuggestStickers?.call();
      case _PhonePaletteAction.pasteImage:
        ctrl.pasteImageNote(ctrl.currentPage);
      case _PhonePaletteAction.lassoSettings:
        await LassoSettings.show(context, ctrl: ctrl);
    }
  }

  Widget _phoneActionChip(
    BuildContext context, {
    required IconData icon,
    required String label,
    required _PhonePaletteAction value,
    required bool enabled,
  }) {
    return ActionChip(
      avatar: Icon(icon, size: 18),
      label: Text(label),
      onPressed: enabled ? () => Navigator.pop(context, value) : null,
    );
  }

  Widget _phoneToolTile(
    BuildContext context, {
    required EditorTool tool,
    required IconData icon,
    required String label,
  }) {
    final selected = ctrl.tool == tool;
    return ListTile(
      leading: Icon(icon),
      title: Text(label),
      trailing: selected ? const Icon(Icons.check_rounded) : null,
      selected: selected,
      // 選ばれている投げ縄をもう一度押すと、形と選ぶものの設定を出す。
      onTap: () => Navigator.pop(
          context,
          selected && tool == EditorTool.lasso
              ? _PhonePaletteAction.lassoSettings
              : tool),
    );
  }

  bool _toolHasSettings(EditorTool tool) =>
      isDrawingTool(tool) ||
      tool == EditorTool.eraser ||
      tool == EditorTool.shape ||
      tool == EditorTool.ruler ||
      tool == EditorTool.sticker;

  Future<void> _showPhoneToolSettings(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: AnimatedBuilder(
          animation: ctrl.shell,
          builder: (context, _) {
            final theme = Theme.of(context);
            final showColors = isDrawingTool(ctrl.tool) ||
                ctrl.tool == EditorTool.sticker ||
                ctrl.tool == EditorTool.shape ||
                ctrl.tool == EditorTool.ruler;
            final showWidth = showColors || ctrl.tool == EditorTool.eraser;
            final palette = switch (ctrl.tool) {
              EditorTool.marker => markerColors,
              EditorTool.sticker => stickerColors,
              _ => penColors,
            };
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('ツール設定', style: theme.textTheme.titleLarge),
                  if (showColors) ...[
                    const SizedBox(height: 18),
                    Text('色', style: theme.textTheme.labelLarge),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final color in palette) _colorButton(theme, color),
                      ],
                    ),
                  ],
                  if (showWidth) ...[
                    const SizedBox(height: 12),
                    Text('太さ', style: theme.textTheme.labelLarge),
                    const SizedBox(height: 2),
                    SizedBox(
                      width: double.infinity,
                      child: _widthSlider(theme),
                    ),
                  ],
                  if (isDrawingTool(ctrl.tool)) ...[
                    const SizedBox(height: 18),
                    PenStyleSettings(ctrl: ctrl),
                  ],
                  if (ctrl.tool == EditorTool.eraser) ...[
                    const SizedBox(height: 12),
                    EraserSettings(ctrl: ctrl),
                  ],
                  if (ctrl.tool == EditorTool.shape) ...[
                    const SizedBox(height: 18),
                    Text('図形', style: theme.textTheme.labelLarge),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        ChoiceChip(
                          avatar: const Icon(Icons.auto_fix_high, size: 18),
                          label: const Text('自動'),
                          tooltip: '手で描いた形を図形に直す',
                          selected: ctrl.shapeAuto,
                          onSelected: (_) => ctrl.setShapeAuto(),
                        ),
                        for (final (shape, icon, tooltip) in const [
                          (StrokeShape.line, Icons.horizontal_rule, '直線'),
                          (
                            StrokeShape.rectangle,
                            Icons.rectangle_outlined,
                            '四角'
                          ),
                          (StrokeShape.ellipse, Icons.circle_outlined, '円・楕円'),
                          (StrokeShape.arrow, Icons.arrow_forward, '矢印'),
                          (StrokeShape.triangle, Icons.change_history, '三角定規'),
                          (StrokeShape.axes, Icons.grid_3x3, '座標軸'),
                        ])
                          ChoiceChip(
                            avatar: Icon(icon, size: 18),
                            label: Text(tooltip),
                            selected:
                                !ctrl.shapeAuto && ctrl.shapeTool == shape,
                            onSelected: (_) => ctrl.setShapeTool(shape),
                          ),
                      ],
                    ),
                  ],
                  if (ctrl.tool == EditorTool.ruler) ...[
                    const SizedBox(height: 18),
                    Text('角度', style: theme.textTheme.labelLarge),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final angle in const [0, 15, 30, 45, 60, 90])
                          ChoiceChip(
                            label: Text('$angle°'),
                            selected: ctrl.rulerAngleDegrees == angle,
                            onSelected: (_) =>
                                ctrl.setRulerAngle(angle.toDouble()),
                          ),
                      ],
                    ),
                  ],
                  if (ctrl.tool == EditorTool.sticker &&
                      onSuggestStickers != null)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: aiStickerSuggesting
                          ? const SizedBox.square(
                              dimension: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(LucideIcons.highlighter300),
                      title: Text(aiStickerSuggesting
                          ? 'AIがページを解析中…'
                          : 'AIに暗記付箋の場所を提案してもらう'),
                      subtitle: const Text('重要語句や答えを隠す位置を自動で探します'),
                      onTap: aiStickerSuggesting
                          ? null
                          : () {
                              Navigator.pop(context);
                              onSuggestStickers?.call();
                            },
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _glassSurface(
    ThemeData theme, {
    required double borderRadius,
    required Widget child,
    double elevation = 7,
  }) {
    return Material(
      elevation: elevation,
      shadowColor: Colors.black.withValues(alpha: 0.24),
      color: theme.colorScheme.surface.withValues(alpha: 0.94),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(borderRadius),
        side: BorderSide(
          color: theme.brightness == Brightness.dark
              ? Colors.white.withValues(alpha: 0.18)
              : Colors.white.withValues(alpha: 0.72),
          width: 0.7,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }

  List<Widget> _primaryTools(ThemeData theme, bool expanded) {
    // ペンケースのレール表示のときは、この下の帯自体を出さない(Apple Pencilの切り替えは
    // 「その他」→書き込み の設定にある)。
    final items = <Widget>[
      _toolButton(
        theme,
        tool: EditorTool.view,
        icon: Icons.pan_tool_alt_outlined,
        tooltip: '表示・ズーム',
      ),
      _toolButton(
        theme,
        tool: EditorTool.pen,
        icon: Icons.edit_rounded,
        tooltip: 'ペン',
        accent: Color(ctrl.penColor),
      ),
    ];
    items.addAll([
      _toolButton(
        theme,
        tool: EditorTool.eraser,
        icon: Icons.cleaning_services_outlined,
        tooltip: '消しゴム',
      ),
      _toolButton(
        theme,
        tool: EditorTool.lasso,
        icon: Icons.gesture,
        tooltip: '投げ縄選択',
      ),
    ]);
    if (expanded) {
      items.addAll([
        _toolButton(
          theme,
          tool: EditorTool.shape,
          icon: Icons.category_outlined,
          tooltip: '図形',
        ),
        _toolButton(
          theme,
          tool: EditorTool.ruler,
          icon: Icons.straighten,
          tooltip: '角度定規',
        ),
      ]);
    } else {
      items.add(_moreDrawingTools(theme));
    }
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      items.add(_palmRejection());
    }
    items.add(_insertTools(theme));
    return items;
  }

  Widget _palmRejection() => IconButton(
        tooltip: ctrl.palmRejectionActive
            ? '手のひら誤操作防止: ON'
            : ctrl.palmRejectionEnabled
                ? '手のひら誤操作防止: Pencil待機中'
                : '手のひら誤操作防止: OFF',
        isSelected: ctrl.palmRejectionEnabled,
        selectedIcon: const Icon(Icons.back_hand),
        icon: const Icon(Icons.back_hand_outlined),
        onPressed: ctrl.togglePalmRejection,
      );

  Widget _toolButton(
    ThemeData theme, {
    required EditorTool tool,
    required IconData icon,
    required String tooltip,
    Color? accent,
  }) {
    final selected = ctrl.tool == tool;
    final iconColor = selected
        ? theme.colorScheme.onPrimaryContainer
        : theme.colorScheme.onSurfaceVariant;
    Widget toolIcon() => accent == null
        ? Icon(icon, color: iconColor)
        : _InkToolIcon(
            key: ValueKey('ink-tool-${tool.name}'),
            icon: icon,
            inkColor: accent,
            iconColor: iconColor,
          );
    return TweenAnimationBuilder<double>(
      tween: Tween(end: selected ? 1 : 0),
      duration: const Duration(milliseconds: 230),
      curve: Motion.settle,
      builder: (context, value, child) => Transform.translate(
        offset: Offset(0, -3.5 * value),
        child: Transform.scale(scale: 1 + 0.08 * value, child: child),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Builder(
          builder: (context) {
            // 長押し・右クリック: 選ばれていなくても、そのツールを選ぶ(投げ縄は設定も出す)。
            void selectAndOpenSettings() {
              ctrl.setTool(tool);
              if (tool == EditorTool.lasso) {
                LassoSettings.show(context,
                    ctrl: ctrl, anchor: globalRectOf(context));
              }
            }

            return SecondaryClickRegion(
              onMenu: (_) => selectAndOpenSettings(),
              child: IconButton(
                tooltip: tooltip,
                isSelected: selected,
                selectedIcon: toolIcon(),
                icon: toolIcon(),
                style: IconButton.styleFrom(
                  minimumSize: const Size(46, 46),
                  backgroundColor: selected
                      ? theme.colorScheme.primaryContainer
                      : Colors.transparent,
                  foregroundColor: iconColor,
                ),
                onPressed: selected && tool == EditorTool.lasso
                    // 選ばれている投げ縄をもう一度押すと、形と選ぶものの設定を出す。
                    ? () => LassoSettings.show(context,
                        ctrl: ctrl, anchor: globalRectOf(context))
                    : () {
                        if (defaultTargetPlatform == TargetPlatform.iOS) {
                          HapticFeedback.selectionClick();
                        }
                        ctrl.setTool(tool);
                      },
                onLongPress: selectAndOpenSettings,
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _moreDrawingTools(ThemeData theme) {
    final selected = const {
      EditorTool.shape,
      EditorTool.ruler,
    }.contains(ctrl.tool);
    return PopupMenuButton<EditorTool>(
      tooltip: 'その他の描画ツール',
      icon: Icon(
        Icons.more_horiz,
        color: selected
            ? theme.colorScheme.primary
            : theme.colorScheme.onSurfaceVariant,
      ),
      onSelected: ctrl.setTool,
      itemBuilder: (context) => const [
        PopupMenuItem(
          value: EditorTool.shape,
          child: _PaletteMenuRow(icon: Icons.category_outlined, label: '図形'),
        ),
        PopupMenuItem(
          value: EditorTool.ruler,
          child: _PaletteMenuRow(icon: Icons.straighten, label: '角度定規'),
        ),
      ],
    );
  }

  Widget _insertTools(ThemeData theme) {
    final selected = const {
      EditorTool.text,
      EditorTool.image,
      EditorTool.sticker,
      EditorTool.question,
    }.contains(ctrl.tool);
    return Builder(
        builder: (buttonContext) => PopupMenuButton<EditorTool>(
              tooltip: 'ページに挿入',
              icon: Icon(
                Icons.add_circle_outline,
                color: selected
                    ? theme.colorScheme.primary
                    : theme.colorScheme.onSurfaceVariant,
              ),
              onSelected: (tool) => _selectTool(buttonContext, tool),
              itemBuilder: (context) => const [
                PopupMenuItem(
                  value: EditorTool.text,
                  child:
                      _PaletteMenuRow(icon: Icons.text_fields, label: 'テキスト'),
                ),
                PopupMenuItem(
                  value: EditorTool.image,
                  child: _PaletteMenuRow(
                    icon: Icons.add_photo_alternate_outlined,
                    label: '写真・図',
                  ),
                ),
                PopupMenuItem(
                  value: EditorTool.sticker,
                  child: _PaletteMenuRow(
                    icon: Icons.sticky_note_2_outlined,
                    label: '暗記付箋',
                  ),
                ),
                PopupMenuItem(
                  value: EditorTool.question,
                  child:
                      _PaletteMenuRow(icon: Icons.help_outline, label: 'あとで質問'),
                ),
              ],
            ));
  }

  Widget _contextControls(ThemeData theme) {
    final showColors = isDrawingTool(ctrl.tool) ||
        ctrl.tool == EditorTool.sticker ||
        ctrl.tool == EditorTool.shape ||
        ctrl.tool == EditorTool.ruler;
    final showWidth = showColors || ctrl.tool == EditorTool.eraser;
    final palette = switch (ctrl.tool) {
      EditorTool.marker => markerColors,
      EditorTool.sticker => stickerColors,
      _ => penColors,
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showColors)
          for (final color in palette) _colorButton(theme, color),
        if (showColors && showWidth) _smallDivider(theme),
        if (showWidth) _widthSlider(theme),
        if (isDrawingTool(ctrl.tool))
          Builder(
            builder: (context) => IconButton(
              tooltip: 'ペン設定',
              icon: const Icon(Icons.tune),
              onPressed: () => PenStyleSettings.show(context, ctrl),
            ),
          ),
        if (ctrl.tool == EditorTool.eraser) ...[
          _smallDivider(theme),
          for (final type in EraserType.values) ...[
            Tooltip(
              message: EraserSettings.typeHelp(type),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => ctrl.setEraserType(type),
                child: Container(
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: ctrl.eraserType == type
                        ? theme.colorScheme.primary.withValues(alpha: 0.16)
                        : theme.colorScheme.onSurface.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Text(
                    EraserSettings.typeLabel(type),
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: ctrl.eraserType == type
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: ctrl.eraserType == type
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurface,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 5),
          ],
        ],
        if (ctrl.tool == EditorTool.shape) ...[
          _smallDivider(theme),
          IconButton(
            tooltip: '自動(手で描いた形を図形に直す)',
            isSelected: ctrl.shapeAuto,
            selectedIcon: const Icon(Icons.auto_fix_high),
            icon: const Icon(Icons.auto_fix_high),
            onPressed: ctrl.setShapeAuto,
          ),
          for (final (shape, icon, tooltip) in const [
            (StrokeShape.line, Icons.horizontal_rule, '直線'),
            (StrokeShape.rectangle, Icons.rectangle_outlined, '四角'),
            (StrokeShape.ellipse, Icons.circle_outlined, '円・楕円'),
            (StrokeShape.arrow, Icons.arrow_forward, '矢印'),
            (StrokeShape.triangle, Icons.change_history, '三角定規'),
            (StrokeShape.axes, Icons.grid_3x3, '座標軸'),
          ])
            IconButton(
              tooltip: tooltip,
              isSelected: !ctrl.shapeAuto && ctrl.shapeTool == shape,
              selectedIcon: Icon(icon),
              icon: Icon(icon),
              onPressed: () => ctrl.setShapeTool(shape),
            ),
        ],
        if (ctrl.tool == EditorTool.ruler) ...[
          _smallDivider(theme),
          for (final angle in const [0, 15, 30, 45, 60, 90])
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: ChoiceChip(
                label: Text('$angle°'),
                selected: ctrl.rulerAngleDegrees == angle,
                onSelected: (_) => ctrl.setRulerAngle(angle.toDouble()),
              ),
            ),
        ],
        if (ctrl.tool == EditorTool.sticker && onSuggestStickers != null) ...[
          _smallDivider(theme),
          FilledButton.tonalIcon(
            icon: aiStickerSuggesting
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(LucideIcons.highlighter300),
            label: Text(aiStickerSuggesting ? 'AIが解析中…' : 'AIで付箋位置を提案'),
            onPressed: aiStickerSuggesting ? null : onSuggestStickers,
          ),
        ],
      ],
    );
  }

  Widget _colorButton(ThemeData theme, int color) {
    final selected = ctrl.currentColor == color;
    return Tooltip(
      message: '色を選択',
      child: InkResponse(
        radius: 22,
        onTap: () => ctrl.setColor(color),
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: AnimatedContainer(
              duration: Motion.medium,
              curve: Motion.settle,
              width: selected ? 28 : 24,
              height: selected ? 28 : 24,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Color(color),
                border: Border.all(
                  color: selected
                      ? theme.colorScheme.onSurface
                      : Colors.black.withValues(alpha: 0.20),
                  width: selected ? 2.5 : 1,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _widthSlider(ThemeData theme) {
    Widget dot(double size) => Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        dot(3),
        SizedBox(
          width: 128,
          child: SliderTheme(
            data: SliderThemeData(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              activeTrackColor: theme.colorScheme.primary,
              inactiveTrackColor: theme.colorScheme.surfaceContainerHighest,
              thumbColor: theme.colorScheme.primary,
            ),
            child: Slider(
              value: ctrl.widthFactor.clamp(0.25, 2.5),
              min: 0.25,
              max: 2.5,
              onChanged: ctrl.setWidthFactor,
            ),
          ),
        ),
        dot(12),
      ],
    );
  }

  Widget _pageControl(ThemeData theme) {
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '前のページ',
            style: IconButton.styleFrom(
              minimumSize: const Size(44, 44),
              padding: EdgeInsets.zero,
            ),
            icon: const Icon(Icons.chevron_left),
            onPressed: onPrevPage,
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 34),
            child: Text(
              '${ctrl.pageIndex + 1}/${ctrl.doc.pages.length}',
              textAlign: TextAlign.center,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          IconButton(
            tooltip: '次のページ',
            style: IconButton.styleFrom(
              minimumSize: const Size(44, 44),
              padding: EdgeInsets.zero,
            ),
            icon: const Icon(Icons.chevron_right),
            onPressed: onNextPage,
          ),
        ],
      ),
    );
  }

  Widget _compactPageControl(ThemeData theme) {
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '前のページ',
            constraints: const BoxConstraints.tightFor(width: 44, height: 44),
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.chevron_left),
            onPressed: onPrevPage,
          ),
          IconButton(
            tooltip: '次のページ',
            constraints: const BoxConstraints.tightFor(width: 44, height: 44),
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.chevron_right),
            onPressed: onNextPage,
          ),
        ],
      ),
    );
  }

  Widget _divider(ThemeData theme) => Container(
        width: 1,
        height: 28,
        margin: const EdgeInsets.symmetric(horizontal: 4),
        color: theme.colorScheme.outlineVariant,
      );

  Widget _smallDivider(ThemeData theme) => Container(
        width: 1,
        height: 26,
        margin: const EdgeInsets.symmetric(horizontal: 8),
        color: theme.colorScheme.outlineVariant,
      );
}

/// ツール本体は背景と必ず区別できる色で描き、実際のインク色は
/// 縁取り付きの色見本で示す。黒インク×ダーク背景でもペンを見失わない。
class _InkToolIcon extends StatelessWidget {
  const _InkToolIcon({
    super.key,
    required this.icon,
    required this.inkColor,
    required this.iconColor,
  });

  final IconData icon;
  final Color inkColor;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 28,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Icon(icon, size: 24, color: iconColor),
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              key: const ValueKey('ink-color-swatch'),
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: inkColor,
                shape: BoxShape.circle,
                border: Border.all(color: iconColor, width: 1.4),
                boxShadow: [
                  BoxShadow(
                    color: Theme.of(context)
                        .colorScheme
                        .surface
                        .withValues(alpha: 0.75),
                    blurRadius: 1.5,
                    spreadRadius: 0.8,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PaletteMenuRow extends StatelessWidget {
  const _PaletteMenuRow({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 12),
          Text(label),
        ],
      );
}

enum _PhonePaletteAction {
  undo,
  settings,
  ai,
  addPage,
  suggestStickers,
  pasteImage,
  lassoSettings,
}
