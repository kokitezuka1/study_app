import 'package:flutter/material.dart';

import '../data/class_questions.dart';

/// 「授業でわからなかったこと」を記録する入力(予定の画面・ノートの画面から)。
/// 記録したら true。[noteId]・[page] を渡すと、そのノートのページを付ける。
Future<bool> showClassQuestionSheet(
  BuildContext context, {
  String subject = '',
  String noteId = '',
  int? page,
  String noteTitle = '',
}) async {
  final subjectField = TextEditingController(text: subject);
  final textField = TextEditingController();
  final ok = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => Padding(
      padding: EdgeInsets.fromLTRB(
          20, 0, 20, MediaQuery.viewInsetsOf(context).bottom + 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('授業でわからなかったこと', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            noteId.isEmpty
                ? '記録すると、明日の予定で振り返りのタスクになります。'
                : '「$noteTitle」の${page == null ? '' : '${page + 1}ページ目'}を付けて記録します。'
                    '明日の予定で振り返りのタスクになります。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 14),
          TextField(
            controller: subjectField,
            decoration: const InputDecoration(
                labelText: '教科',
                hintText: '例: 数学Ⅱ',
                border: OutlineInputBorder()),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('class-question-text'),
            controller: textField,
            autofocus: true,
            minLines: 3,
            maxLines: 6,
            decoration: const InputDecoration(
              labelText: 'わからなかったこと',
              hintText: '例: 加法定理で tan の式の作り方がわからなかった',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 14),
          FilledButton(
            key: const ValueKey('class-question-save'),
            onPressed: () {
              if (textField.text.trim().isEmpty) return;
              Navigator.pop(context, true);
            },
            child: const Text('記録する'),
          ),
        ],
      ),
    ),
  );
  if (ok == true && textField.text.trim().isNotEmpty) {
    await ClassQuestions.instance.add(textField.text,
        subject: subjectField.text, noteId: noteId, page: page);
    return true;
  }
  return false;
}
