import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../widgets/apple_design.dart';
import '../widgets/content_width.dart';
import '../state/document_controller.dart';
import '../widgets/context_menu.dart';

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
      body: ContentWidth(
          child: entries.isEmpty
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
                        : ctrl.doc.pages
                            .indexWhere((p) => p.id == entry.pageId);
                    void removeWithUndo() {
                      final at = ctrl.doc.vocabulary.indexOf(entry);
                      ctrl.deleteVocabulary(entry);
                      showUndoSnackBar(context, '「${entry.word}」を削除しました', () {
                        ctrl.doc.vocabulary.insert(
                            at.clamp(0, ctrl.doc.vocabulary.length), entry);
                        ctrl.updateVocabulary(entry);
                      });
                    }

                    // 左スワイプで削除(元に戻せる)、長押し・右クリックでメニュー。
                    return Dismissible(
                      key: ValueKey('vocab-${entry.id}'),
                      direction: DismissDirection.endToStart,
                      background: Container(
                        alignment: Alignment.centerRight,
                        padding: const EdgeInsets.only(right: 20),
                        decoration: BoxDecoration(
                          color: AppleDesign.red,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(Icons.delete_outline,
                            color: Colors.white),
                      ),
                      onDismissed: (_) => removeWithUndo(),
                      child: ContextMenuRegion(
                        onMenu: (at) => showItemContextMenu(
                          context,
                          globalPosition: at,
                          items: [
                            ContextMenuItem(
                              label: '編集',
                              icon: Icons.edit_outlined,
                              onTap: () => onEdit(entry),
                            ),
                            ContextMenuItem(
                              label: '削除',
                              icon: Icons.delete_outline,
                              destructive: true,
                              dividerBefore: true,
                              onTap: removeWithUndo,
                            ),
                          ],
                        ),
                        child: Card(
                          child: ListTile(
                            onTap: () => onEdit(entry),
                            title: Text(entry.word,
                                style: const TextStyle(
                                    fontSize: 20, fontWeight: FontWeight.w600)),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (entry.reading.isNotEmpty)
                                  Text(entry.reading),
                                if (entry.meaning.isNotEmpty)
                                  Text(entry.meaning),
                                if (entry.example.isNotEmpty) ...[
                                  const SizedBox(height: 4),
                                  Text(entry.example,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall),
                                ],
                                if (pageIndex >= 0) ...[
                                  const SizedBox(height: 4),
                                  Text('元のプリント: ${pageIndex + 1}ページ目',
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelSmall),
                                ],
                              ],
                            ),
                            trailing: IconButton(
                              tooltip: '削除',
                              icon: const Icon(Icons.delete_outline),
                              onPressed: removeWithUndo,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                )),
    );
  }
}
