import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/agenda_service.dart';
import '../data/assignment_service.dart';
import '../data/notification_service.dart';
import '../data/repository.dart';
import '../models/models.dart';
import '../state/library_provider.dart';
import '../widgets/apple_design.dart';
import '../widgets/loading_dialog.dart';
import 'document_screen.dart';

/// 学習マネージャーの「今日の予定」。時間帯ごとに、何を何分やるかを並べ、
/// 終わったらチェックする。項目から、関係するノートや問題ノートを開ける。
class AgendaScreen extends StatefulWidget {
  const AgendaScreen({super.key});

  @override
  State<AgendaScreen> createState() => _AgendaScreenState();
}

class _AgendaScreenState extends State<AgendaScreen> {
  AgendaService get _service => AgendaService.instance;
  late String _date = AgendaService.today;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final repo = context.read<StudyRepository>();
    await Future.wait([
      _service.refresh(repo, _date),
      AssignmentService.instance.refresh(repo),
    ]);
  }

  String get _tomorrow =>
      AgendaService.dateKey(DateTime.now().add(const Duration(days: 1)));

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _regenerate() async {
    final controller = TextEditingController();
    final request = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
            20, 0, 20, 20 + MediaQuery.viewInsetsOf(sheetContext).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_date == AgendaService.today ? '今日の予定を作り直す' : '明日の予定を作る',
                style:
                    AppleDesign.heading(sheetContext).copyWith(fontSize: 20)),
            const SizedBox(height: 6),
            Text(
              '成績・課題の提出日・小テスト・時間割・これまでの記録をもとに、'
              '家のサーバーのClaudeが時間帯ごとの予定を作ります(数分かかります)。',
              style: AppleDesign.caption(sheetContext),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: '要望(任意)',
                hintText: '例: 今日は部活で帰りが19時になる/数学の課題を優先したい',
              ),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () => Navigator.pop(sheetContext, controller.text),
              icon: const Icon(Icons.auto_awesome),
              label: const Text('作る'),
            ),
          ],
        ),
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
    if (request == null || !mounted) return;
    final repo = context.read<StudyRepository>();
    try {
      await _service.regenerate(repo, _date, request: request.trim());
      await AssignmentService.instance.refresh(repo);
      _message('予定を作りました');
    } catch (error) {
      _message('$error');
    }
  }

  static NotificationService? _notifications(BuildContext context) {
    try {
      return context.read<NotificationService>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  Future<void> _openDoc(StudyDocument doc) => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => DocumentScreen(doc: doc)),
      );

  /// 項目に関係するノート(問題ノートなら取り込んでから)を開く。
  Future<void> _openItem(AgendaItem item) async {
    final repo = context.read<StudyRepository>();
    final library = context.read<LibraryProvider>();
    if (item.assignmentId.isNotEmpty) {
      var a = _assignment(item.assignmentId);
      if (a == null) {
        await AssignmentService.instance.refresh(repo);
        a = _assignment(item.assignmentId);
      }
      if (a == null || !mounted) {
        _message('問題がまだサーバーにありません');
        return;
      }
      final assignment = a;
      try {
        final doc = await withLoadingDialog(
          context,
          '問題ノートを開いています…',
          () => AssignmentService.instance
              .open(assignment, repo: repo, library: library),
        );
        if (mounted) await _openDoc(doc);
      } catch (error) {
        _message('開けませんでした: $error');
      }
      return;
    }
    final doc = item.noteId.isEmpty ? null : repo.documentById(item.noteId);
    if (doc == null || doc.trashed) {
      _message('ノートがこの端末にありません');
      return;
    }
    await _openDoc(doc);
  }

  Assignment? _assignment(String id) {
    for (final a in AssignmentService.instance.items) {
      if (a.assignmentId == id) return a;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('学習マネージャー'),
        actions: [
          if (_notifications(context) case final notifications?)
            AnimatedBuilder(
              animation: notifications,
              builder: (context, _) => IconButton(
                tooltip:
                    notifications.agendaEnabled ? '時間帯の通知: オン' : '時間帯の通知: オフ',
                icon: Icon(notifications.agendaEnabled
                    ? CupertinoIcons.bell_fill
                    : CupertinoIcons.bell_slash),
                onPressed: () async {
                  final turnOn = !notifications.agendaEnabled;
                  final ok = await notifications.setAgendaEnabled(turnOn);
                  _message(turnOn
                      ? (ok
                          ? '時間帯が始まるときに、やることを通知します'
                          : '通知が許可されていません。設定アプリで許可してください')
                      : '時間帯の通知をオフにしました');
                },
              ),
            ),
          IconButton(
            tooltip: '更新',
            icon: const Icon(CupertinoIcons.refresh),
            onPressed: _refresh,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: AnimatedBuilder(
        animation: Listenable.merge([_service, AssignmentService.instance]),
        builder: (context, _) {
          final agenda = _service.agendaFor(_date);
          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: CupertinoSlidingSegmentedControl<String>(
                        groupValue: _date,
                        children: {
                          AgendaService.today: const Text('今日'),
                          _tomorrow: const Text('明日'),
                        },
                        onValueChanged: (v) {
                          if (v == null) return;
                          setState(() => _date = v);
                          _refresh();
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    FilledButton.tonalIcon(
                      onPressed:
                          _service.generating != null ? null : _regenerate,
                      icon: const Icon(Icons.auto_awesome, size: 18),
                      label: Text(agenda == null ? '予定を作る' : '作り直す'),
                    ),
                  ],
                ),
                if (_service.generating != null) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(),
                  const SizedBox(height: 4),
                  Text(_service.generating!,
                      style: AppleDesign.caption(context)),
                ],
                if (_service.lastError != null && agenda == null) ...[
                  const SizedBox(height: 12),
                  Text(_service.lastError!,
                      style: const TextStyle(color: Colors.red)),
                ],
                const SizedBox(height: 12),
                if (agenda == null)
                  _empty(context)
                else
                  ..._agendaView(context, agenda),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _empty(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 48),
        child: Text(
          _service.loading
              ? '読み込んでいます…'
              : 'まだ予定がありません。\n毎朝6:50ごろに自動で作られます。「予定を作る」で今すぐ作れます。',
          textAlign: TextAlign.center,
          style: AppleDesign.caption(context),
        ),
      );

  List<Widget> _agendaView(BuildContext context, Agenda agenda) {
    final theme = Theme.of(context);
    final items = agenda.items;
    final done = items.where((i) => _service.isChecked(_date, i.id)).length;
    final totalMinutes = items.fold(0, (s, i) => s + i.minutes);
    final doneMinutes = items
        .where((i) => _service.isChecked(_date, i.id))
        .fold(0, (s, i) => s + i.minutes);
    return [
      Card(
        margin: EdgeInsets.zero,
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.6),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text('$done / ${items.length} 完了',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700)),
                  const Spacer(),
                  Text('$doneMinutes / $totalMinutes 分',
                      style: theme.textTheme.bodyMedium),
                ],
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: items.isEmpty ? 0 : done / items.length,
                borderRadius: BorderRadius.circular(4),
              ),
              if (agenda.summary.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(agenda.summary, style: theme.textTheme.bodyMedium),
              ],
              if (agenda.notes.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('注意: ${agenda.notes}',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ],
              if (agenda.generatedAt != null) ...[
                const SizedBox(height: 8),
                Text(
                  '${agenda.source == 'app' ? 'アプリから' : '毎朝の自動で'}作成 '
                  '${agenda.generatedAt!.toLocal().hour}:${agenda.generatedAt!.toLocal().minute.toString().padLeft(2, '0')}'
                  '${agenda.request.isNotEmpty ? ' ・ 要望: ${agenda.request}' : ''}',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ],
          ),
        ),
      ),
      const SizedBox(height: 16),
      for (final block in agenda.blocks) _blockCard(context, block),
      if (agenda.deadlines.isNotEmpty) ...[
        const SizedBox(height: 8),
        _sectionTitle(context, '近い提出・テスト'),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              for (final (date, title, subject) in agenda.deadlines)
                ListTile(
                  dense: true,
                  leading: Text(_md(date),
                      style: theme.textTheme.titleSmall
                          ?.copyWith(color: theme.colorScheme.primary)),
                  title: Text(title),
                  subtitle: subject.isEmpty ? null : Text(subject),
                ),
            ],
          ),
        ),
      ],
      if (agenda.untilDays.isNotEmpty) ...[
        const SizedBox(height: 16),
        _sectionTitle(
            context,
            '${agenda.untilTitle.isEmpty ? '次のテスト' : agenda.untilTitle}'
            '${agenda.untilDate.isEmpty ? '' : '(${_md(agenda.untilDate)})'}まで'),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              for (final (date, focus) in agenda.untilDays)
                ListTile(
                  dense: true,
                  leading: SizedBox(
                      width: 44,
                      child:
                          Text(_md(date), style: theme.textTheme.titleSmall)),
                  title: Text(focus),
                ),
            ],
          ),
        ),
      ],
    ];
  }

  static String _md(String ymd) {
    final p = ymd.split('-');
    if (p.length != 3) return ymd;
    return '${int.tryParse(p[1]) ?? p[1]}/${int.tryParse(p[2]) ?? p[2]}';
  }

  Widget _sectionTitle(BuildContext context, String text) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
        child: Text(text,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );

  static IconData _blockIcon(String kind) => switch (kind) {
        'morning' => CupertinoIcons.sunrise,
        'commute' => CupertinoIcons.tram_fill,
        'class' => CupertinoIcons.book,
        'break' => CupertinoIcons.cart,
        'after_school' => CupertinoIcons.music_note_2,
        'home' => CupertinoIcons.house,
        'night' => CupertinoIcons.moon,
        _ => CupertinoIcons.clock,
      };

  Widget _blockCard(BuildContext context, AgendaBlock block) {
    final theme = Theme.of(context);
    final allDone = block.items.isNotEmpty &&
        block.items.every((i) => _service.isChecked(_date, i.id));
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(_blockIcon(block.kind),
                      size: 20,
                      color:
                          allDone ? Colors.green : theme.colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(block.slot,
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700)),
                  ),
                  if (block.timeText.isNotEmpty)
                    Text(block.timeText,
                        style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant)),
                  const SizedBox(width: 8),
                ],
              ),
              const SizedBox(height: 4),
              for (final item in block.items) _itemRow(context, item),
            ],
          ),
        ),
      ),
    );
  }

  Widget _itemRow(BuildContext context, AgendaItem item) {
    final theme = Theme.of(context);
    final checked = _service.isChecked(_date, item.id);
    final repo = context.read<StudyRepository>();
    final hasNote = item.assignmentId.isNotEmpty ||
        (item.noteId.isNotEmpty && repo.documentById(item.noteId) != null);
    return InkWell(
      key: ValueKey('agenda-item-${item.id}'),
      borderRadius: BorderRadius.circular(10),
      onTap: () => _service.toggle(_date, item.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: checked,
              onChanged: (_) => _service.toggle(_date, item.id),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (item.subject.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.secondaryContainer,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(item.subject,
                              style: theme.textTheme.labelSmall),
                        ),
                      if (item.minutes > 0)
                        Text('${item.minutes}分',
                            style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant)),
                      if (item.due.isNotEmpty)
                        Text('締切 ${_md(item.due)}',
                            style: theme.textTheme.labelSmall
                                ?.copyWith(color: Colors.red.shade700)),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    item.task,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      decoration: checked ? TextDecoration.lineThrough : null,
                      color:
                          checked ? theme.colorScheme.onSurfaceVariant : null,
                    ),
                  ),
                  if (item.reason.isNotEmpty)
                    Text(item.reason,
                        style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant)),
                  if (item.problemError.isNotEmpty)
                    Text('問題ノートを作れませんでした: ${item.problemError}',
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: Colors.red.shade700)),
                ],
              ),
            ),
            if (hasNote)
              TextButton.icon(
                onPressed: () => _openItem(item),
                icon: Icon(
                    item.assignmentId.isNotEmpty
                        ? CupertinoIcons.pencil_outline
                        : CupertinoIcons.book,
                    size: 18),
                label: Text(item.assignmentId.isNotEmpty ? '問題' : 'ノート'),
              ),
          ],
        ),
      ),
    );
  }
}
