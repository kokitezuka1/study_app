import 'package:flutter/material.dart';
import 'apple_design.dart';

/// AIクイズ/フラッシュカード/記述問題を最後まで終えた時に表示する結果画面。
/// クイズ形式・フラッシュカード形式・記述問題のどれからも同じ見た目で使えるように、
/// 進行状態(ラウンドや解答)は呼び出し側のStateが持ち、ここでは結果表示と
/// ボタン操作(やり直し/終了)だけを担当する。問題の型は呼び出し側ごとに違う
/// (AiQuizItem/AiWrittenItem)ため、ジェネリックにして[labelFor]でラベル文字列を作らせる。
class AiQuizResultView<T> extends StatelessWidget {
  const AiQuizResultView({
    super.key,
    required this.total,
    required this.wrongItems,
    required this.labelFor,
    required this.onRetryWrong,
    required this.onRestart,
    required this.onFinish,
  });

  final int total;
  final List<T> wrongItems;
  final String Function(T item) labelFor;
  final VoidCallback onRetryWrong;
  final VoidCallback onRestart;
  final VoidCallback onFinish;

  @override
  Widget build(BuildContext context) {
    final correct = total - wrongItems.length;
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              wrongItems.isEmpty ? Icons.emoji_events : Icons.flag,
              size: 72,
              color: wrongItems.isEmpty
                  ? Colors.amber.shade600
                  : theme.colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text(
              wrongItems.isEmpty ? '全問クリア!' : 'おつかれさま!',
              style: theme.textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            Text('○ $correct / $total',
                style: theme.textTheme.headlineMedium
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 16),
            if (wrongItems.isNotEmpty) ...[
              Text('間違えたところ', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  for (final it in wrongItems)
                    Chip(
                      label: Text(labelFor(it)),
                      backgroundColor: AppleDesign.red.withValues(alpha: 0.12),
                      side: BorderSide(color: AppleDesign.red.withValues(alpha: 0.4)),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 24),
            if (wrongItems.isNotEmpty)
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: onRetryWrong,
                  icon: const Icon(Icons.replay),
                  label: Text('間違えた問題だけもう一度 (${wrongItems.length}問)'),
                  style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16)),
                ),
              ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: onRestart,
                style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16)),
                child: const Text('最初からもう一度'),
              ),
            ),
            const SizedBox(height: 10),
            TextButton(
              onPressed: onFinish,
              child: const Text('終了する'),
            ),
          ],
        ),
      ),
    );
  }
}
