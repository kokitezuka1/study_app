import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 「ページへ移動」(Goodnotesの ⌥⌘G)。ページ番号(1始まり)を入力して、移動先の
/// ページの位置(0始まり)を返す。やめたら null。範囲外は端のページに丸める。
Future<int?> showGoToPageDialog(
  BuildContext context, {
  required int pageCount,
  required int currentIndex,
}) =>
    showDialog<int>(
      context: context,
      builder: (_) =>
          _GoToPageDialog(pageCount: pageCount, currentIndex: currentIndex),
    );

class _GoToPageDialog extends StatefulWidget {
  const _GoToPageDialog({required this.pageCount, required this.currentIndex});

  final int pageCount;
  final int currentIndex;

  @override
  State<_GoToPageDialog> createState() => _GoToPageDialogState();
}

class _GoToPageDialogState extends State<_GoToPageDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: '${widget.currentIndex + 1}')
        ..selection = TextSelection(
            baseOffset: 0, extentOffset: '${widget.currentIndex + 1}'.length);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final number = int.tryParse(_controller.text.trim());
    if (number == null) return;
    Navigator.pop(context, number.clamp(1, widget.pageCount) - 1);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('ページへ移動'),
        content: TextField(
          key: const ValueKey('go-to-page-field'),
          controller: _controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            labelText: 'ページ番号',
            helperText: '1〜${widget.pageCount}',
          ),
          onSubmitted: (_) => _submit(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('キャンセル'),
          ),
          FilledButton(onPressed: _submit, child: const Text('移動')),
        ],
      );
}
