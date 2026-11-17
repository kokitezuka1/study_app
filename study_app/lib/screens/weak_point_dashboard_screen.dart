import 'package:flutter/material.dart';
import '../widgets/apple_design.dart';
import '../widgets/content_width.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../state/library_provider.dart';

class _Bucket {
  int weakStickers = 0;
  int totalStickers = 0;
  int weakAi = 0;
  int totalAi = 0;

  int get weakTotal => weakStickers + weakAi;
}

/// 全ノート横断で、教科別・フォルダ別の苦手数を集計して表示する画面。
class WeakPointDashboardScreen extends StatelessWidget {
  const WeakPointDashboardScreen({super.key});

  Map<String, _Bucket> _aggregate(
      List<StudyDocument> docs, String Function(StudyDocument) keyOf) {
    final map = <String, _Bucket>{};
    for (final doc in docs) {
      final bucket = map.putIfAbsent(keyOf(doc), () => _Bucket());
      for (final page in doc.pages) {
        for (final s in page.stickers) {
          bucket.totalStickers++;
          if (s.wrongCount > 0) bucket.weakStickers++;
        }
      }
      for (final batch in doc.aiQuizBatches) {
        for (final item in batch.items) {
          bucket.totalAi++;
          if (item.wrongCount > 0) bucket.weakAi++;
        }
      }
    }
    return map;
  }

  @override
  Widget build(BuildContext context) {
    final docs = context.watch<LibraryProvider>().documents;
    final bySubject =
        _aggregate(docs, (d) => d.subject.isEmpty ? '教科未設定' : d.subject);
    final byGroup = _aggregate(docs, (d) => d.group.isEmpty ? '未分類' : d.group);

    final totalWeakStickers =
        bySubject.values.fold(0, (sum, b) => sum + b.weakStickers);
    final totalWeakAi = bySubject.values.fold(0, (sum, b) => sum + b.weakAi);

    return Scaffold(
      appBar: AppBar(title: const Text('弱点ダッシュボード')),
      body: ContentWidth(
          child: docs.isEmpty
              ? const Center(child: Text('ノートがまだありません'))
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    _summaryCard(context, totalWeakStickers, totalWeakAi),
                    const SizedBox(height: 20),
                    _sectionTitle(context, '教科別'),
                    const SizedBox(height: 8),
                    _bucketList(context, bySubject),
                    const SizedBox(height: 20),
                    _sectionTitle(context, 'フォルダ別'),
                    const SizedBox(height: 8),
                    _bucketList(context, byGroup),
                  ],
                )),
    );
  }

  Widget _summaryCard(BuildContext context, int weakStickers, int weakAi) {
    final theme = Theme.of(context);
    return Card(
      color: theme.colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          children: [
            Expanded(
              child: _statColumn(
                  theme, '苦手な付箋', '$weakStickers', Icons.sticky_note_2),
            ),
            Container(
                width: 1,
                height: 40,
                color: theme.colorScheme.onPrimaryContainer
                    .withValues(alpha: 0.2)),
            Expanded(
              child: _statColumn(
                  theme, '苦手なAI問題', '$weakAi', Icons.checklist_rounded),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statColumn(
      ThemeData theme, String label, String value, IconData icon) {
    return Column(
      children: [
        Icon(icon, color: theme.colorScheme.onPrimaryContainer),
        const SizedBox(height: 6),
        Text(value,
            style: theme.textTheme.headlineMedium?.copyWith(
                color: theme.colorScheme.onPrimaryContainer,
                fontWeight: FontWeight.w700)),
        Text(label,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.onPrimaryContainer)),
      ],
    );
  }

  Widget _sectionTitle(BuildContext context, String title) {
    return Text(title, style: Theme.of(context).textTheme.titleMedium);
  }

  Widget _bucketList(BuildContext context, Map<String, _Bucket> buckets) {
    final entries = buckets.entries.toList()
      ..sort((a, b) => b.value.weakTotal.compareTo(a.value.weakTotal));
    if (entries.isEmpty) {
      return const Text('データがありません');
    }
    final theme = Theme.of(context);
    return Column(
      children: [
        for (final e in entries)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              title: Text(e.key),
              subtitle:
                  Text('付箋 ${e.value.weakStickers}/${e.value.totalStickers} ・ '
                      'AI問題 ${e.value.weakAi}/${e.value.totalAi}'),
              trailing: e.value.weakTotal > 0
                  ? Chip(
                      label: Text('${e.value.weakTotal}'),
                      backgroundColor: AppleDesign.red.withValues(alpha: 0.12),
                      side: BorderSide(color: AppleDesign.red.withValues(alpha: 0.4)),
                      labelStyle: TextStyle(color: AppleDesign.red),
                    )
                  : Icon(Icons.check_circle_outline,
                      color: theme.colorScheme.outline),
            ),
          ),
      ],
    );
  }
}
