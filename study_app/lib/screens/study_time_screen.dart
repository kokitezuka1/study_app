import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/flashcards.dart';
import '../data/streak_service.dart';
import '../data/study_goals.dart';
import '../data/study_log.dart';
import '../state/library_provider.dart';
import '../widgets/apple_design.dart';
import 'goals_screen.dart';

const _weekdays = ['月', '火', '水', '木', '金', '土', '日'];

/// 教科の候補。最近記録した教科、ノート・カードの教科、よく使う教科の順。
List<String> studySubjects(BuildContext context) {
  final out = <String>[];
  void add(String s) {
    final t = s.trim();
    if (t.isNotEmpty && !out.contains(t)) out.add(t);
  }

  final now = DateTime.now();
  for (var i = 0; i < 14; i++) {
    for (final e in StudyLog.instance
        .entriesOn(DateTime(now.year, now.month, now.day - i))) {
      add(e.subject);
    }
  }
  try {
    for (final d in context.read<LibraryProvider>().documents) {
      add(d.subject);
    }
  } on ProviderNotFoundException {
    // テストなど、ライブラリが無いとき。
  }
  for (final d in FlashcardStore.instance.decks) {
    add(d.subject);
  }
  for (final s in const [
    '英語',
    '数学',
    '国語',
    '物理',
    '化学',
    '生物',
    '日本史',
    '世界史',
    '地理',
    '情報'
  ]) {
    add(s);
  }
  return out;
}

String _dayLabel(DateTime d) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final diff = today.difference(DateTime(d.year, d.month, d.day)).inDays;
  final date = '${d.month}月${d.day}日(${_weekdays[d.weekday - 1]})';
  return switch (diff) {
    0 => '今日 $date',
    1 => '昨日 $date',
    _ => date,
  };
}

String _clock(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes % 60;
  final s = d.inSeconds % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

/// 自分で記録した勉強時間を、連続日数(今日の目標)にも数える。
void _countForStreak(BuildContext context, StudyEntry? entry) {
  if (entry == null) return;
  final now = DateTime.now();
  final today =
      '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  if (entry.date.isNotEmpty && entry.date != today) return;
  try {
    context.read<StreakService>().addStudySeconds(entry.seconds);
  } on ProviderNotFoundException {
    // テストなど。
  }
}

/// 勉強時間(Study Plus の代わり)。今日の合計・教科ごとの内訳・タイマー・1週間・記録の一覧。
class StudyTimeScreen extends StatefulWidget {
  const StudyTimeScreen({super.key, this.openEntry = false});

  /// 開いたらすぐ「記録する」を出す(ウィジェットの＋から)。
  final bool openEntry;

  @override
  State<StudyTimeScreen> createState() => _StudyTimeScreenState();
}

class _StudyTimeScreenState extends State<StudyTimeScreen> {
  final _log = StudyLog.instance;
  Timer? _clockTimer;

  @override
  void initState() {
    super.initState();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _log.timerRunning) setState(() {});
    });
    if (widget.openEntry) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _addEntry());
    }
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    super.dispose();
  }

  void _message(String text, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), action: action));
  }

  Future<void> _addEntry() async {
    final result = await showStudyEntrySheet(context);
    if (result == null || !mounted) return;
    final entry = _log.addManual(
      subject: result.subject,
      title: result.title,
      seconds: result.seconds,
      memo: result.memo,
      date: result.date,
    );
    _countForStreak(context, entry);
    _message('${formatStudyMinutes(entry.minutes)} を記録しました');
  }

  Future<void> _startTimer() async {
    final result = await showStudyEntrySheet(context, timer: true);
    if (result == null || !mounted) return;
    _log.startTimer(subject: result.subject, title: result.title);
  }

  Future<void> _finishTimer() async {
    final entry = _log.finishTimer();
    if (!mounted) return;
    if (entry == null) {
      _message('1分未満だったので記録しませんでした');
      return;
    }
    _countForStreak(context, entry);
    _message('${formatStudyMinutes(entry.minutes)} を記録しました');
  }

  Future<void> _discardTimer() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('タイマーを取り消しますか?'),
        content: const Text('測った時間は記録しません。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('続ける')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              style: TextButton.styleFrom(foregroundColor: AppleDesign.red),
              child: const Text('取り消す')),
        ],
      ),
    );
    if (ok == true) _log.discardTimer();
  }

  void _delete(StudyEntry e) {
    _log.removeManual(e.date, e.id);
    _message(
      '「${e.title.isEmpty ? e.subject : e.title}」を消しました',
      action: SnackBarAction(
        label: '元に戻す',
        onPressed: () => _log.addManual(
          subject: e.subject,
          title: e.title,
          seconds: e.seconds,
          memo: e.memo,
          date: DateTime.tryParse(e.date),
          source: e.source,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_log, StudyGoals.instance]),
      builder: (context, _) {
        final now = DateTime.now();
        final week = _log.weekMinutes(now: now);
        final days = [
          for (var i = 0; i < 7; i++)
            DateTime(now.year, now.month, now.day - i),
        ];
        var index = 0;
        return Scaffold(
          appBar: AppBar(
            title: const Text('勉強時間'),
            actions: [
              IconButton(
                key: const ValueKey('study-add'),
                tooltip: '勉強時間を記録',
                icon: const Icon(CupertinoIcons.plus),
                onPressed: _addEntry,
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
            children: [
              Entrance(
                id: 'study-today',
                child: _TodayCard(
                  minutes: week.last.$2,
                  yesterday: week[week.length - 2].$2,
                  bySubject: _log.minutesBySubject(now),
                  goal: StudyGoals.instance.main,
                  onGoal: () => Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const GoalsScreen())),
                  onAdd: _addEntry,
                ),
              ),
              const SizedBox(height: 12),
              Entrance(
                id: 'study-timer',
                index: ++index,
                child: _TimerCard(
                  active: _log.timerActive,
                  running: _log.timerRunning,
                  elapsed: _log.timerElapsed,
                  subject: _log.timerSubject,
                  title: _log.timerTitle,
                  onStart: _startTimer,
                  onPause: _log.pauseTimer,
                  onResume: _log.resumeTimer,
                  onFinish: _finishTimer,
                  onDiscard: _discardTimer,
                ),
              ),
              const SectionLabel('1週間'),
              Entrance(
                id: 'study-week',
                index: ++index,
                child: AppSurface(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                  child: StudyWeekBars(week: week),
                ),
              ),
              for (final day in days)
                if (_log.entriesOn(day).isNotEmpty) ...[
                  SectionLabel(
                    _dayLabel(day),
                    trailing: Text(
                      formatStudyMinutes((_log.secondsOn(day) / 60).round()),
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: AppleDesign.secondaryLabel(context),
                          fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                  ),
                  Entrance(
                    id: 'study-day-${day.day}',
                    index: ++index,
                    child: AppSurface(
                      child: Column(
                        children: [
                          for (final (i, e) in _log.entriesOn(day).indexed) ...[
                            if (i > 0)
                              Padding(
                                padding: const EdgeInsets.only(left: 60),
                                child: Divider(
                                    height: 0.5,
                                    color: AppleDesign.hairline(context)),
                              ),
                            _EntryRow(
                              entry: e,
                              onDelete: e.editable ? () => _delete(e) : null,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
            ],
          ),
        );
      },
    );
  }
}

/// 今日の合計と、教科ごとの内訳。目標の日までの日数も添える。
class _TodayCard extends StatelessWidget {
  const _TodayCard({
    required this.minutes,
    required this.yesterday,
    required this.bySubject,
    required this.goal,
    required this.onGoal,
    required this.onAdd,
  });

  final int minutes;
  final int yesterday;
  final Map<String, int> bySubject;
  final StudyGoal? goal;
  final VoidCallback onGoal;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final big = theme.textTheme.headlineLarge?.copyWith(
        fontSize: 38,
        height: 1.0,
        fontWeight: FontWeight.w600,
        letterSpacing: -1.2,
        fontFeatures: const [FontFeature.tabularFigures()]);
    final unit = theme.textTheme.bodyMedium?.copyWith(
        fontWeight: FontWeight.w600,
        color: AppleDesign.secondaryLabel(context));
    final diff = minutes - yesterday;
    final total = bySubject.values.fold(0, (s, v) => s + v);
    final shades = [
      AppleDesign.tint(context),
      AppleDesign.tint(context).withValues(alpha: 0.6),
      AppleDesign.tint(context).withValues(alpha: 0.38),
      AppleDesign.tint(context).withValues(alpha: 0.22),
    ];
    final subjects = bySubject.entries.where((e) => e.value > 0).toList();
    return AppSurface(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('今日', style: theme.textTheme.titleMedium),
              const Spacer(),
              if (goal != null)
                Pressable(
                  onTap: onGoal,
                  child: TagPill(
                    goal!.daysLeft() == 0
                        ? '${goal!.title} 当日'
                        : '${goal!.title}まで ${goal!.daysLeft()}日',
                    icon: CupertinoIcons.flag,
                  ),
                )
              else
                Pressable(
                  onTap: onGoal,
                  child: const TagPill('目標の日を決める', icon: CupertinoIcons.flag),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              if (minutes >= 60) ...[
                Text('${minutes ~/ 60}', style: big),
                Text(' 時間 ', style: unit),
              ],
              Text('${minutes % 60}', style: big),
              Text(' 分', style: unit),
              const Spacer(),
              Text(
                yesterday == 0 && minutes == 0
                    ? ''
                    : diff >= 0
                        ? '昨日より +${formatStudyMinutes(diff)}'
                        : '昨日より −${formatStudyMinutes(-diff)}',
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: AppleDesign.secondaryLabel(context)),
              ),
            ],
          ),
          const SizedBox(height: 14),
          // 教科ごとの内訳(1本の帯を教科で分ける)。
          ClipRSuperellipse(
            borderRadius: BorderRadius.circular(4),
            child: SizedBox(
              height: 8,
              child: total == 0
                  ? ColoredBox(color: AppleDesign.fill(context))
                  : Row(
                      children: [
                        for (final (i, e) in subjects.indexed)
                          Expanded(
                            flex: e.value,
                            child: Container(
                              margin: EdgeInsets.only(
                                  right: i == subjects.length - 1 ? 0 : 2),
                              color: shades[i.clamp(0, shades.length - 1)],
                            ),
                          ),
                      ],
                    ),
            ),
          ),
          const SizedBox(height: 10),
          if (subjects.isEmpty)
            Text('まだ記録がありません。右上の＋か、下のタイマーで記録できます。',
                style: theme.textTheme.bodySmall)
          else
            Wrap(
              spacing: 14,
              runSpacing: 6,
              children: [
                for (final (i, e) in subjects.indexed)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: ShapeDecoration(
                            color: shades[i.clamp(0, shades.length - 1)],
                            shape: AppleDesign.shape(2.5)),
                      ),
                      const SizedBox(width: 6),
                      Text(e.key,
                          style: theme.textTheme.labelMedium
                              ?.copyWith(fontWeight: FontWeight.w600)),
                      const SizedBox(width: 4),
                      Text(formatStudyMinutes(e.value),
                          style: theme.textTheme.labelMedium?.copyWith(
                              color: AppleDesign.secondaryLabel(context),
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ])),
                    ],
                  ),
              ],
            ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const ValueKey('study-add-inline'),
              onPressed: onAdd,
              icon: const Icon(CupertinoIcons.plus, size: 16),
              label: const Text('勉強時間を記録'),
            ),
          ),
        ],
      ),
    );
  }
}

/// 紙の問題集などを解く時間を測るタイマー。アプリを閉じても進み続ける。
class _TimerCard extends StatelessWidget {
  const _TimerCard({
    required this.active,
    required this.running,
    required this.elapsed,
    required this.subject,
    required this.title,
    required this.onStart,
    required this.onPause,
    required this.onResume,
    required this.onFinish,
    required this.onDiscard,
  });

  final bool active;
  final bool running;
  final Duration elapsed;
  final String subject;
  final String title;
  final VoidCallback onStart;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onFinish;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = [subject, title].where((s) => s.isNotEmpty).join(' ・ ');
    return AppSurface(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(CupertinoIcons.timer,
                        size: 15,
                        color: running
                            ? AppleDesign.tint(context)
                            : AppleDesign.secondaryLabel(context)),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        active
                            ? (running ? '計測中' : '一時停止中') +
                                (label.isEmpty ? '' : ' ・ $label')
                            : 'タイマー',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: running
                                ? AppleDesign.tint(context)
                                : AppleDesign.secondaryLabel(context)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  _clock(elapsed),
                  key: const ValueKey('study-timer-clock'),
                  style: theme.textTheme.headlineLarge?.copyWith(
                      fontSize: 32,
                      height: 1.05,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.8,
                      color: active
                          ? AppleDesign.label(context)
                          : AppleDesign.tertiaryLabel(context),
                      fontFeatures: const [FontFeature.tabularFigures()]),
                ),
                if (!active) ...[
                  const SizedBox(height: 4),
                  Text('紙の問題集など、アプリの外での勉強を測れます',
                      style: theme.textTheme.bodySmall),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          AnimatedSwitcher(
            duration: Motion.of(context, Motion.medium),
            switchInCurve: Motion.enter,
            switchOutCurve: Motion.exit,
            child: !active
                ? FilledButton.icon(
                    key: const ValueKey('study-timer-start'),
                    onPressed: onStart,
                    icon: const Icon(CupertinoIcons.play_fill, size: 15),
                    label: const Text('開始'),
                  )
                : Row(
                    key: const ValueKey('study-timer-controls'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: '取り消す',
                        onPressed: onDiscard,
                        icon: Icon(CupertinoIcons.xmark,
                            size: 18,
                            color: AppleDesign.secondaryLabel(context)),
                      ),
                      IconButton.outlined(
                        key: const ValueKey('study-timer-pause'),
                        tooltip: running ? '一時停止' : '再開',
                        onPressed: running ? onPause : onResume,
                        icon: Icon(
                            running
                                ? CupertinoIcons.pause_fill
                                : CupertinoIcons.play_fill,
                            size: 17),
                      ),
                      const SizedBox(width: 6),
                      FilledButton(
                        key: const ValueKey('study-timer-finish'),
                        onPressed: onFinish,
                        child: const Text('記録'),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// 1週間の勉強時間の棒グラフ(今日だけ強調の色)。
class StudyWeekBars extends StatelessWidget {
  const StudyWeekBars({super.key, required this.week, this.height = 96});

  final List<(DateTime, int)> week;
  final double height;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final maxMinutes =
        week.fold(0, (m, e) => e.$2 > m ? e.$2 : m).clamp(30, 1 << 30);
    final total = week.fold(0, (s, e) => s + e.$2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('合計 ${formatStudyMinutes(total)}',
                style: theme.textTheme.labelMedium
                    ?.copyWith(fontWeight: FontWeight.w600)),
            const Spacer(),
            Text('1日平均 ${formatStudyMinutes((total / 7).round())}',
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: AppleDesign.secondaryLabel(context))),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: height,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < week.length; i++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    child: Column(
                      children: [
                        Text(
                          week[i].$2 == 0 ? '' : '${week[i].$2}',
                          style: theme.textTheme.labelSmall?.copyWith(
                              fontSize: 10,
                              color: AppleDesign.tertiaryLabel(context),
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ]),
                        ),
                        const SizedBox(height: 3),
                        Expanded(
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: TweenAnimationBuilder<double>(
                              tween: Tween(
                                  end: (week[i].$2 / maxMinutes)
                                      .clamp(0.04, 1.0)),
                              duration: Motion.of(context, Motion.slow),
                              curve: Motion.enter,
                              builder: (context, v, _) => FractionallySizedBox(
                                heightFactor: v,
                                child: Container(
                                  decoration: ShapeDecoration(
                                    color: i == week.length - 1
                                        ? AppleDesign.tint(context)
                                        : AppleDesign.tint(context)
                                            .withValues(alpha: 0.28),
                                    shape: AppleDesign.shape(4),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(_weekdays[week[i].$1.weekday - 1],
                            style: theme.textTheme.labelSmall?.copyWith(
                                color: i == week.length - 1
                                    ? AppleDesign.label(context)
                                    : AppleDesign.tertiaryLabel(context),
                                fontWeight: i == week.length - 1
                                    ? FontWeight.w700
                                    : FontWeight.w500)),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({required this.entry, this.onDelete});

  final StudyEntry entry;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final e = entry;
    final icon = switch (e.source) {
      'timer' => CupertinoIcons.timer,
      'note' => CupertinoIcons.doc_text,
      'cards' => CupertinoIcons.rectangle_stack,
      _ => CupertinoIcons.pencil,
    };
    final at = e.at;
    final detail = [
      if (e.subject.isNotEmpty) e.subject,
      switch (e.source) {
        'timer' => 'タイマー',
        'note' => 'ノート',
        'cards' => 'カード',
        _ => '手入力',
      },
      if (at != null) '${at.hour}:${at.minute.toString().padLeft(2, '0')}',
      if (e.memo.isNotEmpty) e.memo,
    ].join(' ・ ');
    final row = Padding(
      padding: const EdgeInsets.fromLTRB(14, 11, 16, 11),
      child: Row(
        children: [
          IconTile(icon, size: 30),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(e.title.isEmpty ? e.subject : e.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall),
                const SizedBox(height: 2),
                Text(detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Text(formatStudyMinutes(e.minutes),
              style: theme.textTheme.titleSmall?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()])),
        ],
      ),
    );
    if (onDelete == null) return row;
    return Dismissible(
      key: ValueKey('entry-${e.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        color: AppleDesign.red,
        child: const Icon(CupertinoIcons.trash, color: Colors.white, size: 20),
      ),
      onDismissed: (_) => onDelete!(),
      child: row,
    );
  }
}

/// 記録シートの結果。
typedef StudyEntryInput = ({
  String subject,
  String title,
  int seconds,
  String memo,
  DateTime date,
});

/// 勉強時間を記録するシート。[timer] のときは教科と内容だけを聞く(タイマーを始める前)。
Future<StudyEntryInput?> showStudyEntrySheet(BuildContext context,
    {bool timer = false}) {
  final subjects = studySubjects(context);
  return showModalBottomSheet<StudyEntryInput>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _EntrySheet(subjects: subjects, timer: timer),
  );
}

class _EntrySheet extends StatefulWidget {
  const _EntrySheet({required this.subjects, required this.timer});

  final List<String> subjects;
  final bool timer;

  @override
  State<_EntrySheet> createState() => _EntrySheetState();
}

class _EntrySheetState extends State<_EntrySheet> {
  late String _subject = widget.subjects.isEmpty ? '' : widget.subjects.first;
  final _title = TextEditingController();
  final _memo = TextEditingController();
  final _newSubject = TextEditingController();
  bool _typingSubject = false;
  Duration _duration = const Duration(minutes: 30);
  int _pickerVersion = 0;
  int _daysAgo = 0;

  @override
  void dispose() {
    _title.dispose();
    _memo.dispose();
    _newSubject.dispose();
    super.dispose();
  }

  String get _effectiveSubject =>
      _typingSubject ? _newSubject.text.trim() : _subject;

  List<String> get _suggestions {
    final out = <String>[];
    for (final t
        in StudyLog.instance.recentTitles(subject: _effectiveSubject)) {
      if (!out.contains(t)) out.add(t);
    }
    for (final d in FlashcardStore.instance.decks) {
      if (d.subject == _effectiveSubject && !out.contains(d.title)) {
        out.add(d.title);
      }
    }
    return out.take(8).toList();
  }

  void _save() {
    final now = DateTime.now();
    Navigator.pop<StudyEntryInput>(context, (
      subject: _effectiveSubject,
      title: _title.text.trim(),
      seconds: _duration.inSeconds,
      memo: _memo.text.trim(),
      date: DateTime(
          now.year, now.month, now.day - _daysAgo, now.hour, now.minute),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canSave = _effectiveSubject.isNotEmpty &&
        (widget.timer || _duration.inMinutes > 0);
    final suggestions = _suggestions;
    return Padding(
      padding: EdgeInsets.fromLTRB(
          20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.timer ? 'タイマーを始める' : '勉強時間を記録',
                style: AppleDesign.heading(context).copyWith(fontSize: 20)),
            const SizedBox(height: 14),
            Text('教科', style: theme.textTheme.labelMedium),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final s in widget.subjects)
                  ChoiceChip(
                    label: Text(s),
                    selected: !_typingSubject && _subject == s,
                    onSelected: (_) => setState(() {
                      _subject = s;
                      _typingSubject = false;
                    }),
                  ),
                ChoiceChip(
                  avatar: const Icon(CupertinoIcons.plus, size: 14),
                  label: const Text('ほかの教科'),
                  selected: _typingSubject,
                  onSelected: (_) => setState(() => _typingSubject = true),
                ),
              ],
            ),
            if (_typingSubject) ...[
              const SizedBox(height: 8),
              TextField(
                controller: _newSubject,
                autofocus: true,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(hintText: '教科の名前'),
              ),
            ],
            const SizedBox(height: 16),
            Text('内容(教材など・任意)', style: theme.textTheme.labelMedium),
            const SizedBox(height: 6),
            TextField(
              key: const ValueKey('study-entry-title'),
              controller: _title,
              decoration:
                  const InputDecoration(hintText: '例: 青チャート 数II p.120–128'),
            ),
            if (suggestions.isNotEmpty) ...[
              const SizedBox(height: 8),
              SizedBox(
                height: 32,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final t in suggestions)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ActionChip(
                          label: Text(t, overflow: TextOverflow.ellipsis),
                          onPressed: () => setState(() => _title.text = t),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            if (!widget.timer) ...[
              const SizedBox(height: 16),
              Row(
                children: [
                  Text('時間', style: theme.textTheme.labelMedium),
                  const Spacer(),
                  Text(formatStudyMinutes(_duration.inMinutes),
                      style: theme.textTheme.titleSmall?.copyWith(
                          color: AppleDesign.tint(context),
                          fontFeatures: const [FontFeature.tabularFigures()])),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                children: [
                  for (final m in const [15, 30, 45, 60, 90, 120])
                    ChoiceChip(
                      label: Text(formatStudyMinutes(m)),
                      selected: _duration.inMinutes == m,
                      onSelected: (_) => setState(() {
                        _duration = Duration(minutes: m);
                        _pickerVersion++;
                      }),
                    ),
                ],
              ),
              SizedBox(
                height: 132,
                child: CupertinoTimerPicker(
                  key: ValueKey('picker-$_pickerVersion'),
                  mode: CupertinoTimerPickerMode.hm,
                  initialTimerDuration: _duration,
                  onTimerDurationChanged: (d) => setState(() => _duration = d),
                ),
              ),
              const SizedBox(height: 10),
              Text('日付', style: theme.textTheme.labelMedium),
              const SizedBox(height: 6),
              GlassSegmented<int>(
                segments: const [(0, '今日'), (1, '昨日'), (2, 'おととい')],
                selected: _daysAgo,
                onChanged: (v) => setState(() => _daysAgo = v),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _memo,
                decoration: const InputDecoration(hintText: 'メモ(任意)'),
              ),
            ],
            const SizedBox(height: 18),
            FilledButton.icon(
              key: const ValueKey('study-entry-save'),
              onPressed: canSave ? _save : null,
              icon: Icon(
                  widget.timer
                      ? CupertinoIcons.play_fill
                      : CupertinoIcons.checkmark,
                  size: 16),
              label: Text(widget.timer ? '始める' : '記録する'),
            ),
          ],
        ),
      ),
    );
  }
}
