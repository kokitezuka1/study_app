import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'home_sync_engine.dart';
import 'note_recorder.dart';
import 'recording_insights.dart';
import 'app_boxes.dart';

/// 録音(音声・情報)と、その文字起こし・要約を、家のサーバー経由で端末間に同期する。
///
/// - 録音の情報: kv `recording:{id}`(NoteRecording の内容)
/// - 文字起こし・要約: kv `recordingInsight:{id}`
/// - 音声ファイル: blobs `recordings/{ファイル名}`。他の端末では、再生・文字起こしの
///   ときに取りに行く(全部を先にダウンロードしない)。
///
/// 送れなかったものは覚えておき、サーバーにつながったときに送り直す。
class RecordingSync {
  RecordingSync._();

  static final instance = RecordingSync._();

  static const _boxName = 'recording_sync_v1';

  HomeSyncEngine? _engine;
  Box<dynamic>? _state;
  bool _uploading = false;

  static String blobKey(NoteRecording r) => 'recordings/${r.fileName}';

  /// テストで、つなぎ直せるようにする。
  @visibleForTesting
  void detachForTest() {
    _engine = null;
    _state = null;
    _uploading = false;
    NoteRecorder.onSaved = null;
    NoteRecorder.onDeleted = null;
    NoteRecorder.fetchRemote = null;
    RecordingInsights.onStored = null;
    RecordingInsights.onDeleted = null;
  }

  Future<void> attach(HomeSyncEngine engine) async {
    if (!engine.enabled || _engine != null) return;
    _engine = engine;
    _state = await AppBoxes.open(_boxName);

    NoteRecorder.onSaved = (r) => unawaited(_queue(r));
    NoteRecorder.onDeleted = (r) => unawaited(_deleted(r));
    NoteRecorder.fetchRemote = (r) => engine.downloadImage(blobKey(r));
    RecordingInsights.onStored = (id, insight) =>
        unawaited(engine.putKv('recordingInsight:$id', insight.toMap()));
    RecordingInsights.onDeleted =
        (id) => unawaited(engine.putKv('recordingInsight:$id', null));

    engine.onKv('recording:', _onRemoteRecording);
    engine.onKv('recordingInsight:', _onRemoteInsight);
    engine.afterPull(_uploadPending);

    await _backfill();
  }

  /// 同期を始める前からこの端末にあった録音・文字起こしも送る(1回だけ)。
  Future<void> _backfill() async {
    final state = _state!;
    for (final r in await NoteRecorder.allRecordings()) {
      if (state.get('up:${r.id}') == true) continue;
      if (await NoteRecorder.hasFile(r)) {
        await state.put('pending:${r.id}', r.toMap());
      }
    }
    if (state.get('insightsBackfilled') != true) {
      for (final r in await NoteRecorder.allRecordings()) {
        final insight = await RecordingInsights.instance.load(r.id);
        if (insight.hasTranscript) {
          await _engine!.putKv('recordingInsight:${r.id}', insight.toMap());
        }
      }
      await state.put('insightsBackfilled', true);
    }
    unawaited(_uploadPending());
  }

  Future<void> _queue(NoteRecording r) async {
    await _state?.put('pending:${r.id}', r.toMap());
    await _uploadPending();
  }

  /// まだ送れていない録音を送る(音声を置いてから情報を書く)。
  Future<void> _uploadPending() async {
    final engine = _engine;
    final state = _state;
    if (engine == null || state == null || _uploading) return;
    _uploading = true;
    try {
      final keys = [
        for (final k in state.keys)
          if ('$k'.startsWith('pending:')) '$k',
      ];
      for (final key in keys) {
        final r = NoteRecording.fromMap(state.get(key));
        if (r == null) {
          await state.delete(key);
          continue;
        }
        final file = File(await NoteRecorder.pathOf(r));
        if (!file.existsSync()) {
          // 消された・他の端末から来た録音は送らない。
          await state.delete(key);
          continue;
        }
        final ok = await engine.putBlob(blobKey(r), await file.readAsBytes());
        if (!ok) break; // つながらない。次の受信のあとにまた試す。
        await engine.putKv('recording:${r.id}', r.toMap());
        await state.put('up:${r.id}', true);
        await state.delete(key);
      }
    } catch (error) {
      debugPrint('Recording upload failed: $error');
    } finally {
      _uploading = false;
    }
  }

  Future<void> _deleted(NoteRecording r) async {
    final engine = _engine;
    await _state?.delete('pending:${r.id}');
    if (engine == null) return;
    await engine.putKv('recording:${r.id}', null);
    await engine.removeBlob(blobKey(r));
  }

  Future<void> _onRemoteRecording(String id, Map<String, dynamic>? value,
      Map<String, dynamic> record) async {
    await _state?.put('up:$id', true);
    if (value == null) {
      await NoteRecorder.removeRemote(id);
      await RecordingInsights.instance.putRemote(id, null);
      return;
    }
    final recording = NoteRecording.fromMap(value);
    if (recording != null) await NoteRecorder.putRemote(recording);
  }

  Future<void> _onRemoteInsight(String id, Map<String, dynamic>? value,
      Map<String, dynamic> record) async {
    await RecordingInsights.instance.putRemote(
      id,
      value == null ? null : RecordingInsight.fromMap(value),
      editedMs: (record['edited'] as num?)?.toInt() ?? 0,
    );
  }
}
