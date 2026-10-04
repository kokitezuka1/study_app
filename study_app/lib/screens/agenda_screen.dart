import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/agenda_service.dart';
import '../data/assignment_service.dart';
import '../data/flashcards.dart';
import '../data/notification_service.dart';
import '../data/repository.dart';
import '../models/models.dart';
import '../state/library_provider.dart';
import '../widgets/apple_design.dart';
import '../widgets/loading_dialog.dart';
import 'document_screen.dart';
import 'flashcards_screen.dart';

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
              'Obsidian の日記(前日の気分・体調・やりたいこと・予定)と Study Record を必ず読み、'
              '成績・課題の提出日・小テスト・時間割と合わせて、'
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
              icon: const Icon(CupertinoIcons.arrow_clockwise),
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

  /// カードの項目: 指定の範囲のカードをめくり、全部終えたらチェックを付ける。
  Future<void> _openCards(AgendaItem item) async {
    final range = item.cards!;
    final store = FlashcardStore.instance;
    if (store.deck(range.deck) == null || store.missingParts(range.deck)) {
      await withLoadingDialog(context, 'カードを読み込んでいます…', store.refresh);
    }
    if (!mounted) return;
    final cards = store.select(range);
    if (cards.isEmpty) {
      _message(
          store.deck(range.deck) == null ? 'カードがまだサーバーにありません' : '出すカードがありません');
      return;
    }
    final done = await openFlashcardSession(context,
        title: range.describe(store.deck(range.deck)),
        cards: [for (final c in cards) (range.deck, c)]);
    if (done && mounted && !_service.isChecked(_date, item.id)) {
      _service.toggle(_date, item.id);
    }
  }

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
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: GlassSegmented<String>(
                        selected: _date,
                        segments: [
                          (AgendaService.today, '今日'),
                          (_tomorrow, '明日'),
                        ],
                        onChanged: (v) {
                          if (v == _date) return;
                          setState(() => _date = v);
                          _refresh();
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        shape: const StadiumBorder(),
                      ),
                      onPressed:
                          _service.generating != null ? null : _regenerate,
                      icon:
                          const Icon(CupertinoIcons.arrow_clockwise, size: 15),
                      label: Text(agenda == null ? '予定を作る' : '作り直す'),
                    ),
                  ],
                ),
                AnimatedSize(
                  duration: Motion.medium,
                  curve: Motion.standard,
                  child: _service.generating == null
                      ? const SizedBox(width: double.infinity)
                      : Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: AppSurface(
                            padding: const EdgeInsets.all(14),
                            child: Row(
                              children: [
                                const SizedBox.square(
                                  dimension: 18,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2.2),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: AnimatedSwitcher(
                                    duration: Motion.medium,
                                    child: Text(_service.generating!,
                                        key: ValueKey(_service.generating),
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodyMedium),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                ),
                if (_service.lastError != null && agenda == null) ...[
                  const SizedBox(height: 12),
                  Text(_service.lastError!,
                      style: const TextStyle(color: Colors.red)),
                ],
                const SizedBox(height: 14),
                AnimatedSwitcher(
                  duration: Motion.of(context, Motion.medium),
                  switchInCurve: Motion.enter,
                  switchOutCurve: Motion.exit,
                  transitionBuilder: (child, a) => FadeTransition(
                    opacity: a,
                    child: SlideTransition(
                      position:
                          Tween(begin: const Offset(0, 0.02), end: Offset.zero)
                              .animate(a),
                      child: child,
                    ),
                  ),
                  child: Column(
                    key: ValueKey('agenda-$_date-${agenda == null}'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: agenda == null
                        ? [_empty(context)]
                        : _agendaView(context, agenda),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// 予定を作った後に日記が書き足されたとき。
  Widget _diaryChangedBanner(BuildContext context) {
    final theme = Theme.of(context);
    return AppSurface(
      key: const ValueKey('agenda-diary-changed'),
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      child: Row(
        children: [
          Icon(CupertinoIcons.book, size: 18, color: AppleDesign.tint(context)),
          const SizedBox(width: 10),
          Expanded(
            child: Text('予定を作った後に日記が書き足されました。今の気分や予定に合わせて作り直せます。',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: AppleDesign.label(context))),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: _service.generating != null ? null : _regenerate,
            child: const Text('作り直す'),
          ),
        ],
      ),
    );
  }

  /// 日記(前日の気分・体調・やりたいこと・予定)から読み取ったことと、その反映。
  Widget _diaryCard(BuildContext context, AgendaDiary diary) {
    final theme = Theme.of(context);
    String md(String iso) {
      final p = iso.split('-');
      return p.length == 3 ? '${int.parse(p[1])}/${int.parse(p[2])}' : iso;
    }

    final sources = [
      if (diary.read.isNotEmpty) '日記 ${diary.read.map(md).join('・')}',
      if (diary.studyRecords.isNotEmpty)
        'Study Record ${diary.studyRecords.map(md).join('・')}',
    ].join(' ／ ');
    Widget list(String title, List<String> items) => Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: AppleDesign.secondaryLabel(context))),
              const SizedBox(height: 4),
              for (final t in items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 7, right: 8),
                        child: Container(
                          width: 4,
                          height: 4,
                          decoration: BoxDecoration(
                              color: AppleDesign.tertiaryLabel(context),
                              shape: BoxShape.circle),
                        ),
                      ),
                      Expanded(
                          child: Text(t, style: theme.textTheme.bodySmall
                              ?.copyWith(color: AppleDesign.label(context)))),
                    ],
                  ),
                ),
            ],
          ),
        );
    return AppSurface(
      key: const ValueKey('agenda-diary'),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IconTile(CupertinoIcons.book, size: 26),
              const SizedBox(width: 10),
              Text('日記から', style: theme.textTheme.titleSmall),
              const SizedBox(width: 10),
              Expanded(
                child: Text(sources,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: AppleDesign.tertiaryLabel(context))),
              ),
            ],
          ),
          if (diary.mood.isNotEmpty || diary.health.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (diary.mood.isNotEmpty) TagPill('気分 ${diary.mood}'),
                if (diary.health.isNotEmpty) TagPill('体調 ${diary.health}'),
              ],
            ),
          ],
          if (diary.adjust.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(diary.adjust,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.5)),
          ],
          if (diary.wishes.isNotEmpty) list('やりたいこと', diary.wishes),
          if (diary.events.isNotEmpty) list('今日の予定', diary.events),
          if (diary.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                  diary.read.isEmpty
                      ? '前日・今日の日記が見つかりませんでした。日記を書いてから「作り直す」と、気分や予定に合わせます。'
                      : '日記から読み取れることはありませんでした。',
                  style: theme.textTheme.bodySmall),
            ),
        ],
      ),
    );
  }

  Widget _empty(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 56, horizontal: 24),
        child: Column(
          children: [
            const IconTile(CupertinoIcons.calendar, size: 48),
            const SizedBox(height: 16),
            Text(_service.loading ? '読み込んでいます…' : 'まだ予定がありません',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              '毎朝6:50ごろに自動で作られます。「予定を作る」で今すぐ作れます。',
              textAlign: TextAlign.center,
              style: AppleDesign.caption(context),
            ),
          ],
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
    final allDone = items.isNotEmpty && done == items.length;
    final ringColor = AppleDesign.tint(context);
    final made = agenda.generatedAt?.toLocal();
    return [
      Entrance(
        id: 'agenda-summary-$_date',
        child: AppSurface(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  ProgressRing(
                    value: items.isEmpty ? 0 : done / items.length,
                    size: 64,
                    stroke: 7,
                    color: ringColor,
                    child: allDone
                        ? Icon(CupertinoIcons.checkmark_alt,
                            color: ringColor, size: 28)
                        : Text(
                            '${items.isEmpty ? 0 : (done * 100 / items.length).round()}%',
                            style: theme.textTheme.labelMedium
                                ?.copyWith(fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            AnimatedCount(done,
                                style: theme.textTheme.headlineMedium
                                    ?.copyWith(height: 1.1)),
                            Text(' / ${items.length} 完了',
                                style: theme.textTheme.titleMedium?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ThinProgress(
                            value: totalMinutes == 0
                                ? 0
                                : doneMinutes / totalMinutes,
                            color: ringColor),
                        const SizedBox(height: 5),
                        Text('$doneMinutes / $totalMinutes 分',
                            style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
                ],
              ),
              if (agenda.summary.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(agenda.summary,
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.55)),
              ],
              if (agenda.notes.isNotEmpty) ...[
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 2),
                      child: Icon(CupertinoIcons.exclamationmark_circle,
                          size: 15, color: AppleDesign.orange),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                        child: Text(agenda.notes,
                            style: theme.textTheme.bodySmall)),
                  ],
                ),
              ],
              if (made != null) ...[
                const SizedBox(height: 10),
                Text(
                  '${agenda.source == 'app' ? 'アプリから' : '毎朝の自動で'}作成 '
                  '${made.hour}:${made.minute.toString().padLeft(2, '0')}'
                  '${agenda.request.isNotEmpty ? ' ・ 要望: ${agenda.request}' : ''}',
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: AppleDesign.tertiaryLabel(context)),
                ),
              ],
            ],
          ),
        ),
      ),
      if (_date == AgendaService.today &&
          _service.diaryChangedSince(_date)) ...[
        const SizedBox(height: 12),
        Entrance(
          id: 'agenda-diary-changed-$_date',
          child: _diaryChangedBanner(context),
        ),
      ],
      if (!agenda.diary.isEmpty ||
          agenda.diary.read.isNotEmpty ||
          agenda.diaryUpdatedAt > 0) ...[
        const SizedBox(height: 12),
        Entrance(
          id: 'agenda-diary-$_date',
          child: _diaryCard(context, agenda.diary),
        ),
      ],
      const SizedBox(height: 14),
      for (var i = 0; i < agenda.blocks.length; i++)
        Entrance(
          id: 'agenda-block-$_date-${agenda.blocks[i].id}',
          index: i + 1,
          child: _blockCard(context, agenda.blocks[i]),
        ),
      if (agenda.deadlines.isNotEmpty) ...[
        _sectionTitle(context, '近い提出・テスト'),
        AppSurface(
          child: Column(
            children: [
              for (var i = 0; i < agenda.deadlines.length; i++) ...[
                if (i > 0) const _InsetDivider(indent: 70),
                _dateRow(context, agenda.deadlines[i].$1,
                    agenda.deadlines[i].$2, agenda.deadlines[i].$3),
              ],
            ],
          ),
        ),
      ],
      if (agenda.untilDays.isNotEmpty) ...[
        _sectionTitle(
            context,
            '${agenda.untilTitle.isEmpty ? '次のテスト' : agenda.untilTitle}'
            '${agenda.untilDate.isEmpty ? '' : '(${_md(agenda.untilDate)})'}まで'),
        AppSurface(
          child: Column(
            children: [
              for (var i = 0; i < agenda.untilDays.length; i++) ...[
                if (i > 0) const _InsetDivider(indent: 70),
                _dateRow(context, agenda.untilDays[i].$1,
                    agenda.untilDays[i].$2, ''),
              ],
            ],
          ),
        ),
      ],
    ];
  }

  /// カレンダーの日めくりのような日付と、その日のこと。
  Widget _dateRow(BuildContext context, String date, String title, String sub) {
    final theme = Theme.of(context);
    final p = date.split('-');
    final month = p.length == 3 ? '${int.tryParse(p[1]) ?? p[1]}月' : '';
    final day = p.length == 3 ? '${int.tryParse(p[2]) ?? p[2]}' : date;
    final isToday = date == AgendaService.today;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 46,
            decoration: ShapeDecoration(
              color: AppleDesign.surface(context),
              shape: AppleDesign.shape(10,
                  side: BorderSide(color: AppleDesign.hairline(context))),
            ),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text(month,
                      style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 9.5,
                          color: isToday
                              ? AppleDesign.tint(context)
                              : AppleDesign.secondaryLabel(context))),
                ),
                Expanded(
                  child: Center(
                    child: Text(day,
                        style: theme.textTheme.titleMedium
                            ?.copyWith(height: 1, fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.bodyLarge),
                if (sub.isNotEmpty || isToday)
                  Text([if (isToday) '今日', if (sub.isNotEmpty) sub].join(' ・ '),
                      style: theme.textTheme.bodySmall?.copyWith(
                          color: isToday ? AppleDesign.tint(context) : null)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _md(String ymd) {
    final p = ymd.split('-');
    if (p.length != 3) return ymd;
    return '${int.tryParse(p[1]) ?? p[1]}/${int.tryParse(p[2]) ?? p[2]}';
  }

  Widget _sectionTitle(BuildContext context, String text) =>
      SectionLabel(text, padding: const EdgeInsets.fromLTRB(4, 14, 4, 8));

  static IconData _blockIcon(String kind) => switch (kind) {
        'morning' => CupertinoIcons.sunrise_fill,
        'commute' => CupertinoIcons.tram_fill,
        'class' => CupertinoIcons.book_fill,
        'break' => CupertinoIcons.cart_fill,
        'after_school' => CupertinoIcons.music_note_2,
        'home' => CupertinoIcons.house_fill,
        'night' => CupertinoIcons.moon_fill,
        _ => CupertinoIcons.clock_fill,
      };

  Widget _blockCard(BuildContext context, AgendaBlock block) {
    final theme = Theme.of(context);
    final allDone = block.items.isNotEmpty &&
        block.items.every((i) => _service.isChecked(_date, i.id));
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppSurface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 16, 6),
              child: Row(
                children: [
                  AnimatedSwitcher(
                    duration: Motion.medium,
                    switchInCurve: Motion.settle,
                    transitionBuilder: (c, a) =>
                        ScaleTransition(scale: a, child: c),
                    child: IconTile(
                      allDone
                          ? CupertinoIcons.checkmark_alt
                          : _blockIcon(block.kind),
                      key: ValueKey(allDone),
                      color: allDone ? AppleDesign.tint(context) : null,
                      size: 28,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(block.slot, style: theme.textTheme.titleMedium),
                  ),
                  if (block.timeText.isNotEmpty)
                    Text(block.timeText,
                        style: theme.textTheme.labelMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontFeatures: const [
                              FontFeature.tabularFigures()
                            ])),
                ],
              ),
            ),
            for (var i = 0; i < block.items.length; i++) ...[
              if (i > 0) const _InsetDivider(indent: 52),
              _itemRow(context, block.items[i]),
            ],
            const SizedBox(height: 6),
          ],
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
    final muted = theme.colorScheme.onSurfaceVariant;
    Widget? action;
    if (item.cards != null) {
      action = _actionPill(context, CupertinoIcons.rectangle_stack_fill, 'カード',
          AppleDesign.indigo, () => _openCards(item));
    } else if (hasNote) {
      action = _actionPill(
          context,
          item.assignmentId.isNotEmpty
              ? CupertinoIcons.pencil_outline
              : CupertinoIcons.book_fill,
          item.assignmentId.isNotEmpty ? '問題' : 'ノート',
          AppleDesign.tint(context),
          () => _openItem(item));
    }
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: ValueKey('agenda-item-${item.id}'),
        onTap: () => _service.toggle(_date, item.id),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 4, 14, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CheckCircle(
                checked: checked,
                onChanged: (_) => _service.toggle(_date, item.id),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AnimatedDefaultTextStyle(
                        duration: Motion.medium,
                        curve: Motion.standard,
                        style: theme.textTheme.bodyLarge!.copyWith(
                          color: checked ? muted : null,
                          decoration: checked
                              ? TextDecoration.lineThrough
                              : TextDecoration.none,
                          decorationColor: muted,
                        ),
                        child: Text(item.task),
                      ),
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (item.subject.isNotEmpty) TagPill(item.subject),
                          if (item.minutes > 0)
                            _meta(context, CupertinoIcons.timer,
                                '${item.minutes}分', muted),
                          if (item.due.isNotEmpty)
                            _meta(context, CupertinoIcons.flag_fill,
                                '締切 ${_md(item.due)}', AppleDesign.red),
                          if (item.cards case final range?)
                            _meta(
                                context,
                                CupertinoIcons.rectangle_stack,
                                range.describe(
                                    FlashcardStore.instance.deck(range.deck)),
                                AppleDesign.indigo),
                        ],
                      ),
                      if (item.reason.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(item.reason, style: theme.textTheme.bodySmall),
                      ],
                      if (item.problemError.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text('問題ノートを作れませんでした: ${item.problemError}',
                            style: theme.textTheme.bodySmall
                                ?.copyWith(color: AppleDesign.red)),
                      ],
                    ],
                  ),
                ),
              ),
              if (action != null)
                Padding(
                  padding: const EdgeInsets.only(left: 8, top: 8),
                  child: action,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _meta(BuildContext context, IconData icon, String text, Color color) =>
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 3),
          Text(text,
              style: Theme.of(context)
                  .textTheme
                  .labelMedium
                  ?.copyWith(color: color, fontWeight: FontWeight.w500)),
        ],
      );

  Widget _actionPill(BuildContext context, IconData icon, String label,
      Color color, VoidCallback onTap) {
    final theme = Theme.of(context);
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: ShapeDecoration(
          color: AppleDesign.surface(context),
          shape: AppleDesign.shape(8,
              side: BorderSide(color: AppleDesign.hairline(context))),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: AppleDesign.secondaryLabel(context)),
            const SizedBox(width: 5),
            Text(label,
                style: theme.textTheme.labelMedium?.copyWith(
                    color: AppleDesign.label(context),
                    fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}

/// 面の中の区切り線(左を少し空ける)。
class _InsetDivider extends StatelessWidget {
  const _InsetDivider({this.indent = 16});

  final double indent;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(left: indent),
        child: Divider(height: 0.5, color: AppleDesign.hairline(context)),
      );
}
