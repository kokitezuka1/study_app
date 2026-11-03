import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/pomodoro_timer.dart';
import 'apple_design.dart';
import 'liquid_glass.dart';

/// タイマー(ポモドーロ)のパネル。
class PomodoroPanel extends StatelessWidget {
  const PomodoroPanel({super.key});

  static Future<void> show(BuildContext context, {required Rect anchor}) =>
      showGlassPopover<void>(
        context: context,
        anchor: anchor,
        side: AxisDirection.up,
        width: 330,
        builder: (_) => const PomodoroPanel(),
      );

  @override
  Widget build(BuildContext context) {
    final timer = PomodoroTimer.instance;
    return AnimatedBuilder(
      animation: timer,
      builder: (context, _) {
        final tint = timer.phase == PomodoroPhase.focus
            ? const Color(0xFFFF6B35)
            : const Color(0xFF34C759);
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('タイマー', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 16),
              SizedBox(
                width: 180,
                height: 180,
                child: CustomPaint(
                  painter: _RingPainter(
                    progress: timer.progress,
                    color: tint,
                    track: AppleDesign.label(context).withValues(alpha: 0.08),
                  ),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(timer.phase.label,
                            style: TextStyle(
                                color: tint, fontWeight: FontWeight.w600)),
                        Text(
                          timer.label,
                          style: TextStyle(
                            fontSize: 40,
                            fontWeight: FontWeight.w300,
                            letterSpacing: AppleDesign.tracking(40),
                            fontFeatures: const [FontFeature.tabularFigures()],
                            color: AppleDesign.label(context),
                          ),
                        ),
                        Text('今日 ${timer.completedFocus} 回',
                            style: AppleDesign.caption(context)),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _roundButton(context, LucideIcons.rotateCcw300, 'リセット',
                      timer.started ? timer.reset : null),
                  const SizedBox(width: 18),
                  Pressable(
                    onTap: timer.running ? timer.pause : timer.start,
                    child: Container(
                      width: 64,
                      height: 64,
                      decoration:
                          BoxDecoration(color: tint, shape: BoxShape.circle),
                      child: Icon(
                        timer.running ? LucideIcons.pause : LucideIcons.play,
                        color: Colors.white,
                        size: 28,
                      ),
                    ),
                  ),
                  const SizedBox(width: 18),
                  _roundButton(
                      context, LucideIcons.skipForward300, '次へ', timer.skip),
                ],
              ),
              const SizedBox(height: 18),
              _minutes(context, '集中', timer.focusMinutes,
                  const [15, 25, 45, 50], (m) => timer.setMinutes(focus: m)),
              const SizedBox(height: 10),
              _minutes(context, '休憩', timer.restMinutes, const [5, 10, 15],
                  (m) => timer.setMinutes(rest: m)),
            ],
          ),
        );
      },
    );
  }

  Widget _roundButton(BuildContext context, IconData icon, String tooltip,
          VoidCallback? onTap) =>
      Tooltip(
        message: tooltip,
        child: Pressable(
          onTap: onTap,
          child: Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: AppleDesign.label(context).withValues(alpha: 0.07),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 20, color: AppleDesign.label(context)),
          ),
        ),
      );

  Widget _minutes(BuildContext context, String label, int value,
          List<int> options, ValueChanged<int> onChanged) =>
      Row(
        children: [
          SizedBox(
            width: 40,
            child: Text(label, style: AppleDesign.caption(context)),
          ),
          Expanded(
            child: GlassSegmented<int>(
              segments: [for (final m in options) (m, '$m分')],
              selected: options.contains(value) ? value : options.first,
              onChanged: onChanged,
            ),
          ),
        ],
      );
}

class _RingPainter extends CustomPainter {
  const _RingPainter({
    required this.progress,
    required this.color,
    required this.track,
  });

  final double progress;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(8);
    final base = Paint()
      ..color = track
      ..style = PaintingStyle.stroke
      ..strokeWidth = 10;
    canvas.drawArc(rect, 0, math.pi * 2, false, base);
    canvas.drawArc(
      rect,
      -math.pi / 2,
      math.pi * 2 * (1 - progress),
      false,
      base
        ..color = color
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.progress != progress || old.color != color || old.track != track;
}

/// ポモフライト: 画面の右下に浮かぶタイマーのボタン(時計のアイコン)。
class PomoflightButton extends StatelessWidget {
  const PomoflightButton({super.key});

  @override
  Widget build(BuildContext context) {
    final timer = PomodoroTimer.instance;
    return AnimatedBuilder(
      animation: timer,
      builder: (context, _) {
        final tint = timer.phase == PomodoroPhase.focus
            ? const Color(0xFFFF6B35)
            : const Color(0xFF34C759);
        return Tooltip(
          message: 'タイマー',
          child: Builder(
            builder: (buttonContext) => Pressable(
              onTap: () => PomodoroPanel.show(
                buttonContext,
                anchor: globalRectOf(buttonContext),
              ),
              hoverScale: 1.05,
              pressScale: 0.94,
              child: LiquidGlass(
                borderRadius: 28,
                child: SizedBox(
                  height: 56,
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                        horizontal: timer.started ? 16 : 0),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: timer.started ? null : 56,
                          child: Icon(LucideIcons.clock300,
                              size: 24,
                              color: timer.running
                                  ? tint
                                  : AppleDesign.label(context)),
                        ),
                        if (timer.started) ...[
                          const SizedBox(width: 8),
                          Text(
                            timer.label,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                              color: timer.running
                                  ? tint
                                  : AppleDesign.secondaryLabel(context),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
