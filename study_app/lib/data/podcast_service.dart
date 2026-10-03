import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:just_audio/just_audio.dart';

import 'claude_service.dart';
import 'home_server.dart';
import 'note_recorder.dart';

/// Podcastの形式(NotebookLMの音声概要の種類)。
enum PodcastFormat {
  deepDive('deep_dive', '深掘り'),
  brief('brief', '要約'),
  critique('critique', '批評'),
  debate('debate', '討論');

  const PodcastFormat(this.code, this.label);
  final String code;
  final String label;
}

enum PodcastLength {
  short('short', '短め'),
  standard('default', '標準'),
  long('long', '長め');

  const PodcastLength(this.code, this.label);
  final String code;
  final String label;
}

/// サーバーで作っているPodcast1件。
class PodcastJob {
  PodcastJob({
    required this.id,
    required this.docId,
    required this.title,
    required this.startedAt,
    required this.pageIndex,
    this.state = 'queued',
    this.stage = '順番を待っています',
    this.error,
  });

  final String id;
  final String docId;
  final String title;
  final DateTime startedAt;
  final int pageIndex;
  String state;
  String stage;
  String? error;

  bool get finished => state == 'done' || state == 'error' || state == 'saved';

  Map<String, Object?> toMap() => {
        'id': id,
        'doc': docId,
        'title': title,
        'at': startedAt.millisecondsSinceEpoch,
        'page': pageIndex,
      };

  static PodcastJob? fromMap(Object? raw) {
    if (raw is! Map || raw['id'] is! String) return null;
    return PodcastJob(
      id: raw['id'] as String,
      docId: raw['doc'] as String? ?? '',
      title: raw['title'] as String? ?? 'Podcast',
      startedAt: DateTime.fromMillisecondsSinceEpoch(raw['at'] as int? ?? 0),
      pageIndex: raw['page'] as int? ?? 0,
    );
  }
}

/// NotebookLMの音声概要(Podcast)を自宅サーバー経由で作る。
///
/// サーバーが、Claudeでノートを書き起こし、NotebookLMに音声を作らせる。
/// 数分〜十数分かかるので、アプリは数秒ごとに進み具合を聞き、できたら
/// そのノートの「録音の一覧」に加える。アプリを閉じても、次に開いたときに続きを待つ。
class PodcastService extends ChangeNotifier {
  PodcastService._();

  static final instance = PodcastService._();

  static const _key = 'podcastJobs';
  final List<PodcastJob> jobs = [];
  Timer? _poller;
  bool _polling = false;

  /// 完成したPodcast(画面に知らせる)。
  final StreamController<PodcastJob> _completed =
      StreamController<PodcastJob>.broadcast();
  Stream<PodcastJob> get completed => _completed.stream;

  static Box<dynamic>? get _box =>
      Hive.isBoxOpen('settings') ? Hive.box<dynamic>('settings') : null;

  /// 前回の起動で待っていたPodcastの続きを待つ。
  void resume() {
    if (jobs.isNotEmpty) return;
    final saved = _box?.get(_key);
    if (saved is List) {
      jobs.addAll(saved.map(PodcastJob.fromMap).whereType<PodcastJob>());
    }
    if (jobs.isNotEmpty) _startPolling();
  }

  void _persist() {
    unawaited(_box?.put(_key, [
      for (final job in jobs)
        if (!job.finished) job.toMap(),
    ]));
  }

  List<PodcastJob> jobsFor(String docId) => [
        for (final job in jobs)
          if (job.docId == docId) job
      ];

  /// サーバーで作り始める。
  Future<PodcastJob> start({
    required String docId,
    required String title,
    required List<Uint8List> pageImages,
    required int pageIndex,
    PodcastFormat format = PodcastFormat.deepDive,
    PodcastLength length = PodcastLength.standard,
    String instructions = '',
  }) async {
    final config = HomeServerConfig.load();
    if (!config.hasAi) {
      throw HomeServerException('自宅サーバー(URLと合言葉)を設定してください');
    }
    final images = await prepareImagesForAi(pageImages.take(30).toList());
    final response = await HomeServerClient(config).request(
      'POST',
      '/ai/podcast',
      body: utf8.encode(jsonEncode({
        'title': title,
        'format': format.code,
        'length': length.code,
        'language': 'ja',
        'instructions': instructions,
        'images': [
          for (final jpeg in images)
            {'mediaType': 'image/jpeg', 'data': base64Encode(jpeg)},
        ],
      })),
      contentType: ContentType.json,
      timeout: const Duration(minutes: 3),
    );
    final json = response.json;
    if (!response.ok) {
      if (json['loggedIn'] == false) {
        throw HomeServerException(
            'サーバーのNotebookLMにログインしていません。Macで一度ログインしてください');
      }
      throw HomeServerException(
          'Podcastを作り始められませんでした(${response.statusCode}): ${json['error'] ?? ''}');
    }
    final job = PodcastJob(
      id: json['job'] as String,
      docId: docId,
      title: title,
      startedAt: DateTime.now(),
      pageIndex: pageIndex,
    );
    jobs.add(job);
    _persist();
    _startPolling();
    notifyListeners();
    return job;
  }

  void _startPolling() {
    _poller ??= Timer.periodic(const Duration(seconds: 8), (_) => _poll());
    unawaited(_poll());
  }

  Future<void> _poll() async {
    if (_polling) return;
    _polling = true;
    try {
      final client = HomeServerClient(HomeServerConfig.load());
      for (final job in [...jobs]) {
        if (job.finished) continue;
        try {
          final status =
              (await client.request('GET', '/ai/podcast/${job.id}')).json;
          job.state = status['state'] as String? ?? job.state;
          job.stage = status['stage'] as String? ?? job.stage;
          job.error = status['error'] as String?;
          if (job.state == 'missing') {
            job.state = 'error';
            job.error = 'サーバーに作業が見つかりませんでした';
          }
          if (job.state == 'done') await _save(client, job);
        } on HomeServerException {
          // 家のネットワークにいないときは、つながるまで待つ。
        }
      }
      jobs.removeWhere((job) =>
          job.finished &&
          DateTime.now().difference(job.startedAt) > const Duration(hours: 6));
      _persist();
      if (jobs.every((job) => job.finished)) {
        _poller?.cancel();
        _poller = null;
      }
    } finally {
      _polling = false;
      notifyListeners();
    }
  }

  Future<void> _save(HomeServerClient client, PodcastJob job) async {
    final response = await client.request(
      'GET',
      '/ai/podcast/${job.id}/audio',
      timeout: const Duration(minutes: 5),
    );
    if (!response.ok) return;
    final duration = await _durationOf(response.bytes);
    await NoteRecorder.addExternal(
      docId: job.docId,
      bytes: response.bytes,
      extension: 'm4a',
      title: job.title,
      duration: duration,
      pageIndex: job.pageIndex,
    );
    job.state = 'saved';
    job.stage = '録音の一覧に入れました';
    _completed.add(job);
  }

  static Future<Duration> _durationOf(Uint8List bytes) async {
    final file = File(
        '${Directory.systemTemp.path}/podcast_${DateTime.now().microsecondsSinceEpoch}.m4a');
    final player = AudioPlayer();
    try {
      await file.writeAsBytes(bytes);
      return await player.setFilePath(file.path) ?? Duration.zero;
    } catch (_) {
      return Duration.zero;
    } finally {
      await player.dispose();
      if (file.existsSync()) await file.delete();
    }
  }
}
