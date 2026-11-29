import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../data/assignment_service.dart';
import '../data/repository.dart';
import '../models/models.dart';
import '../state/library_provider.dart';
import '../widgets/apple_design.dart';
import '../widgets/content_width.dart';
import '../widgets/glass_controls.dart';
import '../widgets/loading_dialog.dart';
import 'document_screen.dart';
import 'typed_answer_screen.dart';

/// 学習支援の「問題」一覧。家のサーバーが作った問題PDFを開いて手書きで解き、
/// ノートの「提出」で採点に回す。採点が終わると点数とコメントが見られる。
class AssignmentsScreen extends StatefulWidget {
  const AssignmentsScreen({super.key});

  @override
  State<AssignmentsScreen> createState() => _AssignmentsScreenState();
}

class _AssignmentsScreenState extends State<AssignmentsScreen> {
  AssignmentService get _service => AssignmentService.instance;

  @override
  void initState() {
    super.initState();
    _service.refresh(context.read<StudyRepository>());
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _openNote(StudyDocument doc) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => DocumentScreen(doc: doc)),
    );
    if (mounted) await _service.refresh(context.read<StudyRepository>());
  }

  Future<void> _open(Assignment a) async {
    final repo = context.read<StudyRepository>();
    final library = context.read<LibraryProvider>();
    try {
      final doc = await withLoadingDialog(
        context,
        '問題を開いています…',
        () => _service.open(a, repo: repo, library: library),
      );
      if (mounted) await _openNote(doc);
    } catch (error) {
      _message('開けませんでした: $error');
    }
  }

  Future<void> _showResult(Assignment a) async {
    final repo = context.read<StudyRepository>();
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ResultSheet(assignment: a),
    );
    if (!mounted || action == null) return;
    final local = a.noteId.isEmpty ? null : repo.documentById(a.noteId);
    switch (action) {
      case 'note':
        if (local == null) {
          _message('問題のノートがこの端末にありません');
        } else {
          await _openNote(local);
        }
      case 'answers':
        try {
          final doc = await withLoadingDialog(
            context,
            '解答を取り込んでいます…',
            () => _service.appendAnswers(a, repo: repo),
          );
          if (!mounted) return;
          _message('解答をノートの最後に加えました');
          await _openNote(doc);
        } catch (error) {
          _message('解答を取り込めませんでした: $error');
        }
    }
  }

  Future<void> _onTap(Assignment a) async {
    if (a.status == 'graded') {
      await _showResult(a);
      return;
    }
    // 英文和訳・構文など文章の問題はキーボードで答える(右上から手書きのノートにも切り替えられる)。
    if (await TypedAnswerScreen.openIfTyped(context, a,
        onHandwrite: () => _open(a))) {
      if (mounted) await _service.refresh(context.read<StudyRepository>());
      return;
    }
    await _open(a);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('問題'),
        actions: [
          IconButton(
            tooltip: '更新',
            icon: const Icon(LucideIcons.refreshCw300),
            onPressed: () => _service.refresh(context.read<StudyRepository>()),
          ),
        ],
      ),
      body: ContentWidth(
          child: AnimatedBuilder(
        animation: _service,
        builder: (context, _) {
          final items = _service.items;
          final todo = [
            for (final a in items)
              if (a.todo) a
          ]..sort((a, b) => a.forDate.compareTo(b.forDate));
          final waiting = [
            for (final a in items)
              if (a.status == 'submitted') a
          ];
          final graded = [
            for (final a in items)
              if (a.status == 'graded') a
          ];
          return RefreshIndicator(
            onRefresh: () => _service.refresh(context.read<StudyRepository>()),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                if (_service.loading && items.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(40),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                if (_service.lastError != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      'サーバーから最新の一覧を取れませんでした。\n${_service.lastError}',
                      style: AppleDesign.caption(context),
                    ),
                  ),
                if (!_service.loading && items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(40),
                    child: Text(
                      'まだ問題はありません。\n家のサーバーが問題を作ると、ここに出ます。',
                      textAlign: TextAlign.center,
                      style: AppleDesign.caption(context),
                    ),
                  ),
                if (todo.isNotEmpty) _section('やること', todo),
                if (waiting.isNotEmpty) _section('採点待ち', waiting),
                if (graded.isNotEmpty) _section('採点済み', graded),
              ],
            ),
          );
        },
      )),
    );
  }

  Widget _section(String title, List<Assignment> list) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: GlassGroup(
          title: title,
          children: [
            for (final a in list)
              _AssignmentTile(assignment: a, onTap: () => _onTap(a)),
          ],
        ),
      );
}

class _AssignmentTile extends StatelessWidget {
  const _AssignmentTile({required this.assignment, required this.onTap});

  final Assignment assignment;
  final VoidCallback onTap;

  static String _date(String ymd) {
    final parts = ymd.split('-');
    if (parts.length != 3) return ymd;
    return '${int.tryParse(parts[1]) ?? parts[1]}/${int.tryParse(parts[2]) ?? parts[2]}';
  }

  @override
  Widget build(BuildContext context) {
    final a = assignment;
    final details = [
      a.kindLabel,
      if (a.subject.isNotEmpty) a.subject,
      if (a.forDate.isNotEmpty) '${_date(a.forDate)}に取り組む',
      if (a.due.isNotEmpty) '本番 ${_date(a.due)}',
    ].join(' ・ ');
    final range = a.rangeText;
    final graded = a.status == 'graded' && a.score != null && a.total != null;
    final theme = Theme.of(context);
    final (icon, color) = switch (a.status) {
      'graded' => (CupertinoIcons.checkmark_seal, AppleDesign.gray),
      'submitted' => (CupertinoIcons.hourglass, AppleDesign.gray),
      'in_progress' => (CupertinoIcons.pencil, AppleDesign.tint(context)),
      _ => (CupertinoIcons.doc_text, AppleDesign.gray),
    };
    final ratio = graded && a.total! > 0 ? a.score! / a.total! : 0.0;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            IconTile(icon, color: color, size: 32),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(a.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(fontSize: 16)),
                  const SizedBox(height: 2),
                  Text(details,
                      style: theme.textTheme.bodySmall?.copyWith(fontSize: 12)),
                  if (range.isNotEmpty)
                    Text(range,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            theme.textTheme.bodySmall?.copyWith(fontSize: 12)),
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (graded)
              ProgressRing(
                value: ratio,
                size: 40,
                stroke: 4,
                color: AppleDesign.tint(context),
                child: Text('${a.score}/${a.total}',
                    style: theme.textTheme.labelSmall
                        ?.copyWith(fontWeight: FontWeight.w700, fontSize: 10)),
              )
            else
              TagPill(a.statusLabel, color: color),
            const SizedBox(width: 6),
            Icon(CupertinoIcons.chevron_right,
                size: 14, color: AppleDesign.tertiaryLabel(context)),
          ],
        ),
      ),
    );
  }
}

/// 採点結果: 点数、問題ごとの正誤とコメント、弱点のタグ。
class _ResultSheet extends StatelessWidget {
  const _ResultSheet({required this.assignment});

  final Assignment assignment;

  @override
  Widget build(BuildContext context) {
    final a = assignment;
    final items = [
      for (final item
          in a.result?['items'] is List ? a.result!['items'] as List : const [])
        if (item is Map) item.cast<String, dynamic>(),
    ];
    final weak = a.weakTags;
    final hasNote = a.noteId.isNotEmpty &&
        context.read<StudyRepository>().documentById(a.noteId) != null;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          children: [
            Text(a.displayTitle,
                style: AppleDesign.heading(context).copyWith(fontSize: 20)),
            const SizedBox(height: 8),
            if (a.score != null && a.total != null)
              Row(
                children: [
                  ProgressRing(
                    value: a.total! == 0 ? 0 : a.score! / a.total!,
                    size: 64,
                    stroke: 7,
                    color: AppleDesign.tint(context),
                    child: Text(
                        '${a.total! == 0 ? 0 : (a.score! * 100 / a.total!).round()}%',
                        style: Theme.of(context)
                            .textTheme
                            .labelMedium
                            ?.copyWith(fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(width: 16),
                  Text('${a.score} / ${a.total}',
                      style: Theme.of(context).textTheme.displaySmall),
                ],
              ),
            if (weak.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final tag in weak) TagPill(tag),
                ],
              ),
            ],
            const SizedBox(height: 12),
            if (items.isNotEmpty)
              GlassGroup(
                title: '問題ごと',
                children: [
                  for (final item in items)
                    GlassRow(
                      iconColor: item['correct'] == true
                          ? AppleDesign.green
                          : AppleDesign.red,
                      icon: item['correct'] == true
                          ? CupertinoIcons.checkmark_circle_fill
                          : CupertinoIcons.xmark_circle_fill,
                      label: [
                        if (item['no'] != null) '${item['no']}',
                        if (item['tag'] is String &&
                            (item['tag'] as String).isNotEmpty)
                          item['tag'] as String,
                      ].join('  '),
                      subtitle: item['comment'] is String &&
                              (item['comment'] as String).isNotEmpty
                          ? item['comment'] as String
                          : null,
                    ),
                ],
              ),
            if (a.kind == 'english')
              for (final item in items) ...[
                const SizedBox(height: 12),
                EnglishItemResult(item: item),
              ],
            const SizedBox(height: 16),
            if (hasNote)
              OutlinedButton.icon(
                onPressed: () => Navigator.pop(context, 'note'),
                icon: const Icon(LucideIcons.notebookPen300),
                label: const Text('解いたノートを開く'),
              ),
            if (hasNote && a.hasAnswers) ...[
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: () => Navigator.pop(context, 'answers'),
                icon: const Icon(LucideIcons.bookOpenCheck300),
                label: Text(AssignmentService.instance.answersAdded(a)
                    ? '解答を見る'
                    : '解答をノートの最後に加えて見る'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 英語の演習(kind=english)の採点結果の1題: 評価・点、直した答え、模範解答、講評、
/// 誤りの種類、ミスの一覧、カードに入れたつづり。
class EnglishItemResult extends StatelessWidget {
  const EnglishItemResult({super.key, required this.item});

  final Map<String, dynamic> item;

  static List<Map<String, dynamic>> _maps(Object? v) => [
        for (final m in v is List ? v : const [])
          if (m is Map) m.cast<String, dynamic>(),
      ];

  static String _text(Object? v) => v is String ? v.trim() : '';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final secondary = AppleDesign.secondaryLabel(context);
    final grade = _text(item['grade']);
    final points =
        item['points'] is num ? (item['points'] as num).toInt() : null;
    final corrected = _text(item['corrected']);
    final model = _text(item['model']);
    final review = _text(item['review']);
    final errors = [
      for (final e
          in item['errors'] is List ? item['errors'] as List : const [])
        if (e is String && e.isNotEmpty) e,
    ];
    final mistakes = _maps(item['mistakes']);
    final spelling = _maps(item['spelling']);

    Widget section(String title, Widget body) => Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: theme.textTheme.labelMedium?.copyWith(
                      color: secondary, fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              body,
            ],
          ),
        );

    return AppSurface(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('${item['no'] ?? ''}',
                    style: theme.textTheme.labelLarge?.copyWith(
                        color: AppleDesign.tint(context),
                        fontWeight: FontWeight.w700)),
              ),
              if (grade.isNotEmpty || points != null)
                Text(
                    [
                      if (grade.isNotEmpty) grade,
                      if (points != null) '$points点',
                    ].join('  '),
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700)),
            ],
          ),
          if (errors.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [for (final e in errors) TagPill(e)],
            ),
          ],
          if (corrected.isNotEmpty)
            section(
                '直した答え',
                SelectableText(corrected,
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.5))),
          if (model.isNotEmpty)
            section(
                '模範解答',
                SelectableText(model,
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.5))),
          if (review.isNotEmpty)
            section(
                '講評',
                SelectableText(review,
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.5))),
          if (mistakes.isNotEmpty)
            section(
              'ミス',
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final m in mistakes)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                          '× ${m['wrong'] ?? ''} → ○ ${m['right'] ?? ''}'
                          '${_text(m['note']).isEmpty ? '' : '(${_text(m['note'])})'}',
                          style: theme.textTheme.bodyMedium),
                    ),
                ],
              ),
            ),
          if (spelling.isNotEmpty)
            section(
              'つづり(カードに入れました)',
              Text(
                  [
                    for (final w in spelling) '${w['right'] ?? ''}',
                  ].where((w) => w.isNotEmpty).join('、'),
                  style: theme.textTheme.bodyMedium),
            ),
        ],
      ),
    );
  }
}
