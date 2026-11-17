import 'package:flutter/material.dart';

import '../data/notebook_template.dart';
import 'apple_design.dart';

/// 用紙の形(縦横比)。ページは画像で作るので、比で決める。
enum NotePaper {
  a4('A4', 1.4142),
  letter('レター', 1.2941),
  ipad('4:3', 1.3333),
  square('正方形', 1.0);

  const NotePaper(this.label, this.ratio);

  final String label;

  /// 長辺 ÷ 短辺。
  final double ratio;

  /// 短辺1600pxを基準にした、縦長のページの大きさ(幅, 高さ)。[landscape] なら入れ替える。
  (double, double) pixels({bool landscape = false}) {
    const short = 1600.0;
    final long = (short * ratio).roundToDouble();
    return landscape ? (long, short) : (short, long);
  }
}

/// 新しいノートのフォームで決めた内容。
class NewNoteSpec {
  const NewNoteSpec({
    required this.title,
    required this.folder,
    required this.template,
    required this.paper,
    required this.landscape,
  });

  final String title;

  /// 入れるフォルダの道筋(''ならフォルダなし)。
  final String folder;
  final NotebookPageTemplate template;
  final NotePaper paper;
  final bool landscape;
}

/// 新しいノートを作る、画面中央の1枚のフォーム(iPhoneは下からのシート)。
/// 題名・紙(罫線と間隔・大きさ・向き)・フォルダを決めて「作成」を押す。
Future<NewNoteSpec?> showNewNoteForm(
  BuildContext context, {
  required String initialTitle,
  required List<String> folders,
  String initialFolder = '',
}) {
  final form = NewNoteForm(
    initialTitle: initialTitle,
    folders: folders,
    initialFolder: initialFolder,
  );
  if (MediaQuery.sizeOf(context).width >= 600) {
    return showDialog<NewNoteSpec>(
      context: context,
      builder: (_) => Dialog(
        clipBehavior: Clip.antiAlias,
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: form,
        ),
      ),
    );
  }
  return showModalBottomSheet<NewNoteSpec>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => form,
  );
}

class NewNoteForm extends StatefulWidget {
  const NewNoteForm({
    super.key,
    required this.initialTitle,
    required this.folders,
    this.initialFolder = '',
  });

  final String initialTitle;
  final List<String> folders;
  final String initialFolder;

  @override
  State<NewNoteForm> createState() => _NewNoteFormState();
}

class _NewNoteFormState extends State<NewNoteForm> {
  late final _title = TextEditingController(text: widget.initialTitle);
  var _style = NotebookPageStyle.blank;
  var _spacing = 8.0;
  var _paper = NotePaper.a4;
  var _landscape = false;
  late String _folder = widget.folders.contains(widget.initialFolder)
      ? widget.initialFolder
      : '';

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  void _create() {
    final title = _title.text.trim();
    Navigator.pop(
      context,
      NewNoteSpec(
        title: title.isEmpty ? widget.initialTitle : title,
        folder: _folder,
        template: NotebookPageTemplate(style: _style, spacingMm: _spacing),
        paper: _paper,
        landscape: _landscape,
      ),
    );
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 6),
        child: Text(text, style: AppleDesign.caption(context)),
      );

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 12, 0),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '閉じる',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                  Expanded(
                    child: Text('新しいノート',
                        textAlign: TextAlign.center,
                        style: AppleDesign.heading(context)),
                  ),
                  FilledButton(
                    key: const ValueKey('new-note-create'),
                    onPressed: _create,
                    child: const Text('作成'),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      key: const ValueKey('new-note-title'),
                      controller: _title,
                      autofocus: true,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _create(),
                      decoration: const InputDecoration(labelText: '題名'),
                    ),
                    _label('紙'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final style in NotebookPageStyle.values)
                          ChoiceChip(
                            label: Text(style.label),
                            selected: _style == style,
                            onSelected: (_) => setState(() => _style = style),
                          ),
                      ],
                    ),
                    if (_style != NotebookPageStyle.blank) ...[
                      _label('線の間隔 ${_spacing.round()} mm'),
                      Slider(
                        min: 4,
                        max: 20,
                        divisions: 16,
                        value: _spacing,
                        onChanged: (v) => setState(() => _spacing = v),
                      ),
                    ],
                    _label('大きさと向き'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final paper in NotePaper.values)
                          ChoiceChip(
                            label: Text(paper.label),
                            selected: _paper == paper,
                            onSelected: (_) => setState(() => _paper = paper),
                          ),
                        const SizedBox(width: 8),
                        SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment(value: false, label: Text('縦')),
                            ButtonSegment(value: true, label: Text('横')),
                          ],
                          selected: {_landscape},
                          onSelectionChanged: (v) =>
                              setState(() => _landscape = v.first),
                        ),
                      ],
                    ),
                    _label('フォルダ'),
                    DropdownButtonFormField<String>(
                      key: const ValueKey('new-note-folder'),
                      initialValue: _folder,
                      isExpanded: true,
                      items: [
                        const DropdownMenuItem(value: '', child: Text('フォルダなし')),
                        for (final f in widget.folders)
                          DropdownMenuItem(
                              value: f, child: Text(f.replaceAll('/', ' › '))),
                      ],
                      onChanged: (v) => setState(() => _folder = v ?? ''),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
