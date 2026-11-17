import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/agenda_service.dart';
import '../data/assignment_service.dart';
import '../data/class_questions.dart';
import '../data/flashcards.dart';
import '../data/notification_service.dart';
import '../data/repository.dart';
import '../models/models.dart';
import '../state/library_provider.dart';
import '../widgets/apple_design.dart';
import '../widgets/content_width.dart';
import '../widgets/brief_card.dart';
import '../widgets/class_question_sheet.dart';
import '../widgets/context_menu.dart';
import '../widgets/loading_dialog.dart';
import '../widgets/sapuri_agenda_section.dart';
import 'document_screen.dart';
import 'flashcards_screen.dart';
import 'typed_answer_screen.dart';

/// 学習マネージャーの「今日の予定」。時間帯ごとに、何を何分やるかを並べ、
/// 終わったらチェックする。項目から、関係するノートや問題ノートを開ける。
class AgendaScreen extends StatefulWidget {
  const AgendaScreen({
    super.key,
    this.initialDate,
    this.focusBlock,
    this.rebuildOnOpen = false,
  });

  /// 開いてすぐ「予定を作り直す」の入力を出す(ホームの知らせから)。
  final bool rebuildOnOpen;

  /// 開く日(nullなら今日)。
  final String? initialDate;

  /// 開いたときにその時間帯まで送って目立たせる(通知・ウィジェットから)。
  /// 空文字なら、いま・次にやる時間帯。nullなら送らない。
  final String? focusBlock;

  @override
  State<AgendaScreen> createState() => _AgendaScreenState();
}

class _AgendaScreenState extends State<AgendaScreen> {
  AgendaService get _service => AgendaService.instance;
  late String _date = widget.initialDate ?? AgendaService.today;

  /// 時間帯のカード(そこまで送るため)と、いま目立たせている時間帯。
  final Map<String, GlobalKey> _blockKeys = {};
  String? _highlight;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _refresh();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.rebuildOnOpen) {
        unawaited(_regenerate());
      } else {
        unawaited(_askNotifyOnce());
      }
    });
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

  /// 閉じても消さない要望欄の下書き(作ったら空にする)。
  static String _requestDraft = '';

  Future<void> _regenerate() async {
    final controller = TextEditingController(text: _requestDraft);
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
    // スワイプなどで閉じたときは下書きを残し、「作る」を押したら空にする。
    _requestDraft = request == null ? controller.text : '';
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

  /// 項目のチェック。授業でわからなかったことの振り返りなら、わかった(解決)にもする。
  void _toggleItem(AgendaItem item) {
    _service.toggle(_date, item.id);
    if (item.classQuestion.isNotEmpty) {
      unawaited(ClassQuestions.instance
          .setResolved(item.classQuestion, _service.isChecked(_date, item.id)));
    }
  }

  /// 授業でわからなかったことを記録したノートの、そのページを開く。
  Future<void> _openQuestion(ClassQuestion q) async {
    final doc = context.read<StudyRepository>().documentById(q.noteId);
    if (doc == null || doc.trashed) {
      _message('ノートがこの端末にありません');
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
          builder: (_) => DocumentScreen(doc: doc, initialPageIndex: q.page)),
    );
  }

  /// 授業でわからなかったこと: まだ解決していないものと、記録するボタン。
  Widget _questionsCard(BuildContext context) {
    final theme = Theme.of(context);
    final open = ClassQuestions.instance.open;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppSurface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 8, 4),
              child: Row(
                children: [
                  IconTile(CupertinoIcons.question_circle_fill,
                      color: AppleDesign.orange, size: 28),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                        open.isEmpty
                            ? '授業でわからなかったこと'
                            : '授業でわからなかったこと（${open.length}）',
                        style: theme.textTheme.titleMedium),
                  ),
                  TextButton.icon(
                    key: const ValueKey('class-question-add'),
                    onPressed: () async {
                      if (await showClassQuestionSheet(context) && mounted) {
                        _message('記録しました。明日の予定で振り返りのタスクになります');
                      }
                    },
                    icon: const Icon(CupertinoIcons.add, size: 16),
                    label: const Text('記録'),
                  ),
                ],
              ),
            ),
            if (open.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(52, 0, 16, 12),
                child: Text('授業でわからなかったことを記録すると、次の日の予定で振り返りのタスクになります。',
                    style: theme.textTheme.bodySmall),
              ),
            for (final q in open)
              Padding(
                padding: const EdgeInsets.fromLTRB(52, 2, 8, 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: q.noteId.isEmpty ? null : () => _openQuestion(q),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(q.text, style: theme.textTheme.bodyMedium),
                            const SizedBox(height: 2),
                            Text(
                                [
                                  if (q.subject.isNotEmpty) q.subject,
                                  if (q.date.length >= 10) _md(q.date),
                                  if (q.noteId.isNotEmpty)
                                    'ノート${q.page == null ? '' : ' ${q.page! + 1}ページ'}を開く',
                                ].join(' ・ '),
                                style: theme.textTheme.bodySmall),
                          ],
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () =>
                          ClassQuestions.instance.setResolved(q.id, true),
                      child: const Text('わかった'),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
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
    // ほかの端末で答えた分を受け取ってから選ぶ。
    await store.catchUp();
    if (!mounted) return;
    final all = store.select(range);
    // 一度正解して次の復習日が先のカードは出さない。全部済んでいれば、めくり直すか聞く。
    final left = await unfinishedOrAsk(context, range.deck, all);
    if (!mounted) return;
    if (left == null) {
      // 範囲は済んでいて、めくり直さなかった。項目は終わったことにする。
      if (!_service.isChecked(_date, item.id)) _service.toggle(_date, item.id);
      return;
    }
    final cards = left;
    if (cards.isEmpty) {
      final deck = store.deck(range.deck);
      final noPages = range.by == 'page' &&
          deck != null &&
          deck.parts.isNotEmpty &&
          deck.parts.every((p) => p.by == 'no');
      _message(deck == null
          ? 'カードがまだサーバーにありません'
          : noPages
              ? '「${deck.title}」のカードには本のページが入っていないので、ページの範囲では出せません。束の画面から番号で選んでください'
              : '出すカードがありません(${range.describe(deck)})');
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
      // 英文和訳・構文など文章の問題はキーボードで答える(数学・理科は手書きのノート)。
      if (await TypedAnswerScreen.openIfTyped(context, assignment,
          onHandwrite: () => unawaited(_openAssignmentNote(assignment)))) {
        return;
      }
      await _openAssignmentNote(assignment);
      return;
    }
    final doc = item.noteId.isEmpty ? null : repo.documentById(item.noteId);
    if (doc == null || doc.trashed) {
      _message('ノートがこの端末にありません');
      return;
    }
    await _openDoc(doc);
  }

  /// 問題を、手書きで解く問題ノートとして開く(初めてなら取り込む)。
  Future<void> _openAssignmentNote(Assignment assignment) async {
    final repo = context.read<StudyRepository>();
    final library = context.read<LibraryProvider>();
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
  }

  Assignment? _assignment(String id) {
    for (final a in AssignmentService.instance.items) {
      if (a.assignmentId == id) return a;
    }
    return null;
  }

  static String _leadLabel(int lead) => lead == 0 ? '時間ちょうどに通知' : '$lead分前に通知';

  Future<void> _setNotify(NotificationService notifications, int lead) async {
    final on = lead >= 0;
    final ok = await notifications.setAgendaEnabled(on, lead: on ? lead : null);
    _message(on
        ? (ok
            ? '予定の時間帯が始まる${lead == 0 ? 'とき' : '$lead分前'}に、やることを通知します'
            : '通知が許可されていません。設定アプリで許可してください')
        : '予定の通知をオフにしました');
  }

  /// 予定の通知をまだ決めていなければ、最初に一度だけ聞く。
  Future<void> _askNotifyOnce() async {
    final notifications = _notifications(context);
    if (notifications == null ||
        notifications.agendaEnabled ||
        notifications.agendaAsked) {
      return;
    }
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('予定を通知しますか？'),
        content: const Text('最優先のタスクが夜まで残っていたら20時に知らせます'
            '(時間帯の予定のときは、時間帯が始まるときに知らせます)。'
            'あとから右上のベルで、5分前・10分前やオフに変えられます。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('今はしない')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('通知する')),
        ],
      ),
    );
    if (!mounted) return;
    if (yes == true) {
      await _setNotify(notifications, 0);
    } else {
      await notifications.setAgendaEnabled(false);
    }
  }

  /// 次の通知(オンのとき)。予定の上に小さく出す。
  Widget _nextAlert(BuildContext context) {
    final notifications = _notifications(context);
    final next = notifications?.nextAgendaAlert;
    if (notifications == null || !notifications.agendaEnabled || next == null) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final (at, title) = next;
    String two(int v) => v.toString().padLeft(2, '0');
    final today = DateTime.now();
    final day = at.day == today.day ? '' : '${at.month}/${at.day} ';
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          Icon(CupertinoIcons.bell_fill,
              size: 13, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Expanded(
            child: Text('次の通知 $day${two(at.hour)}:${two(at.minute)} ・ $title',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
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
              builder: (context, _) => PopupMenuButton<int>(
                key: const ValueKey('agenda-notify'),
                tooltip: notifications.agendaEnabled
                    ? '予定の通知: ${_leadLabel(notifications.agendaLead)}'
                    : '予定の通知: オフ',
                icon: Icon(notifications.agendaEnabled
                    ? CupertinoIcons.bell_fill
                    : CupertinoIcons.bell_slash),
                // -1 はオフ、それ以外は始まる何分前に知らせるか。
                onSelected: (lead) => _setNotify(notifications, lead),
                itemBuilder: (context) => [
                  for (final lead in const [0, 5, 10])
                    CheckedPopupMenuItem(
                      value: lead,
                      checked: notifications.agendaEnabled &&
                          notifications.agendaLead == lead,
                      child: Text(_leadLabel(lead)),
                    ),
                  CheckedPopupMenuItem(
                    value: -1,
                    checked: !notifications.agendaEnabled,
                    child: const Text('通知しない'),
                  ),
                ],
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
      body: ContentWidth(
          child: AnimatedBuilder(
        animation: Listenable.merge(
            [_service, AssignmentService.instance, ClassQuestions.instance]),
        builder: (context, _) {
          final agenda = _service.agendaFor(_date);
          if (agenda != null) _focusBlockOnce(agenda);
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
                if (_date == AgendaService.today)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: BriefChangeBanner(onRebuild: _regenerate),
                  ),
                if (_notifications(context) case final notifications?)
                  AnimatedBuilder(
                    animation: notifications,
                    builder: (context, _) => _nextAlert(context),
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
                    children: [
                      ...(agenda == null
                          ? [_empty(context)]
                          : _agendaView(context, agenda)),
                      SapuriAgendaSection(date: _date),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      )),
    );
  }

  /// 優先度順(最優先 → できれば今日 → 余裕があれば)に並べたまとまり。
  /// 時間帯の古い予定は、そのままの順。
  List<AgendaBlock> _orderedBlocks(Agenda agenda) {
    if (!agenda.blocks.any((b) => b.isPriority)) return agenda.blocks;
    int rank(AgendaBlock b) => switch (b.kind) {
          'must' => 0,
          'should' => 1,
          'extra' => 2,
          _ => 3,
        };
    final sorted = [...agenda.blocks];
    // List.sort は安定とは限らないので、元の順を添える。
    final indexed = [for (var i = 0; i < sorted.length; i++) (i, sorted[i])]
      ..sort((a, b) {
        final c = rank(a.$2).compareTo(rank(b.$2));
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
    return [for (final e in indexed) e.$2];
  }

  /// 「いまやること」: 優先度の順で最初のまだ終わっていない項目を1つだけ大きく出す。
  Widget _nowCard(BuildContext context, Agenda agenda) {
    final theme = Theme.of(context);
    final tint = AppleDesign.tint(context);
    final blocks = _orderedBlocks(agenda);
    AgendaItem? next;
    AgendaBlock? nextBlock;
    for (final b in blocks) {
      for (final i in b.items) {
        if (!_service.isChecked(_date, i.id)) {
          next = i;
          nextBlock = b;
          break;
        }
      }
      if (next != null) break;
    }
    final title = _date == AgendaService.today ? 'いまやること' : '最初にやること';
    if (next == null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: AppSurface(
          key: const ValueKey('agenda-now-done'),
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              IconTile(CupertinoIcons.checkmark_seal_fill,
                  color: AppleDesign.green, size: 32),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                    agenda.items.isEmpty
                        ? '予定の項目がありません'
                        : _date == AgendaService.today
                            ? '今日の予定はすべて終わりました'
                            : '明日の予定はすべて終わりました',
                    style: theme.textTheme.titleMedium),
              ),
            ],
          ),
        ),
      );
    }
    final item = next;
    final block = nextBlock!;
    // 最優先がすべて済んで、次の優先度に進んだときの一言。
    final mustBlocks = blocks.where((b) => b.kind == 'must').toList();
    final movedOn = block.kind != 'must' &&
        mustBlocks.isNotEmpty &&
        mustBlocks.every(
            (b) => b.items.every((i) => _service.isChecked(_date, i.id)));
    final color = _blockColor(context, block.kind) ?? tint;
    final muted = theme.colorScheme.onSurfaceVariant;
    final action = _itemAction(context, item);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppSurface(
        key: const ValueKey('agenda-now'),
        padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IconTile(CupertinoIcons.scope, color: color, size: 26),
                const SizedBox(width: 10),
                Text(title, style: theme.textTheme.titleSmall),
                const SizedBox(width: 8),
                if (block.isPriority) TagPill(block.slot),
              ],
            ),
            if (movedOn) ...[
              const SizedBox(height: 8),
              Text('最優先はすべて終わりました。次に進みます。',
                  key: const ValueKey('agenda-now-moved'),
                  style: theme.textTheme.bodySmall?.copyWith(
                      color: AppleDesign.green, fontWeight: FontWeight.w600)),
            ],
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CheckCircle(
                  key: const ValueKey('agenda-now-check'),
                  checked: false,
                  size: 30,
                  onChanged: (_) => _toggleItem(item),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(item.task,
                          key: const ValueKey('agenda-now-task'),
                          style: theme.textTheme.titleMedium
                              ?.copyWith(height: 1.35)),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (item.subject.isNotEmpty) TagPill(item.subject),
                          if (item.minutes > 0)
                            _meta(context, CupertinoIcons.timer,
                                '${item.minutes}分', muted),
                          if (item.when.isNotEmpty)
                            _meta(context, CupertinoIcons.clock, item.when,
                                muted),
                          if (item.due.isNotEmpty)
                            _meta(context, CupertinoIcons.flag_fill,
                                '締切 ${_md(item.due)}', AppleDesign.red),
                        ],
                      ),
                      if (item.reason.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(item.reason, style: theme.textTheme.bodySmall),
                      ],
                    ],
                  ),
                ),
                if (action != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: KeyedSubtree(
                        key: const ValueKey('agenda-now-action'),
                        child: action),
                  ),
              ],
            ),
          ],
        ),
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
                          child: Text(t,
                              style: theme.textTheme.bodySmall?.copyWith(
                                  color: AppleDesign.label(context)))),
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
        id: 'agenda-now-$_date',
        child: _nowCard(context, agenda),
      ),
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
                const SizedBox(height: 10),
                Text(agenda.summary,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.45)),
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
      for (var i = 0; i < agenda.blocks.length; i++)
        Entrance(
          id: 'agenda-block-$_date-${agenda.blocks[i].id}',
          index: i + 1,
          child: KeyedSubtree(
            key: _blockKeys.putIfAbsent(
                '$_date/${agenda.blocks[i].id}', GlobalKey.new),
            child: _blockCard(context, agenda.blocks[i]),
          ),
        ),
      if (!agenda.diary.isEmpty ||
          agenda.diary.read.isNotEmpty ||
          agenda.diaryUpdatedAt > 0) ...[
        Entrance(
          id: 'agenda-diary-$_date',
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _diaryCard(context, agenda.diary),
          ),
        ),
      ],
      _questionsCard(context),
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
        // 今日のタスクの優先度。
        'must' => CupertinoIcons.exclamationmark_circle_fill,
        'should' => CupertinoIcons.circle_grid_hex_fill,
        'extra' => CupertinoIcons.sparkles,
        _ => CupertinoIcons.clock_fill,
      };

  /// 優先度のまとまりの色(最優先は赤、できれば今日は青、余裕があれば緑)。
  static Color? _blockColor(BuildContext context, String kind) =>
      switch (kind) {
        'must' => AppleDesign.red,
        'should' => AppleDesign.tint(context),
        'extra' => AppleDesign.green,
        _ => null,
      };

  /// 通知・ウィジェットから開いたとき、その時間帯まで送って少しのあいだ目立たせる。
  void _focusBlockOnce(Agenda agenda) {
    if (_focused || widget.focusBlock == null || agenda.blocks.isEmpty) return;
    _focused = true;
    var id = widget.focusBlock!;
    if (id.isEmpty || !agenda.blocks.any((b) => b.id == id)) {
      // いま・次にやる時間帯: まだ済んでいない項目がある時間帯のうち、終わりが過ぎていない最初のもの。
      final now = TimeOfDay.now();
      final minutes = now.hour * 60 + now.minute;
      int? toMinutes(String t) {
        final m = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(t.trim());
        return m == null ? null : int.parse(m[1]!) * 60 + int.parse(m[2]!);
      }

      final open = agenda.blocks
          .where((b) => b.items.any((i) => !_service.isChecked(_date, i.id)));
      id = (open
                  .where((b) => (toMinutes(b.end) ?? 24 * 60) > minutes)
                  .firstOrNull ??
              open.firstOrNull ??
              agenda.blocks.first)
          .id;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // カードが出てくる動きを待ってから送る。
      await Future<void>.delayed(const Duration(milliseconds: 350));
      final target = _blockKeys['$_date/$id']?.currentContext;
      if (!mounted || target == null || !target.mounted) return;
      setState(() => _highlight = id);
      await Scrollable.ensureVisible(target,
          duration: Motion.of(context, Motion.slow),
          curve: Curves.easeOutCubic,
          alignment: 0.08);
      await Future<void>.delayed(const Duration(milliseconds: 2200));
      if (mounted) setState(() => _highlight = null);
    });
  }

  Widget _blockCard(BuildContext context, AgendaBlock block) {
    final theme = Theme.of(context);
    final allDone = block.items.isNotEmpty &&
        block.items.every((i) => _service.isChecked(_date, i.id));
    final highlighted = _highlight == block.id;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AnimatedContainer(
        duration: Motion.medium,
        decoration: ShapeDecoration(
          shape: AppleDesign.shape(18,
              side: highlighted
                  ? BorderSide(color: AppleDesign.tint(context), width: 2)
                  : BorderSide.none),
        ),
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
                        color: allDone
                            ? AppleDesign.tint(context)
                            : _blockColor(context, block.kind),
                        size: 28,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child:
                          Text(block.slot, style: theme.textTheme.titleMedium),
                    ),
                    // 今日のタスクの方式: 残りの数と分数。
                    if (block.isPriority)
                      Text(
                          allDone
                              ? '完了'
                              : '残り ${block.items.where((i) => !_service.isChecked(_date, i.id)).length}/${block.items.length}'
                                  '${block.minutes > 0 ? '・${block.minutes}分' : ''}',
                          style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ]))
                    else if (block.timeText.isNotEmpty)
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
      ),
    );
  }

  /// 項目の主な操作ボタン(カード・問題・ノート・授業の振り返り)。なければ null。
  /// 項目の行と「いまやること」のカードで同じものを使う。
  Widget? _itemAction(BuildContext context, AgendaItem item) {
    final repo = context.read<StudyRepository>();
    final hasNote = item.assignmentId.isNotEmpty ||
        (item.noteId.isNotEmpty && repo.documentById(item.noteId) != null);
    Widget? action;
    final question = item.classQuestion.isEmpty
        ? null
        : ClassQuestions.instance.byId(item.classQuestion);
    if (question != null &&
        question.noteId.isNotEmpty &&
        repo.documentById(question.noteId) != null) {
      // 授業でわからなかったことの振り返り: 記録したノートのそのページを開く。
      action = _actionPill(context, CupertinoIcons.arrow_turn_up_left, '振り返る',
          AppleDesign.orange, () => _openQuestion(question));
    } else if (item.cards != null) {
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
    return action;
  }

  /// 項目の「開く」先(振り返り・カード・問題・ノート)。なければ null。
  ({String label, VoidCallback open})? _itemTarget(
      BuildContext context, AgendaItem item) {
    final repo = context.read<StudyRepository>();
    final question = item.classQuestion.isEmpty
        ? null
        : ClassQuestions.instance.byId(item.classQuestion);
    if (question != null &&
        question.noteId.isNotEmpty &&
        repo.documentById(question.noteId) != null) {
      return (label: '振り返る', open: () => _openQuestion(question));
    }
    if (item.cards != null) {
      return (label: 'カードで覚える', open: () => _openCards(item));
    }
    final hasNote = item.assignmentId.isNotEmpty ||
        (item.noteId.isNotEmpty && repo.documentById(item.noteId) != null);
    if (hasNote) {
      return (
        label: item.assignmentId.isNotEmpty ? '問題を開く' : 'ノートを開く',
        open: () => _openItem(item),
      );
    }
    return null;
  }

  Widget _itemRow(BuildContext context, AgendaItem item) {
    final theme = Theme.of(context);
    final checked = _service.isChecked(_date, item.id);
    final muted = theme.colorScheme.onSurfaceVariant;
    final action = _itemAction(context, item);
    // リマインダーと同じ: 丸=完了、行のタップ=詳細、右スワイプ=完了、左スワイプ=削除、
    // 長押し/右クリック=メニュー。
    return Dismissible(
      key: ValueKey('agenda-swipe-${item.id}'),
      direction: DismissDirection.horizontal,
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.endToStart) return true;
        _toggleItem(item);
        return false;
      },
      onDismissed: (_) => _removeWithUndo(item),
      background: Container(
        color: AppleDesign.sage,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: 20),
        child: Icon(
          checked ? CupertinoIcons.arrow_uturn_left : CupertinoIcons.checkmark,
          color: Colors.white,
        ),
      ),
      secondaryBackground: Container(
        color: AppleDesign.red,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        child: const Icon(CupertinoIcons.trash, color: Colors.white),
      ),
      child: ContextMenuRegion(
        onMenu: (at) => _showItemMenu(item, at),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey('agenda-item-${item.id}'),
            onTap: () => _showItemDetail(item),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 4, 14, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CheckCircle(
                    checked: checked,
                    onChanged: (_) => _toggleItem(item),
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
                              if (item.subject.isNotEmpty)
                                TagPill(item.subject),
                              if (item.minutes > 0)
                                _meta(context, CupertinoIcons.timer,
                                    '${item.minutes}分', muted),
                              if (item.when.isNotEmpty)
                                _meta(context, CupertinoIcons.clock, item.when,
                                    muted),
                              if (item.due.isNotEmpty)
                                _meta(context, CupertinoIcons.flag_fill,
                                    '締切 ${_md(item.due)}', AppleDesign.red),
                              if (item.cards case final range?)
                                _meta(
                                    context,
                                    CupertinoIcons.rectangle_stack,
                                    range.describe(FlashcardStore.instance
                                        .deck(range.deck)),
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
        ),
      ),
    );
  }

  /// 項目を予定から外す(サーバーの予定は残り、この予定からだけ見えなくなる)。元に戻せる。
  void _removeWithUndo(AgendaItem item) {
    final date = _date;
    _service.hide(date, item.id);
    showUndoSnackBar(
        context, '「${item.task}」を削除しました', () => _service.unhide(date, item.id));
  }

  /// 長押し/右クリックのメニュー。
  void _showItemMenu(AgendaItem item, Offset at) {
    final checked = _service.isChecked(_date, item.id);
    final target = _itemTarget(context, item);
    showItemContextMenu(
      context,
      globalPosition: at,
      items: [
        ContextMenuItem(
          label: '詳細',
          icon: CupertinoIcons.info,
          onTap: () => _showItemDetail(item),
        ),
        ContextMenuItem(
          label: checked ? '未完了に戻す' : '完了にする',
          icon:
              checked ? CupertinoIcons.circle : CupertinoIcons.checkmark_circle,
          onTap: () => _toggleItem(item),
        ),
        if (target != null)
          ContextMenuItem(
            label: target.label,
            icon: CupertinoIcons.book,
            onTap: target.open,
          ),
        ContextMenuItem(
          label: '削除',
          icon: CupertinoIcons.trash,
          destructive: true,
          dividerBefore: true,
          onTap: () => _removeWithUndo(item),
        ),
      ],
    );
  }

  /// 行のタップで開く詳細(リマインダーの詳細と同じ位置づけ)。
  Future<void> _showItemDetail(AgendaItem item) {
    final theme = Theme.of(context);
    final target = _itemTarget(context, item);
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: AnimatedBuilder(
          animation: _service,
          builder: (context, _) {
            final checked = _service.isChecked(_date, item.id);
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.task, style: theme.textTheme.titleLarge),
                  const SizedBox(height: 10),
                  Wrap(spacing: 10, runSpacing: 6, children: [
                    if (item.subject.isNotEmpty) TagPill(item.subject),
                    if (item.minutes > 0)
                      _meta(context, CupertinoIcons.timer, '${item.minutes}分',
                          theme.colorScheme.onSurfaceVariant),
                    if (item.due.isNotEmpty)
                      _meta(context, CupertinoIcons.flag_fill,
                          '締切 ${_md(item.due)}', AppleDesign.red),
                  ]),
                  if (item.reason.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(item.reason, style: theme.textTheme.bodyMedium),
                  ],
                  const SizedBox(height: 16),
                  Row(children: [
                    Expanded(
                      child: FilledButton(
                        onPressed: () => _toggleItem(item),
                        child: Text(checked ? '未完了に戻す' : '完了にする'),
                      ),
                    ),
                    if (target != null) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () {
                            Navigator.pop(sheetContext);
                            target.open();
                          },
                          child: Text(target.label),
                        ),
                      ),
                    ],
                  ]),
                ],
              ),
            );
          },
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
