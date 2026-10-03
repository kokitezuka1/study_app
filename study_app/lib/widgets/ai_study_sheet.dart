import 'package:flutter/material.dart';

import '../models/models.dart';
import '../screens/ai_flashcard_screen.dart';
import '../screens/ai_quiz_screen.dart';

/// AI問題セットを開く時に「4択クイズ」「フラッシュカード」どちらで
/// 学習するかを選ばせてから、対応する画面へ遷移する。
/// [wrap]でProviderなどを画面にかぶせたい場合に使う。
Future<void> openAiStudy(
  BuildContext context, {
  required List<AiQuizItem> items,
  required void Function(AiQuizItem item, bool correct) onAnswer,
  Widget Function(Widget child)? wrap,
}) async {
  final choice = await showModalBottomSheet<int>(
    context: context,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text('学習方法を選ぶ',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.quiz_outlined),
            title: const Text('4択クイズ'),
            onTap: () => Navigator.pop(sheetContext, 0),
          ),
          ListTile(
            leading: const Icon(Icons.style_outlined),
            title: const Text('フラッシュカード'),
            onTap: () => Navigator.pop(sheetContext, 1),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted) return;

  final screen = choice == 0
      ? AiQuizScreen(items: items, onAnswer: onAnswer)
      : AiFlashcardScreen(items: items, onAnswer: onAnswer);

  await Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => wrap == null ? screen : wrap(screen)),
  );
}
