import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'apple_design.dart';
import 'glass_controls.dart';
import 'liquid_glass.dart';

enum ExportRange { current, all, custom }

enum ExportFormat { pdf, png }

/// 書き出しの操作(共有・印刷・他の端末へ送る・苦手の書き出し)。
enum ExportAction { share, print, raw, weak }

/// 「共有」ポップオーバーで選んだ内容。
class ExportRequest {
  const ExportRequest({
    required this.action,
    required this.pages,
    required this.format,
    required this.annotations,
    required this.background,
  });

  final ExportAction action;

  /// 書き出すページ(0始まりの番号)。
  final List<int> pages;
  final ExportFormat format;
  final bool annotations;
  final bool background;
}

/// 「1-3, 5」のようなページ範囲を、0始まりの番号の並びにする。
/// 範囲外は切り捨て、重複は除く。読めないときはnull。
List<int>? parsePageRange(String text, int pageCount) {
  final result = <int>{};
  final parts = text
      .replaceAll('、', ',')
      .replaceAll('〜', '-')
      .replaceAll('~', '-')
      .replaceAll('ー', '-')
      .split(',')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty);
  for (final part in parts) {
    final m = RegExp(r'^(\d+)(?:\s*-\s*(\d+))?$').firstMatch(part);
    if (m == null) return null;
    var a = int.parse(m.group(1)!);
    var b = m.group(2) == null ? a : int.parse(m.group(2)!);
    if (a > b) (a, b) = (b, a);
    for (var i = a; i <= b; i++) {
      if (i >= 1 && i <= pageCount) result.add(i - 1);
    }
  }
  if (result.isEmpty) return null;
  return result.toList()..sort();
}

/// 上部バーの「共有」ボタンから開く書き出しのポップオーバー
/// (範囲・形式・書き込みを含めるか。共有と印刷)。
class ExportPopover extends StatefulWidget {
  const ExportPopover({
    super.key,
    required this.pageCount,
    required this.currentPage,
    this.hasWeakPoints = false,
  });

  final int pageCount;
  final int currentPage;
  final bool hasWeakPoints;

  static Future<ExportRequest?> show(
    BuildContext context, {
    required Rect anchor,
    required int pageCount,
    required int currentPage,
    bool hasWeakPoints = false,
  }) =>
      showGlassPopover<ExportRequest>(
        context: context,
        anchor: anchor,
        side: AxisDirection.down,
        width: 380,
        fitAnchor: true,
        builder: (_) => ExportPopover(
          pageCount: pageCount,
          currentPage: currentPage,
          hasWeakPoints: hasWeakPoints,
        ),
      );

  @override
  State<ExportPopover> createState() => _ExportPopoverState();
}

class _ExportPopoverState extends State<ExportPopover> {
  ExportRange _range = ExportRange.current;
  ExportFormat _format = ExportFormat.pdf;
  bool _annotations = true;
  bool _background = true;
  final _custom = TextEditingController();

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  List<int>? get _pages => switch (_range) {
        ExportRange.current => [widget.currentPage],
        ExportRange.all => [for (var i = 0; i < widget.pageCount; i++) i],
        ExportRange.custom => parsePageRange(_custom.text, widget.pageCount),
      };

  void _done(ExportAction action) {
    final pages = _pages;
    if (pages == null) return;
    Navigator.pop(
      context,
      ExportRequest(
        action: action,
        pages: pages,
        format: _format,
        annotations: _annotations,
        background: _background,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final valid = _pages != null;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('共有・書き出し',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          Text('範囲', style: AppleDesign.caption(context)),
          const SizedBox(height: 6),
          GlassSegmented<ExportRange>(
            segments: const [
              (ExportRange.current, 'このページ'),
              (ExportRange.all, 'すべて'),
              (ExportRange.custom, 'ページ範囲'),
            ],
            selected: _range,
            onChanged: (v) => setState(() => _range = v),
          ),
          if (_range == ExportRange.custom) ...[
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('export-range-field'),
              controller: _custom,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                isDense: true,
                hintText: '例: 1-3, 5(全${widget.pageCount}ページ)',
                errorText: valid || _custom.text.isEmpty
                    ? null
                    : 'ページの番号を確認してください',
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text('形式', style: AppleDesign.caption(context)),
          const SizedBox(height: 6),
          GlassSegmented<ExportFormat>(
            segments: const [
              (ExportFormat.pdf, 'PDF'),
              (ExportFormat.png, '画像 (PNG)'),
            ],
            selected: _format,
            onChanged: (v) => setState(() => _format = v),
          ),
          const SizedBox(height: 10),
          GlassGroup(children: [
            GlassRow(
              icon: LucideIcons.penLine300,
              label: '書き込みを含める',
              toggle: _annotations,
              onToggle: (v) => setState(() => _annotations = v),
            ),
            GlassRow(
              icon: LucideIcons.image300,
              label: '背景を含める',
              toggle: _background,
              onToggle: (v) => setState(() => _background = v),
            ),
          ]),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  key: const ValueKey('export-share'),
                  onPressed: valid ? () => _done(ExportAction.share) : null,
                  icon: const Icon(LucideIcons.share300, size: 18),
                  label: const Text('共有'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  key: const ValueKey('export-print'),
                  onPressed: valid && _format == ExportFormat.pdf
                      ? () => _done(ExportAction.print)
                      : null,
                  icon: const Icon(LucideIcons.printer300, size: 18),
                  label: const Text('印刷'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          GlassGroup(children: [
            GlassRow(
              icon: LucideIcons.archive300,
              label: '他の端末にノートを送る',
              subtitle: '書き込みも含むzip形式',
              onTap: () => _done(ExportAction.raw),
            ),
            if (widget.hasWeakPoints)
              GlassRow(
                icon: LucideIcons.brain300,
                label: '苦手を書き出す',
                subtitle: 'Claudeに渡せる学習データ',
                onTap: () => _done(ExportAction.weak),
              ),
          ]),
        ],
      ),
    );
  }
}
