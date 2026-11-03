import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/models.dart';

/// 画面右側に常時表示するAI機能パネル。4択問題・記述問題・学習ガイド・チャットを
/// タブで切り替える(各セクションが縦に並ぶ形だと項目数が増えるほど窮屈になるため)。
class AiSidebar extends StatelessWidget {
  const AiSidebar({
    super.key,
    required this.batches,
    required this.generating,
    required this.canGenerate,
    required this.onGenerate,
    required this.onOpenBatch,
    required this.onDeleteBatch,
    required this.writtenBatches,
    required this.writtenGenerating,
    required this.onGenerateWritten,
    required this.onOpenWrittenBatch,
    required this.onDeleteWrittenBatch,
    required this.studyGuides,
    required this.studyGuideGenerating,
    required this.onGenerateStudyGuide,
    required this.onOpenStudyGuide,
    required this.onDeleteStudyGuide,
    required this.chatHistory,
    required this.onOpenChat,
    this.onClose,
  });

  final List<AiQuizBatch> batches;
  final bool generating;
  final bool canGenerate;
  final VoidCallback onGenerate;
  final ValueChanged<AiQuizBatch> onOpenBatch;
  final ValueChanged<AiQuizBatch> onDeleteBatch;

  final List<AiWrittenBatch> writtenBatches;
  final bool writtenGenerating;
  final VoidCallback onGenerateWritten;
  final ValueChanged<AiWrittenBatch> onOpenWrittenBatch;
  final ValueChanged<AiWrittenBatch> onDeleteWrittenBatch;

  final List<StudyGuide> studyGuides;
  final bool studyGuideGenerating;
  final VoidCallback onGenerateStudyGuide;
  final ValueChanged<StudyGuide> onOpenStudyGuide;
  final ValueChanged<StudyGuide> onDeleteStudyGuide;

  final List<ChatMessage> chatHistory;
  final VoidCallback onOpenChat;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: DefaultTabController(
        length: 4,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 52,
              child: Padding(
                padding: const EdgeInsets.only(left: 16, right: 6),
                child: Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color:
                            theme.colorScheme.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Icon(
                        CupertinoIcons.text_bubble,
                        size: 17,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '学習アシスタント',
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                    if (onClose != null)
                      IconButton(
                        tooltip: '閉じる',
                        icon: const Icon(CupertinoIcons.xmark, size: 17),
                        onPressed: onClose,
                      ),
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            TabBar(
              tabAlignment: TabAlignment.start,
              isScrollable: true,
              labelStyle: theme.textTheme.labelMedium,
              tabs: const [
                Tab(
                    icon: Icon(CupertinoIcons.list_bullet, size: 18),
                    text: '4択'),
                Tab(icon: Icon(Icons.edit_note, size: 18), text: '記述'),
                Tab(
                    icon: Icon(Icons.menu_book_outlined, size: 18),
                    text: '学習ガイド'),
                Tab(
                    icon: Icon(Icons.chat_bubble_outline, size: 18),
                    text: 'チャット'),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _QuizTab(
                    batches: batches,
                    generating: generating,
                    canGenerate: canGenerate,
                    onGenerate: onGenerate,
                    onOpenBatch: onOpenBatch,
                    onDeleteBatch: onDeleteBatch,
                  ),
                  _WrittenTab(
                    batches: writtenBatches,
                    generating: writtenGenerating,
                    onGenerate: onGenerateWritten,
                    onOpenBatch: onOpenWrittenBatch,
                    onDeleteBatch: onDeleteWrittenBatch,
                  ),
                  _StudyGuideTab(
                    guides: studyGuides,
                    generating: studyGuideGenerating,
                    onGenerate: onGenerateStudyGuide,
                    onOpen: onOpenStudyGuide,
                    onDelete: onDeleteStudyGuide,
                  ),
                  _ChatTab(history: chatHistory, onOpen: onOpenChat),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GenerateButton extends StatelessWidget {
  const _GenerateButton({
    required this.generating,
    required this.enabled,
    required this.onPressed,
    required this.label,
  });

  final bool generating;
  final bool enabled;
  final VoidCallback onPressed;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: FilledButton.tonalIcon(
        onPressed: (!generating && enabled) ? onPressed : null,
        icon: generating
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.add),
        label: Text(generating ? '作成中(バックグラウンド実行中)...' : label),
      ),
    );
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

class _QuizTab extends StatelessWidget {
  const _QuizTab({
    required this.batches,
    required this.generating,
    required this.canGenerate,
    required this.onGenerate,
    required this.onOpenBatch,
    required this.onDeleteBatch,
  });

  final List<AiQuizBatch> batches;
  final bool generating;
  final bool canGenerate;
  final VoidCallback onGenerate;
  final ValueChanged<AiQuizBatch> onOpenBatch;
  final ValueChanged<AiQuizBatch> onDeleteBatch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GenerateButton(
          generating: generating,
          enabled: canGenerate,
          onPressed: onGenerate,
          label: '類似問題を作る',
        ),
        if (!canGenerate && !generating)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              '苦手な付箋(×がある付箋)ができると作成できます',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Divider(height: 1),
        ),
        Expanded(
          child: batches.isEmpty
              ? const _EmptyHint(text: 'まだAIの問題がありません')
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: batches.length,
                  itemBuilder: (context, i) => _BatchTile(
                    batch: batches[i],
                    onTap: () => onOpenBatch(batches[i]),
                    onDelete: () => onDeleteBatch(batches[i]),
                  ),
                ),
        ),
      ],
    );
  }
}

class _WrittenTab extends StatelessWidget {
  const _WrittenTab({
    required this.batches,
    required this.generating,
    required this.onGenerate,
    required this.onOpenBatch,
    required this.onDeleteBatch,
  });

  final List<AiWrittenBatch> batches;
  final bool generating;
  final VoidCallback onGenerate;
  final ValueChanged<AiWrittenBatch> onOpenBatch;
  final ValueChanged<AiWrittenBatch> onDeleteBatch;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GenerateButton(
          generating: generating,
          enabled: true,
          onPressed: onGenerate,
          label: '記述問題を作る',
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Divider(height: 1),
        ),
        Expanded(
          child: batches.isEmpty
              ? const _EmptyHint(text: 'まだ記述問題がありません')
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: batches.length,
                  itemBuilder: (context, i) => _WrittenBatchTile(
                    batch: batches[i],
                    onTap: () => onOpenBatch(batches[i]),
                    onDelete: () => onDeleteBatch(batches[i]),
                  ),
                ),
        ),
      ],
    );
  }
}

class _StudyGuideTab extends StatelessWidget {
  const _StudyGuideTab({
    required this.guides,
    required this.generating,
    required this.onGenerate,
    required this.onOpen,
    required this.onDelete,
  });

  final List<StudyGuide> guides;
  final bool generating;
  final VoidCallback onGenerate;
  final ValueChanged<StudyGuide> onOpen;
  final ValueChanged<StudyGuide> onDelete;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GenerateButton(
          generating: generating,
          enabled: true,
          onPressed: onGenerate,
          label: '学習ガイドを作る',
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Divider(height: 1),
        ),
        Expanded(
          child: guides.isEmpty
              ? const _EmptyHint(text: 'まだ学習ガイドがありません')
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: guides.length,
                  itemBuilder: (context, i) => _StudyGuideTile(
                    guide: guides[i],
                    onTap: () => onOpen(guides[i]),
                    onDelete: () => onDelete(guides[i]),
                  ),
                ),
        ),
      ],
    );
  }
}

class _ChatTab extends StatelessWidget {
  const _ChatTab({required this.history, required this.onOpen});

  final List<ChatMessage> history;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final last = history.isEmpty ? null : history.last;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: FilledButton.icon(
            onPressed: onOpen,
            icon: const Icon(Icons.chat_bubble_outline),
            label: Text(history.isEmpty ? 'チャットを始める' : 'チャットを続ける'),
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Divider(height: 1),
        ),
        Expanded(
          child: last == null
              ? const _EmptyHint(
                  text: 'プリントの内容についてAIに質問できます\n(出典ページ番号つきで回答します)')
              : Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        last.role == 'user' ? '最後の質問' : '最後の回答',
                        style: theme.textTheme.labelLarge,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        last.text,
                        maxLines: 6,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}

String _formatBatchDate(DateTime dt) {
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  final h = dt.hour.toString().padLeft(2, '0');
  final mi = dt.minute.toString().padLeft(2, '0');
  return '$m/$d $h:$mi';
}

class _BatchTile extends StatelessWidget {
  const _BatchTile({
    required this.batch,
    required this.onTap,
    required this.onDelete,
  });

  final AiQuizBatch batch;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = batch.items.length;
    final answered =
        batch.items.where((it) => it.lastReviewedAt != null).length;
    final weak = batch.items.where((it) => it.wrongCount > 0).length;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _formatBatchDate(batch.createdAt),
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: '削除',
                    icon: const Icon(Icons.delete_outline, size: 18),
                    visualDensity: VisualDensity.compact,
                    onPressed: onDelete,
                  ),
                ],
              ),
              Text(
                '問題数 $total ・ 解答済み $answered ・ 苦手 $weak',
                style: theme.textTheme.bodySmall,
              ),
              if (batch.items.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  batch.items.first.question,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _WrittenBatchTile extends StatelessWidget {
  const _WrittenBatchTile({
    required this.batch,
    required this.onTap,
    required this.onDelete,
  });

  final AiWrittenBatch batch;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = batch.items.length;
    final scored = [
      for (final it in batch.items)
        if (it.score != null) it.score!
    ];
    final avgScoreText = scored.isEmpty
        ? '-'
        : (scored.reduce((a, b) => a + b) / scored.length).round().toString();

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _formatBatchDate(batch.createdAt),
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: '削除',
                    icon: const Icon(Icons.delete_outline, size: 18),
                    visualDensity: VisualDensity.compact,
                    onPressed: onDelete,
                  ),
                ],
              ),
              Text(
                '問題数 $total ・ 解答済み ${scored.length} ・ 平均 $avgScoreText点',
                style: theme.textTheme.bodySmall,
              ),
              if (batch.items.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  batch.items.first.question,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _StudyGuideTile extends StatelessWidget {
  const _StudyGuideTile({
    required this.guide,
    required this.onTap,
    required this.onDelete,
  });

  final StudyGuide guide;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final firstLine = guide.content
        .split('\n')
        .map((l) => l.replaceAll(RegExp(r'^#+\s*'), '').trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => guide.content);

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      guide.scopeLabel,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSecondaryContainer,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _formatBatchDate(guide.createdAt),
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: '削除',
                    icon: const Icon(Icons.delete_outline, size: 18),
                    visualDensity: VisualDensity.compact,
                    onPressed: onDelete,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                firstLine,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
