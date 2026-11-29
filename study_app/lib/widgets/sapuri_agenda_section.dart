import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../data/sapuri_service.dart';
import '../screens/sapuri_screen.dart';
import 'apple_design.dart';

/// 今日の予定に出す「今週の受講」。今週のスタサプの講義のうち、スタサプでまだ確認できていないものを並べ、
/// 受講したら自分でチェックする(自己申告)。自己申告は受講予定表の色には影響しない。
class SapuriAgendaSection extends StatelessWidget {
  const SapuriAgendaSection({super.key, required this.date, this.now});

  final String date;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: SapuriService.instance,
      builder: (context, _) {
        final svc = SapuriService.instance;
        final s = svc.schedule;
        final week = s?.weekOfDate(date);
        if (s == null || week == null) return const SizedBox.shrink();
        // 過ぎた週は出さない。
        if (week.end
                .compareTo(SapuriSchedule.mondayKey(now ?? DateTime.now())) <
            0) {
          return const SizedBox.shrink();
        }
        final all = svc.pendingFor(date);
        if (all.isEmpty) return const SizedBox.shrink();
        final remaining = [
          for (final p in all)
            if (!p.verified) p
        ];
        final verified = [
          for (final p in all)
            if (p.verified) p
        ];
        final theme = Theme.of(context);
        Widget row(SapuriPending p) => _Row(p: p);
        return Column(
          key: const ValueKey('sapuri-agenda'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionLabel('今週の受講(スタサプ)',
                padding: const EdgeInsets.fromLTRB(4, 14, 4, 8),
                trailing: Text('確認済み ${verified.length}/${all.length}',
                    style: theme.textTheme.labelSmall)),
            AppSurface(
              child: Column(children: [
                if (remaining.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text('今週の講義は、すべてスタサプで確認できました。',
                        style: theme.textTheme.bodyMedium),
                  ),
                for (final p in remaining) row(p),
                for (final p in verified) row(p),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
              child: Text('チェックは自己申告です。スタサプでの完了は、受講予定表に反映されたときに「確認済み」になります。',
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: AppleDesign.tertiaryLabel(context))),
            ),
          ],
        );
      },
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.p});

  final SapuriPending p;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final svc = SapuriService.instance;
    final done = sapuriColor(context, SapuriStatus.done);
    final String badge;
    final Color badgeColor;
    if (p.verified) {
      badge = 'スタサプで確認済み';
      badgeColor = done;
    } else if (p.selfReported) {
      badge = '自己申告済み';
      badgeColor = AppleDesign.secondaryLabel(context);
    } else {
      badge = '';
      badgeColor = AppleDesign.secondaryLabel(context);
    }
    return Padding(
      key: ValueKey('sapuri-agenda-${p.course.key}-${p.n}'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      child: Row(children: [
        if (p.verified)
          Icon(CupertinoIcons.check_mark_circled_solid, size: 24, color: done)
        else
          CheckCircle(
            checked: p.selfReported,
            onChanged: (v) => svc.setSelfReported(p.course.key, p.n, v),
          ),
        const SizedBox(width: 12),
        Expanded(
          child: Opacity(
            opacity: p.verified ? 0.6 : 1,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${p.course.displayLabel} ${p.course.lectureTitle(p.n)}',
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w600)),
                if (!p.course.selfOnly && p.name.isNotEmpty)
                  Text(p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall),
              ],
            ),
          ),
        ),
        if (badge.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              border: Border.all(color: badgeColor.withValues(alpha: 0.6)),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(badge,
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: badgeColor, fontWeight: FontWeight.w700)),
          ),
      ]),
    );
  }
}
