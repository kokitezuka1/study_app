import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../data/sapuri_service.dart';
import '../widgets/apple_design.dart';
import '../widgets/content_width.dart';
import '../widgets/context_menu.dart';

/// 色だけに頼らない(アイコンと文字も付ける)、色覚にやさしい配色。
/// 完了=青 / 途中=黄 / 未=赤紫(Okabe-Ito をもとに、ダークモードでは明るめ)。
Color sapuriColor(BuildContext context, SapuriStatus s) {
  final dark = AppleDesign.isDark(context);
  return switch (s) {
    SapuriStatus.done =>
      dark ? const Color(0xFF63B3F0) : const Color(0xFF0072B2),
    SapuriStatus.part =>
      dark ? const Color(0xFFF0C050) : const Color(0xFFB98300),
    SapuriStatus.todo =>
      dark ? const Color(0xFFE59AC4) : const Color(0xFFB04A82),
    SapuriStatus.unknown =>
      dark ? const Color(0xFF98A6AB) : const Color(0xFF6B7B82),
  };
}

IconData sapuriIcon(SapuriStatus s) => switch (s) {
      SapuriStatus.done => CupertinoIcons.check_mark_circled_solid,
      SapuriStatus.part => CupertinoIcons.circle_lefthalf_fill,
      SapuriStatus.todo => CupertinoIcons.circle,
      SapuriStatus.unknown => CupertinoIcons.question_circle,
    };

String sapuriShort(SapuriStatus s) => switch (s) {
      SapuriStatus.done => '完了',
      SapuriStatus.part => '途中',
      SapuriStatus.todo => '未',
      SapuriStatus.unknown => '不明',
    };

/// [3,4,5,8] → 「3〜5・8」。
String sapuriLectureText(List<int> lectures) {
  if (lectures.isEmpty) return '';
  final sorted = [...lectures]..sort();
  final parts = <String>[];
  var start = sorted.first, prev = start;
  void flush() => parts.add(start == prev
      ? '$start'
      : (prev == start + 1 ? '$start・$prev' : '$start〜$prev'));
  for (final n in sorted.skip(1)) {
    if (n == prev + 1) {
      prev = n;
    } else {
      flush();
      start = prev = n;
    }
  }
  flush();
  return '第${parts.join('・')}講';
}

/// マスの中の文字。スタサプは「第3〜5講」、ほかの教材はやる範囲(「p9〜24」)。
String sapuriCellText(SapuriCourse course, SapuriCell cell) => course.selfOnly
    ? [for (final n in cell.lectures) course.lectureTitle(n)].join('・')
    : sapuriLectureText(cell.lectures);

enum SapuriPhase { past, current, future }

/// 1マスで、自分で完了にした講(スタサプではまだ完了になっていないもの)の数。
/// 表の色と数はスタサプで確認できた状態のままにして、これは別に出す。
int sapuriSelfDone(SapuriCell cell, String course) {
  final svc = SapuriService.instance;
  var self = 0;
  for (final n in cell.lectures) {
    if (cell.statusOf(n) != SapuriStatus.done &&
        svc.isSelfReported(course, n)) {
      self++;
    }
  }
  return self;
}

/// スタディサプリの受講予定表(講座 × 週のマス)。色は、サーバーがスタサプで確認した状態だけで決まる
/// (自己申告のチェックでは変わらない)。
class SapuriScreen extends StatefulWidget {
  const SapuriScreen({super.key, this.now});

  /// テスト用に今を差し替える。
  final DateTime? now;

  @override
  State<SapuriScreen> createState() => _SapuriScreenState();
}

class _SapuriScreenState extends State<SapuriScreen> {
  static const _labelW = 112.0;
  static const _colW = 124.0;
  static const _headH = 52.0;
  static const _rowH = 76.0;

  final _h = ScrollController();
  bool _jumped = false;

  DateTime get _now => widget.now ?? DateTime.now();

  @override
  void dispose() {
    _h.dispose();
    super.dispose();
  }

  void _jumpToCurrent(int? index, double viewport) {
    if (_jumped || index == null) return;
    _jumped = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_h.hasClients) return;
      final target = (index * _colW - (viewport - _colW) / 2)
          .clamp(0.0, _h.position.maxScrollExtent);
      _h.jumpTo(target);
    });
  }

  SapuriPhase _phase(SapuriWeek w, SapuriSchedule s) {
    final key = SapuriSchedule.mondayKey(_now);
    final c = w.start.compareTo(key);
    return c < 0
        ? SapuriPhase.past
        : (c == 0 ? SapuriPhase.current : SapuriPhase.future);
  }

  Future<void> _open(String courseKey) async {
    final ok = await SapuriService.instance.openCourse(courseKey);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('講座のページを開けませんでした')));
    }
  }

  void _menu(SapuriSchedule s, SapuriCourse course, SapuriWeek week,
      SapuriPhase phase, Offset at) {
    final cell = week.cell(course.key);
    final svc = SapuriService.instance;
    ContextMenuItem lectureItem(int i) {
      final n = cell.lectures[i];
      final status = cell.statusOf(n);
      final title =
          '${course.lectureTitle(n)} ${course.lectureDetail(n)}'.trim();
      if (status == SapuriStatus.done) {
        // スタサプで完了を確認できた講は、そのまま(取り消せない)。
        return ContextMenuItem(
          label: '完了  $title',
          icon: sapuriIcon(status),
          dividerBefore: i == 0,
        );
      }
      final self = svc.isSelfReported(course.key, n);
      return ContextMenuItem(
        label: self ? '完了(自分で)  $title' : '${sapuriShort(status)}  $title',
        icon: self ? CupertinoIcons.check_mark_circled : sapuriIcon(status),
        dividerBefore: i == 0,
        onTap: () => svc.setSelfReported(course.key, n, !self),
      );
    }

    showItemContextMenu(context, globalPosition: at, items: [
      ContextMenuItem(
        label: '講座を開く',
        icon: CupertinoIcons.arrow_up_right_square,
        onTap: course.canOpen ? () => _open(course.key) : null,
      ),
      for (var i = 0; i < cell.lectures.length; i++) lectureItem(i),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('受講予定表')),
      body: ContentWidth(
        child: ListenableBuilder(
          listenable: SapuriService.instance,
          builder: (context, _) {
            final s = SapuriService.instance.schedule;
            if (s == null || s.courses.isEmpty || s.weeks.isEmpty) {
              return _empty(context);
            }
            return _grid(context, s);
          },
        ),
      ),
    );
  }

  Widget _empty(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const IconTile(CupertinoIcons.calendar, size: 52),
          const SizedBox(height: 16),
          Text('受講予定表はまだありません', style: theme.textTheme.titleMedium),
          const SizedBox(height: 6),
          Text('家のサーバーが毎朝6:30と夜22:30に作ります。',
              textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
        ]),
      ),
    );
  }

  Widget _legend(BuildContext context, SapuriSchedule s) {
    final theme = Theme.of(context);
    return Wrap(
      spacing: 14,
      runSpacing: 6,
      children: [
        for (final st in SapuriStatus.values)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(sapuriIcon(st), size: 15, color: sapuriColor(context, st)),
            const SizedBox(width: 4),
            Text(s.legendOf(st), style: theme.textTheme.labelSmall),
          ]),
      ],
    );
  }

  Widget _grid(BuildContext context, SapuriSchedule s) {
    final theme = Theme.of(context);
    final current = s.currentWeekIndex(_now);
    final week = current == null ? null : s.weeks[current];
    return LayoutBuilder(builder: (context, box) {
      _jumpToCurrent(current, box.maxWidth - _labelW);
      return ListView(
        padding: const EdgeInsets.fromLTRB(0, 4, 0, 40),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _legend(context, s),
                const SizedBox(height: 6),
                Text(
                  '色と数はスタサプで確認できた状態です。マスを右クリック(長押し)して講を押すと、'
                  '自分で完了にできます(「自分で+1」のように別に出ます)。'
                  '${s.updated.isEmpty ? '' : ' 更新 ${_updatedLabel(s.updated)}'}',
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: AppleDesign.tertiaryLabel(context)),
                ),
                if (week != null && week.note.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(week.note, style: theme.textTheme.bodySmall),
                ],
              ],
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: _labelW,
                child: Column(children: [
                  const SizedBox(height: _headH),
                  for (final c in s.courses) _courseLabel(context, c),
                ]),
              ),
              Expanded(
                child: SingleChildScrollView(
                  key: const ValueKey('sapuri-h-scroll'),
                  controller: _h,
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    for (var i = 0; i < s.weeks.length; i++)
                      _weekColumn(context, s, s.weeks[i]),
                  ]),
                ),
              ),
            ],
          ),
        ],
      );
    });
  }

  Widget _courseLabel(BuildContext context, SapuriCourse c) {
    final theme = Theme.of(context);
    return SizedBox(
      height: _rowH,
      child: Pressable(
        onTap: c.canOpen ? () => _open(c.key) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 6, 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Flexible(
                    child: Text(c.displayLabel,
                        key: ValueKey('sapuri-course-${c.key}'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700)),
                  ),
                  if (c.canOpen) ...[
                    const SizedBox(width: 3),
                    Icon(CupertinoIcons.arrow_up_right_square,
                        size: 12, color: AppleDesign.tertiaryLabel(context)),
                  ],
                ]),
                if (c.missing)
                  Text('講座情報なし',
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: AppleDesign.orange)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _weekColumn(BuildContext context, SapuriSchedule s, SapuriWeek w) {
    final theme = Theme.of(context);
    final phase = _phase(w, s);
    final isCurrent = phase == SapuriPhase.current;
    final tint = AppleDesign.tint(context);
    final d = DateTime.tryParse(w.start);
    return Container(
      key: ValueKey('sapuri-week-${w.start}'),
      width: _colW,
      decoration: BoxDecoration(
        color: isCurrent ? tint.withValues(alpha: 0.08) : null,
        border: Border(
          left: BorderSide(
              color:
                  isCurrent ? tint.withValues(alpha: 0.5) : Colors.transparent),
          right: BorderSide(
              color:
                  isCurrent ? tint.withValues(alpha: 0.5) : Colors.transparent),
        ),
      ),
      child: Column(children: [
        SizedBox(
          height: _headH,
          child: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (isCurrent)
                Text('今週',
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: tint, fontWeight: FontWeight.w800)),
              Text(d == null ? w.start : '${d.month}/${d.day}〜',
                  style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w600,
                      color: isCurrent ? tint : null)),
              if (w.label.isNotEmpty && w.label != '${d?.month}/${d?.day}')
                Text(w.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: AppleDesign.tertiaryLabel(context))),
            ]),
          ),
        ),
        for (final c in s.courses) _cell(context, s, c, w, phase),
      ]),
    );
  }

  Widget _cell(BuildContext context, SapuriSchedule s, SapuriCourse c,
      SapuriWeek w, SapuriPhase phase) {
    final theme = Theme.of(context);
    final cell = w.cell(c.key);
    if (cell.lectures.isEmpty) {
      return SizedBox(
        height: _rowH,
        child: Center(
            child: Text('—',
                style: TextStyle(color: AppleDesign.tertiaryLabel(context)))),
      );
    }
    // スタサプ以外の教材は確かめる手段が無いので、自分で完了にしたものをそのまま完了として出す。
    final self = sapuriSelfDone(cell, c.key);
    final selfOnly = c.selfOnly;
    final selfText = !selfOnly && self > 0 ? '・自分で+$self' : '';
    final doneCount =
        selfOnly ? (cell.done + self).clamp(0, cell.total) : cell.done;
    final ratio =
        selfOnly && cell.total > 0 ? doneCount / cell.total : cell.ratio;
    final overall = !selfOnly || cell.total == 0
        ? cell.overall
        : doneCount >= cell.total
            ? SapuriStatus.done
            : (doneCount > 0 ? SapuriStatus.part : SapuriStatus.todo);
    final countText = selfOnly
        ? sapuriShort(overall)
        : '${cell.done}/${cell.total}講$selfText';
    final textLines = selfOnly ? 2 : 1;
    final color = sapuriColor(context, overall);
    final text = sapuriCellText(c, cell);
    Widget inner;
    Color? bg;
    BoxBorder? border;
    switch (phase) {
      case SapuriPhase.current:
        final done = sapuriColor(context, SapuriStatus.done);
        bg = AppleDesign.fill(context);
        inner = Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(text,
                maxLines: textLines,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: Stack(children: [
                Container(
                    key: const ValueKey('sapuri-bar-track'),
                    height: 6,
                    color: AppleDesign.hairlineStrong(context)),
                // 自分で完了にした分は、確認済みの分の先に薄く出す。
                if (!selfOnly && self > 0 && cell.total > 0)
                  FractionallySizedBox(
                    widthFactor:
                        (cell.ratio + self / cell.total).clamp(0.0, 1.0),
                    child: Container(
                        key: ValueKey('sapuri-bar-self-${c.key}'),
                        height: 6,
                        color: done.withValues(alpha: 0.35)),
                  ),
                FractionallySizedBox(
                  widthFactor: ratio.clamp(0.0, 1.0),
                  child: Container(
                      key: ValueKey('sapuri-bar-fill-${c.key}'),
                      height: 6,
                      color: done),
                ),
              ]),
            ),
            const SizedBox(height: 4),
            Text(countText,
                style: theme.textTheme.labelSmall?.copyWith(
                    color: AppleDesign.secondaryLabel(context),
                    fontWeight: FontWeight.w600)),
          ],
        );
      case SapuriPhase.past:
        bg = color.withValues(alpha: AppleDesign.isDark(context) ? 0.22 : 0.14);
        border = Border.all(color: color.withValues(alpha: 0.55));
        inner = Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(text,
                maxLines: textLines,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 5),
            Row(children: [
              Icon(sapuriIcon(overall), size: 14, color: color),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                    selfOnly
                        ? sapuriShort(overall)
                        : '${sapuriShort(overall)} ${cell.done}/${cell.total}$selfText',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: color, fontWeight: FontWeight.w700)),
              ),
            ]),
          ],
        );
      case SapuriPhase.future:
        bg = AppleDesign.fill(context, 0.6);
        inner = Align(
          alignment: Alignment.centerLeft,
          child: Text(text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium),
        );
    }
    final phaseText = switch (phase) {
      SapuriPhase.current => '今週 $countText',
      SapuriPhase.past => '${sapuriShort(overall)}$selfText',
      SapuriPhase.future => '予定',
    };
    return SizedBox(
      height: _rowH,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: ContextMenuRegion(
          onMenu: (at) => _menu(s, c, w, phase, at),
          child: Semantics(
            button: true,
            label: '${c.displayLabel} ${w.start}の週 $text $phaseText',
            child: GestureDetector(
              key: ValueKey('sapuri-cell-${c.key}-${w.start}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => _open(c.key),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9),
                decoration: BoxDecoration(
                  color: bg,
                  border: border,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: inner,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// サーバーの更新時刻(UTC など)を日本時間の「11/18 6:31」にする。読めなければそのまま。
String _updatedLabel(String raw) {
  // 「+0000」のようにコロンの無い時差は DateTime.tryParse が読めないので直す。
  final fixed = raw.replaceFirstMapped(
      RegExp(r'([+-]\d{2})(\d{2})$'), (m) => '${m[1]}:${m[2]}');
  final t = DateTime.tryParse(fixed);
  if (t == null) return raw;
  final jst = t.toUtc().add(const Duration(hours: 9));
  return '${jst.month}/${jst.day} ${jst.hour}:${jst.minute.toString().padLeft(2, '0')}';
}
