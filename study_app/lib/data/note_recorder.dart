import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'app_boxes.dart';

/// ノートに付けた録音1件。音声ファイルは端末に置き、家のサーバー経由で
/// 他の端末と同期する(他の端末では、再生するときに取りに行く)。
class NoteRecording {
  NoteRecording({
    required this.id,
    required this.docId,
    required this.fileName,
    required this.startedAt,
    required this.duration,
    required this.pageIndex,
    this.title,
  });

  final String id;

  /// Podcastなど、録音以外で作った音声の名前。
  final String? title;
  final String docId;
  final String fileName;
  final DateTime startedAt;
  final Duration duration;

  /// 録音を始めたときに開いていたページ。
  final int pageIndex;

  Map<String, Object> toMap() => {
        'id': id,
        'doc': docId,
        'file': fileName,
        'at': startedAt.millisecondsSinceEpoch,
        'ms': duration.inMilliseconds,
        'page': pageIndex,
        if (title != null) 'title': title!,
      };

  static NoteRecording? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final file = raw['file'];
    final at = raw['at'];
    if (file is! String || at is! int) return null;
    return NoteRecording(
      id: raw['id'] as String? ?? file,
      docId: raw['doc'] as String? ?? '',
      fileName: file,
      startedAt: DateTime.fromMillisecondsSinceEpoch(at),
      duration: Duration(milliseconds: raw['ms'] as int? ?? 0),
      pageIndex: raw['page'] as int? ?? 0,
      title: raw['title'] as String?,
    );
  }
}

/// 授業の録音。アプリ全体で1つだけ録音できる。
class NoteRecorder extends ChangeNotifier {
  NoteRecorder._();

  static final instance = NoteRecorder._();

  static const _boxName = 'note_recordings';
  static Box<dynamic>? _box;

  /// 録音を保存・削除したとき(同期が送るため)。
  static void Function(NoteRecording recording)? onSaved;
  static void Function(NoteRecording recording)? onDeleted;

  /// 手元に音声ファイルが無いとき、家のサーバーから取ってくる(同期が設定する)。
  static Future<Uint8List?> Function(NoteRecording recording)? fetchRemote;

  /// 一覧が変わった(他の端末から届いた・消えた)ことを画面に知らせる。
  static final ValueNotifier<int> changes = ValueNotifier(0);

  AudioRecorder? _recorder;
  String? _docId;
  String? _fileName;
  DateTime? _startedAt;
  int _pageIndex = 0;
  Timer? _ticker;

  /// 1秒ごとに進む。経過時間の表示だけがこれを見る(画面全体を毎秒描き直さない)。
  final ValueNotifier<int> secondTick = ValueNotifier<int>(0);

  bool get recording => _startedAt != null;

  /// 録音しているノート(別のノートを開いていても録音は続く)。
  String? get recordingDocId => _docId;

  Duration get elapsed => _startedAt == null
      ? Duration.zero
      : DateTime.now().difference(_startedAt!);

  static String format(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    final s = d.inSeconds % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  static Future<Directory> _folder() async {
    final base = await getApplicationDocumentsDirectory();
    final folder = Directory('${base.path}/recordings');
    if (!folder.existsSync()) await folder.create(recursive: true);
    return folder;
  }

  static Future<String> pathOf(NoteRecording recording) async =>
      '${(await _folder()).path}/${recording.fileName}';

  /// 録音を始める。マイクを使えなければfalse。
  Future<bool> start({required String docId, required int pageIndex}) async {
    if (recording || kIsWeb) return false;
    final recorder = _recorder ??= AudioRecorder();
    if (!await recorder.hasPermission()) return false;
    final now = DateTime.now();
    final fileName = '${docId}_${now.millisecondsSinceEpoch}.m4a';
    await recorder.start(
      const RecordConfig(
        encoder: AudioEncoder.aacLc,
        bitRate: 64000,
        sampleRate: 22050,
        numChannels: 1,
      ),
      path: '${(await _folder()).path}/$fileName',
    );
    _docId = docId;
    _fileName = fileName;
    _startedAt = now;
    _pageIndex = pageIndex;
    _ticker =
        Timer.periodic(const Duration(seconds: 1), (_) => secondTick.value++);
    notifyListeners();
    return true;
  }

  /// 録音を止めて保存する。
  Future<NoteRecording?> stop() async {
    final recorder = _recorder;
    final startedAt = _startedAt;
    final fileName = _fileName;
    final docId = _docId;
    if (recorder == null ||
        startedAt == null ||
        fileName == null ||
        docId == null) {
      return null;
    }
    await recorder.stop();
    _ticker?.cancel();
    final saved = NoteRecording(
      id: '${startedAt.microsecondsSinceEpoch}',
      docId: docId,
      fileName: fileName,
      startedAt: startedAt,
      duration: DateTime.now().difference(startedAt),
      pageIndex: _pageIndex,
    );
    _startedAt = null;
    _fileName = null;
    _docId = null;
    final box = await _open();
    final list = [saved, ...await recordings(docId)];
    await box.put(docId, [for (final r in list) r.toMap()]);
    notifyListeners();
    changes.value++;
    onSaved?.call(saved);
    return saved;
  }

  static Future<Box<dynamic>> _open() async {
    final box = _box;
    if (box != null && box.isOpen) return box;
    return _box = await AppBoxes.open(_boxName);
  }

  /// この端末にあるすべての録音(同期の最初の送信に使う)。
  static Future<List<NoteRecording>> allRecordings() async {
    final box = await _open();
    return [
      for (final raw in box.values)
        if (raw is List)
          ...raw.map(NoteRecording.fromMap).whereType<NoteRecording>(),
    ];
  }

  static Future<bool> hasFile(NoteRecording recording) async =>
      File(await pathOf(recording)).existsSync();

  /// 再生・文字起こしのために、音声ファイルの場所を返す。手元に無ければ
  /// 家のサーバーから取ってくる。取れなければ例外。
  static Future<String> ensureLocalFile(NoteRecording recording) async {
    final path = await pathOf(recording);
    if (File(path).existsSync()) return path;
    final bytes = await fetchRemote?.call(recording);
    if (bytes == null || bytes.isEmpty) {
      throw StateError('録音ファイルをダウンロードできませんでした。家のサーバーにつながるか確かめてください');
    }
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }

  /// 他の端末の録音を一覧に入れる(同じIDなら置き換える)。音声は再生時に取る。
  static Future<void> putRemote(NoteRecording recording) async {
    final box = await _open();
    final list = (await recordings(recording.docId))
      ..removeWhere((r) => r.id == recording.id)
      ..add(recording);
    list.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    await box.put(recording.docId, [for (final r in list) r.toMap()]);
    changes.value++;
  }

  /// 他の端末で消された録音を、この端末からも消す。
  static Future<void> removeRemote(String id) async {
    final box = await _open();
    for (final docId in box.keys.toList()) {
      final list = await recordings('$docId');
      final target = list.where((r) => r.id == id).firstOrNull;
      if (target == null) continue;
      final file = File(await pathOf(target));
      if (file.existsSync()) await file.delete();
      list.removeWhere((r) => r.id == id);
      await box.put(docId, [for (final r in list) r.toMap()]);
      changes.value++;
    }
  }

  static Future<List<NoteRecording>> recordings(String docId) async {
    final raw = (await _open()).get(docId);
    final list = raw is List
        ? raw.map(NoteRecording.fromMap).whereType<NoteRecording>().toList()
        : <NoteRecording>[];
    list.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return list;
  }

  /// 外で作った音声(Podcastなど)を、このノートの録音の一覧に加える。
  static Future<NoteRecording> addExternal({
    required String docId,
    required Uint8List bytes,
    required String extension,
    required String title,
    required Duration duration,
    int pageIndex = 0,
  }) async {
    final now = DateTime.now();
    final fileName = '${docId}_${now.millisecondsSinceEpoch}.$extension';
    await File('${(await _folder()).path}/$fileName').writeAsBytes(bytes);
    final saved = NoteRecording(
      id: '${now.microsecondsSinceEpoch}',
      docId: docId,
      fileName: fileName,
      startedAt: now,
      duration: duration,
      pageIndex: pageIndex,
      title: title,
    );
    final box = await _open();
    final list = [saved, ...await recordings(docId)];
    await box.put(docId, [for (final r in list) r.toMap()]);
    changes.value++;
    onSaved?.call(saved);
    return saved;
  }

  static Future<void> delete(NoteRecording recording) async {
    final file = File(await pathOf(recording));
    if (file.existsSync()) await file.delete();
    final list = await recordings(recording.docId)
      ..removeWhere((r) => r.id == recording.id);
    await (await _open())
        .put(recording.docId, [for (final r in list) r.toMap()]);
    changes.value++;
    onDeleted?.call(recording);
  }
}
