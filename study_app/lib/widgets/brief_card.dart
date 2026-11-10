import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../data/brief_service.dart';
import 'apple_design.dart';

/// 予定に影響しそうな学校からの連絡の知らせ(「予定を作り直す」「閉じる」)。
/// 出す条件に合わなければ何も描かない。
class BriefChangeBanner extends StatelessWidget {
  const BriefChangeBanner({
    super.key,
    required this.onRebuild,
    this.date,
    this.service,
  });

  final VoidCallback onRebuild;
  final String? date;
  final BriefService? service;

  @override
  Widget build(BuildContext context) {
    final svc = service ?? BriefService.instance;
    return AnimatedBuilder(
      animation: svc,
      builder: (context, _) {
        final change = svc.pendingChange(date);
        if (change == null) return const SizedBox.shrink();
        final theme = Theme.of(context);
        const accent = Color(0xFFFF9500);
        return Container(
          key: const ValueKey('brief-change-banner'),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 2),
                    child: Icon(CupertinoIcons.exclamationmark_circle_fill,
                        size: 16, color: accent),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '学校からの連絡で予定に影響がありそうです: ${change.reason}',
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  spacing: 4,
                  children: [
                    TextButton(
                      onPressed: () => svc.dismiss(date),
                      child: const Text('閉じる'),
                    ),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 34),
                        shape: const StadiumBorder(),
                      ),
                      onPressed: onRebuild,
                      child: const Text('予定を作り直す'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// ホームの一番上の「今日の一言」。今日のブリーフがなければ何も描かない。
class BriefCard extends StatelessWidget {
  const BriefCard({
    super.key,
    required this.onOpen,
    required this.onRebuild,
    this.service,
  });

  final VoidCallback onOpen;
  final VoidCallback onRebuild;
  final BriefService? service;

  @override
  Widget build(BuildContext context) {
    final svc = service ?? BriefService.instance;
    return AnimatedBuilder(
      animation: svc,
      builder: (context, _) {
        final brief = svc.today;
        final hasBanner = svc.pendingChange() != null;
        if (brief == null && !hasBanner) return const SizedBox.shrink();
        final theme = Theme.of(context);
        const warm = Color(0xFFE08A00);
        const alert = Color(0xFFD9483B);
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hasBanner)
                Padding(
                  padding: EdgeInsets.only(bottom: brief == null ? 0 : 8),
                  child: BriefChangeBanner(service: svc, onRebuild: onRebuild),
                ),
              if (brief != null)
                AppSurface(
                  key: const ValueKey('brief-card'),
                  onTap: onOpen,
                  padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('今日の一言',
                                style: theme.textTheme.labelMedium?.copyWith(
                                    color:
                                        AppleDesign.secondaryLabel(context))),
                            if (brief.headline.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(brief.headline,
                                  style: theme.textTheme.titleMedium
                                      ?.copyWith(fontWeight: FontWeight.w700)),
                            ],
                            for (final p in brief.praise.take(3))
                              _line(
                                  theme, CupertinoIcons.checkmark_alt, warm, p),
                            for (final w in brief.warnings.take(3))
                              _line(
                                  theme,
                                  CupertinoIcons.exclamationmark_triangle_fill,
                                  alert,
                                  w),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 2, left: 6),
                        child: Icon(CupertinoIcons.chevron_right,
                            size: 14,
                            color: AppleDesign.tertiaryLabel(context)),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _line(ThemeData theme, IconData icon, Color color, String text) =>
      Padding(
        padding: const EdgeInsets.only(top: 5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Icon(icon, size: 13, color: color),
            ),
            const SizedBox(width: 7),
            Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
          ],
        ),
      );
}
