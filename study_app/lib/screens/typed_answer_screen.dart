import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:provider/provider.dart';

import '../data/app_boxes.dart';
import '../data/assignment_service.dart';
import '../data/repository.dart';
import '../widgets/apple_design.dart';
import '../widgets/loading_dialog.dart';
import '../widgets/secretary_dock.dart';

/// 文章の問題(英文和訳・構文・英作文・国語・社会・情報など)を、キーボードで答える画面。
///
/// 題ごとに入力欄を出す(見出しで分けられない問題は全体で1つ)。書きかけは端末に残すので、
/// 途中で閉じても続きから書ける。提出すると家のサーバー(grade_job.py)が入力した答えを
/// 採点する。手書きで解きたいときは右上から問題ノートを開く([onHandwrite])。
class TypedAnswerScreen extends StatefulWidget {
  const TypedAnswerScreen(
      {super.key, required this.assignment, this.onHandwrite});

  final Assignment assignment;

  /// 手書きの問題ノートで解く(nullなら出さない)。
  final VoidCallback? onHandwrite;

  /// キーボードで答えるほうが便利な問題ならこの画面を開いて true を返す
  /// (数学・理科・本のPDFの問題などは false。呼び出し側が手書きのノートを開く)。
  static Future<bool> openIfTyped(BuildContext context, Assignment a,
      {VoidCallback? onHandwrite}) async {
    if (a.typedItems.isEmpty || !a.todo) return false;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            TypedAnswerScreen(assignment: a, onHandwrite: onHandwrite),
      ),
    );
    return true;
  }

  @override
  State<TypedAnswerScreen> createState() => _TypedAnswerScreenState();
}

class _TypedAnswerScreenState extends State<TypedAnswerScreen> {
  late final _items = widget.assignment.typedItems;
  late final _translation = widget.assignment.translationItems.isNotEmpty;
  late final _english = widget.assignment.englishItems;
  late final Map<String, TextEditingController> _fields = {
    for (final i in _items) i.no: TextEditingController(),
  };
  bool _sending = false;

  String get _draftKey => 'typedDraft:${widget.assignment.assignmentId}';
  static Box<dynamic>? get _settings => AppBoxes.maybe('settings');

  @override
  void initState() {
    super.initState();
    final draft = _settings?.get(_draftKey);
    final typed = widget.assignment.typedAnswers;
    for (final e in _fields.entries) {
      e.value.text =
          draft is Map ? '${draft[e.key] ?? ''}' : (typed[e.key] ?? '');
      e.value.addListener(_saveDraft);
    }
    unawaited(AssignmentService.instance
        .markStarted(widget.assignment, repo: context.read<StudyRepository>()));
  }

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _saveDraft() {
    unawaited(_settings?.put(_draftKey, {
      for (final e in _fields.entries) e.key: e.value.text,
    }));
  }

  /// 英語の演習の型の名前とやり方(free=英作文 / ja2en=和文英訳 / en2ja=英文和訳)。
  static (String, String) _englishKind(String type, int? words) =>
      switch (type) {
        'free' => ('英作文', words == null ? '英語で書いてください' : '英語で約$words語で書いてください'),
        'ja2en' => ('和文英訳', '英語に訳してください'),
        'en2ja' => ('英文和訳', '日本語に訳してください'),
        _ => ('', ''),
      };

  /// 英単語の数(空白で区切った語。語数の表示用)。
  static int wordCount(String text) => RegExp(
          r'[A-Za-z0-9\u00C0-\u024F]+(?:[\x27\u2019\-][A-Za-z0-9\u00C0-\u024F]+)*')
      .allMatches(text)
      .length;

  int get _filled =>
      _fields.values.where((c) => c.text.trim().isNotEmpty).length;

  Future<void> _submit() async {
    final empty = _items.length - _filled;
    if (empty > 0) {
      final go = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('まだ書いていない題があります'),
          content: Text('$empty題が空欄です。空欄は不正解になります。提出しますか？'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('書き続ける')),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('提出する')),
          ],
        ),
      );
      if (go != true || !mounted) return;
    }
    setState(() => _sending = true);
    try {
      await withLoadingDialog(
        context,
        '提出しています…',
        () => AssignmentService.instance.submitTyped(
          widget.assignment,
          {for (final e in _fields.entries) e.key: e.value.text},
          repo: context.read<StudyRepository>(),
        ),
      );
      unawaited(_settings?.delete(_draftKey));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('提出しました。採点が終わると「問題」に点数が出ます')));
      Navigator.pop(context);
    } catch (error) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('提出できませんでした: $error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.assignment.displayTitle),
        actions: [
          if (widget.onHandwrite != null)
            IconButton(
              tooltip: '手書きのノートで解く',
              icon: const Icon(CupertinoIcons.pencil_outline),
              onPressed: () {
                Navigator.pop(context);
                widget.onHandwrite!();
              },
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                if (widget.assignment.typedIntro.isNotEmpty) ...[
                  SelectableText(widget.assignment.typedIntro,
                      style: theme.textTheme.bodyMedium?.copyWith(height: 1.5)),
                  const SizedBox(height: 6),
                ],
                Text(
                    _english.isNotEmpty
                        ? '上の問題を読んで、下に答えを書いてください。書きかけは自動で残ります。'
                        : _translation
                            ? '英文を読んで、日本語に訳してください。書きかけは自動で残ります。'
                            : '答えを入力してください(英作文・空所は英文で)。書きかけは自動で残ります。',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: AppleDesign.secondaryLabel(context))),
                for (final (n, item) in _items.indexed) ...[
                  const SizedBox(height: 16),
                  Builder(builder: (context) {
                    final en = n < _english.length ? _english[n] : null;
                    final (kindName, how) =
                        en == null ? ('', '') : _englishKind(en.type, en.words);
                    final writesEnglish =
                        en != null && (en.type == 'free' || en.type == 'ja2en');
                    final label = kindName.isEmpty
                        ? (item.no.isEmpty ? '(${n + 1})' : item.no)
                        : (item.no.contains(kindName)
                            ? item.no
                            : '${item.no.isEmpty ? '(${n + 1})' : item.no} $kindName');
                    return AppSurface(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(label,
                              style: theme.textTheme.labelLarge?.copyWith(
                                  color: AppleDesign.tint(context),
                                  fontWeight: FontWeight.w700)),
                          if (how.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(how,
                                style: theme.textTheme.bodySmall?.copyWith(
                                    color:
                                        AppleDesign.secondaryLabel(context))),
                          ],
                          const SizedBox(height: 6),
                          if (item.prompt.isNotEmpty)
                            SelectableText(item.prompt,
                                style: (_translation || en?.type == 'en2ja'
                                        ? theme.textTheme.titleMedium
                                        : theme.textTheme.bodyLarge)
                                    ?.copyWith(height: 1.6)),
                          if (en != null && en.note.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(en.note,
                                style: theme.textTheme.bodySmall?.copyWith(
                                    color: AppleDesign.tertiaryLabel(context))),
                          ],
                          const SizedBox(height: 12),
                          TextField(
                            key: ValueKey('typed-${item.no}'),
                            controller: _fields[item.no],
                            minLines: 3,
                            maxLines: null,
                            keyboardType: TextInputType.multiline,
                            textInputAction: TextInputAction.newline,
                            // 試験の練習なので、つづりの指摘・自動修正は出さない。
                            autocorrect: false,
                            enableSuggestions: false,
                            spellCheckConfiguration:
                                const SpellCheckConfiguration.disabled(),
                            smartDashesType: SmartDashesType.disabled,
                            smartQuotesType: SmartQuotesType.disabled,
                            decoration: InputDecoration(
                              hintText: en != null
                                  ? (en.type == 'en2ja' ? '訳を入力' : '英文を入力')
                                  : (_translation ? '訳を入力' : '答えを入力'),
                              border: const OutlineInputBorder(),
                            ),
                          ),
                          if (writesEnglish)
                            ValueListenableBuilder<TextEditingValue>(
                              valueListenable: _fields[item.no]!,
                              builder: (context, v, _) => Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Align(
                                  alignment: Alignment.centerRight,
                                  child: Text(
                                      en.type == 'free' && en.words != null
                                          ? '${wordCount(v.text)} / ${en.words}語'
                                          : '${wordCount(v.text)}語',
                                      key: ValueKey('typed-count-${item.no}'),
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                              color: AppleDesign.secondaryLabel(
                                                  context))),
                                ),
                              ),
                            ),
                        ],
                      ),
                    );
                  }),
                ],
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: SecretaryLift(
          child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: ListenableBuilder(
            listenable: Listenable.merge(_fields.values.toList()),
            builder: (context, _) => FilledButton.icon(
              key: const ValueKey('typed-submit'),
              onPressed: _sending ? null : _submit,
              icon: const Icon(CupertinoIcons.paperplane_fill, size: 18),
              label: Text('提出して採点（$_filled/${_items.length}題）'),
            ),
          ),
        ),
      )),
    );
  }
}
