import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

import '../data/home_sync_api.dart';
import '../data/morning_audio.dart';

/// 音声の長さの目安(分)。NotebookLMの音声は 256kbps(およそ 1.9MB で1分)。
int morningAudioMinutes(int size) => (size / 1920000).round().clamp(1, 60);

/// 朝の提案:「今朝の学校連絡の音声ができています(約◯分)。流しますか?」
/// 「聞く」なら再生の画面を開く。どれを選んでも他の機能は止めない。
Future<void> showMorningAudioPrompt(
    BuildContext context, HomeSyncApi? api) async {
  final audio = MorningAudio.instance;
  final info = audio.info;
  if (info == null) return;
  await audio.markShown();
  // 回線が遅いので、提案を出したところで取りに行っておく。
  if (api != null) unawaited(audio.download(api, info.date));
  if (!context.mounted) return;
  final choice = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      icon: const Icon(CupertinoIcons.headphones),
      title: const Text('今朝の学校連絡'),
      content:
          Text('今朝の学校連絡の音声ができています(約${morningAudioMinutes(info.size)}分)。流しますか?'),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context, 'skip'),
            child: const Text('今日はいい')),
        TextButton(
            onPressed: () => Navigator.pop(context, 'later'),
            child: const Text('あとで')),
        FilledButton(
            key: const ValueKey('morning-audio-listen'),
            onPressed: () => Navigator.pop(context, 'listen'),
            child: const Text('聞く')),
      ],
    ),
  );
  if (choice == 'listen' || choice == 'skip') await audio.choose(choice!);
  if (choice == 'listen' && context.mounted) {
    await showMorningAudioSheet(context, api, date: info.date);
  }
}

/// 朝の音声の再生(過去7日分から選べる)。
Future<void> showMorningAudioSheet(BuildContext context, HomeSyncApi? api,
    {String? date}) {
  final audio = MorningAudio.instance;
  if (api != null) unawaited(audio.refresh(api));
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _MorningAudioSheet(api: api, initialDate: date),
  );
}

class _MorningAudioSheet extends StatefulWidget {
  const _MorningAudioSheet({required this.api, this.initialDate});

  final HomeSyncApi? api;
  final String? initialDate;

  @override
  State<_MorningAudioSheet> createState() => _MorningAudioSheetState();
}

class _MorningAudioSheetState extends State<_MorningAudioSheet> {
  final audio = MorningAudio.instance;
  String? _date;
  double? _dragging;

  @override
  void initState() {
    super.initState();
    _date = widget.initialDate ?? audio.playingDate ?? audio.info?.date;
    final date = _date;
    if (date != null && audio.playingDate != date) {
      unawaited(audio.play(widget.api, date));
    }
  }

  void _select(String date) {
    setState(() => _date = date);
    unawaited(audio.play(widget.api, date));
  }

  static String _label(String date) {
    final d = DateTime.tryParse(date);
    if (d == null) return date;
    const week = ['月', '火', '水', '木', '金', '土', '日'];
    return '${d.month}/${d.day}(${week[d.weekday - 1]})';
  }

  static String _time(Duration d) {
    final s = d.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final player = audio.player;
    return AnimatedBuilder(
      animation: audio,
      builder: (context, _) {
        final date = _date;
        final dates = audio.dates;
        final loading = date != null && audio.isDownloading(date);
        final ready = date != null && audio.playingDate == date;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('朝の学校連絡', style: theme.textTheme.titleMedium),
                if (date != null &&
                    audio.info?.date == date &&
                    audio.info!.title.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(audio.info!.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall),
                  ),
                const SizedBox(height: 10),
                if (dates.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Text('まだ音声がありません', textAlign: TextAlign.center),
                  )
                else
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final d in dates)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              label: Text(_label(d)),
                              selected: d == date,
                              onSelected: (_) => _select(d),
                            ),
                          ),
                      ],
                    ),
                  ),
                const SizedBox(height: 12),
                if (loading)
                  Column(
                    children: [
                      const LinearProgressIndicator(),
                      const SizedBox(height: 6),
                      Text(
                          '音声を取得しています'
                          '${audio.info?.date == date && audio.info!.size > 0 ? '(${(audio.info!.size / 1000000).toStringAsFixed(1)}MB)' : ''}',
                          style: theme.textTheme.bodySmall),
                    ],
                  )
                else if (!ready && audio.error != null)
                  Column(
                    children: [
                      Text(audio.error!,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: theme.colorScheme.error)),
                      TextButton(
                          onPressed: date == null ? null : () => _select(date),
                          child: const Text('もう一度')),
                    ],
                  )
                else if (ready)
                  _controls(context, player),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _controls(BuildContext context, AudioPlayer player) {
    final theme = Theme.of(context);
    return StreamBuilder<Duration>(
      stream: player.positionStream,
      builder: (context, snap) {
        final total = player.duration ?? Duration.zero;
        final pos = snap.data ?? Duration.zero;
        final max = total.inMilliseconds.toDouble().clamp(1.0, double.infinity);
        final value =
            (_dragging ?? pos.inMilliseconds.toDouble()).clamp(0.0, max);
        return Column(
          children: [
            Slider(
              value: value,
              max: max,
              onChanged: (v) => setState(() => _dragging = v),
              onChangeEnd: (v) {
                player.seek(Duration(milliseconds: v.round()));
                setState(() => _dragging = null);
              },
            ),
            Row(
              children: [
                Text(_time(Duration(milliseconds: value.round())),
                    style: theme.textTheme.bodySmall),
                const Spacer(),
                Text('-${_time(total - Duration(milliseconds: value.round()))}',
                    style: theme.textTheme.bodySmall),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  tooltip: '15秒戻る',
                  icon: const Icon(CupertinoIcons.gobackward_15),
                  onPressed: () => player.seek(
                      pos - const Duration(seconds: 15) < Duration.zero
                          ? Duration.zero
                          : pos - const Duration(seconds: 15)),
                ),
                const SizedBox(width: 12),
                StreamBuilder<PlayerState>(
                  stream: player.playerStateStream,
                  builder: (context, s) {
                    final playing = s.data?.playing ?? false;
                    final ended =
                        s.data?.processingState == ProcessingState.completed;
                    return IconButton.filled(
                      key: const ValueKey('morning-audio-play'),
                      iconSize: 36,
                      icon: Icon(playing && !ended
                          ? CupertinoIcons.pause_fill
                          : CupertinoIcons.play_fill),
                      onPressed: () async {
                        if (playing && !ended) {
                          await audio.pause();
                        } else {
                          if (ended) await player.seek(Duration.zero);
                          await audio.play(widget.api, _date!);
                        }
                      },
                    );
                  },
                ),
                const SizedBox(width: 12),
                IconButton(
                  tooltip: '30秒進む',
                  icon: const Icon(CupertinoIcons.goforward_30),
                  onPressed: () =>
                      player.seek(pos + const Duration(seconds: 30)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SegmentedButton<double>(
              segments: [
                for (final s in MorningAudio.speeds)
                  ButtonSegment(value: s, label: Text('×$s')),
              ],
              selected: {audio.speed},
              onSelectionChanged: (v) => audio.setSpeed(v.first),
            ),
          ],
        );
      },
    );
  }
}
