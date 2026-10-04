import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/document_controller.dart';
import 'apple_design.dart';

/// Appleメモ風のツールパレット。
/// ペン/マーカー/消しゴムはペンの形のアイコンで並べ、選択中のツールが
/// せり上がる。右側に色・太さ・その他ツール・undo・ページ送りを置く。
class ToolPalette extends StatelessWidget {
  const ToolPalette({
    super.key,
    required this.ctrl,
    required this.onPrevPage,
    required this.onNextPage,
  });

  final DocumentController ctrl;
  final VoidCallback? onPrevPage;
  final VoidCallback? onNextPage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final showColors = isDrawingTool(ctrl.tool) ||
        ctrl.tool == EditorTool.shape ||
        ctrl.tool == EditorTool.ruler;
    // 消しゴムは色は選べないが、太さは調整できる。
    final showWidth = showColors || ctrl.tool == EditorTool.eraser;
    final palette = ctrl.tool == EditorTool.marker ? markerColors : penColors;
    final showPencilControls = defaultTargetPlatform == TargetPlatform.iOS;

    return ColoredBox(
      color: AppleDesign.background(context),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(10, 7, 10, 8),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(22),
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: Material(
              elevation: 10,
              shadowColor: Colors.black.withValues(alpha: 0.22),
              color: theme.colorScheme.surface.withValues(alpha: 0.94),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(22),
                side: BorderSide(
                  color:
                      theme.colorScheme.outlineVariant.withValues(alpha: 0.65),
                  width: 0.5,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: SizedBox(
                height: 64,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      _liftButton(
                        context,
                        tool: EditorTool.view,
                        tooltip: '表示(ズーム/スクロール)',
                        child: _roundIcon(theme, Icons.pan_tool_alt,
                            selected: ctrl.tool == EditorTool.view),
                      ),
                      _liftButton(
                        context,
                        tool: EditorTool.pen,
                        tooltip: 'ペン',
                        child: CustomPaint(
                          size: const Size(30, 52),
                          painter: _PenIconPainter(
                            kind: _PenKind.pen,
                            color: Color(ctrl.penColor),
                            outline: theme.colorScheme.outline,
                          ),
                        ),
                      ),
                      _liftButton(
                        context,
                        tool: EditorTool.pencil,
                        tooltip: '鉛筆',
                        child: CustomPaint(
                          size: const Size(30, 52),
                          painter: _PenIconPainter(
                            kind: _PenKind.pencil,
                            color: Color(ctrl.penColor),
                            outline: theme.colorScheme.outline,
                          ),
                        ),
                      ),
                      _liftButton(
                        context,
                        tool: EditorTool.fountainPen,
                        tooltip: '万年筆',
                        child: CustomPaint(
                          size: const Size(30, 52),
                          painter: _PenIconPainter(
                            kind: _PenKind.fountain,
                            color: Color(ctrl.penColor),
                            outline: theme.colorScheme.outline,
                          ),
                        ),
                      ),
                      _liftButton(
                        context,
                        tool: EditorTool.marker,
                        tooltip: 'マーカー',
                        child: CustomPaint(
                          size: const Size(30, 52),
                          painter: _PenIconPainter(
                            kind: _PenKind.marker,
                            color: Color(ctrl.markerColor),
                            outline: theme.colorScheme.outline,
                          ),
                        ),
                      ),
                      _liftButton(
                        context,
                        tool: EditorTool.eraser,
                        tooltip: '消しゴム',
                        child: CustomPaint(
                          size: const Size(30, 52),
                          painter: _PenIconPainter(
                            kind: _PenKind.eraser,
                            color: const Color(0xFFF48FB1),
                            outline: theme.colorScheme.outline,
                          ),
                        ),
                      ),
                      _liftButton(
                        context,
                        tool: EditorTool.lasso,
                        tooltip: '投げ縄選択',
                        child: _roundIcon(theme, Icons.gesture,
                            selected: ctrl.tool == EditorTool.lasso),
                      ),
                      _liftButton(
                        context,
                        tool: EditorTool.shape,
                        tooltip: '図形',
                        child: _roundIcon(theme, Icons.category_outlined,
                            selected: ctrl.tool == EditorTool.shape),
                      ),
                      _liftButton(
                        context,
                        tool: EditorTool.ruler,
                        tooltip: '角度定規',
                        child: _roundIcon(theme, Icons.straighten,
                            selected: ctrl.tool == EditorTool.ruler),
                      ),
                      if (showPencilControls)
                        IconButton(
                          tooltip: ctrl.palmRejectionActive
                              ? '手のひら誤操作防止: ON'
                              : ctrl.palmRejectionEnabled
                                  ? '手のひら誤操作防止: Pencil待機中'
                                  : '手のひら誤操作防止: OFF',
                          isSelected: ctrl.palmRejectionEnabled,
                          selectedIcon: const Icon(Icons.back_hand),
                          icon: const Icon(Icons.back_hand_outlined),
                          style: IconButton.styleFrom(
                            backgroundColor: ctrl.palmRejectionActive
                                ? theme.colorScheme.primaryContainer
                                : null,
                            foregroundColor: ctrl.palmRejectionActive
                                ? theme.colorScheme.onPrimaryContainer
                                : null,
                          ),
                          onPressed: ctrl.togglePalmRejection,
                        ),
                      if (showColors) ...[
                        const SizedBox(width: 10),
                        for (final c in palette)
                          GestureDetector(
                            onTap: () => ctrl.setColor(c),
                            child: Container(
                              width: 24,
                              height: 24,
                              margin: const EdgeInsets.symmetric(horizontal: 3),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Color(c),
                                border: Border.all(
                                  color: ctrl.currentColor == c
                                      ? theme.colorScheme.onSurface
                                      : Colors.black26,
                                  width: ctrl.currentColor == c ? 2.5 : 1,
                                ),
                              ),
                            ),
                          ),
                      ],
                      if (showWidth) ...[
                        const SizedBox(width: 8),
                        _widthSlider(theme),
                      ],
                      if (ctrl.tool == EditorTool.eraser) ...[
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: const Text('ストローク'),
                          tooltip: '触れた線をまるごと消す',
                          selected: !ctrl.partialEraser,
                          onSelected: (_) => ctrl.setPartialEraser(false),
                        ),
                        const SizedBox(width: 4),
                        ChoiceChip(
                          label: const Text('部分'),
                          tooltip: '触れた部分だけ削る',
                          selected: ctrl.partialEraser,
                          onSelected: (_) => ctrl.setPartialEraser(true),
                        ),
                      ],
                      if (ctrl.tool == EditorTool.shape) ...[
                        const SizedBox(width: 8),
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
                          IconButton(
                            tooltip: tooltip,
                            isSelected: ctrl.shapeTool == shape,
                            selectedIcon: Icon(icon),
                            icon: Icon(icon),
                            onPressed: () => ctrl.setShapeTool(shape),
                          ),
                      ],
                      if (ctrl.tool == EditorTool.ruler) ...[
                        const SizedBox(width: 8),
                        for (final angle in const [0, 15, 30, 45, 60, 90])
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 2),
                            child: ChoiceChip(
                              label: Text('$angle°'),
                              selected: ctrl.rulerAngleDegrees == angle,
                              onSelected: (_) =>
                                  ctrl.setRulerAngle(angle.toDouble()),
                            ),
                          ),
                      ],
                      if (ctrl.tool == EditorTool.image &&
                          ctrl.hasCopiedImageNote)
                        IconButton(
                          tooltip: 'コピーした画像を貼り付け',
                          icon: const Icon(Icons.content_paste),
                          onPressed: ctrl.currentPage.layerSettings
                                      .isVisible(PageLayer.images) &&
                                  !ctrl.currentPage.layerSettings
                                      .isLocked(PageLayer.images)
                              ? () => ctrl.pasteImageNote(ctrl.currentPage)
                              : null,
                        ),
                      const SizedBox(width: 6),
                      _dividerDot(theme),
                      for (final (tool, icon, tooltip) in const [
                        (EditorTool.text, Icons.text_fields, 'テキスト'),
                        (
                          EditorTool.image,
                          Icons.add_photo_alternate,
                          '写真/図を挿入'
                        ),
                        (EditorTool.sticker, Icons.sticky_note_2, '暗記付箋'),
                        (EditorTool.question, Icons.help_outline, 'あとで質問'),
                      ])
                        Tooltip(
                          message: tooltip,
                          child: GestureDetector(
                            onTap: () => ctrl.setTool(tool),
                            child: _roundIcon(theme, icon,
                                selected: ctrl.tool == tool),
                          ),
                        ),
                      _dividerDot(theme),
                      IconButton(
                        tooltip: '元に戻す',
                        icon: const Icon(Icons.undo),
                        onPressed: ctrl.canUndo ? ctrl.undo : null,
                      ),
                      const SizedBox(width: 6),
                      IconButton(
                        icon: const Icon(Icons.chevron_left),
                        onPressed: onPrevPage,
                      ),
                      Text('${ctrl.pageIndex + 1} / ${ctrl.doc.pages.length}'),
                      IconButton(
                        icon: const Icon(Icons.chevron_right),
                        onPressed: onNextPage,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 太さの無段階スライダー。両端の点が細い/太いを示す。
  /// 0.25(既存の最小0.6よりさらに細い)〜2.5の範囲で連続的に選べる。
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
          width: 140,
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

  /// 選択中のツールがせり上がるボタン(Appleメモの挙動)。
  Widget _liftButton(
    BuildContext context, {
    required EditorTool tool,
    required String tooltip,
    required Widget child,
  }) {
    final selected = ctrl.tool == tool;
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: () => ctrl.setTool(tool),
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: AnimatedSlide(
            offset: selected ? const Offset(0, -0.10) : const Offset(0, 0.06),
            duration: Motion.fast,
            curve: Motion.enter,
            child: child,
          ),
        ),
      ),
    );
  }

  Widget _roundIcon(ThemeData theme, IconData icon, {required bool selected}) {
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected
            ? theme.colorScheme.primaryContainer
            : theme.colorScheme.surfaceContainerHighest,
      ),
      child: Icon(
        icon,
        size: 20,
        color: selected
            ? theme.colorScheme.onPrimaryContainer
            : theme.colorScheme.onSurfaceVariant,
      ),
    );
  }

  Widget _dividerDot(ThemeData theme) => Container(
        width: 1,
        height: 32,
        margin: const EdgeInsets.symmetric(horizontal: 8),
        color: theme.colorScheme.outlineVariant,
      );
}

enum _PenKind { pen, pencil, fountain, marker, eraser }

/// ペン・マーカー・消しゴムの形を描く(Appleメモのツール絵風)。
/// [color]は先端バンド/キャップに使い、現在の色に追従する。
class _PenIconPainter extends CustomPainter {
  _PenIconPainter({
    required this.kind,
    required this.color,
    required this.outline,
  });

  final _PenKind kind;
  final Color color;
  final Color outline;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final bodyPaint = Paint()..color = const Color(0xFFECEDEF);
    final outlinePaint = Paint()
      ..color = outline.withValues(alpha: 0.6)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final colorPaint = Paint()..color = color;

    switch (kind) {
      case _PenKind.pen:
        // 先端(色付きの円錐)
        final tip = Path()
          ..moveTo(w * 0.5, h * 0.02)
          ..lineTo(w * 0.30, h * 0.22)
          ..lineTo(w * 0.70, h * 0.22)
          ..close();
        canvas.drawPath(tip, colorPaint);
        canvas.drawPath(tip, outlinePaint);
        // 色バンド
        final band = Rect.fromLTRB(w * 0.30, h * 0.22, w * 0.70, h * 0.30);
        canvas.drawRect(band, colorPaint);
        canvas.drawRect(band, outlinePaint);
        // 軸
        final body = RRect.fromRectAndRadius(
          Rect.fromLTRB(w * 0.30, h * 0.30, w * 0.70, h * 0.98),
          Radius.circular(w * 0.10),
        );
        canvas.drawRRect(body, bodyPaint);
        canvas.drawRRect(body, outlinePaint);
      case _PenKind.pencil:
        // 削り出した木の円錐(先端)
        final wood = Path()
          ..moveTo(w * 0.5, h * 0.03)
          ..lineTo(w * 0.27, h * 0.30)
          ..lineTo(w * 0.73, h * 0.30)
          ..close();
        canvas.drawPath(wood, Paint()..color = const Color(0xFFE6C495));
        // 芯(現在の色)— 先端に小さく重ねる
        final lead = Path()
          ..moveTo(w * 0.5, h * 0.03)
          ..lineTo(w * 0.425, h * 0.12)
          ..lineTo(w * 0.575, h * 0.12)
          ..close();
        canvas.drawPath(lead, colorPaint);
        canvas.drawPath(wood, outlinePaint);
        // 削り際の波型エッジ(鉛筆削りの跡)
        final sharpenEdge = Path()
          ..moveTo(w * 0.27, h * 0.30)
          ..quadraticBezierTo(w * 0.34, h * 0.265, w * 0.42, h * 0.30)
          ..quadraticBezierTo(w * 0.50, h * 0.335, w * 0.58, h * 0.30)
          ..quadraticBezierTo(w * 0.66, h * 0.265, w * 0.73, h * 0.30);
        canvas.drawPath(
          sharpenEdge,
          Paint()
            ..color = const Color(0xFFC79A62)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2,
        );
        // 六角軸: 中央の面を明るく、両サイドの面を影にして立体感を出す
        final bodyRect = Rect.fromLTRB(w * 0.27, h * 0.30, w * 0.73, h * 0.98);
        canvas.drawRect(bodyRect, Paint()..color = const Color(0xFFFBC02D));
        canvas.drawRect(
          Rect.fromLTRB(w * 0.27, h * 0.30, w * 0.40, h * 0.98),
          Paint()..color = const Color(0xFFF9A825),
        );
        canvas.drawRect(
          Rect.fromLTRB(w * 0.60, h * 0.30, w * 0.73, h * 0.98),
          Paint()..color = const Color(0xFFF57F17).withValues(alpha: 0.75),
        );
        canvas.drawRect(bodyRect, outlinePaint);
      case _PenKind.fountain:
        // 金属ニブ
        final nib = Path()
          ..moveTo(w * 0.5, h * 0.02)
          ..lineTo(w * 0.28, h * 0.30)
          ..lineTo(w * 0.72, h * 0.30)
          ..close();
        canvas.drawPath(nib, Paint()..color = const Color(0xFFCFD8DC));
        canvas.drawPath(nib, outlinePaint);
        // ニブの割れ目
        canvas.drawLine(
          Offset(w * 0.5, h * 0.07),
          Offset(w * 0.5, h * 0.26),
          Paint()
            ..color = outline.withValues(alpha: 0.7)
            ..strokeWidth = 1,
        );
        // 色バンド
        final band = Rect.fromLTRB(w * 0.30, h * 0.30, w * 0.70, h * 0.38);
        canvas.drawRect(band, colorPaint);
        canvas.drawRect(band, outlinePaint);
        // 軸(濃色)
        final fbody = RRect.fromRectAndRadius(
          Rect.fromLTRB(w * 0.30, h * 0.38, w * 0.70, h * 0.98),
          Radius.circular(w * 0.10),
        );
        canvas.drawRRect(fbody, Paint()..color = const Color(0xFF37474F));
        canvas.drawRRect(fbody, outlinePaint);
      case _PenKind.marker:
        // 平たいチゼル先端
        final tip = Path()
          ..moveTo(w * 0.34, h * 0.04)
          ..lineTo(w * 0.66, h * 0.04)
          ..lineTo(w * 0.78, h * 0.22)
          ..lineTo(w * 0.22, h * 0.22)
          ..close();
        canvas.drawPath(tip, colorPaint);
        // キャップ(色付き)
        canvas.drawRect(
            Rect.fromLTRB(w * 0.22, h * 0.22, w * 0.78, h * 0.34), colorPaint);
        // 太い軸
        final body = RRect.fromRectAndRadius(
          Rect.fromLTRB(w * 0.22, h * 0.34, w * 0.78, h * 0.98),
          Radius.circular(w * 0.10),
        );
        canvas.drawRRect(body, bodyPaint);
        canvas.drawRRect(body, outlinePaint);
      case _PenKind.eraser:
        // 上半分がピンクの消しゴムブロック
        final top = RRect.fromRectAndRadius(
          Rect.fromLTRB(w * 0.20, h * 0.16, w * 0.80, h * 0.50),
          Radius.circular(w * 0.14),
        );
        canvas.drawRRect(top, colorPaint);
        final bottom = RRect.fromRectAndRadius(
          Rect.fromLTRB(w * 0.20, h * 0.42, w * 0.80, h * 0.98),
          Radius.circular(w * 0.14),
        );
        canvas.drawRRect(bottom, bodyPaint);
        canvas.drawRRect(bottom, outlinePaint);
    }
  }

  @override
  bool shouldRepaint(_PenIconPainter oldDelegate) =>
      oldDelegate.kind != kind ||
      oldDelegate.color != color ||
      oldDelegate.outline != outline;
}
