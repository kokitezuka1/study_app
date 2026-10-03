import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/streak_service.dart';

/// ホーム画面上部に表示する、Appleのグループカード風の学習記録。
class StreakBanner extends StatelessWidget {
  const StreakBanner({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final streak = context.watch<StreakService>();
    final theme = Theme.of(context);
    final remainingMinutes =
        ((StreakService.thresholdSeconds - streak.todaySeconds) / 60).ceil();

    if (compact) {
      return Card(
        margin: const EdgeInsets.fromLTRB(12, 2, 12, 2),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            children: [
              const Icon(
                Icons.local_fire_department_rounded,
                color: Color(0xFFFF9500),
                size: 22,
              ),
              const SizedBox(width: 6),
              Text(
                '${streak.current}日連続',
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: streak.todayGoalMet ? 1 : streak.todayProgress,
                    minHeight: 5,
                    color: streak.todayGoalMet ? const Color(0xFF34C759) : null,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                streak.todayGoalMet ? '達成' : 'あと$remainingMinutes分',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: streak.todayGoalMet
                      ? const Color(0xFF34C759)
                      : theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: const Color(0xFFFF9500).withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                Icons.local_fire_department_rounded,
                color: Color(0xFFFF9500),
                size: 24,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        '学習の記録',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '${streak.current}日連続',
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: const Color(0xFFFF9500),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (streak.longest > streak.current) ...[
                        const SizedBox(width: 8),
                        Text('(最長 ${streak.longest}日)',
                            style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant)),
                      ],
                    ],
                  ),
                  const SizedBox(height: 7),
                  if (streak.todayGoalMet)
                    Row(
                      children: [
                        const Icon(Icons.check_circle,
                            size: 16, color: Color(0xFF34C759)),
                        const SizedBox(width: 4),
                        Text('今日の学習目標を達成しました',
                            style: theme.textTheme.bodySmall),
                      ],
                    )
                  else ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                          value: streak.todayProgress, minHeight: 6),
                    ),
                    const SizedBox(height: 4),
                    Text('今日はあと$remainingMinutes分で目標達成',
                        style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant)),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
