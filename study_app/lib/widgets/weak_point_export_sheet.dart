import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/export_service.dart';

/// 苦手分析エクスポートの結果を表示するシート。
/// Claude.ai は無料の範囲で画像添付に対応しているため、
/// 「フォルダを開く→画像をドラッグ&ドロップ→プロンプトを貼り付け」という
/// 手動連携を前提にした案内を表示する。
class WeakPointExportSheet extends StatelessWidget {
  const WeakPointExportSheet({super.key, required this.export});

  final WeakPointExport export;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('苦手分析データを書き出しました', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(
              '${export.imageCount}枚の画像とプロンプトをフォルダに保存しました。'
              'Claude.ai(無料)を開いて、画像をドラッグ&ドロップし、'
              '下のプロンプトを貼り付けると類似問題を作ってもらえます。',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.outline),
            ),
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  const Icon(Icons.folder_outlined, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      export.folderPath,
                      style: theme.textTheme.bodySmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed: () => Process.run('open', [export.folderPath]),
                    child: const Text('Finderで開く'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('プロンプト', style: theme.textTheme.labelLarge),
                TextButton.icon(
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('コピー'),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: export.prompt));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('プロンプトをコピーしました')),
                    );
                  },
                ),
              ],
            ),
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 160),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: SingleChildScrollView(
                child: Text(export.prompt, style: theme.textTheme.bodySmall),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('閉じる'),
                ),
                const Spacer(),
                FilledButton.icon(
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('Claude.aiを開く'),
                  onPressed: () => Process.run('open', ['https://claude.ai']),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
