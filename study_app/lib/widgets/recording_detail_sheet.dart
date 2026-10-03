import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/note_recorder.dart';
import '../data/recording_insights.dart';
import 'apple_design.dart';
import 'glass_controls.dart';

/// 録音1件の「要約」と「文字起こし」。文字起こしの行を押すと、その時刻から再生する。
class RecordingDetailSheet extends StatefulWidget {
  const RecordingDetailSheet({
    super.key,
    required this.recording,
    this.noteTitle = '',
    this.onAddToNote,
  });

  final NoteRecording recording;
  final String noteTitle;

  /// 要約(または全文)をノートのページとして加える。
  final Future<void> Function(String title, String text)? onAddToNote;

  static Future<void> show(
    BuildContext context, {
    required NoteRecording recording,
    String noteTitle = '',
    Future<void> Function(String title, String text)? onAddToNote,
  }) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => FractionallySizedBox(
          heightFactor: 0.88,
          child: RecordingDetailSheet(
            recording: recording,
            noteTitle: noteTitle,
            onAddToNote: onAddToNote,
          ),
        ),
      );

  @override
  State<RecordingDetailSheet> createState() => _RecordingDetailSheetState();
}

enum _Tab { summary, transcript }

class _RecordingDetailSheetState extends State<RecordingDetailSheet> {
  final AudioPlayer _player = AudioPlayer();
  final _insights = RecordingInsights.instance;
  RecordingInsight _insight = const RecordingInsight();
  _Tab _tab = _Tab.summary;
  Duration _position = Duration.zero;
  bool _ready = false;
  bool _downloading = false;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<PlayerState>? _stateSub;

  NoteRecording get _recording => widget.recording;

  @override
  void initState() {
    super.initState();
    _insights.addListener(_reload);
    _reload();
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

  Future<void> _reload() async {
    final insight = await _insights.load(_recording.id);
    if (!mounted) return;
    setState(() {
      _insight = insight;
      // 要約がまだなら、文字起こしの方を先に見せる。
      if (!insight.hasSummary &&
          insight.hasTranscript &&
          _tab == _Tab.summary) {
        _tab = _Tab.transcript;
      }
    });
  }

  @override
  void dispose() {
    _insights.removeListener(_reload);
    _positionSub?.cancel();
    _stateSub?.cancel();
    _player.dispose();
    super.dispose();
  }

  Future<void> _ensureLoaded() async {
    if (_ready) return;
    await _player.setFilePath(await NoteRecorder.ensureLocalFile(_recording));
    _ready = true;
  }

  /// 再生の準備。手元に音声が無ければダウンロードする(できなければ知らせる)。
  Future<bool> _prepare() async {
    if (_ready) return true;
    setState(() => _downloading = true);
    try {
      await _ensureLoaded();
      return true;
    } catch (error) {
      _message('$error'.replaceFirst('Bad state: ', ''));
      return false;
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  Future<void> _togglePlay() async {
    if (!await _prepare()) return;
    _player.playing ? await _player.pause() : await _player.play();
  }

  Future<void> _playFrom(Duration at) async {
    if (!await _prepare()) return;
    await _player.seek(at);
    if (!_player.playing) await _player.play();
  }

  void _message(String text) => ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  Future<void> _copy() async {
    final text = _tab == _Tab.summary ? _insight.summary : _insight.plainText;
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    _message('コピーしました');
  }

  Future<void> _addToNote() async {
    final add = widget.onAddToNote;
    if (add == null) return;
    final summary = _tab == _Tab.summary;
    final text = summary ? _insight.summary : _insight.plainText;
    if (text.isEmpty) return;
    final name = _recording.title ?? '録音';
    await add(summary ? '$nameの要約' : '$nameの文字起こし', text);
    _message(summary ? '要約をノートの最後に加えました' : '文字起こしをノートの最後に加えました');
  }

  @override
  Widget build(BuildContext context) {
    final id = _recording.id;
    final stage = _insights.stageOf(id);
    final error = _insights.errorOf(id);
    final total = _player.duration ?? _recording.duration;
    final playing = _player.playing;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _recording.title ??
                '${_recording.startedAt.month}/${_recording.startedAt.day} の録音',
            style: AppleDesign.heading(context).copyWith(fontSize: 20),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              if (_downloading)
                const SizedBox(
                  width: 40,
                  height: 40,
                  child: Padding(
                    padding: EdgeInsets.all(10),
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else
                GlassToolbarButton(
                  icon: playing ? LucideIcons.pause300 : LucideIcons.play300,
                  tooltip: playing ? '一時停止' : '再生',
                  selected: playing,
                  onTap: (_) => _togglePlay(),
                ),
              Text(NoteRecorder.format(_position),
                  style: AppleDesign.caption(context).copyWith(fontSize: 12)),
              Expanded(
                child: Slider(
                  value: _position.inMilliseconds
                      .clamp(0, total.inMilliseconds)
                      .toDouble(),
                  max:
                      total.inMilliseconds.toDouble().clamp(1, double.infinity),
                  onChanged: (v) async {
                    if (!await _prepare()) return;
                    await _player.seek(Duration(milliseconds: v.round()));
                  },
                ),
              ),
              Text(NoteRecorder.format(total),
                  style: AppleDesign.caption(context).copyWith(fontSize: 12)),
            ],
          ),
          if (stage != InsightStage.idle) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(
              value: stage == InsightStage.transcribing
                  ? _insights.progressOf(id).clamp(0.02, 1.0)
                  : null,
            ),
            const SizedBox(height: 4),
            Text(
              stage == InsightStage.transcribing
                  ? 'この端末で文字起こししています… ${(_insights.progressOf(id) * 100).round()}%'
                  : '家のサーバーのClaudeが要約しています…',
              style: AppleDesign.caption(context),
            ),
          ],
          if (error != null) ...[
            const SizedBox(height: 4),
            Text(error,
                style: const TextStyle(color: Colors.red, fontSize: 13)),
          ],
          const SizedBox(height: 10),
          GlassSegmented<_Tab>(
            segments: const [(_Tab.summary, '要約'), (_Tab.transcript, '文字起こし')],
            selected: _tab,
            onChanged: (t) => setState(() => _tab = t),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: _tab == _Tab.summary
                ? _summaryView(context, stage)
                : _transcriptView(context, stage),
          ),
          _actions(context, stage),
        ],
      ),
    );
  }

  Widget _empty(BuildContext context, String text, String button,
          VoidCallback? onPressed, IconData icon) =>
      Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(text,
                textAlign: TextAlign.center,
                style: AppleDesign.caption(context)),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: onPressed,
              icon: Icon(icon),
              label: Text(button),
            ),
          ],
        ),
      );

  Widget _summaryView(BuildContext context, InsightStage stage) {
    if (_insight.hasSummary) {
      return Markdown(
        data: _insight.summary,
        selectable: true,
        padding: const EdgeInsets.symmetric(vertical: 8),
      );
    }
    final busy = stage != InsightStage.idle;
    if (!_insight.hasTranscript) {
      return _empty(
        context,
        '文字起こしをしてから、Claudeが要点・用語・確認問題にまとめます。',
        '文字起こしして要約する',
        busy
            ? null
            : () => _insights.process(_recording, noteTitle: widget.noteTitle),
        LucideIcons.sparkles300,
      );
    }
    return _empty(
      context,
      _insight.segments.isEmpty ? '話し声を聞き取れませんでした。' : 'まだ要約していません。',
      '要約する',
      busy || _insight.segments.isEmpty
          ? null
          : () => _insights.summarize(_recording, noteTitle: widget.noteTitle),
      LucideIcons.sparkles300,
    );
  }

  Widget _transcriptView(BuildContext context, InsightStage stage) {
    if (!_insight.hasTranscript) {
      return _empty(
        context,
        '録音を、この端末の中で文字にします(音声はどこにも送りません)。',
        '文字起こしする',
        stage != InsightStage.idle
            ? null
            : () => _insights.transcribe(_recording),
        LucideIcons.captions300,
      );
    }
    final segments = _insight.segments;
    if (segments.isEmpty) {
      return Center(
        child: Text('話し声を聞き取れませんでした。', style: AppleDesign.caption(context)),
      );
    }
    final tint = AppleDesign.tint(context);
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: segments.length,
      itemBuilder: (context, i) {
        final s = segments[i];
        final next = i + 1 < segments.length ? segments[i + 1].start : s.end;
        final current = _ready &&
            _position >= s.start &&
            _position <
                (next > s.start ? next : s.end + const Duration(seconds: 1));
        return InkWell(
          onTap: () => _playFrom(s.start),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: current ? tint.withValues(alpha: 0.12) : null,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 52,
                  child: Text(
                    RecordingInsight.clock(s.start),
                    style: TextStyle(
                      color: tint,
                      fontSize: 13,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                Expanded(
                  child: Text(s.text,
                      style: const TextStyle(fontSize: 15, height: 1.45)),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _actions(BuildContext context, InsightStage stage) {
    final busy = stage != InsightStage.idle;
    final hasText = _tab == _Tab.summary
        ? _insight.hasSummary
        : _insight.segments.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          TextButton.icon(
            onPressed: hasText ? _copy : null,
            icon: const Icon(LucideIcons.copy300, size: 18),
            label: const Text('コピー'),
          ),
          if (widget.onAddToNote != null)
            TextButton.icon(
              onPressed: hasText ? _addToNote : null,
              icon: const Icon(LucideIcons.filePlus2300, size: 18),
              label: const Text('ノートに加える'),
            ),
          const Spacer(),
          if (_tab == _Tab.summary && _insight.hasSummary)
            TextButton(
              onPressed: busy
                  ? null
                  : () => _insights.summarize(_recording,
                      noteTitle: widget.noteTitle),
              child: const Text('要約し直す'),
            ),
          if (_tab == _Tab.transcript && _insight.hasTranscript)
            TextButton(
              onPressed: busy ? null : () => _insights.transcribe(_recording),
              child: const Text('文字起こしし直す'),
            ),
        ],
      ),
    );
  }
}
