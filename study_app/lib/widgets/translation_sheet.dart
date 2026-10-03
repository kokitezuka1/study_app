import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'apple_design.dart';

/// 翻訳の結果を出すシート。訳す先の言語を切り替えると訳し直す。
class TranslationSheet extends StatefulWidget {
  const TranslationSheet({
    super.key,
    required this.title,
    required this.translate,
    this.initialTarget = '日本語',
  });

  final String title;
  final Future<String> Function(String to) translate;
  final String initialTarget;

  static Future<void> show(
    BuildContext context, {
    required String title,
    required Future<String> Function(String to) translate,
    String initialTarget = '日本語',
  }) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (_) => FractionallySizedBox(
          heightFactor: 0.75,
          child: TranslationSheet(
            title: title,
            translate: translate,
            initialTarget: initialTarget,
          ),
        ),
      );

  /// 日本語の文字が多ければ英語へ、そうでなければ日本語へ訳す。
  static String targetFor(String text) {
    final japanese = RegExp(r'[぀-ヿ一-鿿]').allMatches(text).length;
    return japanese > text.length * 0.2 ? '英語' : '日本語';
  }

  @override
  State<TranslationSheet> createState() => _TranslationSheetState();
}

class _TranslationSheetState extends State<TranslationSheet> {
  late String _target = widget.initialTarget;
  String? _result;
  String? _error;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    setState(() {
      _result = null;
      _error = null;
    });
    try {
      final text = await widget.translate(_target);
      if (mounted) setState(() => _result = text);
    } catch (error) {
      if (mounted) setState(() => _error = '翻訳できませんでした: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(widget.title,
                    style: AppleDesign.heading(context).copyWith(fontSize: 20)),
              ),
              if (_result != null)
                IconButton(
                  tooltip: 'コピー',
                  icon: const Icon(LucideIcons.copy300),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: _result!));
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('訳文をコピーしました')),
                    );
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          GlassSegmented<String>(
            segments: const [('日本語', '日本語へ'), ('英語', '英語へ')],
            selected: _target,
            onChanged: (value) {
              if (value == _target) return;
              setState(() => _target = value);
              _run();
            },
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _error != null
                ? Center(child: Text(_error!, textAlign: TextAlign.center))
                : _result == null
                    ? Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 12),
                          Text('Claudeが翻訳しています…',
                              style: AppleDesign.caption(context)),
                        ],
                      )
                    : Markdown(
                        data: _result!,
                        selectable: true,
                        padding: EdgeInsets.zero,
                      ),
          ),
        ],
      ),
    );
  }
}
