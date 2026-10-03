import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../state/document_controller.dart';

class VocabularyScreen extends StatelessWidget {
  const VocabularyScreen({
    super.key,
    required this.onEdit,
    required this.onAdd,
  });

  final Future<void> Function(VocabularyEntry entry) onEdit;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<DocumentController>();
    final entries = ctrl.doc.vocabulary;
    return Scaffold(
      appBar: AppBar(
        title: Text('単語帳 (${entries.length})'),
        actions: [
          IconButton(
            tooltip: '手入力で追加',
            icon: const Icon(Icons.add),
            onPressed: onAdd,
          ),
        ],
      ),
      body: entries.isEmpty
          ? const Center(
              child: Text('Live Textで文字を選択し、\n「単語帳に追加」を押してください。',
                  textAlign: TextAlign.center),
            )
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: entries.length,
              separatorBuilder: (_, __) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final entry = entries[index];
                final pageIndex = entry.pageId == null
                    ? -1
                    : ctrl.doc.pages.indexWhere((p) => p.id == entry.pageId);
                return Card(
                  child: ListTile(
                    onTap: () => onEdit(entry),
                    title: Text(entry.word,
                        style: const TextStyle(
                            fontSize: 20, fontWeight: FontWeight.w600)),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (entry.reading.isNotEmpty) Text(entry.reading),
                        if (entry.meaning.isNotEmpty) Text(entry.meaning),
                        if (entry.example.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(entry.example,
                              style: Theme.of(context).textTheme.bodySmall),
                        ],
                        if (pageIndex >= 0) ...[
                          const SizedBox(height: 4),
                          Text('元のプリント: ${pageIndex + 1}ページ目',
                              style: Theme.of(context).textTheme.labelSmall),
                        ],
                      ],
                    ),
                    trailing: IconButton(
                      tooltip: '削除',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => ctrl.deleteVocabulary(entry),
                    ),
                  ),
                );
              },
            ),
    );
  }
}
