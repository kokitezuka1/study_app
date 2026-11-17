import 'package:flutter/material.dart';

import 'apple_design.dart';

/// 上部バーに出すノート名。タップするとその場で書き換えられる
/// (確定は return かフォーカスが外れたとき。空にしたら元に戻す)。
class NoteTitleLabel extends StatefulWidget {
  const NoteTitleLabel({
    super.key,
    required this.title,
    required this.onRename,
    this.enabled = true,
    this.maxWidth = 220,
  });

  final String title;
  final ValueChanged<String> onRename;

  /// 読み取り専用のときはfalse(書き換えない)。
  final bool enabled;
  final double maxWidth;

  @override
  State<NoteTitleLabel> createState() => _NoteTitleLabelState();
}

class _NoteTitleLabelState extends State<NoteTitleLabel> {
  bool _editing = false;
  late final TextEditingController _text = TextEditingController();
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _editing) _commit();
    });
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _start() {
    if (!widget.enabled) return;
    setState(() {
      _editing = true;
      _text.text = widget.title;
      _text.selection =
          TextSelection(baseOffset: 0, extentOffset: widget.title.length);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  void _commit() {
    if (!_editing) return;
    final value = _text.text.trim();
    setState(() => _editing = false);
    if (value.isNotEmpty && value != widget.title) widget.onRename(value);
  }

  @override
  Widget build(BuildContext context) {
    final style = AppleDesign.caption(context).copyWith(
      color: AppleDesign.label(context),
      fontWeight: FontWeight.w600,
    );
    if (_editing) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.maxWidth, minWidth: 120),
        child: TextField(
          key: const ValueKey('note-title-field'),
          controller: _text,
          focusNode: _focus,
          style: style,
          maxLines: 1,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _commit(),
          decoration: const InputDecoration(
            isDense: true,
            border: InputBorder.none,
            contentPadding: EdgeInsets.symmetric(vertical: 6),
          ),
        ),
      );
    }
    return Tooltip(
      message: widget.enabled ? 'タップしてノート名を変更' : widget.title,
      child: GestureDetector(
        key: const ValueKey('note-title-label'),
        behavior: HitTestBehavior.opaque,
        onTap: _start,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: widget.maxWidth, minHeight: 44),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              widget.title.isEmpty ? '無題のノート' : widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
        ),
      ),
    );
  }
}
