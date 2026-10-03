import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../data/assignment_service.dart';
import '../data/repository.dart';
import '../models/models.dart';
import '../state/library_provider.dart';
import '../widgets/apple_design.dart';
import '../widgets/glass_controls.dart';
import '../widgets/loading_dialog.dart';
import 'document_screen.dart';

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

  void _onTap(Assignment a) {
    if (a.status == 'graded') {
      _showResult(a);
    } else {
      _open(a);
    }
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
      body: AnimatedBuilder(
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
      ),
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
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppleDesign.radius2xl),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(
              switch (a.status) {
                'graded' => LucideIcons.circleCheck300,
                'submitted' => LucideIcons.hourglass300,
                'in_progress' => LucideIcons.pencilLine300,
                _ => LucideIcons.fileText300,
              },
              color: AppleDesign.tint(context),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(a.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 16)),
                  const SizedBox(height: 2),
                  Text(details,
                      style:
                          AppleDesign.caption(context).copyWith(fontSize: 12)),
                  if (range.isNotEmpty)
                    Text(range,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppleDesign.caption(context)
                            .copyWith(fontSize: 12)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              graded ? '${a.score}/${a.total}' : a.statusLabel,
              style: graded
                  ? Theme.of(context).textTheme.titleMedium
                  : AppleDesign.caption(context),
            ),
            const SizedBox(width: 4),
            Icon(LucideIcons.chevronRight300,
                size: 18, color: AppleDesign.secondaryLabel(context)),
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
              Text('${a.score} / ${a.total}',
                  style: Theme.of(context).textTheme.displaySmall),
            if (weak.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final tag in weak)
                    Chip(
                      label: Text(tag),
                      visualDensity: VisualDensity.compact,
                    ),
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
                      icon: item['correct'] == true
                          ? LucideIcons.circleCheck300
                          : LucideIcons.circleX300,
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
            const SizedBox(height: 16),
            if (hasNote)
              OutlinedButton.icon(
                onPressed: () => Navigator.pop(context, 'note'),
                icon: const Icon(LucideIcons.notebookPen300),
                label: const Text('解いたノートを開く'),
              ),
            if (hasNote && a.answerKey.isNotEmpty) ...[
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
