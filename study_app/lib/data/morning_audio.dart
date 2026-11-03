import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import 'agenda_service.dart';
import 'app_boxes.dart';
import 'home_sync_api.dart';

/// 朝の学校連絡の音声(家のサーバーが毎朝6:30に kv `morningAudio` と blobs に置く)。
@immutable
class MorningAudioInfo {
  const MorningAudioInfo({
    required this.date,
    required this.key,
    this.title = '',
    this.size = 0,
    this.history = const [],
  });

  /// 音声の日付(YYYY-MM-DD、JST)。
  final String date;

  /// blobs のキー(morning-audio/YYYY-MM-DD.m4a)。
  final String key;
  final String title;
  final int size;

  /// サーバーに残っている日付(直近7日分)。
  final List<String> history;

  static MorningAudioInfo? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final date = raw['date'];
    final key = raw['key'];
    if (date is! String || key is! String || date.isEmpty || key.isEmpty) {
      return null;
    }
    return MorningAudioInfo(
      date: date,
      key: key,
      title: raw['title'] as String? ?? '',
      size: (raw['size'] as num?)?.toInt() ?? 0,
      history: [
        for (final d in raw['history'] as List? ?? const [])
          if (d is String && d.isNotEmpty) d,
      ],
    );
  }

  /// その日の音声の blobs のキー。
  static String keyFor(String date) => 'morning-audio/$date.m4a';
}

/// 朝の音声の、提案・取得・再生。
///
/// 提案に何を選んだかは、端末の settings `morningAudioPrompt` に日付つきで覚える(サーバーには書かない)。
/// 取得した音声は端末に置き(直近7日分)、再生位置は settings `morningAudioPos:{日付}` に覚える。
class MorningAudio extends ChangeNotifier {
  MorningAudio._();

  static final instance = MorningAudio._();

  static const _promptKey = 'morningAudioPrompt';

  /// 「あとで」を選べる回数(その日のうち)。
  static const maxPrompts = 3;
  static const speeds = [1.0, 1.25, 1.5];

  static Box<dynamic>? get _box => AppBoxes.maybe('settings');

  MorningAudioInfo? info;
  late final AudioPlayer player = AudioPlayer();
  bool _sessionReady = false;

  /// いま読み込んでいる(再生中の)音声の日付。
  String? playingDate;

  /// 取得中の日付と、失敗したときの文言。
  final Set<String> _downloading = {};
  final Map<String, Future<File?>> _pending = {};
  String? error;

  bool isDownloading(String date) => _downloading.contains(date);

  Timer? _saveTimer;

  /// サーバーの kv `morningAudio` を読む(読めなければ前のまま)。
  Future<MorningAudioInfo?> refresh(HomeSyncApi api) async {
    try {
      final record =
          await api.get('kv', HomeSyncApi.recordId('k:morningAudio'));
      final next = MorningAudioInfo.fromJson(record?['data']);
      if (next != null) {
        info = next;
        notifyListeners();
      }
    } catch (e) {
      debugPrint('morning audio info failed: $e');
    }
    return info;
  }

  /// 選べる日付(新しい順)。
  List<String> get dates {
    final all = {...?info?.history, if (info != null) info!.date}.toList()
      ..sort((a, b) => b.compareTo(a));
    return all;
  }

  // ---- 提案 ----

  Map<String, dynamic> get _prompt {
    final raw = _box?.get(_promptKey);
    return raw is Map ? Map<String, dynamic>.from(raw) : {};
  }

  /// 今朝の提案を出すか。今日の音声があり、朝(4:00〜正午)で、
  /// 今日はまだ「聞く」「今日はいい」を選んでおらず、出した回数が [maxPrompts] 未満。
  bool shouldPrompt([DateTime? now]) {
    now ??= DateTime.now();
    final today = AgendaService.dateKey(now);
    if (info?.date != today) return false;
    if (now.hour < 4 || now.hour >= 12) return false;
    final p = _prompt;
    if (p['date'] != today) return true;
    if ((p['choice'] as String? ?? '').isNotEmpty) return false;
    return ((p['shown'] as num?)?.toInt() ?? 0) < maxPrompts;
  }

  /// 提案を出したことを数える。
  Future<void> markShown() async {
    final today = AgendaService.today;
    final p = _prompt;
    final shown = p['date'] == today ? (p['shown'] as num?)?.toInt() ?? 0 : 0;
    await _box
        ?.put(_promptKey, {'date': today, 'shown': shown + 1, 'choice': ''});
  }

  /// 「聞く」(listen)・「今日はいい」(skip)を覚える。「あとで」は覚えない(次に開いたときにまた出す)。
  Future<void> choose(String choice) async {
    final p = _prompt;
    await _box?.put(
        _promptKey, {...p, 'date': AgendaService.today, 'choice': choice});
  }

  // ---- 取得 ----

  Future<Directory> _dir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/morning_audio');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  Future<File?> cached(String date) async {
    final file = File('${(await _dir()).path}/$date.m4a');
    if (!file.existsSync() || file.lengthSync() == 0) return null;
    // サーバーで作り直された(大きさが違う)ときは、取り直す。
    final size = info?.date == date ? info!.size : 0;
    if (size > 0 && file.lengthSync() != size) {
      if (playingDate == date) return file;
      file.deleteSync();
      return null;
    }
    return file;
  }

  /// その日の音声を端末に取ってくる(取ってあればそれを使う)。失敗したら null で [error] に理由。
  Future<File?> download(HomeSyncApi api, String date) => _pending[date] ??=
      _download(api, date).whenComplete(() => _pending.remove(date));

  Future<File?> _download(HomeSyncApi api, String date) async {
    final have = await cached(date);
    if (have != null) return have;
    _downloading.add(date);
    error = null;
    notifyListeners();
    try {
      final key =
          info?.date == date ? info!.key : MorningAudioInfo.keyFor(date);
      final bytes = await api.downloadBlob(key);
      if (bytes == null || bytes.isEmpty) {
        error = 'この日の音声はサーバーにありません';
        return null;
      }
      final dir = await _dir();
      final tmp = File('${dir.path}/$date.m4a.part');
      await tmp.writeAsBytes(bytes, flush: true);
      final file = await tmp.rename('${dir.path}/$date.m4a');
      await _prune(dir);
      return file;
    } catch (e) {
      error = '音声を取得できませんでした';
      debugPrint('morning audio download failed: $e');
      return null;
    } finally {
      _downloading.remove(date);
      notifyListeners();
    }
  }

  /// 端末に置く音声は新しい7日分まで。
  Future<void> _prune(Directory dir) async {
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.m4a'))
        .toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    for (final f in files.skip(7)) {
      try {
        f.deleteSync();
      } catch (_) {}
    }
  }

  // ---- 再生 ----

  /// 取ってきてから、前回の位置から再生する。
  Future<bool> play(HomeSyncApi? api, String date) async {
    if (playingDate != date) {
      final file = await cached(date) ??
          (api == null ? null : await download(api, date));
      if (file == null) {
        error ??= '自宅サーバーにつながっていません';
        notifyListeners();
        return false;
      }
      await _saveNow();
      try {
        await _configureSession();
        await player.setFilePath(file.path);
        final pos = (_box?.get('morningAudioPos:$date') as num?)?.toInt() ?? 0;
        final total = player.duration ?? Duration.zero;
        // 最後まで聞いた(残り10秒未満)ものは頭から。
        if (pos > 0 && total.inMilliseconds - pos > 10000) {
          await player.seek(Duration(milliseconds: pos));
        }
      } catch (e) {
        error = '音声を再生できませんでした';
        debugPrint('morning audio play failed: $e');
        notifyListeners();
        return false;
      }
      playingDate = date;
      _saveTimer?.cancel();
      _saveTimer =
          Timer.periodic(const Duration(seconds: 5), (_) => _saveNow());
      notifyListeners();
    }
    unawaited(player.play());
    return true;
  }

  Future<void> pause() async {
    await player.pause();
    await _saveNow();
  }

  Future<void> setSpeed(double speed) async {
    await player.setSpeed(speed);
    await _box?.put('morningAudioSpeed', speed);
    notifyListeners();
  }

  double get speed =>
      (_box?.get('morningAudioSpeed') as num?)?.toDouble() ?? 1.0;

  Future<void> _configureSession() async {
    if (_sessionReady) return;
    // ほかのアプリの音を止め、画面を消しても・消音スイッチでも流れるようにする。
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.speech());
    await player.setSpeed(speed);
    _sessionReady = true;
  }

  Future<void> _saveNow() async {
    final date = playingDate;
    if (date == null) return;
    await _box?.put('morningAudioPos:$date', player.position.inMilliseconds);
  }
}
