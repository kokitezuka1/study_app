import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../data/study_goals.dart';
import '../widgets/apple_design.dart';

const _weekdays = ['月', '火', '水', '木', '金', '土', '日'];

String _date(DateTime d) =>
    '${d.year}年${d.month}月${d.day}日(${_weekdays[d.weekday - 1]})';

/// 目標の日(試験日など)の一覧。印を付けた目標を、ウィジェットとダッシュボードに出す。
class GoalsScreen extends StatelessWidget {
  const GoalsScreen({super.key});

  Future<void> _edit(BuildContext context, [StudyGoal? goal]) async {
    final result = await showModalBottomSheet<_GoalEdit>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _GoalSheet(goal: goal),
    );
    if (result == null) return;
    final goals = StudyGoals.instance;
    if (result.delete && goal != null) {
      goals.remove(goal.id);
    } else if (goal == null) {
      goals.add(result.title, result.date);
    } else {
      goals.update(goal.copyWith(title: result.title, date: result.date));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: StudyGoals.instance,
      builder: (context, _) {
        final theme = Theme.of(context);
        final goals = StudyGoals.instance.goals;
        final main = StudyGoals.instance.main;
        final upcoming = goals.where((g) => g.daysLeft() >= 0).toList();
        final past = goals.where((g) => g.daysLeft() < 0).toList().reversed.toList();
        Widget list(List<StudyGoal> items) => AppSurface(
              child: Column(
                children: [
                  for (final (i, g) in items.indexed) ...[
                    if (i > 0)
                      Padding(
                        padding: const EdgeInsets.only(left: 16),
                        child: Divider(
                            height: 0.5, color: AppleDesign.hairline(context)),
                      ),
                    _GoalRow(
                      goal: g,
                      shown: g.id == main?.id,
                      onTap: () => _edit(context, g),
                      onPin: () => StudyGoals.instance.pin(g.id),
                    ),
                  ],
                ],
              ),
            );
        return Scaffold(
          appBar: AppBar(
            title: const Text('目標の日'),
            actions: [
              IconButton(
                key: const ValueKey('goal-add'),
                tooltip: '目標を追加',
                icon: const Icon(CupertinoIcons.plus),
                onPressed: () => _edit(context),
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: goals.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const IconTile(CupertinoIcons.flag, size: 52),
                        const SizedBox(height: 16),
                        Text('目標の日がありません',
                            style: theme.textTheme.titleMedium),
                        const SizedBox(height: 6),
                        Text('試験日などを入れると、ウィジェットに「あと何日」が出ます。',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall),
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          onPressed: () => _edit(context),
                          icon: const Icon(CupertinoIcons.plus, size: 16),
                          label: const Text('目標を追加'),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                  children: [
                    if (upcoming.isNotEmpty) ...[
                      SectionLabel('これから',
                          padding: const EdgeInsets.fromLTRB(2, 8, 2, 8)),
                      Entrance(id: 'goals-upcoming', child: list(upcoming)),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                        child: Text(
                          '星を付けた目標をウィジェットとダッシュボードに出します'
                          '(付けなければ、いちばん近い目標)。',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ],
                    if (past.isNotEmpty) ...[
                      const SectionLabel('終わった目標'),
                      Entrance(id: 'goals-past', index: 1, child: list(past)),
                    ],
                  ],
                ),
        );
      },
    );
  }
}

class _GoalRow extends StatelessWidget {
  const _GoalRow({
    required this.goal,
    required this.shown,
    required this.onTap,
    required this.onPin,
  });

  final StudyGoal goal;
  final bool shown;
  final VoidCallback onTap;
  final VoidCallback onPin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final days = goal.daysLeft();
    final past = days < 0;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: ValueKey('goal-${goal.id}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 6, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(goal.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall),
                    const SizedBox(height: 2),
                    Text(_date(goal.date), style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              if (days == 0)
                Text('今日',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(color: AppleDesign.tint(context)))
              else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(past ? '' : 'あと ',
                        style: theme.textTheme.labelSmall?.copyWith(
                            color: AppleDesign.secondaryLabel(context))),
                    Text('${days.abs()}',
                        style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            letterSpacing: -0.6,
                            color: past
                                ? AppleDesign.tertiaryLabel(context)
                                : AppleDesign.label(context),
                            fontFeatures: const [
                              FontFeature.tabularFigures()
                            ])),
                    Text(past ? ' 日前' : ' 日',
                        style: theme.textTheme.labelSmall?.copyWith(
                            color: AppleDesign.secondaryLabel(context))),
                  ],
                ),
              if (!past)
                IconButton(
                  key: ValueKey('goal-pin-${goal.id}'),
                  tooltip: goal.pinned ? 'ウィジェットに出すのをやめる' : 'ウィジェットに出す',
                  onPressed: onPin,
                  icon: Icon(
                    goal.pinned ? CupertinoIcons.star_fill : CupertinoIcons.star,
                    size: 18,
                    color: goal.pinned || shown
                        ? AppleDesign.tint(context)
                        : AppleDesign.tertiaryLabel(context),
                  ),
                )
              else
                const SizedBox(width: 10),
            ],
          ),
        ),
      ),
    );
  }
}

typedef _GoalEdit = ({String title, DateTime date, bool delete});

class _GoalSheet extends StatefulWidget {
  const _GoalSheet({this.goal});

  final StudyGoal? goal;

  @override
  State<_GoalSheet> createState() => _GoalSheetState();
}

class _GoalSheetState extends State<_GoalSheet> {
  late final _title = TextEditingController(text: widget.goal?.title ?? '');
  late DateTime _date = widget.goal?.date ??
      DateTime.now().add(const Duration(days: 30));

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final now = DateTime.now();
    final canSave = _title.text.trim().isNotEmpty;
    return Padding(
      padding: EdgeInsets.fromLTRB(
          20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.goal == null ? '目標を追加' : '目標を編集',
              style: AppleDesign.heading(context).copyWith(fontSize: 20)),
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey('goal-title'),
            controller: _title,
            autofocus: widget.goal == null,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(hintText: '例: 共通テスト'),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            children: [
              for (final t in const ['共通テスト', '二次試験', '定期テスト', '模試', '英検'])
                ActionChip(
                  label: Text(t),
                  onPressed: () => setState(() => _title.text = t),
                ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Text('日付', style: theme.textTheme.labelMedium),
              const Spacer(),
              Text(_date.difference(DateTime(now.year, now.month, now.day)).inDays >= 0
                      ? 'あと ${StudyGoal(id: '', title: '', date: _date).daysLeft()} 日'
                      : '',
                  style: theme.textTheme.titleSmall
                      ?.copyWith(color: AppleDesign.tint(context))),
            ],
          ),
          SizedBox(
            height: 160,
            child: CupertinoDatePicker(
              mode: CupertinoDatePickerMode.date,
              dateOrder: DatePickerDateOrder.ymd,
              initialDateTime: _date,
              minimumYear: now.year - 1,
              maximumYear: now.year + 6,
              onDateTimeChanged: (d) => setState(() => _date = d),
            ),
          ),
          const SizedBox(height: 14),
          FilledButton(
            key: const ValueKey('goal-save'),
            onPressed: canSave
                ? () => Navigator.pop<_GoalEdit>(context,
                    (title: _title.text.trim(), date: _date, delete: false))
                : null,
            child: const Text('保存'),
          ),
          if (widget.goal != null) ...[
            const SizedBox(height: 6),
            TextButton(
              onPressed: () => Navigator.pop<_GoalEdit>(context,
                  (title: '', date: _date, delete: true)),
              style: TextButton.styleFrom(foregroundColor: AppleDesign.red),
              child: const Text('この目標を消す'),
            ),
          ],
        ],
      ),
    );
  }
}
