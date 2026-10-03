import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'claude_service.dart';
import 'note_recorder.dart';

/// Markdownの記号を外して、ページに書きやすい文章にする(見出し・箇条書き・強調)。
String plainFromMarkdown(String markdown) {
  final lines = <String>[];
  for (var line in markdown.split('\n')) {
    final heading = RegExp(r'^\s*#{1,6}\s+').firstMatch(line);
    if (heading != null) {
      line = '【${line.substring(heading.end).trim()}】';
    } else {
      line =
          line.replaceFirstMapped(RegExp(r'^(\s*)[-*+]\s+'), (m) => '${m[1]}・');
    }
    lines.add(
        line.replaceAll('**', '').replaceAll('__', '').replaceAll('`', ''));
  }
  return lines.join('\n').trim();
}

/// 文字起こしの1まとまり(話した時刻つき)。
@immutable
class TranscriptSegment {
  const TranscriptSegment({
    required this.start,
    required this.end,
    required this.text,
  });

  final Duration start;
  final Duration end;
  final String text;

  Map<String, Object> toMap() =>
      {'s': start.inMilliseconds, 'e': end.inMilliseconds, 't': text};

  static TranscriptSegment? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final text = raw['t'] ?? raw['text'];
    if (text is! String || text.trim().isEmpty) return null;
    int ms(Object? v) => v is num ? v.toInt() : 0;
    return TranscriptSegment(
      start: Duration(milliseconds: ms(raw['s'] ?? raw['start'])),
      end: Duration(milliseconds: ms(raw['e'] ?? raw['end'])),
      text: text.trim(),
    );
  }
}

/// 長いまとまりを文(。？！で区切る)に分け、時刻を文字数の割合で割り振る。
/// 文字起こしの行を押してその文から再生できるようにするため。
List<TranscriptSegment> splitIntoSentences(List<TranscriptSegment> segments) {
  final out = <TranscriptSegment>[];
  final boundary = RegExp(r'(?<=[。？！?!])');
  for (final segment in segments) {
    final sentences = segment.text
        .split(boundary)
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (sentences.length <= 1) {
      out.add(segment);
      continue;
    }
    final total = sentences.fold<int>(0, (sum, s) => sum + s.length);
    final span = segment.end - segment.start;
    var done = 0;
    for (final sentence in sentences) {
      final start = segment.start + span * (done / total);
      done += sentence.length;
      out.add(TranscriptSegment(
        start: start,
        end: segment.start + span * (done / total),
        text: sentence,
      ));
    }
  }
  return out;
}

/// 録音1件の文字起こしと要約(この端末に保存する)。
@immutable
class RecordingInsight {
  const RecordingInsight({
    this.segments = const [],
    this.summary = '',
    this.transcribedAt,
    this.summarizedAt,
  });

  final List<TranscriptSegment> segments;
  final String summary;
  final DateTime? transcribedAt;
  final DateTime? summarizedAt;

  bool get hasTranscript => transcribedAt != null;

  /// 最後に作り直した時刻(同期でどちらが新しいかを決める)。
  DateTime? get editedAt {
    final a = transcribedAt;
    final b = summarizedAt;
    if (a == null) return b;
    if (b == null) return a;
    return a.isAfter(b) ? a : b;
  }

  bool get hasSummary => summary.isNotEmpty;

  /// 全文(段落ごとに改行)。
  String get plainText => segments.map((s) => s.text).join('\n');

  /// AIに渡す形: 「[12:34] 話した内容」の行。
  String get timedText =>
      segments.map((s) => '[${clock(s.start)}] ${s.text}').join('\n');

  static String clock(Duration d) {
    final h = d.inHours;
    final m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  RecordingInsight copyWith({
    List<TranscriptSegment>? segments,
    String? summary,
    DateTime? transcribedAt,
    DateTime? summarizedAt,
  }) =>
      RecordingInsight(
        segments: segments ?? this.segments,
        summary: summary ?? this.summary,
        transcribedAt: transcribedAt ?? this.transcribedAt,
        summarizedAt: summarizedAt ?? this.summarizedAt,
      );

  Map<String, Object?> toMap() => {
        'segments': [for (final s in segments) s.toMap()],
        'summary': summary,
        'transcribedAt': transcribedAt?.millisecondsSinceEpoch,
        'summarizedAt': summarizedAt?.millisecondsSinceEpoch,
      };

  static List<TranscriptSegment> _segments(Object? raw) => raw is List
      ? raw
          .map(TranscriptSegment.fromMap)
          .whereType<TranscriptSegment>()
          .toList()
      : const [];

  static RecordingInsight fromMap(Object? raw) {
    if (raw is! Map) return const RecordingInsight();
    DateTime? at(Object? v) =>
        v is int ? DateTime.fromMillisecondsSinceEpoch(v) : null;
    return RecordingInsight(
      segments: _segments(raw['segments']),
      summary: raw['summary'] as String? ?? '',
      transcribedAt: at(raw['transcribedAt']),
      summarizedAt: at(raw['summarizedAt']),
    );
  }
}

enum InsightStage { idle, transcribing, summarizing }

/// 録音の文字起こし(端末内)と要約(家のサーバーのClaude)。
///
/// 録音を止めると自動で文字起こしし、続けて要約する(設定で止められる)。
class RecordingInsights extends ChangeNotifier {
  RecordingInsights._();

  static final instance = RecordingInsights._();

  static const _boxName = 'recording_insights';
  static const _autoKey = 'recordingAutoInsights';
  static const _channel = MethodChannel('study_app/speech');

  Box<dynamic>? _box;
  bool _handlerSet = false;
  final Map<String, InsightStage> _stage = {};
  final Map<String, double> _progress = {};
  final Map<String, String> _errors = {};
  final Map<String, RecordingInsight> _cache = {};

  Future<Box<dynamic>> _open() async {
    final box = _box;
    if (box != null && box.isOpen) return box;
    return _box = await Hive.openBox<dynamic>(_boxName);
  }

  static Box<dynamic>? get _settings =>
      Hive.isBoxOpen('settings') ? Hive.box<dynamic>('settings') : null;

  /// 録音を止めたら自動で文字起こし・要約するか。
  bool get auto => _settings?.get(_autoKey) as bool? ?? true;
  set auto(bool value) {
    unawaited(_settings?.put(_autoKey, value));
    notifyListeners();
  }

  InsightStage stageOf(String id) => _stage[id] ?? InsightStage.idle;
  double progressOf(String id) => _progress[id] ?? 0;
  String? errorOf(String id) => _errors[id];

  /// 保存済みの結果(まだ読み込んでいなければ読み込む)。
  Future<RecordingInsight> load(String id) async {
    final cached = _cache[id];
    if (cached != null) return cached;
    final insight = RecordingInsight.fromMap((await _open()).get(id));
    _cache[id] = insight;
    return insight;
  }

  /// 読み込み済みなら、すぐ返す(一覧の表示用)。
  RecordingInsight? peek(String id) => _cache[id];

  /// 保存・削除したとき(同期が他の端末へ送るため)。
  static void Function(String id, RecordingInsight insight)? onStored;
  static void Function(String id)? onDeleted;

  Future<void> _store(String id, RecordingInsight insight) async {
    _cache[id] = insight;
    await (await _open()).put(id, insight.toMap());
    notifyListeners();
    onStored?.call(id, insight);
  }

  Future<void> delete(String id) async {
    final existed =
        _cache.remove(id) != null || (await _open()).containsKey(id);
    await (await _open()).delete(id);
    notifyListeners();
    if (existed) onDeleted?.call(id);
  }

  /// 他の端末の文字起こし・要約を取り込む。手元の方が新しければ残す。
  Future<void> putRemote(String id, RecordingInsight? insight,
      {int editedMs = 0}) async {
    if (stageOf(id) != InsightStage.idle) return;
    final local = await load(id);
    if (insight == null) {
      _cache.remove(id);
      await (await _open()).delete(id);
      notifyListeners();
      return;
    }
    final localMs = local.editedAt?.millisecondsSinceEpoch ?? 0;
    if (localMs > 0 && editedMs > 0 && localMs > editedMs) return;
    _cache[id] = insight;
    await (await _open()).put(id, insight.toMap());
    notifyListeners();
  }

  void _setStage(String id, InsightStage stage) {
    if (stage == InsightStage.idle) {
      _stage.remove(id);
      _progress.remove(id);
    } else {
      _stage[id] = stage;
    }
    notifyListeners();
  }

  void _ensureHandler() {
    if (_handlerSet) return;
    _handlerSet = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'progress') return;
      final args = call.arguments;
      if (args is! Map) return;
      final id = args['id'];
      final value = args['value'];
      if (id is String && value is num) {
        _progress[id] = value.toDouble().clamp(0, 1);
        notifyListeners();
      }
    });
  }

  /// 録音を止めた直後に呼ぶ。設定がオンなら文字起こし→要約まで進める。
  Future<void> onRecordingSaved(NoteRecording recording,
      {String noteTitle = ''}) async {
    if (!auto) return;
    await process(recording, noteTitle: noteTitle);
  }

  /// 文字起こしと要約を続けて行う(できている部分は飛ばす)。
  Future<void> process(NoteRecording recording, {String noteTitle = ''}) async {
    var insight = await load(recording.id);
    if (!insight.hasTranscript) {
      await transcribe(recording);
      insight = await load(recording.id);
    }
    if (insight.hasTranscript &&
        insight.segments.isNotEmpty &&
        !insight.hasSummary) {
      await summarize(recording, noteTitle: noteTitle);
    }
  }

  /// 端末内で文字起こしする(音声は外へ送らない)。
  Future<void> transcribe(NoteRecording recording) async {
    final id = recording.id;
    if (stageOf(id) != InsightStage.idle) return;
    if (kIsWeb) {
      _errors[id] = 'この端末では文字起こしできません';
      notifyListeners();
      return;
    }
    _errors.remove(id);
    _progress[id] = 0;
    _setStage(id, InsightStage.transcribing);
    try {
      _ensureHandler();
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'transcribe',
        {
          'id': id,
          'path': await NoteRecorder.ensureLocalFile(recording),
          'locale': 'ja-JP',
        },
      );
      final segments =
          splitIntoSentences(RecordingInsight._segments(result?['segments']));
      await _store(
        id,
        RecordingInsight(
          segments: segments,
          // 文字起こしをやり直したら、古い要約は合わなくなるので消す。
          summary: '',
          transcribedAt: DateTime.now(),
          summarizedAt: null,
        ),
      );
      if (segments.isEmpty) _errors[id] = '話し声を聞き取れませんでした';
    } on PlatformException catch (error) {
      _errors[id] = error.message ?? '文字起こしできませんでした';
    } on MissingPluginException {
      _errors[id] = 'この端末では文字起こしできません';
    } catch (error) {
      _errors[id] = '文字起こしできませんでした: $error';
    } finally {
      _setStage(id, InsightStage.idle);
    }
  }

  /// 文字起こしを家のサーバーのClaudeで要約する。
  Future<void> summarize(NoteRecording recording,
      {String noteTitle = ''}) async {
    final id = recording.id;
    if (stageOf(id) != InsightStage.idle) return;
    final insight = await load(id);
    if (insight.segments.isEmpty) {
      _errors[id] = '先に文字起こしをしてください';
      notifyListeners();
      return;
    }
    _errors.remove(id);
    _setStage(id, InsightStage.summarizing);
    try {
      final summary = await ClaudeService().summarizeRecording(
        transcript: insight.timedText,
        noteTitle: noteTitle,
      );
      if (summary.isEmpty) throw StateError('要約が空でした');
      await _store(
          id, insight.copyWith(summary: summary, summarizedAt: DateTime.now()));
    } catch (error) {
      _errors[id] = '要約できませんでした: $error';
    } finally {
      _setStage(id, InsightStage.idle);
    }
  }
}
