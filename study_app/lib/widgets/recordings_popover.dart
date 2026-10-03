import 'dart:async';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/note_recorder.dart';
import '../data/recording_insights.dart';
import 'apple_design.dart';
import 'glass_controls.dart';
import 'liquid_glass.dart';
import 'recording_detail_sheet.dart';

/// ノートの録音の一覧と再生(上部ツールバーの波形ボタン)。
class RecordingsPopover extends StatefulWidget {
  const RecordingsPopover({
    super.key,
    required this.docId,
    required this.onOpenPage,
    this.noteTitle = '',
    this.onAddToNote,
  });

  final String docId;
  final ValueChanged<int> onOpenPage;
  final String noteTitle;

  /// 要約や文字起こしを、ノートのページとして加える。
  final Future<void> Function(String title, String text)? onAddToNote;

  static Future<void> show(
    BuildContext context, {
    required Rect anchor,
    required String docId,
    required ValueChanged<int> onOpenPage,
    String noteTitle = '',
    Future<void> Function(String title, String text)? onAddToNote,
  }) =>
      showGlassPopover<void>(
        context: context,
        anchor: anchor,
        side: AxisDirection.down,
        width: 400,
        builder: (_) => RecordingsPopover(
          docId: docId,
          onOpenPage: onOpenPage,
          noteTitle: noteTitle,
          onAddToNote: onAddToNote,
        ),
      );

  @override
  State<RecordingsPopover> createState() => _RecordingsPopoverState();
}

class _RecordingsPopoverState extends State<RecordingsPopover> {
  final AudioPlayer _player = AudioPlayer();
  List<NoteRecording>? _recordings;
  NoteRecording? _current;
  Duration _position = Duration.zero;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<PlayerState>? _stateSub;

  @override
  void initState() {
    super.initState();
    _load();
    // 他の端末の録音が届いたら、一覧を読み直す。
    NoteRecorder.changes.addListener(_load);
    _positionSub = _player.positionStream.listen((p) {
      if (mounted) setState(() => _position = p);
    });
    _stateSub = _player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed) {
        _player.pause();
        _player.seek(Duration.zero);
      }
      if (mounted) setState(() {});
    });
  }

  Future<void> _load() async {
    final list = await NoteRecorder.recordings(widget.docId);
    // 文字起こし・要約の有無を一覧に出すため、先に読み込んでおく。
    for (final r in list) {
      await RecordingInsights.instance.load(r.id);
    }
    if (mounted) setState(() => _recordings = list);
  }

  Future<void> _openDetail(NoteRecording recording) async {
    if (_player.playing) await _player.pause();
    if (!mounted) return;
    await RecordingDetailSheet.show(
      context,
      recording: recording,
      noteTitle: widget.noteTitle,
      onAddToNote: widget.onAddToNote,
    );
  }

  @override
  void dispose() {
    NoteRecorder.changes.removeListener(_load);
    _positionSub?.cancel();
    _stateSub?.cancel();
    _player.dispose();
    super.dispose();
  }

  Future<void> _toggle(NoteRecording recording) async {
    if (_current?.id == recording.id) {
      _player.playing ? await _player.pause() : await _player.play();
      return;
    }
    try {
      await _player.setFilePath(await NoteRecorder.ensureLocalFile(recording));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(content: Text('$error'.replaceFirst('Bad state: ', ''))));
      }
      return;
    }
    setState(() {
      _current = recording;
      _position = Duration.zero;
    });
    await _player.play();
  }

  Future<void> _delete(NoteRecording recording) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('録音を削除'),
        content: const Text('この録音を削除しますか?元に戻せません。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('削除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (_current?.id == recording.id) {
      await _player.stop();
      _current = null;
    }
    await NoteRecorder.delete(recording);
    await RecordingInsights.instance.delete(recording.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final recordings = _recordings;
    String date(DateTime d) => '${d.month}/${d.day} '
        '${d.hour}:${d.minute.toString().padLeft(2, '0')}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('録音・Podcast',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          if (recordings == null)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (recordings.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
              child: Text(
                'まだ録音やPodcastはありません。\n上のマイクのボタンで録音を始められます。',
                textAlign: TextAlign.center,
                style: AppleDesign.caption(context),
              ),
            )
          else
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.5,
              ),
              child: SingleChildScrollView(
                child: GlassGroup(children: [
                  for (final r in recordings)
                    AnimatedBuilder(
                      animation: RecordingInsights.instance,
                      builder: (context, _) => _tile(context, r, date),
                    ),
                ]),
              ),
            ),
        ],
      ),
    );
  }

  /// 文字起こし・要約の状態(何もなければnull)。
  String? _insightLabel(NoteRecording r) {
    final insights = RecordingInsights.instance;
    switch (insights.stageOf(r.id)) {
      case InsightStage.transcribing:
        return '文字起こし中 ${(insights.progressOf(r.id) * 100).round()}%';
      case InsightStage.summarizing:
        return '要約中…';
      case InsightStage.idle:
        break;
    }
    if (insights.errorOf(r.id) != null) return '文字起こし・要約できませんでした';
    final insight = insights.peek(r.id);
    if (insight == null) return null;
    if (insight.hasSummary) return '要約あり';
    if (insight.hasTranscript) return '文字起こしあり';
    return null;
  }

  Widget _tile(
      BuildContext context, NoteRecording r, String Function(DateTime) date) {
    final active = _current?.id == r.id;
    final playing = active && _player.playing;
    final total = _player.duration ?? r.duration;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
      child: Column(
        children: [
          Row(
            children: [
              GlassToolbarButton(
                icon: playing ? LucideIcons.pause300 : LucideIcons.play300,
                tooltip: playing ? '一時停止' : '再生',
                selected: active,
                onTap: (_) => _toggle(r),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(r.title ?? date(r.startedAt),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 15)),
                    Text(
                      r.title != null
                          ? 'Podcast ・ ${NoteRecorder.format(r.duration)} ・ '
                              '${date(r.startedAt)}'
                          : '${NoteRecorder.format(r.duration)} ・ '
                              '${r.pageIndex + 1}ページで録音',
                      style:
                          AppleDesign.caption(context).copyWith(fontSize: 12),
                    ),
                    if (_insightLabel(r) case final label?)
                      Text(
                        label,
                        style: AppleDesign.caption(context).copyWith(
                            fontSize: 12, color: AppleDesign.tint(context)),
                      ),
                  ],
                ),
              ),
              GlassToolbarButton(
                icon: LucideIcons.scrollText300,
                tooltip: '要約・文字起こし',
                onTap: (_) => _openDetail(r),
              ),
              GlassToolbarButton(
                icon: LucideIcons.fileText300,
                tooltip: '録音したページを開く',
                onTap: (_) => widget.onOpenPage(r.pageIndex),
              ),
              GlassToolbarButton(
                icon: LucideIcons.trash2300,
                tooltip: '削除',
                onTap: (_) => _delete(r),
              ),
            ],
          ),
          if (active)
            Row(
              children: [
                Text(NoteRecorder.format(_position),
                    style: AppleDesign.caption(context).copyWith(fontSize: 12)),
                Expanded(
                  child: Slider(
                    value: _position.inMilliseconds
                        .clamp(0, total.inMilliseconds)
                        .toDouble(),
                    max: total.inMilliseconds
                        .toDouble()
                        .clamp(1, double.infinity),
                    onChanged: (v) =>
                        _player.seek(Duration(milliseconds: v.round())),
                  ),
                ),
                Text(NoteRecorder.format(total),
                    style: AppleDesign.caption(context).copyWith(fontSize: 12)),
              ],
            ),
        ],
      ),
    );
  }
}
